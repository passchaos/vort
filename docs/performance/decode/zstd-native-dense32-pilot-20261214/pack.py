"""Seal dense32 throughput diagnostics and prior corrected source/oracle scope."""
import difflib
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import tarfile

ROOT = Path(__file__).resolve().parent
REPO = ROOT.parents[3]
PILOT = Path('/tmp/vort-zstd-native-dense32-pilot.pknfz1dw')
SOURCE = Path('/tmp/vort-zstd-dense-32k.mi14pq33')
VALIDATION = Path('/tmp/vort-zstd-native-candidates-validation.ov5mz6k2/dense32/revision-2')
TEMPLATES = {'run.py': Path('/tmp/vort-zstd-native-batch8-compact-pilot.sc4izy57/run.py'),
             'measure.py': Path('/tmp/vort-zstd-native-kernels-pilot.x70mg5t_/count-low/measure.py')}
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
    assert read(PILOT / 'state.json') == {'pid': 367127, 'phase': 'complete', 'terminal': True}
    files, originals, omissions = {}, {}, []
    def add(path, name):
        assert path.is_file() and not path.is_symlink() and name not in files
        data = path.read_bytes()
        assert data[:4] != b'\x7fELF'
        files[name] = data
        originals[str(path)] = sha(data)
    def tree(path, prefix):
        for child in sorted(path.iterdir()):
            name = prefix + '/' + child.name
            if child.is_symlink():
                omissions.append({'path': name, 'reason': 'symlink', 'target': os.readlink(child)})
            elif child.is_dir():
                if child.name in ('__pycache__', 'cache', 'install', 'bin', '.zig-cache'):
                    omissions.append({'path': name, 'reason': 'cache/executable directory'})
                else:
                    tree(child, name)
            elif child.is_file():
                with child.open('rb') as stream:
                    header = stream.read(4)
                if header == b'\x7fELF' or child.suffix in ('.pyc', '.wire', '.plain', '.o', '.wasm'):
                    omissions.append({'path': name, 'reason': 'ELF/cache/corpus payload; hashes retained'})
                else:
                    add(child, name)
    candidate = read(PILOT / 'dense32/candidate.json')
    frozen = read(PILOT / 'dense32/native-frozen.json')
    freeze = read(SOURCE / 'freeze.json')
    proof = read(SOURCE / 'proof/proof.json')
    setup = read(PILOT / 'setup.json')
    checkout = Path(freeze['worktree'])
    assert candidate == read(VALIDATION / 'candidate.json')
    assert candidate['source_patch_sha256'] == freeze['patch_sha256'] == sha((SOURCE / 'source.patch').read_bytes())
    watches = {str(checkout / name): wanted for name, wanted in candidate['source']['sha256'].items()}
    for path, wanted in [(candidate['executable'], candidate['executable_sha256']),
                         (frozen['probe'], frozen['probe_sha256']),
                         (proof['library'], proof['library_sha256'])]:
        watches[path] = wanted
    for registry in ('header_dependencies_sha256', 'decoder_sources_sha256'):
        watches.update(proof[registry])
    watches[str(SOURCE / 'proof/pinned-repcodes')] = proof['oracle_binary_sha256']
    for name, wanted in proof['fixtures_sha256'].items():
        watches[str(SOURCE / name)] = wanted
    for fixture in frozen['fixtures']:
        if fixture['codec'] == 'zstd':
            watches[fixture['input_path']] = fixture['input_sha256']
            watches[fixture['encoded_input_path']] = fixture['encoded_sha256']
    before = {name: sha(Path(name).read_bytes()) for name in watches}
    assert before == watches
    tree(PILOT, 'pilot')
    tree(SOURCE, 'source')
    tree(VALIDATION, 'validation')
    for name, path in TEMPLATES.items():
        add(path, 'original-template/' + name)
        assert sha(files['original-template/' + name]) == setup['original_' + name.removesuffix('.py') + '_sha256']
    (ROOT / 'helpers').mkdir(exist_ok=True)
    for name in HELPERS:
        add(REPO / 'tools/decode' / name, 'helpers/' + name)
        assert sha(files['helpers/' + name]) == candidate['source']['sha256']['tools/decode/' + name]
        (ROOT / 'helpers' / name).write_bytes(files['helpers/' + name])
    for name, wanted in freeze['source_files_sha256'].items():
        assert candidate['source']['sha256'][name] == wanted
        add(checkout / name, 'source-snapshots/' + name)
    command = ['git', 'diff', '--exit-code', frozen['source']['revision'], candidate['source']['revision'], '--',
               'src', 'tools', 'build', 'build.zig', 'build.zig.zon']
    equivalent = subprocess.run(command, cwd=checkout, capture_output=True)
    assert equivalent.returncode == 0 and not equivalent.stdout
    files['baseline-equivalence.diff'] = equivalent.stdout
    for old_name, new_name in [('run.py', 'run.py'), ('measure.py', 'dense32/measure.py')]:
        old = files['original-template/' + old_name].decode()
        new = files['pilot/' + new_name].decode()
        files['producer-changes/' + old_name + '.diff'] = ''.join(difflib.unified_diff(
            old.splitlines(keepends=True), new.splitlines(keepends=True), fromfile='original/' + old_name,
            tofile='dense32/' + old_name)).encode()
    after = {name: sha(Path(name).read_bytes()) for name in watches}
    assert after == before
    topology = {str(cpu): [int(x) for x in Path(f'/sys/devices/system/cpu/cpu{cpu}/topology/thread_siblings_list').read_text().split(',')]
                for cpu in read(PILOT / 'plan.json')['cpu_choices']}
    write('identities.json', {'schema': 'vort.zstd.native-dense32-identities.v1', 'topology': topology, 'baseline_source': frozen['source'],
          'candidate_source': candidate['source'], 'source_patch_sha256': candidate['source_patch_sha256'],
          'baseline_probe_sha256': frozen['probe_sha256'], 'candidate_probe_sha256': candidate['executable_sha256'],
          'reference': frozen['references']['zstd'], 'before_sha256': before, 'after_sha256': after,
          'all_before_after_equal': True, 'baseline_equivalence_command': command,
          'baseline_equivalence_exit': equivalent.returncode, 'helpers_sha256': {n: sha(files['helpers/' + n]) for n in HELPERS},
          'source_snapshots_sha256': freeze['source_files_sha256'], 'no_build_timing_signals_or_source_edits': True})
    write('archive-index.json', {'schema': 'vort.zstd.native-dense32-raw.v1',
          'files': {n: {'bytes': len(d), 'sha256': sha(d)} for n, d in sorted(files.items())},
          'omissions': omissions, 'original_sibling_ticks_preserved': True,
          'scope': 'New seven-row throughput diagnostic; prior corrected source/oracle validation kept separately',
          'historical_binary_library_corpus_or_source_tree_required_for_replay': False,
          'full_144_completed': False, 'adopted': False})
    with tarfile.open(ROOT / 'raw.tar.xz', 'w:xz', preset=1) as archive:
        for name, data in sorted(files.items()):
            member = tarfile.TarInfo(name)
            member.size, member.mode, member.uid, member.gid, member.mtime = len(data), 0o644, 0, 0, 0
            archive.addfile(member, io.BytesIO(data))
    assert all(sha(Path(n).read_bytes()) == wanted for n, wanted in originals.items())
    write('preservation.json', {'all_original_files_unchanged': True, 'verified_original_files': len(originals),
          'original_file_sha256': originals, 'before_after_identity_files': len(watches), 'all_identity_files_unchanged': True})
    print(json.dumps({'archive_files': len(files), 'archive_bytes': (ROOT / 'raw.tar.xz').stat().st_size,
                      'archive_sha256': sha((ROOT / 'raw.tar.xz').read_bytes()), 'original_files_unchanged': len(originals),
                      'before_after_identity_files': len(watches)}))


if __name__ == '__main__':
    main()
