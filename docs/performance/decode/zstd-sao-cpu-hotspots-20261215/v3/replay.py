"""Strict replay of both embedded v2 raw evidence and secondary v3 projection."""
import argparse
import io
import json
import os
from pathlib import Path, PurePosixPath
import tarfile

from lineage import require, sha, unpack, verify_parent
from pipeline import derive

TOOLS = ('pack.py', 'replay.py', 'lineage.py', 'pipeline.py', 'projection.py', 'projection-policy.json', 'negative.py')


def load(bundle):
    index = json.loads((bundle / 'archive-index.json').read_bytes()); files = {}; total = 0
    with tarfile.open(bundle / 'raw.tar.xz', 'r:xz') as archive:
        for member in archive:
            require(member.isfile() and not PurePosixPath(member.name).is_absolute() and '..' not in PurePosixPath(member.name).parts and
                    member.name not in files and 0 <= member.size <= 128 * 1024**2, 'Invalid v3 archive member')
            total += member.size; require(total <= 128 * 1024**2, 'V3 outer raw bound exceeded')
            files[member.name] = archive.extractfile(member).read()
    require(set(files) == set(index['files']), 'V3 archive scope changed')
    for name, item in index['files'].items():require(item == {'bytes': len(files[name]), 'sha256': sha(files[name])}, 'V3 raw digest changed')
    for name in TOOLS:require((bundle / name).read_bytes() == files['tools/' + name], 'V3 tool/policy changed')
    return files


def verify(files):
    lineage = json.loads(files['lineage.json']); parent_data = files['parent-v2/raw.tar.xz']; parent_index = files['parent-v2/archive-index.json']
    require(sha(parent_data) == lineage['parent_archive_sha256'] and sha(parent_index) == lineage['parent_index_sha256'], 'Immutable parent lineage changed')
    parent_files = unpack(parent_data, json.loads(parent_index)); parent = verify_parent(parent_files)
    rules = json.loads(parent_files['tools/source-group-rules.json']); policy = json.loads(files['tools/projection-policy.json'])
    result = derive(parent, rules, policy); require(result == json.loads(files['analysis-v3.json']), 'Secondary v3 projection differs')
    return {'schema': 'vort.zstd.sao-v3-projection-replay.v1', 'complete_replay': True, 'parent_v2_complete_replay': True,
            'parent_archive_sha256': lineage['parent_archive_sha256'], 'projection_v3': result,
            'unique_native_sample_IPs': parent['unique_native_sample_IPs'], 'source_bindings_and_all_native_IPs_reverified': True,
            'source_or_probe_executions': 0, 'new_capture_performed': False}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bundle', type=Path, default=Path(__file__).resolve().parent)
    parser.add_argument('--out', type=Path)
    parser.add_argument('--negative-tests', action='store_true')
    args = parser.parse_args(); os.sched_setaffinity(0, {0}); files = load(args.bundle)
    if args.negative_tests:
        from negative import negative_tests
        result = negative_tests(files)
    else:result = verify(files)
    if args.out:
        with args.out.open('x') as output:json.dump(result, output, indent=2, sort_keys=True); output.write('\n')
    print(json.dumps({'complete_replay': result.get('complete_replay'), 'parent_v2_complete_replay': result.get('parent_v2_complete_replay'),
                      'negative_tests': result.get('passed')}))
