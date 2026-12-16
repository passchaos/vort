"""Preserve frozen Ring correctness bytes without running any codec or build."""
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import tarfile

ROOT = Path(__file__).resolve().parent
RING = Path('/home/passchaos/project-z/vort-zstd-ring-cache-20261217')
COMPACT = Path('/home/passchaos/project-z/vort-zstd-compact-cache-20261216')
MEDIUM = ROOT.parent / 'zstd-medium-adoption-20261216'
BASE_PILOT = Path('/tmp/vort-medium-adoption-20261216')
PART_MAX = 64 << 20


def identity(data):
    return dict(bytes=len(data), sha256=hashlib.sha256(data).hexdigest())


def read(path):
    return json.loads(Path(path).read_bytes())


def write(path, value):
    Path(path).write_text(json.dumps(value, sort_keys=True, indent=2) + '\n')


def sums():
    files = sorted(p for p in ROOT.iterdir() if p.is_file() and p.name != 'SHA256SUMS')
    (ROOT / 'SHA256SUMS').write_text(''.join(identity(p.read_bytes())['sha256'] + '  ' + p.name + '\n' for p in files))


def main():
    os.sched_setaffinity(0, {0})
    staging = ROOT / '.packing'
    staging.mkdir(exist_ok=False)
    payload = staging / 'payload'
    (payload / 'blobs').mkdir(parents=True)
    canonical = read(MEDIUM / 'archive.json')
    canonical_index = read(MEDIUM / 'artifact-index.json')
    by_digest = {}
    for member, item in canonical_index.items():
        digest = item['sha256']
        if digest not in by_digest or member == 'assets/input-blobs/' + digest:
            by_digest[digest] = dict(member=member, **item)
    blobs, files, provided = {}, {}, {}

    def add(name, data, expected=None):
        item = identity(data)
        if expected is not None:
            assert item['sha256'] == expected, name
        digest = item['sha256']
        if digest in by_digest:
            assert by_digest[digest]['bytes'] == item['bytes'], name
            provided[digest] = by_digest[digest]
            location = 'medium'
        else:
            destination = payload / 'blobs' / digest
            if not destination.exists():
                destination.write_bytes(data)
            location = 'local'
        blobs[digest] = dict(bytes=item['bytes'], location=location)
        assert name not in files
        files[name] = dict(blob=digest, **item)
        return item

    def shared_source(name, digest):
        item = by_digest[digest]
        provided[digest] = item
        blobs[digest] = dict(bytes=item['bytes'], location='medium')
        assert name not in files
        files[name] = dict(blob=digest, bytes=item['bytes'], sha256=digest)

    proof = read(COMPACT / 'experiment/baseline-proof.json')
    states = {
        'base': proof['baseline_source_state'],
        'compact': read(RING / 'experiment/compact-overlay-source.json'),
        'attempt1': read(RING / 'experiment/attempt-1-baseline/source-before.json'),
        'ring': read(RING / 'experiment/release/source-before.json'),
    }
    old_root = (RING / 'src/zstd.zig').read_text().replace(
        'test "Zstd ring decode cache real NCI forced LL OF ML wraps retain full output and warmed zero allocations" {\n'
        '    try @import("zstd/sequence/ring_decode_integration_tests.zig").nciWrap(CompactDecodeTestCodec);\n}\n\n', '')
    old_tests = (RING / 'src/zstd/sequence/ring_decode_cache_tests.zig').read_text().replace(
        '    // Count remains the exact caller identity, including the maximum usize.\n'
        '    candidate.store(&block, 1, std.math.maxInt(usize), &value);\n'
        '    oracle.store(&block, 1, std.math.maxInt(usize), &value);\n'
        '    try query(&candidate, &oracle, &block, 1, std.math.maxInt(usize));\n', '')
    old_tests = old_tests.replace('try std.testing.expectEqual(@as(usize, 2), candidate.entry_count);\n    std.debug.print',
                                  'try std.testing.expectEqual(@as(usize, 1), candidate.entry_count);\n    std.debug.print')
    old_bytes = {'src/zstd.zig': old_root.encode(), 'src/zstd/sequence/ring_decode_cache_tests.zig': old_tests.encode()}
    for role, state in states.items():
        for name, digest in state['sha256'].items():
            logical = 'source/' + role + '/' + name
            if digest in by_digest:
                shared_source(logical, digest)
            else:
                data = old_bytes[name] if role == 'attempt1' and name in old_bytes else (Path(state['root']) / name).read_bytes()
                add(logical, data, digest)
        for name, digest in state['dependency']['sha256'].items():
            logical = 'vail/' + role + '/' + name
            if digest in by_digest:
                shared_source(logical, digest)
            else:
                add(logical, (Path(state['dependency']['root']) / name).read_bytes(), digest)

    for directory in ('attempt-1-baseline', 'final-baseline', 'final-skylake', 'release', 'stack-256k'):
        for path in sorted((RING / 'experiment' / directory).iterdir()):
            if path.is_file():
                add('ring-experiment/' + directory + '/' + path.name, path.read_bytes())
    for name in ('build_ring.py', 'discover_ring.py', 'inspect_ring.py', 'stack_ring.py', 'source_state.py', 'controls.json', 'compact-overlay-source.json'):
        add('ring-experiment/' + name, (RING / 'experiment' / name).read_bytes())
    for name in ('baseline-proof.json', 'seal.json', 'final-source-manifest.json', 'source_state.py'):
        add('compact-origin/' + name, (COMPACT / 'experiment' / name).read_bytes())
    for path in sorted((COMPACT / 'experiment/release').iterdir()):
        if path.is_file():
            add('compact-origin/release/' + path.name, path.read_bytes())
    for name in ('frozen-baseline-build.json', 'provenance.json'):
        add('base-origin/' + name, (BASE_PILOT / name).read_bytes())

    image_paths = {
        'base': Path('/tmp/vort-medium-adoption-20261216/baseline-frozen/bin/vort-decode-compare'),
        'compact': COMPACT / 'experiment/release/install/bin/vort-decode-compare',
        'ring': RING / 'experiment/release/install/bin/vort-decode-compare',
    }
    images = {role: dict(original_path=str(path), logical='images/' + role + '.elf', **add('images/' + role + '.elf', path.read_bytes()))
              for role, path in image_paths.items()}
    for role in ('final-baseline', 'final-skylake'):
        discovery = read(RING / 'experiment' / role / 'discovery.json')
        add('images/' + role + '-tests.elf', Path(discovery['test_elf']['path']).read_bytes(), discovery['test_elf']['sha256'])
    attempt_image = next((RING / 'experiment/attempt-1-baseline/cache/o').glob('*/vort-zstd-tests'))
    add('images/attempt1-tests.elf', attempt_image.read_bytes())

    immutable = {}
    immutable_records = [RING / 'experiment' / name / 'immutable-before.json'
                         for name in ('attempt-1-baseline', 'final-baseline', 'final-skylake', 'release')]
    immutable_records.append(COMPACT / 'experiment/release/immutable-before.json')
    for record in immutable_records:
        for original, descriptor in read(record).items():
            assert original not in immutable or immutable[original] == descriptor
            immutable[original] = descriptor
    immutable_files = {}
    for original, descriptor in immutable.items():
        digest = descriptor['sha256']
        logical = 'immutable/' + digest
        if logical not in files:
            if digest in by_digest:
                shared_source(logical, digest)
            else:
                add(logical, Path(original).read_bytes(), digest)
        assert files[logical]['bytes'] == descriptor['bytes']
        immutable_files[original] = dict(logical=logical, **descriptor)
    source_changes = {}
    for before, after in (('base', 'compact'), ('compact', 'ring'), ('attempt1', 'ring')):
        a, b = states[before]['sha256'], states[after]['sha256']
        source_changes[before + '_to_' + after] = [n for n in sorted(set(a) | set(b)) if a.get(n) != b.get(n)]
    manifest = dict(schema='vort.zstd-ring-correctness-manifest.v1', files=files, blobs=blobs,
                    source_states=states, source_changes=source_changes, images=images, immutable_files=immutable_files,
                    dependency_shared_blobs=provided, source_scratch_bytes=7, production_cache_bytes=50408,
                    workspace_bytes=56352, public_evidence_present=False, timing_evidence_present=False,
                    performance_pass=False, adopted=False, archive_scope='frozen Ring correctness only; future public/timing pilots excluded')
    write(payload / 'manifest.json', manifest)
    index = {str(p.relative_to(payload)): identity(p.read_bytes()) for p in sorted(payload.rglob('*')) if p.is_file()}
    write(payload / 'artifact-index.json', index)
    whole = staging / 'raw.tar.xz'
    with tarfile.open(whole, 'w:xz', preset=3) as bundle:
        for path in sorted(payload.rglob('*')):
            if path.is_file():
                data = path.read_bytes()
                info = tarfile.TarInfo(str(path.relative_to(payload)))
                info.size, info.mtime, info.mode = len(data), 0, 0o644
                bundle.addfile(info, io.BytesIO(data))
    archive_item = identity(whole.read_bytes())
    parts = []
    with whole.open('rb') as source:
        while data := source.read(PART_MAX):
            name = f'raw.tar.xz.part{len(parts):03d}'
            (ROOT / name).write_bytes(data)
            parts.append(dict(name=name, **identity(data)))
    metadata = dict(schema='vort.zstd-ring-correctness-archive.v1', archive=archive_item,
                    distribution=dict(format='split-xz', part_max_bytes=PART_MAX, parts=parts),
                    dependency=dict(package_name=MEDIUM.name, archive_sha256=canonical['archive']['sha256'],
                                    manifest_sha256=identity((MEDIUM / 'archive.json').read_bytes())['sha256'],
                                    provided_blobs=provided), files=len(index), logical_files=len(files),
                    local_blob_count=sum(v['location'] == 'local' for v in blobs.values()), shared_blob_count=len(provided),
                    source_digests={r: s['digest'] for r, s in states.items()}, images=images,
                    manifest_sha256=identity((payload / 'manifest.json').read_bytes())['sha256'],
                    public_evidence_present=False, timing_evidence_present=False, performance_pass=False, adopted=False)
    write(ROOT / 'archive.json', metadata)
    write(ROOT / 'manifest.json', manifest)
    shutil.rmtree(staging)
    sums()
    print(json.dumps({k: metadata[k] for k in ('archive', 'distribution', 'files', 'logical_files', 'local_blob_count', 'shared_blob_count')}, indent=2))


if __name__ == '__main__':
    main()
