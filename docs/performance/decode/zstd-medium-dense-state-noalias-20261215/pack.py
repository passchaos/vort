"""Pack independent state-noalias diagnostic and exact source/code comparison."""
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import tarfile

ROOT = Path(__file__).resolve().parent
REPO = ROOT.parents[3]
PILOT = Path('/tmp/vort-zstd-medium-state-noalias-pilot.59o4nno8')
ORIGIN = Path('/tmp/vort-zstd-medium-dense-state-noalias-20261215.k18o1fsb')
VALIDATION = Path('/tmp/vort-zstd-medium-state-noalias-validation.m71dbu59')
MATURE = Path('/tmp/vort-zstd-medium-dense-kernel.m5e4lb8i')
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
    assert read(PILOT / 'state.json') == {'pid': 623444, 'phase': 'complete', 'terminal': True}
    files, originals, omitted = {}, {}, []
    def add(path, name):
        assert path.is_file() and not path.is_symlink() and name not in files
        data = path.read_bytes()
        assert data[:4] != b'\x7fELF'
        files[name] = data
        originals[str(path)] = sha(data)
    def tree(folder, prefix):
        for path in sorted(folder.iterdir()):
            name = prefix + '/' + path.name
            if path.is_symlink():
                omitted.append({'path': name, 'reason': 'symlink', 'target': os.readlink(path)})
            elif path.is_dir():
                if path.name not in ('__pycache__', 'cache', 'install', 'bin', '.zig-cache'):
                    tree(path, name)
            elif path.is_file():
                with path.open('rb') as stream:
                    header = stream.read(4)
                if header == b'\x7fELF' or path.suffix in ('.pyc', '.o', '.wire', '.plain', '.wasm'):
                    omitted.append({'path': name, 'reason': 'ELF/cache/corpus payload; identity retained'})
                else:
                    add(path, name)
    tree(PILOT, 'pilot')
    tree(ORIGIN, 'source')
    tree(VALIDATION, 'validation')
    tree(MATURE, 'mature-source')
    candidate = read(PILOT / 'medium-state-noalias/candidate.json')
    frozen = read(PILOT / 'medium-state-noalias/native-frozen.json')
    registry = read(ORIGIN / 'registry.json')
    assert candidate == read(VALIDATION / 'candidate.json')
    assert sha(files['source/source.patch']) == registry['patch_sha256'] == candidate['source_patch_sha256']
    assert sha(files['source/state-noalias-delta.patch']) == registry['delta_sha256']
    mature = read(MATURE / 'freeze.json')
    checkout, parent = Path(registry['worktree']), Path(registry['mature_source_worktree'])
    for entry in registry['source_files']:
        name = entry['path']
        assert sha((checkout / name).read_bytes()) == entry['sha256'] == candidate['source']['sha256'][name]
        assert sha(files['source/snapshot/' + name]) == entry['sha256']
        add(parent / name, 'mature-snapshots/' + name)
        assert sha(files['mature-snapshots/' + name]) == mature['source_files_sha256'][name]
        try:
            data = subprocess.check_output(['git', 'show', registry['baseline'] + ':' + name], cwd=checkout, stderr=subprocess.DEVNULL)
        except subprocess.CalledProcessError:
            data = b''
        files['preimages/' + name] = data
    parent_candidate = Path('/tmp/vort-zstd-medium-dense-validation.1dwncfxg/candidate.json')
    add(parent_candidate, 'mature-candidate.json')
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
    add(Path('/tmp/vort-zstd-medium-dense-pilot.ialwajjm/medium-dense/measure.py'), 'original-template/measure.py')
    compared = subprocess.run(['git', 'diff', '--exit-code', frozen['source']['revision'], candidate['source']['revision'], '--',
                              'src', 'tools', 'build', 'build.zig', 'build.zig.zon'], cwd=checkout, capture_output=True)
    assert compared.returncode == 0 and not compared.stdout
    files['baseline-equivalence.diff'] = compared.stdout
    after = {p: sha(Path(p).read_bytes()) for p in watches}
    assert after == before
    topology = {str(cpu): [int(x) for x in Path(f'/sys/devices/system/cpu/cpu{cpu}/topology/thread_siblings_list').read_text().split(',')]
                for cpu in read(PILOT / 'plan.json')['cpu_choices']}
    write('identities.json', {'schema': 'vort.zstd.medium-state-noalias-identities.v1', 'source': candidate['source'],
          'mature_source': read(parent_candidate)['source'], 'topology': topology, 'before_sha256': before,
          'after_sha256': after, 'all_before_after_equal': True, 'baseline_equivalence_exit': 0,
          'source_tests_builds_sampling_signals_edits': False})
    write('archive-index.json', {'schema': 'vort.zstd.medium-state-noalias-raw.v1',
          'files': {n: {'bytes': len(d), 'sha256': sha(d)} for n, d in sorted(files.items())}, 'omitted': omitted,
          'scope': 'Independent f49 eight-row pilot; source keyword/code comparison only, no incremental timing A/B',
          'original_eight_sibling_ticks_preserved': True, 'ELF_cache_corpus_required_for_replay': False,
          'full_144_completed': False, 'adopted': False})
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
                      'identity_before_after_files': len(watches)}))


if __name__ == '__main__':
    main()
