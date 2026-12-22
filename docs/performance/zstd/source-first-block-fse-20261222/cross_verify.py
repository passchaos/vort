"""Offline source and cross-target evidence verification. See --help for replay inputs."""
import argparse
import hashlib
import importlib.util
import json
import os
import re
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
BASE = "f48ce57ea4dc59a4d22bde23fb50b1183c8e4dc8"
FORMAL = "ef95dd5b7703d336fb29acec20d7b7208927bcf3"
PARENT = "d8969a1ac0b6761fd691c13e92c172d7c35f6cf2"
CROSS_SUMS = "8846f75f4c1bb12c62dfe313935fa240e576ec4faef77f675de8d0495f4905b4"
OLD_SUMS = "93875140ed65ee02c1ed5ba969b70b5b2a3f0edefc1423c0a58e306b752ced1c"
FSE_SUMS = "efd77f0e2fbeb87cf31f1a21a5edf4e2d8ae48e8cabc74012fb771c0c3c52037"
SOURCE_ARCHIVE = "source.tar.gz"
ZIG_ARCHIVE = "tools/zig-x86_64-linux-0.16.0.tar.xz"
RUNNERS = "tools/runtimes.tar.xz"
OPTIONAL = {SOURCE_ARCHIVE, ZIG_ARCHIVE, RUNNERS}


def sha(path):
    with path.open('rb') as stream:
        digest = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def read(path):
    return json.loads(path.read_bytes())


def sums(folder, expected):
    manifest = folder / 'SHA256SUMS'
    assert sha(manifest) == expected, manifest
    return {name: h for h, name in (line.split(maxsplit=1) for line in manifest.read_text().splitlines())}


def module_from(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def formal_source(cross, old, fse_package, proof, producer, ids):
    """Verify the cumulative and incremental patches against the formal whole src tree."""
    source_proof = fse_package / 'source-proof.tar.xz'
    changed = ids['changed_files']
    with tempfile.TemporaryDirectory() as directory:
        view = Path(directory)
        (view / 'tools').mkdir()
        (view / 'tools/wasi_test_gate.js').symlink_to(old / 'tools/wasi_test_gate.js')
        for name in ('identities.json', 'candidate.patch', 'instrument.py',
                     'contract_events.zig', 'diagnostic-sources.json'):
            (view / name).symlink_to(cross / name)
        # Authenticates f48 commit, root, src, three preimages and WASI driver.
        # Applies the cumulative patch and recreates every diagnostic source.
        proof.source_proof(source_proof, view)

    assert proof.COMMIT == BASE == ids['baseline']
    tree = {}
    with tempfile.TemporaryDirectory() as directory, tarfile.open(source_proof) as base:
        stage = Path(directory)
        paths = {}
        for line in base.extractfile('src.ls-tree').read().split(b'\0'):
            if not line:
                continue
            attributes, name = line.split(b'\t', 1)
            mode, kind, ident = attributes.split()
            assert kind == b'blob' and name.startswith(b'src/')
            *directories, leaf = name[4:].split(b'/')
            parent = tree
            for entry in directories:
                parent = parent.setdefault(entry, {})
            assert leaf not in parent
            parent[leaf] = (mode, bytes.fromhex(ident.decode()))
        assert producer.hash_tree(tree).hex() == ids['baseline_src_tree'] == proof.TREE
        for name in changed:
            *directories, leaf = name.removeprefix('src/').encode().split(b'/')
            parent = tree
            for entry in directories:
                parent = parent[entry]
            paths[name] = parent, leaf
            if leaf in parent:
                data = base.extractfile('preimages/' + name).read()
                assert parent[leaf] == (b'100644', proof.oid(b'blob', data))
                path = stage / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(data)
        assert sha(old / 'candidate.patch') == ids['parent_patch']
        assert sha(cross / 'first-over-fse.patch') == ids['over_fse_sha256']
        for patch, expected in [(old / 'candidate.patch', read(old / 'identities.json')['changed_files']),
                                (cross / 'first-over-fse.patch', changed)]:
            subprocess.run(['git', 'apply', patch], cwd=stage, check=True,
                           env={**os.environ, 'GIT_CEILING_DIRECTORIES': str(stage.parent)})
            assert {str(p.relative_to(stage)): sha(p) for p in stage.rglob('*') if p.is_file()} == expected
        for name, (parent, leaf) in paths.items():
            path = stage / name
            assert not (path.stat().st_mode & 0o111)
            parent[leaf] = (b'100644', proof.oid(b'blob', path.read_bytes()))
    updated_tree = producer.hash_tree(tree)
    with tarfile.open(HERE / 'source-commit-proof.tar.xz') as archive:
        for prefix, commit_id, src in [('', FORMAL, updated_tree), ('parent-', PARENT, bytes.fromhex(proof.TREE))]:
            commit = archive.extractfile('parent.commit' if prefix else 'commit').read()
            root = archive.extractfile(prefix + 'root.tree').read()
            assert proof.oid(b'commit', commit).hex() == commit_id
            assert commit.splitlines()[0] == b'tree ' + proof.oid(b'tree', root).hex().encode()
            if not prefix:
                assert commit.splitlines()[1] == b'parent ' + PARENT.encode()
            assert proof.entries(root)[b'src'] == (b'40000', src)
    return updated_tree.hex()


def runtime_receipts(cross, old, results):
    """Bind each frozen replay's public and diagnostic transcript to its first run."""
    logs = cross / 'logs'
    aggregate = read(cross / 'receipt.json')
    ids = read(cross / 'identities.json')
    assert aggregate['candidate_patch_sha256'] == ids['patch_sha256']
    assert aggregate['previous_patch_sha256'] == ids['parent_patch']
    assert aggregate['baseline'] == ids['baseline'] and aggregate['baseline_src_tree'] == ids['baseline_src_tree']
    assert aggregate['source_file_hashes'] == ids['changed_files']
    assert aggregate['diagnostic_source_hashes'] == read(cross / 'diagnostic-sources.json')
    assert aggregate['dependency_package'] == read(cross / 'dependencies.json')
    assert aggregate['cases'] == read(cross / 'multi-fixtures.json')['cases']
    assert aggregate['frozen_runtime_reruns'] == 6 and aggregate['unexpected_differences'] == []
    assert aggregate['model_assertions_per_image'] == 7500 and aggregate['empty_tables_per_image'] == 3
    stderr = []
    reports = (logs / 'frozen-runtimes.stdout').read_text().lstrip()
    for target in ('x86-linux-musl', 'aarch64-linux-musl', 'wasm32-wasi'):
        for role in ('source', 'diagnostic'):
            name = role + '-' + target
            rec = read(cross / (name + '.json'))
            summary = aggregate['targets'][target][role]
            assert summary == {key: rec[key] for key in summary}
            assert summary['image_sha256'] == results[name]
            build, run = rec['operations']
            assert build['phase'] == 'build' and run['phase'] == 'run'
            assert build['argv'][:3] == ['zig', 'test', 'contract.zig']
            assert Path(build['argv'][3]).name == target + '.o'
            image = run['argv'][-1]
            assert '-femit-bin=' + image in build['argv']
            assert Path(image).name == name + ('.wasm' if target == 'wasm32-wasi' else '.test')
            for operation in (build, run):
                for channel in ('stdout', 'stderr'):
                    assert operation[channel] == f"{name}-{operation['phase']}.{channel}"
            stderr.append((logs / run['stderr']).read_text())
            if target == 'wasm32-wasi':
                assert run['argv'][:3] == ['node', 'tools/wasi_test_gate.js', name]
                first = read(logs / run['stdout'])
                replay, offset = json.JSONDecoder().raw_decode(reports)
                reports = reports[offset:].lstrip()
                assert first['node_version'] == read(old / 'toolchain.json')['node']['version']
                # Distinct execution time, temp path and driver label. The image,
                # WASI imports, output, byte count, result and runner must match.
                for record, label in [(first, run['argv'][3]), (replay, 'FSE-CROSS')]:
                    del record['utc']
                    result, = record['results']
                    assert Path(result.pop('wasm_path')).name == Path(image).name
                    assert result.pop('test_filter') == label and result['label'] == name
                assert first == replay
            else:
                assert run['argv'] == (['qemu-aarch64-static', image] if target.startswith('aarch64') else [image])
    assert not reports
    # Node prints its current PID in the WASI experimental warning.
    def scrub_pid(output):
        return re.sub(r'\(node:\d+\)(?= ExperimentalWarning: WASI)', '(node:PID)', output)
    assert scrub_pid(''.join(stderr)) == scrub_pid((logs / 'frozen-runtimes.stderr').read_text())


def verify_cross(cross, old_cross, fse_package):
    """Verify restored candidate cross data against verified predecessor cross and handoff directories."""
    if not __debug__:
        raise ValueError('Run without Python assertion optimization')
    cross, old, fse_package = (Path(p).resolve() for p in (cross, old_cross, fse_package))
    for name, expected in sums(cross, CROSS_SUMS).items():
        assert sha(cross / name) == expected, name
    original = sums(old, OLD_SUMS)
    for name in ('candidate.patch', 'identities.json'):
        assert sha(old / name) == original[name], name
    fse = sums(fse_package, FSE_SUMS)
    for name in ('proof.py', 'source-proof.tar.xz'):
        assert sha(fse_package / name) == fse[name], name

    dependencies = read(cross / 'dependencies.json')
    missing = set()
    for name, expected in dependencies['artifacts'].items():
        assert original[name] == expected, name
        if (old / name).is_file():
            assert sha(old / name) == expected, name
        else:
            assert name in OPTIONAL, name
            missing.add(name)
    recorded = read(old / 'toolchain.json')
    assert recorded['zig']['version'] == '0.16.0'
    assert recorded['zig']['distribution_archive_sha256'] == original[ZIG_ARCHIVE]
    assert recorded['wasi_driver_sha256'] == sha(old / 'tools/wasi_test_gate.js')
    assert recorded['runner_archive_members']['bin/node']['sha256'] == recorded['node']['sha256']
    assert recorded['runner_archive_members']['bin/qemu-aarch64-static']['sha256'] == recorded['qemu']['sha256']

    producer = module_from(cross / 'verify.py', 'first_block_cross_producer')
    proof = module_from(fse_package / 'proof.py', 'fse_source_proof')
    src = formal_source(cross, old, fse_package, proof, producer, read(cross / 'identities.json'))
    producer.old = old
    if missing:
        # The original main() first reads and hashes every named dependency.
        # Missing optional archives were checked against both sealed manifests
        # above. Expose just the physical files to that one producer loop.
        original_read = producer.read
        present = {k: v for k, v in dependencies['artifacts'].items() if k not in missing}
        producer.read = lambda name: ({**dependencies, 'artifacts': present}
                                      if name == 'dependencies.json' else original_read(name))
        if SOURCE_ARCHIVE in missing:
            producer.source = lambda: None  # Replaced by the Git proof above.
        if {ZIG_ARCHIVE, RUNNERS} & missing:
            producer.tools = lambda: None  # Recorded identities and all available archive hashes checked above.
    images = producer.main()
    assert len(images) == len(set(images.values())) == 6
    runtime_receipts(cross, old, images)
    return {
        'formal_commit': FORMAL,
        'formal_src_tree': src,
        'source_blobs': len(read(cross / 'identities.json')['changed_files']),
        'images': images,
        'tests_per_image': 20,
        'model_trials_per_image': 7500,
        'recorded_block_observations_per_image': 35,
        'verified_frozen_runtime_transcripts': 6,
        'identity_only_optional_archives': sorted(missing),
        'runtime_and_compiler_archive_members_rehashed': not bool({ZIG_ARCHIVE, RUNNERS} & missing),
    }


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__, epilog=(
        'For all original archive bytes, first restore the predecessor handoff with its --repo and --tools options. '
        'To rerun the six images with the archived runtimes, place the predecessor cross directory alongside '
        'the restored candidate as zstd-stream-fse-cross-20261222 and run sh replay-images.sh in the candidate.'))
    parser.add_argument('cross', type=Path)
    parser.add_argument('old_cross', type=Path)
    parser.add_argument('fse_package', type=Path)
    print(json.dumps(verify_cross(**vars(parser.parse_args())), indent=2))
