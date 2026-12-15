#!/usr/bin/env python3
"""Freeze terminal Huffman word-packing records; never build or run a codec."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import tarfile

ROOT = Path(__file__).resolve().parent
SOURCE = Path('/tmp/vort-zstd-huf-word-pack-20261216')
SUPPORT = Path('/home/passchaos/project-z/vort/docs/performance/decode/zstd-generic-field-wide-20261215/replay_support.py')
SUPPORT_SHA = 'cc46ee36122573d357adb8caf18574a3cd2986feec465298fd62b7474a5683a7'


def identity(data):
    return {'sha256': hashlib.sha256(data).hexdigest(), 'bytes': len(data)}


def main(source, destination):
    os.sched_setaffinity(0, {0})
    for name in ('contracts.exit', 'verify-public.exit', 'combined/word-contracts.exit',
                 'combined/field-contracts.exit', 'combined/verify-public.exit', 'coverage/observe.exit'):
        if (source / name).read_bytes().strip() != b'0':
            raise ValueError('Required terminal correctness receipt: ' + name)
    if (source / 'screen/run.exit').read_bytes().strip() != b'2':
        raise ValueError('Expected terminal partial-screen exit 2')
    result_bytes = (source / 'screen/result.json').read_bytes()
    result = json.loads(result_bytes)
    if result['complete'] is not False or result['contrasts'] != {}:
        raise ValueError('Preserve the original partial result and empty aggregate contrasts')
    def retained(path):
        parts = path.relative_to(source).parts
        return path.is_file() and '__pycache__' not in parts and parts[0] not in (
            'package', 'install', 'diagnostic-install') and parts[:2] != ('combined', 'install')
    files = sorted(path for path in source.rglob('*') if retained(path))
    if any(path.is_symlink() for path in files):
        raise ValueError('Archive only frozen regular producer files')
    values = {path.relative_to(source).as_posix(): path.read_bytes() for path in files}
    index = {name: identity(data) for name, data in values.items()}
    values['artifact-index.json'] = (json.dumps(index, indent=2, sort_keys=True) + '\n').encode()
    destination.mkdir(parents=True, exist_ok=True)
    archive_path = destination / 'raw.tar.xz'
    with tarfile.open(archive_path, 'x:xz', preset=3) as archive:
        for name, data in sorted(values.items()):
            member = tarfile.TarInfo(name)
            member.size = len(data)
            member.mode = 0o644
            archive.addfile(member, io.BytesIO(data))
    for name, record in index.items():
        if identity((source / name).read_bytes()) != record:
            raise ValueError('Producer file changed during sealing: ' + name)
    support = SUPPORT.read_bytes()
    if identity(support)['sha256'] != SUPPORT_SHA:
        raise ValueError('Pinned local statistics support changed')
    (destination / 'replay_support.py').write_bytes(support)
    (destination / 'result.json').write_bytes(result_bytes)
    metadata = {
        'schema': 'vort.zstd-huf-word-pack-archive.v1',
        'archive_sha256': identity(archive_path.read_bytes())['sha256'],
        'compressed_bytes': archive_path.stat().st_size,
        'uncompressed_bytes': sum(map(len, values.values())),
        'members': len(values),
        'indexed_files': len(index),
        'result_identity': identity(result_bytes),
        'statistics_support_identity': identity(support),
        'producer_files_byte_stable_during_sealing': True,
        'includes': 'Frozen root receipts/scripts and all screen, coverage, public-api, reproduction, '
                    'codegen, history and combined records; all three performance ELFs and reference',
        'excludes': 'Active package/, Python bytecode caches, root install/, root diagnostic-install/, '
                    'combined/install/ duplicate installations; diagnostic ELF is not a performance sample',
        'screen_complete': False,
        'screen_terminal_exit': 2,
        'performance_adopted': False,
        'full_gate_claim': False,
        'global_parity_or_leadership_claim': False,
        'build_executions': 0,
        'codec_executions': 0,
        'benchmark_executions': 0,
    }
    (destination / 'archive.json').write_text(json.dumps(metadata, indent=2, sort_keys=True) + '\n')
    print(json.dumps(metadata, sort_keys=True))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path, default=SOURCE)
    parser.add_argument('--destination', type=Path, default=ROOT)
    args = parser.parse_args()
    main(args.source, args.destination)
