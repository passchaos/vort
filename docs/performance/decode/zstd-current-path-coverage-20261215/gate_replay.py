#!/usr/bin/env python3
"""Independently verify sealed old-source gates; never build or execute a codec."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import sys
import tarfile

ROOT = Path(__file__).resolve().parent
RAW_SHA = '4abec7a0562372fa565ea727781f0ea5738adf3699e02e29148b5ed846c8afc4'
GATE_SHA = '2a27181c2c7a0d7a11255128db01a1341ae4da19d0bc720ce7344d34c716571b'
SOURCE_SHA = '3598e92fe148635506f5dfe8cd56d1c8babbfd8ff3eefb75eeb50feb05ffb6ef'
SUMMARY = 'Build Summary: 573/573 steps succeeded; 6533/6535 tests passed (2 skipped)'
SOURCE_NAMES = {'build.zig', 'build/zstd_decode_coverage.zig', 'src/zstd.zig',
                'src/zstd/decode/coverage.zig', 'src/zstd/decode/coverage_tests.zig',
                'tools/zstd/decode_coverage.zig', 'tools/zstd/decode_coverage/files.zig'}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def pairs(items):
    result = {}
    for key, value in items:
        require(key not in result, 'duplicate JSON key: ' + key)
        result[key] = value
    return result


def document(data):
    return json.loads(data, object_pairs_hook=pairs)


def identity(data):
    return {'sha256': sha(data), 'bytes': len(data)}


def inventory(records):
    index = document(records['internal-SHA256.json'])
    require(set(index) == set(records) - {'internal-SHA256.json'}, 'complete member inventory')
    for name, value in index.items():
        require(value == identity(records[name]), 'member SHA256/bytes: ' + name)
    return len(index)


def load(root):
    raw = (root / 'gate-records.tar.xz').read_bytes()
    metadata = document((root / 'gate-archive.json').read_bytes())
    require(metadata['schema'] == 'vort.zstd-current-path-gate-archive.v2' and
            metadata['receipt_prefix'] == 'full-gate-space-rerun', 'sealed gate archive schema/prefix')
    require(metadata['sha256'] == sha(raw) == GATE_SHA and metadata['bytes'] == len(raw),
            'frozen gate external SHA256/bytes')
    records = {}
    total = 0
    with tarfile.open(fileobj=io.BytesIO(raw), mode='r:xz') as archive:
        for member in archive:
            require(member.isfile() and member.name.startswith('records/'), 'regular records member')
            name = member.name[len('records/'):]
            path = PurePosixPath(name)
            require(name and not path.is_absolute() and str(path) == name and
                    all(p not in ('', '.', '..') for p in name.split('/')) and
                    '\\' not in name and '\0' not in name and name not in records, 'safe unique member')
            total += member.size
            require(0 <= member.size <= 16 * 1024 * 1024 and total <= 256 * 1024 * 1024 and
                    len(records) < 10000, 'gate archive extent')
            data = archive.extractfile(member).read()
            require(len(data) == member.size, 'complete gate member bytes')
            records[name] = data
    require(metadata['indexed_files'] == inventory(records) and metadata['members'] == len(records) and
            metadata['uncompressed_bytes'] == total, 'archive metadata inventory totals')
    primary = (root / 'raw.tar.xz').read_bytes()
    require(sha(primary) == RAW_SHA, 'unchanged primary raw SHA256')
    selected = {}
    wanted = {'source-identity.json', 'source-stability.json'} | {'source/' + name for name in SOURCE_NAMES}
    with tarfile.open(fileobj=io.BytesIO(primary), mode='r:xz') as archive:
        for member in archive:
            name = member.name[len('records/'):] if member.name.startswith('records/') else ''
            if name in wanted:
                require(member.isfile() and name not in selected, 'unique primary source member')
                selected[name] = archive.extractfile(member).read()
    require(set(selected) == wanted, 'all seven primary source files and identities')
    return records, selected, metadata


def verify(records, selected):
    indexed = inventory(records)
    require(sha(selected['source-identity.json']) == SOURCE_SHA, 'frozen seven-source identity SHA256')
    ids = document(selected['source-identity.json'])
    require(set(ids) == SOURCE_NAMES, 'exact seven-file source scope')
    require(records['source-identity.json'] == selected['source-identity.json'], 'gate identities equal primary')
    for name, expected in ids.items():
        require(identity(selected['source/' + name]) == expected, 'primary source SHA256/bytes: ' + name)
    stability = document(records['source-stability.json'])
    require(records['source-stability.json'] == selected['source-stability.json'] and
            stability['files'] == ids and stability['unchanged_since_full_gate_start'] is True,
            'recorded original source stability')
    scope = document(records['gate-scope.json'])
    require(scope['base_revision'] == '604853a' and
            scope['production_epoch'] == '8e9f46beab8d882ebae7aa49990653bcabe65f70' and
            scope['checked_files'] == ids and scope['current_seven_files_match_frozen'] is True and
            scope['source_stability_receipt_verified'] is True, 'exact old-source gate stage')
    for field in ('full_source_dependency_audit', 'full_program_byte_identity_claim',
                  'Generic_pilot_gate_claim', 'rebased_tree_gate_claim'):
        require(scope[field] is False, 'source scope promotion: ' + field)
    receipts = {}
    for configuration, prefix, line_number, jobs, affinity in (
            ('ReleaseSafe', 'full-gate-space-rerun', 572, '-j4', '1-5,7-15'),
            ('default', 'full-gate-default', 708, '-j8', '1-6,9-14')):
        base = 'receipts/' + configuration + '/'
        receipt = document(records[base + 'receipt.json'])
        command = document(records[base + 'command.json'])
        expected_files = {name[len(base):]: identity(data) for name, data in records.items()
                          if name.startswith(base) and name != base + 'receipt.json'}
        require(receipt['files'] == expected_files, 'receipt complete file hashes: ' + configuration)
        require(command == receipt['argv'] and command[:6] == ['taskset', '-c', affinity, 'zig', 'build', jobs] and
                command[6:9] == ['test', 'check', 'check-wasm'] and command[-2:] == ['--summary', 'all'],
                'full gate command and configuration: ' + configuration)
        optimize = [v for v in command if v.startswith('-Doptimize=')]
        require(optimize == (['-Doptimize=ReleaseSafe'] if configuration == 'ReleaseSafe' else []),
                'Safe/default optimize configuration')
        if configuration == 'default':
            require(records[base + 'command.argv'].decode().splitlines() == command, 'original default argv')
        require(records[base + 'exit'].strip() == b'0' and receipt['terminal_exit_code'] == 0,
                'terminal successful gate exit: ' + configuration)
        lines = records[base + 'stderr'].decode().splitlines()
        summaries = [(i, text) for i, text in enumerate(lines, 1) if text.startswith('Build Summary:')]
        require(summaries == [(line_number, SUMMARY)] and receipt['full_gate_summary'] == SUMMARY and
                receipt['summary_line'] == line_number and receipt['configuration'] == configuration and
                receipt['source_receipt_prefix'] == prefix, 'exact full final summary: ' + configuration)
        wasm = document(records[base + 'stdout'])
        require(wasm['target'] == 'wasm32-wasi' and wasm['tests_passed'] == 44 and wasm['exit_code'] == 0,
                'recorded WASI stdout terminal success')
        receipts[configuration] = receipt
    require(records['observer-contracts/exit'].strip() == b'0', 'terminal observer contracts')
    history = {}
    for prefix in ('full-gate', 'full-gate-rerun'):
        base = 'history/' + prefix + '/'
        record = document(records[base + 'receipt.json'])
        expected = {name[len(base):]: identity(data) for name, data in records.items()
                    if name.startswith(base) and name != base + 'receipt.json'}
        require(record['files'] == expected and record['adopted_as_success'] is False,
                'historical receipts preserved without adoption')
        if prefix == 'full-gate':
            require(base + 'exit' not in records and record['terminal_exit_code'] is None and
                    record['status'] == 'missing_terminal_exit_receipt', 'initial missing terminal receipt')
        else:
            require(records[base + 'exit'].strip() == b'1' and record['terminal_exit_code'] == 1 and
                    record['status'] == 'terminal_failure' and record['full_gate_summaries'] ==
                    ['Build Summary: 568/573 steps succeeded (2 failed); 259/259 tests passed'] and
                    b'No space left on device' in records[base + 'stderr'], 'historical failed Safe rerun')
        history[prefix] = record
    restoration = document(records['cli-contracts/frozen-source-restoration.json'])
    for name, item in restoration['source_identities'].items():
        require(name in ids and item['current_sha256'] == item['frozen_sha256'] == ids[name]['sha256'] and
                item['byte_equal'] is True, 'final CLI frozen-source restoration')
    return dict(schema='vort.zstd-current-path-gate-replay.v1', complete=True,
                indexed_members_verified=indexed, receipts=receipts, history=history,
                primary_raw_sha256=RAW_SHA, primary_source_files_verified=7,
                source_scope=scope, terminal_gate_successes=2, observer_contract_exit=0,
                CLI_frozen_source_restoration_verified=True,
                independent_full_source_audit=False, temporal_stability_independently_observed=False,
                performance_claim=False, Generic_pilot_gate_claim=False, rebased_tree_gate_claim=False,
                build_executions=0, codec_executions=0, profile_capture_executions=0)


def reseal(records):
    for configuration in ('ReleaseSafe', 'default'):
        base = 'receipts/' + configuration + '/'
        receipt = document(records[base + 'receipt.json'])
        receipt['files'] = {name[len(base):]: identity(data) for name, data in records.items()
                            if name.startswith(base) and name != base + 'receipt.json'}
        records[base + 'receipt.json'] = json.dumps(receipt).encode()
    records['internal-SHA256.json'] = json.dumps({name: identity(data) for name, data in records.items()
                                                if name != 'internal-SHA256.json'}).encode()


def negatives(records, selected):
    cases = []
    def add(label, mutate, repair=True):
        changed = dict(records)
        mutate(changed)
        if repair:
            reseal(changed)
        try:
            verify(changed, selected)
        except (ValueError, KeyError, TypeError, IndexError) as error:
            cases.append(dict(case=label, rejected=True, reason=str(error)))
        else:
            raise ValueError('negative gate mutation accepted: ' + label)
    def change_json(records, path, mutate):
        value = document(records[path])
        mutate(value)
        records[path] = json.dumps(value).encode()
    add('member-hash', lambda v: v.update({'observer-contracts/exit': b'1\n'}), False)
    add('Safe-nonzero-exit', lambda v: v.update({'receipts/ReleaseSafe/exit': b'1\n'}))
    add('default-nonzero-exit', lambda v: v.update({'receipts/default/exit': b'1\n'}))
    add('incomplete-full-summary', lambda v: v.update({'receipts/ReleaseSafe/stderr':
        v['receipts/ReleaseSafe/stderr'].replace(SUMMARY.encode(), b'Build Summary: 572/573 steps succeeded')}))
    add('skipped-count', lambda v: v.update({'receipts/default/stderr':
        v['receipts/default/stderr'].replace(b'(2 skipped)', b'(0 skipped)')}))
    add('receipt-line-number', lambda v: change_json(v, 'receipts/default/receipt.json',
        lambda q: q.update(summary_line=707)))
    add('missing-check-wasm', lambda v: change_json(v, 'receipts/ReleaseSafe/command.json',
        lambda q: q.remove('check-wasm')))
    add('Generic-source-promotion', lambda v: change_json(v, 'gate-scope.json',
        lambda q: q.update(Generic_pilot_gate_claim=True)))
    add('rebased-source-promotion', lambda v: change_json(v, 'gate-scope.json',
        lambda q: q.update(rebased_tree_gate_claim=True)))
    add('unknown-source-ownership', lambda v: change_json(v, 'gate-scope.json',
        lambda q: q['checked_files'].update({'unknown.zig': {'sha256': '0' * 64, 'bytes': 0}})))
    add('full-source-audit-promotion', lambda v: change_json(v, 'gate-scope.json',
        lambda q: q.update(full_source_dependency_audit=True)))
    add('missing-source-stability', lambda v: change_json(v, 'source-stability.json',
        lambda q: q.update(unchanged_since_full_gate_start=False)))
    return dict(all_rejected=True, semantic_mutations=len(cases), cases=cases,
                original_archive_or_source_mutated=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, default=ROOT)
    parser.add_argument('--source-root', type=Path, help='optional read-only check of exactly seven live files')
    parser.add_argument('--negative-tests', action='store_true')
    parser.add_argument('--check', type=Path)
    args = parser.parse_args()
    os.sched_setaffinity(0, {0})
    records, selected, metadata = load(args.root)
    result = verify(records, selected)
    require(metadata['receipts'] == result['receipts'] and metadata['history'] == result['history'] and
            metadata['full_gate_exit'] == 0 and metadata['full_gate_summary'] == SUMMARY, 'published gate receipts')
    if args.source_root:
        ids = document(selected['source-identity.json'])
        require({name: identity((args.source_root / name).read_bytes()) for name in ids} == ids,
                'optional seven live source/build files equal original frozen stage')
        result['optional_live_seven_files_verified'] = True
    output = {'result': result, 'negative_tests': negatives(records, selected)} if args.negative_tests else result
    if args.check:
        require(output == document(args.check.read_bytes()), 'published gate replay output equality')
    print(json.dumps(output, indent=2, sort_keys=True))


if __name__ == '__main__':
    try:
        main()
    except (ValueError, KeyError, TypeError, IndexError, OSError, tarfile.TarError) as error:
        print('gate replay rejected: ' + str(error), file=sys.stderr)
        sys.exit(1)
