"""Pack the R4 diagnostic and keep R1–R4 validation/source/CG scopes separate."""
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import tarfile

ROOT = Path(__file__).resolve().parent
REPO = ROOT.parents[3]
PILOT = Path('/tmp/vort-zstd-positive-repeats-r4-pilot.k2_xndfa')
STAGES = [
    ('/tmp/vort-zstd-positive-repeats-20261214.yamwl4ep', '/tmp/vort-zstd-positive-repeats-revision1-20261214.y8ud782m', '/tmp/vort-zstd-positive-repeats-validation.6y60x2j3'),
    ('/tmp/vort-zstd-positive-repeats-revision2-20261214.avuzg767', '/tmp/vort-zstd-positive-repeats-revision2-validated-20261214.j3f2lg4g', '/tmp/vort-zstd-positive-repeats-r2-validation.jwmlu_oo'),
    ('/tmp/vort-zstd-positive-repeats-revision3-20261214.s7_ik4pw', '/tmp/vort-zstd-positive-repeats-revision3-validated-20261214.p4ahqppq', '/tmp/vort-zstd-positive-repeats-r3-validation.o32bu1qd'),
    ('/tmp/vort-zstd-positive-repeats-revision4-20261214._sr28_n_', '/tmp/vort-zstd-positive-repeats-revision4-20261214._sr28_n_', '/tmp/vort-zstd-positive-repeats-r4-validation.nz58hbe0'),
]
HELPERS = ('evidence.py', 'matrix.py', 'fixtures.py', 'pmu_evidence.py')


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read(path):
    return json.loads(path.read_bytes())


def write(name, value):
    (ROOT / name).write_text(json.dumps(value, indent=2, sort_keys=True) + '\n')


def main():
    os.sched_setaffinity(0, {0})
    assert not (ROOT / 'raw.tar.xz').exists()
    assert (PILOT / 'run.exit').read_text().strip() == '0'
    assert read(PILOT / 'state.json') == {'pid': 542202, 'phase': 'complete', 'terminal': True}
    files, originals, omitted = {}, {}, []
    def add(path, name):
        assert name not in files and path.is_file() and not path.is_symlink()
        data = path.read_bytes()
        assert data[:4] != b'\x7fELF'
        files[name] = data
        originals[str(path)] = sha(data)
    def tree(folder, prefix, skip_snapshot=False):
        for path in sorted(folder.iterdir()):
            name = prefix + '/' + path.name
            if path.is_symlink():
                omitted.append({'path': name, 'reason': 'symlink', 'target': os.readlink(path)})
            elif path.is_dir():
                if path.name in ('__pycache__', 'cache', 'install', 'bin', '.zig-cache') or (skip_snapshot and path.name == 'snapshot'):
                    continue
                tree(path, name)
            elif path.is_file():
                with path.open('rb') as stream:
                    header = stream.read(4)
                if header == b'\x7fELF' or path.suffix in ('.pyc', '.o', '.wire', '.plain', '.wasm'):
                    omitted.append({'path': name, 'reason': 'ELF/cache/corpus payload; identity retained'})
                else:
                    add(path, name)
    tree(PILOT, 'pilot')
    for index, (origin_name, saved_name, validation_name) in enumerate(STAGES, 1):
        origin, saved, validation = map(Path, (origin_name, saved_name, validation_name))
        prefix = f'stages/r{index}'
        tree(origin, prefix + '/origin', skip_snapshot=True)
        if saved != origin:
            for path in sorted(saved.iterdir()):
                if path.is_file():
                    add(path, prefix + '/saved/' + path.name)
        tree(saved / 'snapshot', prefix + '/snapshot')
        tree(validation, prefix + '/validation')
        registry = read(origin / 'registry.json')
        assert sha((origin / 'source.patch').read_bytes()) == registry['patch_sha256']
        for entry in registry['source_files']:
            path = saved / 'snapshot' / entry['path']
            assert sha(path.read_bytes()) == entry['sha256'] and path.stat().st_size == entry['bytes']
    candidate = read(PILOT / 'positive-r4/candidate.json')
    frozen = read(PILOT / 'positive-r4/native-frozen.json')
    source_input = read(PILOT / 'source-input.json')
    checkout = Path(source_input['worktree'])
    r1 = read(Path(STAGES[0][0]) / 'registry.json')
    for entry in r1['source_files']:
        name = entry['path']
        try:
            data = subprocess.check_output(['git', 'show', r1['baseline'] + ':' + name], cwd=checkout, stderr=subprocess.DEVNULL)
        except subprocess.CalledProcessError:
            data = b''
        files['preimages/' + name] = data
    assert len(candidate['source']['sha256']) == 3316
    watches = {str(checkout / n): h for n, h in candidate['source']['sha256'].items()}
    watches[candidate['executable']] = candidate['executable_sha256']
    watches[frozen['probe']] = frozen['probe_sha256']
    watches[frozen['references']['zstd']['path']] = frozen['references']['zstd']['file_sha256'][frozen['references']['zstd']['path']]
    cache = '/dev/shm/vort-zstd-positive-repeats-validation.brbi6s03'
    for install, digest in [('install', '5e6e8493aa5d4e229ec2de310601f8ef1dfa85768c9b0c899221dcaaa7546019'),
                            ('install2', 'eaa2987c5b2ef94152b1edcb5e609ad1e19ec81dabd02fad028be8cbea9af239'),
                            ('install3', 'fd97d5339605e80b393e24b79adc6a3d5645a13a0c1edf6d9f5ac4ca952337d5')]:
        watches[cache + '/' + install + '/bin/vort-decode-compare'] = digest
    for fixture in frozen['fixtures']:
        if fixture['codec'] == 'zstd':
            watches[fixture['input_path']] = fixture['input_sha256']
            watches[fixture['encoded_input_path']] = fixture['encoded_sha256']
    before = {p: sha(Path(p).read_bytes()) for p in watches}
    assert before == watches
    (ROOT / 'helpers').mkdir(exist_ok=True)
    for name in HELPERS:
        add(REPO / 'tools/decode' / name, 'helpers/' + name)
        assert sha(files['helpers/' + name]) == candidate['source']['sha256']['tools/decode/' + name]
        (ROOT / 'helpers' / name).write_bytes(files['helpers/' + name])
    template = Path('/tmp/vort-zstd-native-dense32-pilot.pknfz1dw')
    add(template / 'dense32/measure.py', 'original-template/measure.py')
    add(template / 'run.py', 'original-template/run.py')
    for index in range(1, 5):
        registry = json.loads(files[f'stages/r{index}/origin/registry.json'])
        for entry in registry['source_files']:
            if index == 4:
                assert candidate['source']['sha256'][entry['path']] == entry['sha256']
    command = ['git', 'diff', '--exit-code', frozen['source']['revision'], candidate['source']['revision'], '--',
               'src', 'tools', 'build', 'build.zig', 'build.zig.zon']
    status = subprocess.run(command, cwd=checkout, capture_output=True)
    assert status.returncode == 0 and not status.stdout
    files['baseline-equivalence.diff'] = status.stdout
    after = {p: sha(Path(p).read_bytes()) for p in watches}
    assert after == before
    topology = {str(cpu): [int(x) for x in Path(f'/sys/devices/system/cpu/cpu{cpu}/topology/thread_siblings_list').read_text().split(',')]
                for cpu in read(PILOT / 'plan.json')['cpu_choices']}
    write('identities.json', {'schema': 'vort.zstd.positive-r4-identities.v1', 'topology': topology,
          'source': candidate['source'], 'before_sha256': before, 'after_sha256': after, 'all_before_after_equal': True,
          'source_input': source_input, 'baseline': frozen['source'], 'baseline_equivalence_command': command,
          'baseline_equivalence_exit': 0, 'helpers_sha256': {n: sha(files['helpers/' + n]) for n in HELPERS},
          'template_measure_sha256': sha(files['original-template/measure.py']), 'template_run_sha256': sha(files['original-template/run.py']),
          'source_tests_builds_sampling_signals_edits': False})
    write('archive-index.json', {'schema': 'vort.zstd.positive-r4-raw.v1',
          'files': {n: {'bytes': len(d), 'sha256': sha(d)} for n, d in sorted(files.items())}, 'omitted': omitted,
          'scope': 'R4 seven-row timing only; R1–R4 source/positive gates/preliminary CG and prior failures stay separate',
          'full_144_completed': False, 'adopted': False, 'original_eight_sibling_ticks_preserved': True})
    with tarfile.open(ROOT / 'raw.tar.xz', 'w:xz', preset=1) as archive:
        for name, data in sorted(files.items()):
            m = tarfile.TarInfo(name)
            m.size, m.mode, m.uid, m.gid, m.mtime = len(data), 0o644, 0, 0, 0
            archive.addfile(m, io.BytesIO(data))
    assert all(sha(Path(p).read_bytes()) == h for p, h in originals.items())
    write('preservation.json', {'all_original_files_unchanged': True, 'original_files': len(originals),
          'original_sha256': originals, 'identity_files_before_after': len(watches), 'all_identity_files_unchanged': True})
    print(json.dumps({'archive_files': len(files), 'archive_bytes': (ROOT / 'raw.tar.xz').stat().st_size,
                      'sha256': sha((ROOT / 'raw.tar.xz').read_bytes()), 'original_files_unchanged': len(originals),
                      'before_after_identity_files': len(watches)}))


if __name__ == '__main__':
    main()
