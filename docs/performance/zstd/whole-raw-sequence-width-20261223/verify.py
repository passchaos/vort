"""Restore the trial and recompute actual field widths, instructions and public contracts."""
import argparse
import hashlib
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile

here = Path(__file__).resolve().parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--restore', type=Path, help='keep the reconstructed original files in an empty directory')
opt = parser.parse_args()

def digest(data):
    return hashlib.sha256(data).hexdigest()

def run(folder):
    if any(folder.iterdir()):
        raise ValueError('use an empty restoration directory')
    with tarfile.open(here / 'originals.tar.xz') as archive:
        manifest = archive.extractfile('SHA256SUMS').read()
        assert digest(manifest) == (here / 'original-manifest.sha256').read_text().strip()
        expected = {line.split('  ', 1)[1]: line.split('  ', 1)[0] for line in manifest.decode().splitlines()}
        assert len(expected) == 91
        expected['SHA256SUMS'] = digest(manifest)
        assert len(archive.getnames()) == len(expected) and set(archive.getnames()) == set(expected)
        for entry in archive:
            name = Path(entry.name)
            assert entry.isfile() and not name.is_absolute() and '..' not in name.parts
            data = archive.extractfile(entry).read()
            assert digest(data) == expected[entry.name], entry.name
            destination = folder / name
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(data)
    for table in here.glob('*.csv'):
        assert table.read_bytes() == (folder / table.name).read_bytes()
    import gzip
    assert gzip.decompress((here / 'candidate.patch.gz').read_bytes()) == (folder / 'candidate.patch').read_bytes()
    subprocess.run([sys.executable, '-B', str(folder / 'verify.py')], cwd=folder, check=True)

if opt.restore:
    opt.restore.mkdir(parents=True, exist_ok=True)
    run(opt.restore.resolve())
else:
    with tempfile.TemporaryDirectory() as work:
        run(Path(work))
