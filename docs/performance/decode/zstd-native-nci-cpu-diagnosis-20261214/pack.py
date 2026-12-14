"""Pack fixed NCI raw perf draws and authoritative raw-IP decode text."""
import hashlib
import io
import json
import os
from pathlib import Path
import tarfile

ROOT = Path(__file__).resolve().parent
ORIGIN = Path('/tmp/vort-zstd-nci-cpu-diagnosis.0rzfrti5')
REPO = ROOT.parents[3]


def sha(data):
    return hashlib.sha256(data).hexdigest()


def main():
    os.sched_setaffinity(0, {0})
    assert not (ROOT / 'raw.tar.xz').exists()
    assert (ORIGIN / 'run.exit').read_text().strip() == '0'
    state = json.loads((ORIGIN / 'state.json').read_bytes())
    assert state['terminal'] and state['phase'] == 'complete' and len(state['draws']) == 3
    files, original = {}, {}
    def add(path, name):
        assert path.is_file() and not path.is_symlink() and name not in files
        data = path.read_bytes()
        assert data[:4] != b'\x7fELF'
        files[name] = data
        original[str(path)] = sha(data)
    for folder, prefix in [(ORIGIN, 'origin'), (ROOT / 'decoded', 'decoded')]:
        for path in sorted(folder.rglob('*')):
            if path.is_file():
                add(path, prefix + '/' + str(path.relative_to(folder)))
    add(ROOT / 'supplied-exact-self.json', 'supplied-exact-self.json')
    for name in ('evidence.py', 'matrix.py', 'fixtures.py', 'pmu_evidence.py'):
        add(REPO / 'tools/decode' / name, 'helpers/' + name)
    assert files['origin/identity-before.json'] == files['origin/identity-after.json']
    index = {'schema': 'vort.zstd.nci-exact-ip-raw.v1',
             'files': {n: {'bytes': len(d), 'sha256': sha(d)} for n, d in sorted(files.items())},
             'scope': 'Three fixed draws, raw sample IP self periods; no acceptance/IPC/rank/memory inference',
             'historical_perf_binary_library_or_corpus_required_for_replay': False, 'no_new_sampling': True}
    (ROOT / 'archive-index.json').write_text(json.dumps(index, indent=2, sort_keys=True) + '\n')
    with tarfile.open(ROOT / 'raw.tar.xz', 'w:xz', preset=1) as archive:
        for name, data in sorted(files.items()):
            member = tarfile.TarInfo(name)
            member.size, member.mode, member.uid, member.gid, member.mtime = len(data), 0o644, 0, 0, 0
            archive.addfile(member, io.BytesIO(data))
    assert all(sha(Path(n).read_bytes()) == h for n, h in original.items())
    (ROOT / 'preservation.json').write_text(json.dumps({'original_files_unchanged': len(original),
         'all_original_files_unchanged': True, 'original_sha256': original}, indent=2, sort_keys=True) + '\n')
    print(json.dumps({'files': len(files), 'archive_bytes': (ROOT / 'raw.tar.xz').stat().st_size,
                      'sha256': sha((ROOT / 'raw.tar.xz').read_bytes())}))


if __name__ == '__main__':
    main()
