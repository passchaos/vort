"""Pack frozen five-pointer static CG evidence; never build or run a codec."""
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import tarfile

ROOT = Path(__file__).resolve().parent
ORIGIN = Path('/tmp/vort-zstd-huffman-five-pointer.r74g5t_d')
VALIDATION = Path('/tmp/vort-zstd-five-pointer-validation.kor1xdiw')


def sha(data):
    return hashlib.sha256(data).hexdigest()


def main():
    os.sched_setaffinity(0, {0})
    assert not (ROOT / 'raw.tar.xz').exists()
    files, original = {}, {}
    def add(path, name):
        assert path.is_file() and not path.is_symlink() and name not in files
        data = path.read_bytes()
        assert data[:4] != b'\x7fELF'
        files[name] = data
        original[str(path)] = sha(data)
    for folder, prefix in [(ORIGIN, 'origin'), (VALIDATION, 'validation'), (ROOT / 'decoded', 'decoded')]:
        for path in sorted(folder.rglob('*')):
            if path.is_file():
                add(path, prefix + '/' + str(path.relative_to(folder)))
    add(ROOT / 'supplied-cg.json', 'supplied-cg.json')
    freeze = json.loads(files['origin/freeze.json'])
    cg = json.loads(files['supplied-cg.json'])
    assert sha(files['origin/source.patch']) == freeze['patch_sha256'] == cg['frozen_plan']['source_patch_sha256']
    checkout = Path(freeze['worktree'])
    for name, expected in freeze['source_files_sha256'].items():
        assert sha((checkout / name).read_bytes()) == expected
        add(checkout / name, 'sources/' + name)
        try:
            data = subprocess.check_output(['git', 'show', freeze['base_revision'] + ':' + name], cwd=checkout, stderr=subprocess.DEVNULL)
        except subprocess.CalledProcessError:
            data = b''
        files['preimages/' + name] = data
    for role in ('baseline', 'candidate'):
        assert sha(Path(cg['binary'][role]).read_bytes()) == cg['binary'][role + '_sha256']
    index = {'schema': 'vort.zstd.five-pointer-static-raw.v1',
             'files': {n: {'bytes': len(d), 'sha256': sha(d)} for n, d in sorted(files.items())},
             'scope': 'Frozen static CG and focused validation only; no timing or full gate',
             'binary_payloads_required': False, 'source_mutations': False, 'decision': 'REJECT_NO_TIMING'}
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
