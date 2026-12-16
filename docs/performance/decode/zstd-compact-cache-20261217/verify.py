"""Fresh temporary-directory dual-package offline verification for Compact."""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path, PurePosixPath
import shutil
import sys
import tarfile
import tempfile

CANONICAL = 'c61cd6d8907e34e9625bd7d559e35fbe687472ec23e3e1bd27603f318341e386'


def require(ok, message):
    if not ok:
        raise ValueError(message)


def read(path):
    def pairs(items):
        result = {}
        for key, value in items:
            require(key not in result, 'Duplicate JSON key')
            result[key] = value
        return result
    return json.loads(Path(path).read_bytes(), object_pairs_hook=pairs)


def sha(path):
    checksum = hashlib.sha256()
    with Path(path).open('rb') as stream:
        for block in iter(lambda: stream.read(1 << 20), b''):
            checksum.update(block)
    return checksum.hexdigest()


def safe(name):
    path = PurePosixPath(name)
    require(isinstance(name, str) and bool(name) and not path.is_absolute() and '..' not in path.parts
            and str(path) == name and not any(char in name for char in '\\\x00\r\n'), 'Unsafe member')
    return path


def module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    result = importlib.util.module_from_spec(spec)
    sys.modules[name] = result
    spec.loader.exec_module(result)
    return result


def unpack(package, root, metadata):
    whole = root.parent / 'compact-delta.tar.xz'
    with whole.open('xb') as out:
        for item in metadata['distribution']['parts']:
            safe(item['name'])
            path = package / item['name']
            require(path.is_file() and not path.is_symlink() and path.stat().st_size == item['bytes'] <= 64 << 20
                    and sha(path) == item['sha256'], 'Compact distribution part mismatch')
            with path.open('rb') as stream:
                shutil.copyfileobj(stream, out, 1 << 20)
    require(whole.stat().st_size == metadata['archive']['bytes'] and sha(whole) == metadata['archive']['sha256'],
            'Compact whole hash mismatch')
    observed = {}
    with tarfile.open(whole, 'r:xz') as bundle:
        for item in bundle:
            safe(item.name)
            require(item.isfile() and item.name not in observed and item.size <= 512 << 20, 'Invalid Compact member')
            path = root / item.name
            path.parent.mkdir(parents=True, exist_ok=True)
            with bundle.extractfile(item) as stream, path.open('xb') as out:
                shutil.copyfileobj(stream, out, 1 << 20)
            observed[item.name] = dict(bytes=item.size, sha256=sha(path))
    index = read(root / 'artifact-index.json')
    require(set(observed) == set(index) | {'artifact-index.json'} and len(index) == metadata['files']
            and len(observed) == metadata['regular_tar_members'], 'Compact member/index scope')
    for name, item in index.items():
        require(observed[name] == item, 'Compact indexed member hash: ' + name)
    require((root / 'manifest.json').read_bytes() == (package / 'manifest.json').read_bytes(), 'Manifest duplicate differs')
    return read(root / 'manifest.json')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--package', type=Path, default=Path(__file__).resolve().parent)
    parser.add_argument('--dependency', type=Path)
    parser.add_argument('--scratch', type=Path, default=Path('/tmp'))
    args = parser.parse_args()
    os.sched_setaffinity(0, {0})
    package = args.package.resolve()
    metadata = read(package / 'archive.json')
    dependency_package = args.dependency.resolve() if args.dependency else package.parent / metadata['dependency']['package_name']
    require(metadata['schema'] == 'vort.compact-cache-delta-archive.v1' and metadata['adopted'] is False
            and metadata['performance_pass'] is False and metadata['actual_timing_returncode'] == 1
            and metadata['official_result_present'] is False and metadata['aggregate_target_gm_computed'] is False
            and metadata['aggregate_ci_computed'] is False, 'Compact interrupted scope/claims changed')
    require(metadata['dependency']['archive_sha256'] == CANONICAL
            and sha(dependency_package / 'archive.json') == metadata['dependency']['manifest_sha256']
            and sha(dependency_package / 'artifact-index.json') == metadata['dependency']['artifact_index_sha256'],
            'Canonical dependency metadata pins changed')
    with tempfile.TemporaryDirectory(prefix='vort-compact-offline-', dir=args.scratch) as temporary:
        scratch = Path(temporary)
        allowed = tuple(str(path) for path in (package, dependency_package, scratch))
        blocked = ('subprocess.Popen', 'os.system', 'os.kill', 'os.killpg', 'signal.pidfd_send_signal',
                   'os.exec', 'os.posix_spawn', 'os.fork', 'ctypes.dlopen', 'socket.connect')

        def audit(event, values):
            if event in blocked:
                raise RuntimeError('Offline Compact verifier forbids native/process/network/signals: ' + event)
            if event == 'open' and values and isinstance(values[0], (str, bytes)):
                path = os.fsdecode(values[0])
                if path.startswith(('/home/passchaos/project-z/', '/tmp/vort-', '/proc/', '/sys/')) and not any(
                        path == prefix or path.startswith(prefix + '/') for prefix in allowed):
                    raise RuntimeError('Offline Compact verifier forbids live input: ' + path)

        sys.addaudithook(audit)
        provider = module('compact_medium_provider', package / 'pilot-dependency.py')
        provided = metadata['dependency']['provided_blobs']
        dependency = provider.load_dependency(dependency_package, scratch / 'medium', set(provided), provided)
        root = scratch / 'compact'
        root.mkdir()
        manifest = unpack(package, root, metadata)
        shared = dependency['shared']
        require(manifest['dependency_shared_blobs'] == provided, 'Compact shared content declaration')
        require(set(manifest['local_blobs']) | set(provided) == set(manifest['blobs'])
                and not set(manifest['local_blobs']) & set(provided), 'Compact content partition')
        require(len(manifest['files']) == metadata['logical_files'] and len(manifest['blobs']) == metadata['blob_count']
                and len(manifest['originals']) == metadata['original_paths']
                and len(manifest['local_blobs']) == metadata['local_blob_count']
                and len(provided) == metadata['shared_blob_count'], 'Compact manifest counts')
        require({path.name for path in (root / 'blobs').iterdir()} == set(manifest['local_blobs']), 'Local blob membership')
        require((root / 'compact').exists() is False and (root / 'managed').exists() is False,
                'Archive contains unexpected logical payload')

        def blob(digest):
            path = root / 'blobs' / digest
            if not path.is_file():
                require(digest in shared, 'Missing local/shared blob')
                path = Path(shared[digest]['path'])
            descriptor = manifest['blobs'][digest]
            require(path.stat().st_size == descriptor['bytes'] and sha(path) == digest == descriptor['sha256'],
                    'Content blob hash mismatch')
            return path

        for digest in manifest['blobs']:
            blob(digest)
        for name, item in manifest['files'].items():
            safe(name)
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            require(not path.exists(), 'Logical Compact file collision')
            with blob(item['blob']).open('rb') as stream, path.open('xb') as out:
                shutil.copyfileobj(stream, out, 1 << 20)
            require(path.stat().st_size == item['bytes'] and sha(path) == item['sha256'], 'Logical file hash')
        verifier = module('compact_payload_verifier', package / 'verify-compact.py')
        result = verifier.verify_payload(root, manifest, shared)
        if (package / 'supplement').exists():
            def original(path):
                require(path in manifest['originals'], 'Supplement lacks archived original binding')
                return blob(manifest['originals'][path]['sha256'])
            supplement = module('compact_logical_supplement_verifier', package / 'verify-supplement.py')
            result['logical_supplement'] = supplement.verify(package, original)
        result.update(dependency_verification=dependency['verification'], delta_archive_sha256=metadata['archive']['sha256'],
                      delta_indexed_members=metadata['files'], delta_regular_tar_members=metadata['regular_tar_members'],
                      logical_files=metadata['logical_files'], local_blobs=metadata['local_blob_count'],
                      shared_blobs=metadata['shared_blob_count'], fresh_directory=True,
                      dependency_manifest_sha256=metadata['dependency']['manifest_sha256'], audit_installed=True,
                      audit_blocks_live_native_subprocess_signals=True)
        require(dependency['verification']['fixture_records'] == 72, 'Canonical fixture-record scope')
        fixture_paths = {fixture[key] for fixture in dependency['metadata_members']['native-frozen.json']['fixtures']
                         for key in ('input_path', 'encoded_input_path')}
        require(len(fixture_paths) == 108, 'Canonical original plain/wire path scope')
        result['canonical_fixture_records'] = 72
        result['canonical_original_fixture_paths'] = 108
        print(json.dumps(result, sort_keys=True), flush=True)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
