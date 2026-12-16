"""Archive original Compact interrupted evidence; CPU 0, no native work."""
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import tarfile
import tempfile

PACKAGE = Path(__file__).resolve().parent
MEDIUM = PACKAGE.parent / 'zstd-medium-adoption-20261216'
PILOT = Path('/tmp/vort-zstd-compact-cache-pilot-20261216')
MANAGED = Path('/tmp/vort-zstd-compact-cache-managed-20261216')
WORKER = Path('/home/passchaos/project-z/vort-zstd-compact-cache-20261216/experiment')
CANONICAL = 'c61cd6d8907e34e9625bd7d559e35fbe687472ec23e3e1bd27603f318341e386'


def read(path):
    return json.loads(Path(path).read_bytes())


def sha(path):
    checksum = hashlib.sha256()
    with Path(path).open('rb') as stream:
        for block in iter(lambda: stream.read(1 << 20), b''):
            checksum.update(block)
    return checksum.hexdigest()


def write(path, value):
    Path(path).write_text(json.dumps(value, indent=2, sort_keys=True) + '\n')


def require(ok, message):
    if not ok:
        raise ValueError(message)


def main():
    os.sched_setaffinity(0, {0})
    require(read(MEDIUM / 'archive.json')['archive']['sha256'] == CANONICAL,
            'Canonical Medium archive pin mismatch')
    bysha = {}
    for member, descriptor in read(MEDIUM / 'artifact-index.json').items():
        digest = descriptor['sha256']
        if digest not in bysha or member == 'assets/input-blobs/' + digest:
            bysha[digest] = dict(member=member, **descriptor)
    files, originals, blobs, paths = {}, {}, {}, {}

    def add(path, member=None, expected=None, original=None):
        path = Path(path)
        require(path.is_file() and not path.is_symlink(), 'Not a regular input: ' + str(path))
        digest, size = sha(path), path.stat().st_size
        require(expected is None or digest == expected, 'Original input changed: ' + str(path))
        descriptor = dict(bytes=size, sha256=digest)
        require(digest not in blobs or blobs[digest] == descriptor, 'Blob descriptor conflict')
        blobs[digest] = descriptor
        paths.setdefault(digest, path)
        if member is not None:
            require(member not in files, 'Duplicate logical file: ' + member)
            files[member] = descriptor | dict(blob=digest)
        original = str(path) if original is None else original
        require(original not in originals or originals[original] == descriptor, 'Original path conflict')
        originals[original] = descriptor

    for prefix, root in (('compact', PILOT), ('managed', MANAGED), ('worker/experiment', WORKER)):
        for path in sorted(root.rglob('*')):
            relative = path.relative_to(root)
            if not path.is_file() or any(part in {'__pycache__', 'cache', 'global', 'install'} for part in relative.parts):
                continue
            if prefix == 'managed' and (path.name == 'evidence.tar.xz' or path.name.startswith('compact-delta-')):
                continue
            add(path, prefix + '/' + str(relative))
    plan, frozen = read(PILOT / 'plan.json'), read(PILOT / 'native-frozen.json')
    for state in plan['source_states'].values():
        for name, digest in state['sha256'].items():
            add(Path(state['root']) / name, expected=digest)
        for name, digest in state['dependency']['sha256'].items():
            add(Path(state['dependency']['root']) / name, expected=digest)
    for image in plan['probes'].values():
        add(image['path'], expected=image['sha256'])
    for fixture in frozen['fixtures']:
        for pk, hk in (('input_path', 'input_sha256'), ('encoded_input_path', 'encoded_sha256')):
            add(fixture[pk], expected=fixture[hk])
    for reference in frozen['references'].values():
        for path, digest in reference['file_sha256'].items():
            add(path, expected=digest)
    for folder in ('baseline-final-v2', 'skylake-final'):
        image = read(WORKER / folder / 'discovery.json')['test_elf']
        add(image['path'], 'worker/experiment/' + folder + '/test.elf', image['sha256'])
    seal = read(WORKER / 'seal.json')
    add(seal['candidate_elf']['path'], expected=seal['candidate_elf']['sha256'])
    public = read(PILOT / 'public.json')
    for path, digest in public['baseline']['reports'].items():
        add(path, 'compact/baseline-public/' + Path(path).name, digest)
    original = Path('/tmp/vort-medium-adoption-20261216/current-matrix')
    for name in ('plan.json', 'public.json', 'public-terminal.json', 'public.exit'):
        descriptor = files['compact/original/' + name]
        originals[str(original / name)] = {key: descriptor[key] for key in ('bytes', 'sha256')}
    for name in ('public.stdout', 'public.stderr'):
        add(original / name, 'compact/baseline-' + name)
    execution = read(MANAGED / 'execution-summary.json')
    require(execution['actual_returncode'] == 1 and not execution['complete']
            and execution['native_attempts'] == 65 and execution['last_verified_native'] == 64,
            'Original Compact terminal boundary changed')
    evidence = dict(schema='vort.compact-cache-interrupted-evidence.v1', adopted=False,
                    performance_pass=False, official_result_present=False, finite_scope_complete=False,
                    target_started=False, target_gm=None, target_ci95=None, paired_rows=0,
                    actual_timing_returncode=1, raw_receipts=65, complete_windows=10, partial_windows=1,
                    partial_raw_receipts=5, qualifying_first_pass_windows=4, guard_snapshots=173,
                    native_attempts=65, last_verified_native=64, immutable_pins=212,
                    external_signals_sent=0, owned_processes=[], source_before_after_equal=True,
                    plan_sha256=sha(PILOT / 'plan.json'), public_sha256=sha(PILOT / 'public.json'),
                    source_digest=plan['source_states']['combined']['digest'],
                    candidate_sha256=plan['probes']['combined']['sha256'],
                    compact_fixture_records=72, canonical_fixture_records=72, original_fixture_paths=108,
                    full_gate_executed=False, original_source_roots_inert=True)
    shared = {digest: bysha[digest] for digest in blobs if digest in bysha}
    local = {digest: item for digest, item in blobs.items() if digest not in shared}
    manifest = dict(schema='vort.compact-cache-shared-delta.v1', files=files, originals=originals,
                    blobs=blobs, local_blobs=local, dependency_shared_blobs=shared,
                    sources=plan['source_states'], scope=plan['scope'], evidence=evidence)
    write(PACKAGE / 'manifest.json', manifest)
    write(PACKAGE / 'evidence.json', evidence)
    with tempfile.TemporaryDirectory(prefix='vort-compact-pack-', dir='/tmp') as temporary:
        archive = Path(temporary) / 'raw.tar.xz'
        index = {}
        with tarfile.open(archive, 'x:xz', preset=4) as bundle:
            for name, path in [('manifest.json', PACKAGE / 'manifest.json')] + [
                    ('blobs/' + digest, paths[digest]) for digest in sorted(local)]:
                data = path.read_bytes()
                index[name] = dict(bytes=len(data), sha256=hashlib.sha256(data).hexdigest())
                member = tarfile.TarInfo(name)
                member.size = len(data)
                bundle.addfile(member, io.BytesIO(data))
            data = (json.dumps(index, indent=2, sort_keys=True) + '\n').encode()
            member = tarfile.TarInfo('artifact-index.json')
            member.size = len(data)
            bundle.addfile(member, io.BytesIO(data))
        identity = dict(bytes=archive.stat().st_size, sha256=sha(archive))
        parts = []
        with archive.open('rb') as stream:
            number = 0
            while data := stream.read(64 << 20):
                name = f'raw.tar.xz.part{number:03d}'
                (PACKAGE / name).write_bytes(data)
                parts.append(dict(name=name, bytes=len(data), sha256=hashlib.sha256(data).hexdigest()))
                number += 1
        metadata = dict(schema='vort.compact-cache-delta-archive.v1', archive=identity,
                        files=len(index), regular_tar_members=len(index) + 1, logical_files=len(files),
                        original_paths=len(originals), blob_count=len(blobs), local_blob_count=len(local),
                        shared_blob_count=len(shared), local_blob_bytes=sum(x['bytes'] for x in local.values()),
                        dependency=dict(package_name=MEDIUM.name, archive_sha256=CANONICAL,
                                        manifest_sha256=sha(MEDIUM / 'archive.json'),
                                        artifact_index_sha256=sha(MEDIUM / 'artifact-index.json'),
                                        provided_blobs=shared), distribution=dict(parts=parts, part_max_bytes=64 << 20),
                        adopted=False, performance_pass=False, actual_timing_returncode=1,
                        official_result_present=False, aggregate_target_gm_computed=False,
                        aggregate_ci_computed=False)
        write(PACKAGE / 'archive.json', metadata)
        whole = Path('/tmp') / ('vort-compact-delta-' + identity['sha256'][:12] + '.tar.xz')
        require(not whole.exists(), 'Refusing to overwrite scratch whole')
        shutil.move(archive, whole)
    print(json.dumps(dict(packed=True, archive=identity, logical_files=len(files), indexed_members=len(index),
                          regular_tar_members=len(index) + 1, local_blobs=len(local), shared_blobs=len(shared),
                          local_blob_bytes=metadata['local_blob_bytes'], scratch_whole=str(whole)), sort_keys=True), flush=True)


if __name__ == '__main__':
    main()
