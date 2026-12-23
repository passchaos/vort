"""Reconstruct the complete original TAIL-SHA256SUMS closure in an empty directory."""
import argparse
import contextlib
import hashlib
import json
import lzma
from pathlib import Path
import tempfile
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import records

HERE = Path(__file__).resolve().parent

def json_file(path):
    return json.loads(path.read_bytes())

def package_hashes():
    files=records.manifest((HERE/'SHA256SUMS').read_bytes())
    for n,h in files.items():
        records.require(records.digest((HERE/n).read_bytes())==h, 'package checksum: '+n)
    return files

@contextlib.contextmanager
def sibling_view(explicit=None,scratch=None):
    if explicit is not None:
        root=explicit.resolve()
        records.require((root/records.PLACEMENT/'SHA256SUMS').is_file(),'missing published placement study')
        yield root
        return
    published=HERE.parent
    if (published/records.PLACEMENT/'SHA256SUMS').is_file():
        yield published
        return
    # A pre-publication checkout can put the two handoffs under data/ concurrently.
    # Build the publication layout without writing to the Git checkout.
    old=HERE.parent.parent/'zstd'
    staged=HERE.parent/'zstd-window-literal-placement-handoff-20261223'
    if HERE.parent.name=='data' and old.is_dir():
        if (old/records.PLACEMENT/'SHA256SUMS').is_file():
            yield old
            return
        if (staged/'SHA256SUMS').is_file():
            with tempfile.TemporaryDirectory(prefix='vort-literal-siblings-',dir=scratch) as td:
                root=Path(td)
                for child in old.iterdir():
                    if child.is_dir() and child.name!=records.PLACEMENT:
                        (root/child.name).symlink_to(child.resolve(),target_is_directory=True)
                (root/records.PLACEMENT).symlink_to(staged.resolve(),target_is_directory=True)
                yield root
                return
    raise FileNotFoundError('Use --siblings to select the published docs/performance/zstd directory.')

def reconstruct(out,siblings):
    import cross_images
    import native_images
    import public_files
    out.mkdir(exist_ok=True,parents=True)
    records.require(not any(out.iterdir()),'the restore destination must be empty')
    public_files.restore(out/'tail-public',siblings)
    records.restore(out,siblings)
    native_images.restore(out,siblings)
    cross_images.restore(out,siblings)
    original=records.original(out)
    inv=json.loads(lzma.decompress((HERE/'objects/inventory.json.xz').read_bytes()))
    found={p.relative_to(out).as_posix() for p in out.rglob('*') if p.is_file()}
    records.require(set(inv)==set(original)==found,'unexpected or missing original files')
    total=0
    for n,meta in inv.items():
        count=(out/n).stat().st_size
        records.require(meta['bytes']==count and meta['sha256']==original[n],n)
        total+=count
    records.require(total==17494261 and len(original)==629,'original closure size')
    return len(original),total

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--output',required=True,type=Path)
    p.add_argument('--siblings',type=Path)
    p.add_argument('--scratch',type=Path)
    opt=p.parse_args()
    package_hashes()
    with sibling_view(opt.siblings,opt.scratch) as siblings:
        n,b=reconstruct(opt.output.resolve(),siblings)
    print(f'Restored {n} original files ({b} bytes), TAIL-SHA256SUMS {records.ROOT_SUM}')
if __name__=='__main__':
    main()
