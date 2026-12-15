"""Seal existing Safe/default gate receipts without builds or primary-raw edits."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import re
import tarfile


SUMMARY = 'Build Summary: 573/573 steps succeeded; 6533/6535 tests passed (2 skipped)'
PREFIXES = {'ReleaseSafe': 'full-gate-space-rerun', 'default': 'full-gate-default'}


def identity(data):
    return dict(sha256=hashlib.sha256(data).hexdigest(), bytes=len(data))


def encoded(value):
    return (json.dumps(value, indent=2, sort_keys=True) + '\n').encode()


def command(gate, prefix):
    path = gate / (prefix + '.command.json')
    if path.is_file():
        data = path.read_bytes()
        return data, json.loads(data), None
    data = (gate / (prefix + '.argv')).read_bytes()
    argv = data.decode().splitlines()
    return encoded(argv), argv, data


def receipt(gate, prefix, configuration, values):
    base = 'receipts/' + configuration + '/'
    command_data, argv, original_argv = command(gate, prefix)
    values[base + 'command.json'] = command_data
    if original_argv is not None:
        values[base + 'command.argv'] = original_argv
    for suffix in ('stdout', 'stderr', 'exit'):
        values[base + suffix] = (gate / (prefix + '.' + suffix)).read_bytes()
    if values[base + 'exit'].strip() != b'0':
        raise ValueError('Full correctness gate must reach terminal success: ' + prefix)
    summaries = [(i, line) for i, line in enumerate(values[base + 'stderr'].decode().splitlines(), 1)
                 if line.startswith('Build Summary:')]
    if len(summaries) != 1 or summaries[0][1] != SUMMARY:
        raise ValueError('Exact complete gate summary required: ' + prefix)
    result = dict(configuration=configuration, source_receipt_prefix=prefix,
                  terminal_exit_code=0, full_gate_summary=SUMMARY,
                  summary_line=summaries[0][0], argv=argv,
                  files={name[len(base):]: identity(data) for name, data in values.items()
                         if name.startswith(base)})
    values[base + 'receipt.json'] = encoded(result)
    return result


def historical(gate, prefix, values):
    base = 'history/' + prefix + '/'
    command_data, argv, original_argv = command(gate, prefix)
    values[base + 'command.json'] = command_data
    if original_argv is not None:
        values[base + 'command.argv'] = original_argv
    for suffix in ('stdout', 'stderr', 'exit'):
        path = gate / (prefix + '.' + suffix)
        if path.is_file():
            values[base + suffix] = path.read_bytes()
    exit_data = values.get(base + 'exit')
    result = dict(source_receipt_prefix=prefix, argv=argv,
                  status='terminal_failure' if exit_data is not None else 'missing_terminal_exit_receipt',
                  terminal_exit_code=int(exit_data) if exit_data is not None else None,
                  full_gate_summaries=re.findall(r'^Build Summary:[^\n]+',
                                                values[base + 'stderr'].decode(), re.M),
                  adopted_as_success=False,
                  files={name[len(base):]: identity(data) for name, data in values.items()
                         if name.startswith(base)})
    values[base + 'receipt.json'] = encoded(result)
    return result


def main(source, package, gate_prefix):
    gate = source / 'verification'
    if gate_prefix not in PREFIXES.values():
        raise ValueError('Only the finalized Safe/default receipts can seal this package')
    if (gate / 'observer-contracts.exit').read_bytes().strip() != b'0':
        raise ValueError('Observer contracts must reach terminal success')
    values = {name: (source / name).read_bytes()
              for name in ('source-identity.json', 'source-stability.json')}
    identities = json.loads(values['source-identity.json'])
    stability = json.loads(values['source-stability.json'])
    if stability['files'] != identities or stability['unchanged_since_full_gate_start'] is not True:
        raise ValueError('Original seven-file source-stability receipt mismatch')
    worktree = package.resolve().parents[3]
    current = {name: identity((worktree / name).read_bytes()) for name in identities}
    if current != identities:
        raise ValueError('Checked seven current source/build files differ from original frozen identities')
    values['gate-scope.json'] = encoded(dict(
        schema='vort.zstd-current-path-gate-source-scope.v1', base_revision='604853a',
        production_epoch='8e9f46beab8d882ebae7aa49990653bcabe65f70',
        checked_worktree=str(worktree), checked_files=current,
        current_seven_files_match_frozen=True, source_stability_receipt_verified=True,
        full_source_dependency_audit=False, full_program_byte_identity_claim=False,
        Generic_pilot_gate_claim=False, rebased_tree_gate_claim=False,
        scope='Original 604853a plus observer stage; exactly seven frozen source/build files. '
              'Temporal stability is a recorded producer receipt, not continuous independent observation. '
              'Other dependencies, later Generic pilot and rebased full tree are outside this gate identity.'))
    receipts = {configuration: receipt(gate, prefix, configuration, values)
                for configuration, prefix in PREFIXES.items()}
    history = {prefix: historical(gate, prefix, values) for prefix in ('full-gate', 'full-gate-rerun')}
    for suffix in ('command.json', 'stdout', 'stderr', 'exit'):
        values['observer-contracts/' + suffix] = (gate / ('observer-contracts.' + suffix)).read_bytes()
    for name in ('affinity-transition.json', 'space-recovery-20261215.json'):
        values['history/' + name] = (gate / name).read_bytes()
    # Preserve final CLI/restoration records, excluding corpus payloads and
    # links. The frozen primary raw retains its original CLI evidence unchanged.
    for path in sorted((source / 'cli-contracts').rglob('*')):
        if path.is_file() and not path.is_symlink() and '__pycache__' not in path.parts:
            if path.suffix in ('.json', '.py', '.md') or path.name in ('stdout', 'stderr', 'exit', 'SHA256SUMS'):
                values[path.relative_to(source).as_posix()] = path.read_bytes()
    index = {name: identity(data) for name, data in values.items()}
    values['internal-SHA256.json'] = (json.dumps(index, indent=2, sort_keys=True) + '\n').encode()
    destination = package / 'gate-records.tar.xz'
    with tarfile.open(destination, 'x:xz', preset=3) as archive:
        for name, data in sorted(values.items()):
            entry = tarfile.TarInfo('records/' + name)
            entry.size, entry.mode = len(data), 0o644
            archive.addfile(entry, io.BytesIO(data))
    result = dict(schema='vort.zstd-current-path-gate-archive.v2', receipt_prefix=gate_prefix,
                  full_gate_exit=0, full_gate_summary=SUMMARY, receipts=receipts, history=history,
                  sha256=hashlib.sha256(destination.read_bytes()).hexdigest(), bytes=destination.stat().st_size,
                  members=len(values), indexed_files=len(index), uncompressed_bytes=sum(map(len, values.values())),
                  source_scope='Original 604853a plus observer, seven checked files; no Generic/rebased full-tree claim',
                  build_executions=0, codec_executions=0, profile_capture_executions=0)
    (package / 'gate-archive.json').write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps(result))


if __name__ == '__main__':
    os.sched_setaffinity(0, {0})
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('package', type=Path)
    parser.add_argument('--gate-prefix', choices=('full-gate', 'full-gate-rerun', 'full-gate-default',
                                                'full-gate-space-rerun'), default='full-gate-space-rerun')
    args = parser.parse_args()
    main(args.source, args.package, args.gate_prefix)
