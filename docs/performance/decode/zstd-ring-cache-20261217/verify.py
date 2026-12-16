"""Verify the Ring correctness delta and canonical Medium bytes offline only."""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import struct
import sys
import tarfile
import tempfile

CANONICAL = 'c61cd6d8907e34e9625bd7d559e35fbe687472ec23e3e1bd27603f318341e386'
BASE = '4097044eb6a18bf54d2b8d6682c46c0c6e9e9e0a'
SOURCE = dict(base='0737bad39e6ed395b5dded1153c22c6952c86c5738cfdb03bc1b24bfb664c794',
              compact='e1fbdc00e32c7dbdac3506955366bd966002f73c268afa9d79794df600c43a85',
              attempt1='07ea5575cfd1d40fc9dd5e0d13faf6ef0525a8d8f4f010273962e29434f95391',
              ring='55f8a8a303fcc26e601195fa6b5005fc7d5d2275d416b3a55a940bba346d9681')
IMAGES = dict(base='826521879408888ba24e5fca1d328d1d19299c886b2ae739fa9376694a4370b0',
              compact='305f01ecb5357beaa638e6415368fce9effaf6c6e91e27ff984074d75662eeb7',
              ring='d78607bfd69bc27be25de86b883863a0b59415dd9a46c569c64d52bb2bc9a24e')
DIFFERENTIAL = dict(stores=4096, evictions=4089, table_wraps=233, description_wraps=513,
                    oracle_relocated_tables=70893792, oracle_relocated_descriptions=3141469, ring_relocated=0)
COMPACT_DELTA = ['src/zstd.zig', 'src/zstd/sequence/compact_decode_cache.zig',
                 'src/zstd/sequence/compact_decode_cache_tests.zig', 'src/zstd/sequence/compact_decode_integration_tests.zig',
                 'src/zstd/sequence/compact_test_small_wire.bin', 'src/zstd/sequence/compact_test_wire.bin',
                 'src/zstd/sequence/decode_cache_choice.zig']
RING_DELTA = ['src/zstd.zig', 'src/zstd/sequence/decode_cache_choice.zig',
              'src/zstd/sequence/ring_decode_cache.zig', 'src/zstd/sequence/ring_decode_cache_tests.zig',
              'src/zstd/sequence/ring_decode_integration_tests.zig']


def require(ok, message):
    if not ok:
        raise ValueError(message)


def safe(name):
    require(isinstance(name, str) and name and not name.startswith('/') and '\\' not in name and
            all(p not in ('', '.', '..') for p in name.split('/')) and '\x00' not in name, 'Unsafe member')
    return name


def pairs(items):
    result = {}
    for key, value in items:
        require(key not in result, 'Duplicate JSON key ' + key)
        result[key] = value
    return result


def parse(data):
    return json.loads(data, object_pairs_hook=pairs)


def read(path):
    return parse(Path(path).read_bytes())


def identity(path):
    require(path.is_file() and not path.is_symlink(), 'Nonregular payload ' + str(path))
    digest, size = hashlib.sha256(), 0
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1 << 20), b''):
            digest.update(block)
            size += len(block)
    return dict(bytes=size, sha256=digest.hexdigest())


def checksums(package):
    names = set()
    for line in (package / 'SHA256SUMS').read_text().splitlines():
        digest, name = line.split('  ', 1)
        safe(name)
        require(name not in names and '/' not in name, 'Duplicate/nonlocal SHA entry')
        names.add(name)
        require(identity(package / name)['sha256'] == digest, 'Top-level SHA mismatch ' + name)
    require({'verify.py', 'pilot-dependency.py', 'archive.json', 'manifest.json'} <= names, 'Checksum scope')
    return len(names)


def unpack(package, destination, metadata):
    whole = destination / 'delta.tar.xz'
    with whole.open('xb') as output:
        for number, item in enumerate(metadata['distribution']['parts']):
            require(item['name'] == f'raw.tar.xz.part{number:03d}', 'Part order/name')
            require(item['bytes'] <= 64 << 20 and identity(package / safe(item['name'])) ==
                    {k: item[k] for k in ('bytes', 'sha256')}, 'Part SHA/size mismatch')
            with (package / item['name']).open('rb') as stream:
                shutil.copyfileobj(stream, output, 1 << 20)
    require(identity(whole) == metadata['archive'], 'Whole archive mismatch')
    root = destination / 'payload'
    root.mkdir()
    observed = {}
    with tarfile.open(whole, 'r:xz') as archive:
        for item in archive:
            safe(item.name)
            require(item.isfile() and not item.issparse() and item.name not in observed and
                    item.size <= 256 << 20, 'Unsafe/duplicate/sparse tar payload')
            path = root / item.name
            path.parent.mkdir(parents=True, exist_ok=True)
            with archive.extractfile(item) as stream, path.open('xb') as output:
                shutil.copyfileobj(stream, output, 1 << 20)
            observed[item.name] = identity(path)
    index = read(root / 'artifact-index.json')
    require(set(observed) == set(index) | {'artifact-index.json'} and len(index) == metadata['files'], 'Index membership')
    require(all(observed[n] == item for n, item in index.items()), 'Indexed payload SHA mismatch')
    require(identity(root / 'manifest.json')['sha256'] == metadata['manifest_sha256'] and
            (root / 'manifest.json').read_bytes() == (package / 'manifest.json').read_bytes(), 'Manifest binding')
    return root, read(root / 'manifest.json'), index


def protocol(raw):
    messages, offset = [], 0
    while offset < len(raw):
        require(len(raw) - offset >= 8, 'Truncated protocol header')
        tag, size = struct.unpack_from('<II', raw, offset)
        offset += 8
        require(size <= len(raw) - offset, 'Truncated protocol body')
        messages.append((tag, raw[offset:offset + size]))
        offset += size
    return messages


def verify(manifest, metadata, root, dependency):
    shared = dependency['shared']
    files = manifest['files']
    blobs = manifest['blobs']
    require(manifest['schema'] == 'vort.zstd-ring-correctness-manifest.v1', 'Manifest schema')
    require(manifest['dependency_shared_blobs'] == metadata['dependency']['provided_blobs'], 'Shared map mismatch')
    for digest, descriptor in blobs.items():
        require(re.fullmatch('[0-9a-f]{64}', digest) is not None, 'Invalid digest')
        if descriptor['location'] == 'medium':
            require(digest in shared, 'Missing canonical content')
            path = Path(shared[digest]['path'])
        else:
            require(descriptor['location'] == 'local', 'Invalid blob source')
            path = root / 'blobs' / digest
        require(identity(path) == dict(bytes=descriptor['bytes'], sha256=digest), 'Blob SHA/size mismatch')
    require(len(files) == metadata['logical_files'] and len(shared) == metadata['shared_blob_count'] and
            sum(d['location'] == 'local' for d in blobs.values()) == metadata['local_blob_count'], 'Logical/blob counts')
    require(set(shared) == {h for h, d in blobs.items() if d['location'] == 'medium'}, 'Shared blob membership')
    require({p.name for p in (root / 'blobs').iterdir()} == {h for h, d in blobs.items() if d['location'] == 'local'}, 'Local blob membership')
    for name, item in files.items():
        safe(name)
        require(item == dict(blob=item['sha256'], sha256=item['sha256'], bytes=blobs[item['blob']]['bytes']), 'Logical binding')

    def data(name):
        item = files[name]
        digest = item['blob']
        path = Path(shared[digest]['path']) if blobs[digest]['location'] == 'medium' else root / 'blobs' / digest
        return path.read_bytes()

    def doc(name):
        return parse(data(name))

    def sha(name):
        return files[name]['sha256']

    states = manifest['source_states']
    require(set(states) == set(SOURCE) and metadata['source_digests'] == SOURCE, 'Source roles/digests')
    for role, state in states.items():
        body = {k: v for k, v in state.items() if k != 'digest'}
        require(hashlib.sha256(json.dumps(body, sort_keys=True).encode()).hexdigest() == state['digest'] == SOURCE[role], 'Source digest ' + role)
        require(state['revision'] == BASE and len(state['dependency']['sha256']) == 18, 'Source base/Vail scope')
        for name, digest in state['sha256'].items():
            require(sha('source/' + role + '/' + safe(name)) == digest, 'Source content ' + role + '/' + name)
        for name, digest in state['dependency']['sha256'].items():
            require(sha('vail/' + role + '/' + safe(name)) == digest, 'Vail content')
    require([len(states[r]['sha256']) for r in ('base', 'compact', 'attempt1', 'ring')] == [3319, 3325, 3327, 3328], 'Complete source inventory sizes')
    require(states['base'] == dependency['metadata_members']['plan.json']['source_states']['current'], 'Canonical base source binding')
    require(all(s['dependency'] == states['base']['dependency'] for s in states.values()), 'Vail changed')
    for a, b, expected in (('base', 'compact', COMPACT_DELTA), ('compact', 'ring', RING_DELTA)):
        left, right = states[a]['sha256'], states[b]['sha256']
        observed = [n for n in sorted(set(left) | set(right)) if left.get(n) != right.get(n)]
        require(observed == sorted(expected) == manifest['source_changes'][a + '_to_' + b], 'Source overlay membership')
    numeric_prefix = b'pub fn Cache('
    require(data('source/ring/src/zstd/sequence/ring_decode_cache.zig').split(numeric_prefix)[0] ==
            data('source/compact/src/zstd/sequence/compact_decode_cache.zig').split(numeric_prefix)[0], 'Numeric encoding changed')

    for role, expected in IMAGES.items():
        require(sha('images/' + role + '.elf') == expected == manifest['images'][role]['sha256'] == metadata['images'][role]['sha256'], 'RF ELF binding')
    origin = doc('base-origin/provenance.json')
    build = doc('base-origin/frozen-baseline-build.json')
    require(origin['base'] == BASE and origin['source_digests']['current'] == SOURCE['base'] and
            origin['probes']['current']['sha256'] == IMAGES['base'] and build == origin['builds']['current'] and
            build['result']['exit_code'] == 0 and 'Build Summary: 11/11 steps succeeded' in build['result']['output'], 'Baseline build provenance')

    def receipt(prefix, role, cpu, step, total):
        terminal = doc(prefix + '/terminal.json')
        require(terminal['exit_code'] == 0 and data(prefix + '/exit') == b'0\n', 'True terminal/marker ' + prefix)
        for suffix in ('stdout', 'stderr'):
            require(terminal[suffix + '_sha256'] == sha(prefix + '/' + suffix), 'Terminal stdio SHA')
        require(terminal['argv'] == doc(prefix + '/argv.json'), 'Recorded argv')
        argv = terminal['argv']
        require(argv[:7] == ['taskset', '-c', '0,8', 'zig', 'build', '-j2', step] and '-Dcpu=' + cpu in argv and
                '-Dtarget=x86_64-linux-gnu' in argv, 'CPU/target/lifecycle argv')
        require(doc(prefix + '/source-before.json') == doc(prefix + '/source-after.json') == states[role] and
                terminal['source_equal'] is True and terminal['source_digest'] == SOURCE[role] and terminal['dependency_files'] == 18, 'Source before/after')
        immutable = doc(prefix + '/immutable-before.json')
        require(immutable == doc(prefix + '/immutable-after.json') and terminal['immutable_inputs_equal'] is True, 'Immutable before/after')
        for path, item in immutable.items():
            require(manifest['immutable_files'][path]['sha256'] == item['sha256'] and manifest['immutable_files'][path]['bytes'] == item['bytes'], 'Immutable content inventory')
        stderr = data(prefix + '/stderr').decode()
        expected = f'Build Summary: {total} steps succeeded' if step == 'build-decode-compare' else f'{total} tests passed'
        require(expected in stderr, 'Actual successful build/test summary')
        return terminal, stderr

    final_names = []
    diagnostics = []
    for name, cpu in (('final-baseline', 'x86_64'), ('final-skylake', 'skylake+pku+sgx')):
        prefix = 'ring-experiment/' + name
        terminal, stderr = receipt(prefix, 'ring', cpu, 'test-zstd', '28/28')
        require('-Doptimize=ReleaseSafe' in terminal['argv'] and '-Dzstd-test-filter=decode cache' in terminal['argv'], 'Narrow ReleaseSafe flags')
        discovery = doc(prefix + '/discovery.json')
        require(discovery['exit_code'] == 0 and discovery['discovery_only'] is True and discovery['count'] == 28 and
                discovery['test_elf']['sha256'] == sha('images/' + name + '-tests.elf'), 'Discovery/test ELF binding')
        for suffix in ('stdout', 'stderr'):
            require(discovery[suffix + '_sha256'] == sha(prefix + '/discovery.' + suffix), 'Discovery IPC hashes')
        found = [body for tag, body in protocol(data(prefix + '/discovery.stdout')) if tag == 3]
        require(len(found) == 1, 'Discovery metadata message')
        body = found[0]
        strings_len, count = struct.unpack_from('<II', body)
        indices = struct.unpack_from('<' + 'I' * count, body, 8)
        strings = body[8 + count * 8:]
        names = [strings[i:].split(b'\0', 1)[0].decode() for i in indices]
        require(len(strings) == strings_len and names == discovery['names'], 'Discovery names from raw IPC')
        source = data('source/ring/src/zstd.zig').decode()
        expected = re.findall(r'^test "(Zstd (?:compact|ring) decode cache[^\"]*)"', source, re.M)
        require(len(expected) == 13 and expected == discovery['expected_contract_names'] and
                sorted(expected) == sorted(n.removeprefix('zstd.test.') for n in names if 'Zstd ring decode cache' in n or 'Zstd compact decode cache' in n), 'All 13 named contracts')
        final_names.append(names)
        line = re.findall(r'^ring differential: (.+)$', stderr, re.M)
        require(len(line) == 1, 'Differential diagnostic count')
        values = {k: int(v) for k, v in re.findall(r'(\w+)=(\d+)', line[0])}
        require(values == DIFFERENTIAL, '4096 differential fields')
        diagnostics.append(values)
        for literal in ('table_starts=49152 descriptor_starts=1024 widths=5,7 max_symbol_scratch=7',
                        'ring_cache_bytes=50432 compact_oracle_bytes=50400 old_cache_bytes=50672 test_diagnostics_bytes=24',
                        'workspace_bytes=56352', 'forced_LL_OF_ML_wraps=3 prime_fresh=6 warm_hits=12 ordinary_Repeat=2 warm_heap_allocations=0'):
            require(literal in stderr, 'Exhaustive/layout/NCI diagnostic')
    require(final_names[0] == final_names[1], 'CPU discovery names differ')
    receipt('ring-experiment/attempt-1-baseline', 'attempt1', 'x86_64', 'test-zstd', '27/27')
    ring_build, _ = receipt('ring-experiment/release', 'ring', 'skylake+pku+sgx', 'build-decode-compare', '11/11')
    compact_build, _ = receipt('compact-origin/release', 'compact', 'skylake+pku+sgx', 'build-decode-compare', '11/11')
    require('-Doptimize=ReleaseFast' in ring_build['argv'] and ring_build['elf']['sha256'] == IMAGES['ring'] and
            compact_build['elf']['sha256'] == IMAGES['compact'] and doc('compact-origin/seal.json')['release_builds'] == 1, 'Unique RF provenance')

    stack_prefix = 'ring-experiment/stack-256k'
    stack = doc(stack_prefix + '/terminal.json')
    require(stack['exit_code'] == 0 and data(stack_prefix + '/exit') == b'0\n' and stack['stack_soft_limit_bytes'] == 262144 and
            stack['source_digest'] == SOURCE['ring'] and all(stack[k] is True for k in ('source_equal', 'test_elf_unchanged', 'release_elf_unchanged', 'controls_unchanged')), 'Actual stack cap terminal')
    for suffix in ('stdout', 'stderr'):
        require(stack[suffix + '_sha256'] == sha(stack_prefix + '/' + suffix), 'Stack IPC hashes')
    records = []
    for tag, body in protocol(data(stack_prefix + '/stdout')):
        if tag == 4:
            index, flags = struct.unpack('<IQ', body)
            records.append(dict(index=index, name=final_names[1][index], flags=flags, status=flags & 3))
    require(records == stack['tests'] and [r['index'] for r in records] == stack['selected_indices'] == [9, 10, 11, 12, 13] and
            all(r['flags'] == 0 for r in records), 'Five stack tests raw pass/zero leak flags')
    require(data(stack_prefix + '/stdin') == b''.join(struct.pack('<III', 5, 4, i) for i in [9, 10, 11, 12, 13]) + struct.pack('<II', 0, 0), 'Exact stack test request indices')
    require(stack['argv'][3] == doc('ring-experiment/final-skylake/discovery.json')['test_elf']['path'], 'Stack test ELF path binding')

    for original, descriptor in manifest['immutable_files'].items():
        require(sha(descriptor['logical']) == descriptor['sha256'] and files[descriptor['logical']]['bytes'] == descriptor['bytes'], 'Immutable manifest payload')
    immutable = doc('ring-experiment/release/immutable-before.json')
    frozen_paths = [p for p in immutable if p.endswith('/native-frozen.json')]
    require(len(frozen_paths) == 1, 'Frozen fixture manifest scope')
    frozen = doc(manifest['immutable_files'][frozen_paths[0]]['logical'])
    require(len(frozen['fixtures']) == 72 and len(frozen['tasks']) == 144, 'Frozen fixture declaration')
    for fixture in frozen['fixtures']:
        for p, h, b in (('input_path', 'input_sha256', 'input_bytes'), ('encoded_input_path', 'encoded_sha256', 'encoded_bytes')):
            d = manifest['immutable_files'][fixture[p]]
            require(d['sha256'] == fixture[h] and d['bytes'] == fixture[b], 'Fixture bytes/SHA binding')
    ref = frozen['references']['zstd']
    require(ref['version'] == '1.6.0' and all(manifest['immutable_files'][p]['sha256'] == h for p, h in ref['file_sha256'].items()), 'Reference version/bytes')
    static = doc('ring-experiment/release/ring-static.json')
    require(static['elf_sha256'] == IMAGES['ring'] and static['elf_unchanged'] is True and
            static['source_scratch_bytes'] == 7 and static['max_ring_function_prologue_frame_bytes'] == 88 and
            len(static['ring_functions']) == 2 and all(f['exit_code'] == 0 and f['prologue_frame_bytes'] == 88 for f in static['ring_functions']), 'Static local-frame evidence')
    public_spec = importlib.util.spec_from_file_location('ring_public_offline', Path(__file__).resolve().parent / 'public_verify.py')
    public_module = importlib.util.module_from_spec(public_spec)
    public_spec.loader.exec_module(public_module)
    public_result = public_module.verify_public(manifest, root, data, doc, sha, require, states, IMAGES)
    timing_spec = importlib.util.spec_from_file_location('ring_timing_offline', Path(__file__).resolve().parent / 'timing_verify.py')
    timing_module = importlib.util.module_from_spec(timing_spec)
    timing_spec.loader.exec_module(timing_module)
    timing_result = timing_module.verify_timing(manifest, root, data, doc, sha, require, states, IMAGES, public_module.MetadataPath)
    return dict(verified=True, offline_only=True, codec_processes_launched=0, source_files={r: len(s['sha256']) for r, s in states.items()},
                vail_files=18, source_digests=SOURCE, images=IMAGES, final_test_counts=[28, 28], named_contracts=13,
                cpu_discovery_names_equal=True, attempt1_tests=27, differential=DIFFERENTIAL,
                stack_limit_bytes=262144, stack_tests=5, stack_flags=[r['flags'] for r in records],
                release_build_steps=11, release_builds=1, production_cache_bytes=50408, workspace_bytes=56352,
                fixtures=72, timing_records_verified=334, performance_pass=False, adopted=False, **public_result, **timing_result)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--package', type=Path, default=Path(__file__).resolve().parent)
    parser.add_argument('--dependency', type=Path)
    parser.add_argument('--scratch', type=Path)
    args = parser.parse_args()
    os.sched_setaffinity(0, {0})
    package = args.package.resolve()
    checked_files = checksums(package)
    metadata = read(package / 'archive.json')
    require(metadata['schema'] == 'vort.zstd-ring-correctness-archive.v1' and
            metadata['public_evidence_present'] is True and metadata['timing_evidence_present'] is True and
            all(metadata[k] is False for k in ('adopted', 'performance_pass')), 'Correctness-only scope')
    dependency_path = args.dependency.resolve() if args.dependency else package.parent / metadata['dependency']['package_name']
    require(metadata['dependency']['archive_sha256'] == CANONICAL and identity(dependency_path / 'archive.json')['sha256'] ==
            metadata['dependency']['manifest_sha256'], 'Canonical dependency pin')
    scratch = args.scratch.resolve() if args.scratch else package
    with tempfile.TemporaryDirectory(prefix='.scratch-ring-offline-', dir=scratch) as directory:
        temporary = Path(directory)
        allowed = (package, dependency_path, temporary)
        def audit(event, arguments):
            if event in ('subprocess.Popen', 'os.system', 'os.kill', 'signal.pidfd_send_signal', 'os.exec', 'os.posix_spawn'):
                raise RuntimeError('Offline Ring verifier forbids execution/signals')
            if event == 'open' and arguments and isinstance(arguments[0], (str, bytes)):
                path = Path(os.fsdecode(arguments[0]))
                if path.is_absolute() and str(path).startswith(('/home/passchaos/project-z/', '/tmp/vort-')):
                    require(any(path == p or p in path.parents for p in allowed), 'Offline verifier forbids live input reads: ' + str(path))
        sys.addaudithook(audit)
        spec = importlib.util.spec_from_file_location('ring_canonical_provider', package / 'pilot-dependency.py')
        provider = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(provider)
        provided = metadata['dependency']['provided_blobs']
        dependency = provider.load_dependency(dependency_path, temporary / 'medium', set(provided), provided)
        root, manifest, _ = unpack(package, temporary, metadata)
        require(manifest['public_evidence_present'] is True and manifest['timing_evidence_present'] is True and
                all(manifest[k] is False for k in ('adopted', 'performance_pass')), 'Manifest claim scope')
        result = verify(manifest, metadata, root, dependency)
        result.update(delta_archive_sha256=metadata['archive']['sha256'], indexed_payload_members=metadata['files'],
                      logical_files=metadata['logical_files'], local_blobs=metadata['local_blob_count'], shared_blobs=metadata['shared_blob_count'],
                      top_level_checksum_files=checked_files, dependency_verification=dependency['verification'])
        print(json.dumps(result, sort_keys=True), flush=True)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
