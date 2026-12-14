"""Preserve independent inline partial and compact completed followup evidence."""
from datetime import datetime
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import tarfile
from zoneinfo import ZoneInfo

ROOT = Path(__file__).resolve().parent
REPO = ROOT.parents[3]
INPUTS = {
    'batch8-inline': {'pilot': '/tmp/vort-zstd-native-batch8-inline-pilot.p3hai833',
                     'source': '/tmp/vort-zstd-native-batch8-inline.o5tudspb',
                     'validation': '/tmp/vort-zstd-batch8-inline-validation.pttvvgk_'},
    'batch8-compact': {'pilot': '/tmp/vort-zstd-native-batch8-compact-pilot.sc4izy57',
                      'source': '/tmp/vort-zstd-native-batch8-compact.aizw31bi',
                      'validation': '/tmp/vort-zstd-batch8-compact-validation.ix4lndez'},
}
HELPERS = ('evidence.py', 'matrix.py', 'fixtures.py', 'pmu_evidence.py')


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read(path):
    return json.loads(Path(path).read_bytes())


def emit(path, value):
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + '\n')


def main():
    os.sched_setaffinity(0, {0})
    assert not (ROOT / 'raw.tar.xz').exists(), 'Refuse to overwrite original archive'
    files, original, omissions = {}, {}, []

    def add(path, name):
        assert path.is_file() and not path.is_symlink() and name not in files, path
        data = path.read_bytes()
        assert data[:4] != b'\x7fELF', path
        files[name] = data
        original[str(path)] = sha(data)

    def tree(path, prefix):
        for item in sorted(path.iterdir()):
            target = prefix + '/' + item.name
            if item.is_symlink():
                omissions.append({'path': target, 'reason': 'symlink', 'target': os.readlink(item)})
            elif item.is_dir():
                if item.name in ('__pycache__', 'cache', 'install', 'bin', '.zig-cache', '.git'):
                    omissions.append({'path': target, 'reason': 'cache/executable directory'})
                else:
                    tree(item, target)
            elif item.is_file():
                with item.open('rb') as stream:
                    header = stream.read(4)
                if header == b'\x7fELF' or item.suffix in ('.pyc', '.o', '.wasm', '.wire', '.plain'):
                    omissions.append({'path': target, 'reason': 'binary/cache/corpus payload; identity retained'})
                else:
                    add(item, target)

    identities = {'schema': 'vort.zstd.batch8-followup-identities.v1', 'observer_cpu': 0,
                  'generated_at': datetime.now(ZoneInfo('Asia/Shanghai')).isoformat(),
                  'variants': {}, 'topology': {}, 'builds_tests_or_samples_run': False,
                  'sources_modified': False, 'causal_codegen_attribution': False}
    for name, paths in INPUTS.items():
        pilot, source, validation = (Path(paths[k]) for k in ('pilot', 'source', 'validation'))
        for item in sorted(pilot.iterdir()):
            if item.is_file():
                add(item, 'supervision/' + name + '/' + item.name)
        tree(pilot / name, 'pilot/' + name)
        tree(source, 'sources/' + name)
        tree(validation, 'validation/' + name)
        final_validation = validation if name == 'batch8-inline' else validation / 'revision-2'
        candidate = read(pilot / name / 'candidate.json')
        freeze = read(source / 'freeze.json')
        state = read(final_validation / 'state.json')
        baseline = read(pilot / name / 'native-frozen.json')
        assert read(final_validation / 'candidate.json') == candidate
        assert sha((source / 'source.patch').read_bytes()) == candidate['source_patch_sha256'] == freeze['patch_sha256']
        assert state['variant']['patch_sha256'] == candidate['source_patch_sha256']
        assert state['phase'] == 'complete' and state['terminal']
        checkout = Path(freeze['worktree'])
        for relative, wanted in candidate['source']['sha256'].items():
            assert sha((checkout / relative).read_bytes()) == wanted, relative
        snapshots = dict(freeze['source_files_sha256'])
        proof = source / 'literal-mapping-proof.json'
        if proof.is_file():
            snapshots.update(read(proof)['sources_sha256'])
        for relative, wanted in snapshots.items():
            assert sha((checkout / relative).read_bytes()) == wanted, relative
            add(checkout / relative, 'source-snapshots/' + name + '/' + relative)
        assert all(candidate['source']['sha256'].get(n) == h for n, h in freeze['source_files_sha256'].items())
        for role, path, wanted in [('baseline', baseline['probe'], baseline['probe_sha256']),
                                   ('candidate', candidate['executable'], candidate['executable_sha256'])]:
            assert sha(Path(path).read_bytes()) == wanted, role
        ref = baseline['references']['zstd']
        assert sha(Path(ref['path']).read_bytes()) == ref['file_sha256'][ref['path']]
        command = ['git', 'diff', '--exit-code', baseline['source']['revision'], freeze['base_revision'], '--',
                   'src', 'tools', 'build', 'build.zig', 'build.zig.zon']
        equivalent = subprocess.run(command, cwd=checkout, capture_output=True)
        assert equivalent.returncode == 0 and not equivalent.stdout
        files['identities/' + name + '-baseline-equivalence.diff'] = equivalent.stdout
        ready = read(pilot / 'ready.json')
        assert ready['validation_root'] == str(final_validation)
        identities['variants'][name] = {
            **paths, 'checkout': str(checkout), 'base_revision': freeze['base_revision'],
            'source_patch_sha256': candidate['source_patch_sha256'], 'executable_sha256': candidate['executable_sha256'],
            'source_registry_digest': candidate['source']['digest'], 'source_registry_files_verified_live': len(candidate['source']['sha256']),
            'source_snapshots_sha256': snapshots, 'baseline_revision': baseline['source']['revision'],
            'baseline_probe_sha256': baseline['probe_sha256'], 'baseline_equivalence_command': command,
            'baseline_equivalence_exit': equivalent.returncode, 'reference_sha256': ref['file_sha256'][ref['path']],
            'ready_codegen_metadata_sha256': sha((pilot / 'ready.json').read_bytes()),
            'codegen_binding': 'Original ready facts bound to this exact validation candidate/source; no fresh disassembly or causal performance proof',
        }
        for cpu in read(pilot / 'plan.json')['cpu_choices']:
            identities['topology'][str(cpu)] = [int(v) for v in Path(f'/sys/devices/system/cpu/cpu{cpu}/topology/thread_siblings_list').read_text().split(',')]
    (ROOT / 'helpers').mkdir()
    for name in HELPERS:
        add(REPO / 'tools/decode' / name, 'helpers/' + name)
        (ROOT / 'helpers' / name).write_bytes(files['helpers/' + name])
        for variant in INPUTS:
            candidate = json.loads(files['pilot/' + variant + '/candidate.json'])
            assert candidate['source']['sha256']['tools/decode/' + name] == sha(files['helpers/' + name])
    emit(ROOT / 'identities.json', identities)
    index = {'schema': 'vort.zstd.batch8-followup-raw.v1',
             'files': {name: {'sha256': sha(data), 'bytes': len(data)} for name, data in sorted(files.items())},
             'omissions': omissions, 'original_schema_preserved': True,
             'sm_timing_ticks_persisted_by_original_measure': False,
             'missing_evidence': ['Both original measures saved scalar sibling_busy but no before/after tick counters.',
                                  'Inline has no aggregate and no qualified SAO full prepared row.',
                                  'Ready codegen facts do not include independent raw disassembly receipts.'],
             'baseline_and_reference_payloads_required_for_replay': False}
    emit(ROOT / 'archive-index.json', index)
    with tarfile.open(ROOT / 'raw.tar.xz', 'w:xz', preset=1) as archive:
        for name, data in sorted(files.items()):
            member = tarfile.TarInfo(name)
            member.size, member.mode, member.uid, member.gid, member.mtime = len(data), 0o644, 0, 0, 0
            archive.addfile(member, io.BytesIO(data))
    assert all(sha(Path(path).read_bytes()) == wanted for path, wanted in original.items())
    emit(ROOT / 'preservation.json', {'original_files_verified_after_pack': len(original),
         'all_original_files_unchanged': True, 'original_file_sha256': original})
    print(json.dumps({'files': len(files), 'raw_bytes': sum(map(len, files.values())),
                      'archive_bytes': (ROOT / 'raw.tar.xz').stat().st_size,
                      'archive_sha256': sha((ROOT / 'raw.tar.xz').read_bytes()), 'original_files_unchanged': len(original)}))


if __name__ == '__main__':
    main()
