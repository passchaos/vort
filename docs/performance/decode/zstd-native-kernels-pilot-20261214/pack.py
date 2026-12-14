"""Package terminal native pilot evidence without building or sampling."""
from datetime import datetime
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import tarfile
from zoneinfo import ZoneInfo

OUT = Path(__file__).resolve().parent
REPO = Path('/home/passchaos/project-z/vort')
PILOT = Path('/tmp/vort-zstd-native-kernels-pilot.x70mg5t_')
VALIDATION = Path('/tmp/vort-zstd-native-candidates-validation.ov5mz6k2')
SOURCES = {'batch8': Path('/tmp/vort-zstd-native-batch8.sa43pprv'),
           'count-low': Path('/tmp/vort-zstd-huffman-count-low.2abeor6g')}
DENSE = Path('/tmp/vort-zstd-dense-32k.mi14pq33')
HELPERS = ('evidence.py', 'matrix.py', 'fixtures.py', 'pmu_evidence.py')


def sha(data):
    return hashlib.sha256(data).hexdigest()


def main():
    os.sched_setaffinity(0, {0})
    assert not (OUT / 'raw.tar.xz').exists(), 'Refuse to overwrite raw evidence'
    files, original_hashes, omissions = {}, {}, []

    def add(path, name):
        content = path.read_bytes()
        assert name not in files
        files[name] = content
        original_hashes[str(path)] = sha(content)

    def tree(path, name):
        for child in sorted(path.iterdir()):
            target = name + '/' + child.name
            if child.is_symlink():
                omissions.append({'path': target, 'reason': 'symlink', 'target': os.readlink(child)})
            elif child.is_dir():
                if child.name in ('__pycache__', 'cache', 'install', 'bin'):
                    omissions.append({'path': target, 'reason': 'cache or executable directory'})
                else:
                    tree(child, target)
            elif child.is_file():
                with child.open('rb') as stream:
                    header = stream.read(4)
                if header == b'\x7fELF':
                    omissions.append({'path': target, 'reason': 'ELF executable; identity retained in metadata'})
                else:
                    add(child, target)

    tree(PILOT, 'pilot')
    tree(VALIDATION, 'validation')
    for name, path in SOURCES.items():
        tree(path, 'sources/' + name)
    tree(DENSE, 'separate-dense32')
    (OUT / 'helpers').mkdir(exist_ok=True)
    for name in HELPERS:
        path = REPO / 'tools/decode' / name
        add(path, 'helpers/' + name)
        (OUT / 'helpers' / name).write_bytes(files['helpers/' + name])
    baseline = json.loads(files['pilot/batch8/native-frozen.json'])
    assert files['pilot/batch8/native-frozen.json'] == files['pilot/count-low/native-frozen.json']
    variants = json.loads(files['validation/variants.json'])
    inputs = {item['name']: item for item in variants}
    frozen_sources = {}
    for name in SOURCES:
        candidate = json.loads(files['pilot/' + name + '/candidate.json'])
        freeze = json.loads(files['sources/' + name + '/freeze.json'])
        assert sha(files['sources/' + name + '/source.patch']) == candidate['source_patch_sha256'] == freeze['patch_sha256']
        assert json.loads(files['validation/' + name + '/candidate.json']) == candidate
        checkout = Path(inputs[name]['worktree'])
        for relative, expected in candidate['source']['sha256'].items():
            assert sha((checkout / relative).read_bytes()) == expected, relative
        for relative, expected in freeze['source_files_sha256'].items():
            assert sha((checkout / relative).read_bytes()) == expected
            add(checkout / relative, 'source-snapshots/' + name + '/' + relative)
        command = ['git', 'diff', '--exit-code', baseline['source']['revision'], inputs[name]['base_revision'],
                   '--', 'src', 'tools', 'build', 'build.zig', 'build.zig.zon']
        check = subprocess.run(command, cwd=REPO, capture_output=True)
        assert check.returncode == 0 and not check.stdout, 'Baseline and clean candidate inputs differ'
        files['identities/' + name + '-baseline-equivalence.diff'] = check.stdout
        frozen_sources[name] = {'source_patch_sha256': candidate['source_patch_sha256'],
                                'source_registry_digest': candidate['source']['digest'],
                                'source_registry_files_verified_live': len(candidate['source']['sha256']),
                                'base_revision': inputs[name]['base_revision'],
                                'baseline_equivalence_command': command, 'baseline_equivalence_exit': check.returncode,
                                'baseline_equivalence_diff_sha256': sha(check.stdout),
                                'executable_sha256': candidate['executable_sha256']}
    topology = {}
    plan = json.loads(files['pilot/plan.json'])
    for cpu in plan['cpu_choices']:
        topology[str(cpu)] = [int(x) for x in Path(f'/sys/devices/system/cpu/cpu{cpu}/topology/thread_siblings_list').read_text().split(',')]
    aggregate = {'schema': 'vort.zstd.native-kernels-pilot.archive.v1',
                 'scope': 'Two independent seven-row screens; neither variant adopted; no full 144-row acceptance or leadership claim',
                 'targets': plan['targets'], 'controls': plan['controls'], 'full_acceptance': plan['full_acceptance'],
                 'variants': {name: json.loads(files['pilot/' + name + '/aggregate.json']) for name in SOURCES},
                 'decisions': {'batch8': 'Rejected native batch v1; inline candidate requires a new independent experiment',
                               'count-low': 'Pilot signal only; full 144-row matrix remains required'},
                 'dense32': {'scope': 'Separate corrected contract/probe gates and independent C oracle; no timing',
                             'contracts_tests': 14, 'contracts_exit': 0, 'probe_build_steps': 11, 'probe_build_exit': 0}}
    (OUT / 'aggregate.json').write_text(json.dumps(aggregate, indent=2, sort_keys=True) + '\n')
    identities = {'generated_at': datetime.now(ZoneInfo('Asia/Shanghai')).isoformat(),
                  'baseline_revision': baseline['source']['revision'], 'baseline_probe_sha256': baseline['probe_sha256'],
                  'baseline_source_metadata_sha256': sha(json.dumps(baseline['source'], sort_keys=True).encode()), 'variants': frozen_sources,
                  'topology': topology, 'sources_modified': False, 'builds_or_samples_run': False}
    (OUT / 'identities.json').write_text(json.dumps(identities, indent=2, sort_keys=True) + '\n')
    index = {'schema': 'vort.native-kernels.raw.v1', 'source_root': str(PILOT),
             'files': {name: {'sha256': sha(data), 'bytes': len(data)} for name, data in sorted(files.items())},
             'omissions': omissions, 'sm_timing_ticks_persisted_by_original_measure': False,
             'missing_evidence': ['SMT before/after tick counters: original measure saved only sibling_busy'],
             'baseline_and_reference_payloads_required_for_replay': False}
    (OUT / 'archive-index.json').write_text(json.dumps(index, indent=2, sort_keys=True) + '\n')
    with tarfile.open(OUT / 'raw.tar.xz', 'w:xz', preset=6) as archive:
        for name, data in sorted(files.items()):
            header = tarfile.TarInfo(name)
            header.size, header.mode, header.uid, header.gid, header.mtime = len(data), 0o644, 0, 0, 0
            archive.addfile(header, io.BytesIO(data))
    assert all(sha(Path(path).read_bytes()) == digest for path, digest in original_hashes.items())
    (OUT / 'preservation.json').write_text(json.dumps({'original_files_verified_after_pack': len(original_hashes),
               'all_original_files_unchanged': True, 'original_file_sha256': original_hashes}, indent=2, sort_keys=True) + '\n')
    print(json.dumps({'files': len(files), 'raw_bytes': sum(map(len, files.values())),
                      'compressed_bytes': (OUT / 'raw.tar.xz').stat().st_size,
                      'original_files_unchanged': len(original_hashes)}))


if __name__ == '__main__':
    main()
