"""Pack only the frozen eight-row Medium shared dense diagnostic."""
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import tarfile

ROOT = Path(__file__).resolve().parent
REPO = ROOT.parents[3]
PILOT = Path('/tmp/vort-zstd-medium-dense-pilot.ialwajjm')
SOURCE = Path('/tmp/vort-zstd-medium-dense-kernel.m5e4lb8i')
VALIDATION = Path('/tmp/vort-zstd-medium-dense-validation.1dwncfxg')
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
    assert read(PILOT / 'state.json') == {'pid': 583964, 'phase': 'complete', 'terminal': True}
    files, original, omissions = {}, {}, []
    def add(path, name):
        assert path.is_file() and not path.is_symlink() and name not in files
        data = path.read_bytes()
        assert data[:4] != b'\x7fELF'
        files[name] = data
        original[str(path)] = sha(data)
    def tree(folder, prefix):
        for path in sorted(folder.iterdir()):
            name = prefix + '/' + path.name
            if path.is_symlink():
                omissions.append({'path': name, 'reason': 'symlink', 'target': os.readlink(path)})
            elif path.is_dir():
                if path.name in ('__pycache__', 'cache', 'install', 'bin', '.zig-cache'):
                    continue
                tree(path, name)
            elif path.is_file():
                with path.open('rb') as stream:
                    header = stream.read(4)
                if header == b'\x7fELF' or path.suffix in ('.pyc', '.o', '.wasm', '.wire', '.plain'):
                    omissions.append({'path': name, 'reason': 'ELF/cache/corpus payload; identity retained'})
                else:
                    add(path, name)
    tree(PILOT, 'pilot')
    tree(SOURCE, 'source')
    tree(VALIDATION, 'validation')
    freeze = read(SOURCE / 'freeze.json')
    candidate = read(PILOT / 'medium-dense/candidate.json')
    frozen = read(PILOT / 'medium-dense/native-frozen.json')
    assert candidate == read(VALIDATION / 'candidate.json')
    assert sha(files['source/source.patch']) == freeze['patch_sha256'] == candidate['source_patch_sha256']
    checkout = Path(freeze['worktree'])
    for name, expected in freeze['source_files_sha256'].items():
        assert sha((checkout / name).read_bytes()) == expected == candidate['source']['sha256'][name]
        add(checkout / name, 'source-snapshots/' + name)
        try:
            data = subprocess.check_output(['git', 'show', freeze['base_revision'] + ':' + name], cwd=checkout, stderr=subprocess.DEVNULL)
        except subprocess.CalledProcessError:
            data = b''
        files['preimages/' + name] = data
    fixture = read(SOURCE / 'fixture-provenance.json')
    assert candidate['source']['sha256'][fixture['large_json_source']] == fixture['large_json_source_sha256']
    watches = {str(checkout / n): h for n, h in candidate['source']['sha256'].items()}
    watches[candidate['executable']] = candidate['executable_sha256']
    watches[frozen['probe']] = frozen['probe_sha256']
    ref = frozen['references']['zstd']
    watches[ref['path']] = ref['file_sha256'][ref['path']]
    for f in frozen['fixtures']:
        if f['codec'] == 'zstd':
            watches[f['input_path']] = f['input_sha256']
            watches[f['encoded_input_path']] = f['encoded_sha256']
    before = {p: sha(Path(p).read_bytes()) for p in watches}
    assert before == watches
    (ROOT / 'helpers').mkdir(exist_ok=True)
    for name in HELPERS:
        add(REPO / 'tools/decode' / name, 'helpers/' + name)
        assert sha(files['helpers/' + name]) == candidate['source']['sha256']['tools/decode/' + name]
        (ROOT / 'helpers' / name).write_bytes(files['helpers/' + name])
    add(Path('/tmp/vort-zstd-native-dense32-pilot.pknfz1dw/dense32/measure.py'), 'original-template/measure.py')
    command = ['git', 'diff', '--exit-code', frozen['source']['revision'], candidate['source']['revision'], '--',
               'src', 'tools', 'build', 'build.zig', 'build.zig.zon']
    compared = subprocess.run(command, cwd=checkout, capture_output=True)
    assert compared.returncode == 0 and not compared.stdout
    files['baseline-equivalence.diff'] = compared.stdout
    after = {p: sha(Path(p).read_bytes()) for p in watches}
    assert after == before
    topology = {str(cpu): [int(x) for x in Path(f'/sys/devices/system/cpu/cpu{cpu}/topology/thread_siblings_list').read_text().split(',')]
                for cpu in read(PILOT / 'plan.json')['cpu_choices']}
    write('identities.json', {'schema': 'vort.zstd.medium-dense-identities.v1', 'source': candidate['source'],
          'baseline': frozen['source'], 'source_patch_sha256': candidate['source_patch_sha256'],
          'candidate_probe_sha256': candidate['executable_sha256'], 'baseline_probe_sha256': frozen['probe_sha256'],
          'topology': topology, 'before_sha256': before, 'after_sha256': after, 'all_before_after_equal': True,
          'baseline_equivalence_command': command, 'baseline_equivalence_exit': 0,
          'helpers_sha256': {n: sha(files['helpers/' + n]) for n in HELPERS},
          'source_tests_builds_sampling_signals_edits': False})
    write('archive-index.json', {'schema': 'vort.zstd.medium-dense-raw.v1',
          'files': {n: {'bytes': len(d), 'sha256': sha(d)} for n, d in sorted(files.items())}, 'omissions': omissions,
          'scope': 'Two predeclared NCI targets and six controls; no global/full144/leader claim',
          'source_and_cold_proof_preserved': True, 'original_eight_sibling_ticks_preserved': True,
          'ELF_cache_corpus_or_current_source_required_for_replay': False, 'adopted': False})
    with tarfile.open(ROOT / 'raw.tar.xz', 'w:xz', preset=1) as archive:
        for name, data in sorted(files.items()):
            m = tarfile.TarInfo(name)
            m.size, m.mode, m.uid, m.gid, m.mtime = len(data), 0o644, 0, 0, 0
            archive.addfile(m, io.BytesIO(data))
    assert all(sha(Path(p).read_bytes()) == h for p, h in original.items())
    write('preservation.json', {'all_original_files_unchanged': True, 'original_files': len(original),
          'original_sha256': original, 'identity_files_before_after': len(watches), 'all_identity_files_unchanged': True})
    print(json.dumps({'archive_files': len(files), 'archive_bytes': (ROOT / 'raw.tar.xz').stat().st_size,
                      'sha256': sha((ROOT / 'raw.tar.xz').read_bytes()), 'original_files_unchanged': len(original),
                      'before_after_identity_files': len(watches)}))


if __name__ == '__main__':
    main()
