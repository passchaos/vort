#!/usr/bin/env python3
"""Verify archived post-rebase receipts without building or decoding."""
import argparse
import hashlib
import json
from pathlib import Path
import runpy
import tarfile

ROOT = Path(__file__).resolve().parent
GATE = runpy.run_path(str(ROOT / 'gate_replay.py'))


def require(condition, message):
    if not condition:
        raise ValueError(message)


def identity(data):
    return dict(bytes=len(data), sha256=hashlib.sha256(data).hexdigest())


def read_archive(path):
    with tarfile.open(path, 'r:xz') as archive:
        values = {}
        for member in archive.getmembers():
            require(member.isfile() and member.name not in values and
                    not member.name.startswith('/') and '..' not in Path(member.name).parts,
                    'regular unique archive member')
            values[member.name] = archive.extractfile(member).read()
    return values


def stable_records(report):
    values = json.loads(json.dumps(report['records']))
    for value in values:
        value['header'].pop('stream_addresses', None)
    return values


def replay():
    data = (ROOT / 'integration-records.tar.xz').read_bytes()
    values = read_archive(ROOT / 'integration-records.tar.xz')
    index = json.loads(values.pop('index.json'))
    require({name: identity(value) for name, value in values.items()} == index,
            'all integration member identities')
    info = json.loads(values['identity.json'])
    _, selected, _ = GATE['load'](ROOT)
    require(info['source_files'] == json.loads(selected['source-identity.json']),
            'seven integration source identities equal original gate sources')
    require(info['base_production_changes'] == ['src/snappy/match_copy.zig'],
            'declared intervening code changes')
    checks = json.loads(values['checks.json'])
    require(len(checks) == 7 and all(item['exit_code'] == 0 for item in checks),
            'seven post-rebase format and evidence checks')
    require(values['build/exit'] == b'0\n' and
            b'Build Summary: 16/16 steps succeeded; 12/12 tests passed' in values['build/stderr'],
            'terminal integration build and observer tests')
    build_args = json.loads(values['build/command.json'])
    require('test-zstd' in build_args and 'build-zstd-decode-coverage' in build_args and
            '-Doptimize=ReleaseSafe' in build_args and
            '-Dzstd-test-filter=Zstd diagnostic observer' in build_args,
            'declared integration build command')
    audit = json.loads(values['source-audit/stdout'])
    require(values['source-audit/exit'] == b'0\n' and
            audit['optional_live_seven_files_verified'], 'live source audit')
    with tarfile.open(ROOT / 'raw.tar.xz', 'r:xz') as original:
        rows = []
        for wire in ['sao-full-L3', 'x-ray-65536-L3', 'nci-65536-L19']:
            for lifecycle in ['cold', 'prepared']:
                key = wire + '-' + lifecycle
                prefix = 'cli/' + key + '/'
                require(values[prefix + 'exit'] == b'0\n', 'terminal CLI exit: ' + key)
                current = json.loads(values[prefix + 'report.json'])
                previous = json.load(original.extractfile('records/reports/' + key + '/report.json'))
                require(current['complete'] and current['executable_sha256'] == info['executable_sha256']
                        and current['lifecycle'] == lifecycle and not current['performance_claim'],
                        'complete instrumented report: ' + key)
                for field in ['input_sha256', 'encoded_sha256', 'decoded_sha256', 'validation',
                              'priming_validation', 'record_count', 'sequence_counts']:
                    require(current[field] == previous[field], 'stable ' + field + ': ' + key)
                require(stable_records(current) == stable_records(previous),
                        'all execution records except process addresses: ' + key)
                rows.append(dict(key=key, record_count=current['record_count'],
                                 sequence_counts=current['sequence_counts'], exit_code=0))
    return dict(schema='vort.zstd-current-path-integration.v1', archive=identity(data),
                indexed_members=len(values), tested_revision=info['revision'],
                base_revision=info['base_revision'], source_files_verified=7,
                original_full_gates_reexecuted=False, rebased_whole_tree_gate_claim=False,
                post_rebase_build_steps=16, observer_tests_passed=12,
                post_rebase_checks_passed=7, cli_reports=rows,
                executable_sha256=info['executable_sha256'],
                original_payloads_archived=False, offline_codec_executions=0,
                performance_claim=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', type=Path)
    args = parser.parse_args()
    result = replay()
    if args.check:
        require(result == json.loads(args.check.read_text()), 'published integration output')
    print(json.dumps(result, indent=2, sort_keys=True))


if __name__ == '__main__':
    main()
