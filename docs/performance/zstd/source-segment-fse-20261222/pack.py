"""Freeze the completed FSE experiment, preserving original file hashes and all clock attempts."""
import base64
import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
import zlib

from shared import BASE, sha, dependencies, restore_inputs, wanted_inputs

OUT = Path(__file__).resolve().parent
STEM = "zstd-stream-fse-"
SHAPE = STEM + "shape-20261222"
MODEL = STEM + "model-20261222"
CROSS = STEM + "cross-20261222"
CLOCK = STEM + "clock-20261222"
COMMIT = "f48ce57ea4dc59a4d22bde23fb50b1183c8e4dc8"


def compressor(raw, level):
    c = zlib.compressobj(level, zlib.DEFLATED, -15)
    return c.compress(raw) + c.flush()


def gzip_settings(data, raw, hint):
    end = 10
    assert data[:3] == b'\x1f\x8b\x08' and data[3] in (0, 8)
    if data[3] == 8:
        end = data.index(b'\0', end) + 1
    for level in dict.fromkeys([hint,3,4,6,1,9,5,2,7,8]):
        if compressor(raw, level) == data[end:-8]:
            return dict(level=level, header=data[:end].hex(), trailer=data[-8:].hex())
    raise ValueError("Unrecognized gzip encoding")


def main():
    stages = json.loads((OUT.parent / CLOCK / "completed-phases.json").read_bytes())
    for basename, field in [('summary.json','summary_sha256'),('per-row.csv','per_row_sha256')]:
        assert sha((OUT.parent / CLOCK / basename).read_bytes()) == stages[field]
    assert sha((OUT.parent / SHAPE / 'SHA256SUMS').read_bytes()) == '8622c29eabcec52d788154a287899e55e8fa3c8ad05179cff0f6ed7306b101af'
    assert sha((OUT.parent / CROSS / 'SHA256SUMS').read_bytes()) == '93875140ed65ee02c1ed5ba969b70b5b2a3f0edefc1423c0a58e306b752ced1c'
    assert sha((OUT.parent / MODEL / 'SHA256SUMS').read_bytes()) == 'cc90788fa0568548a7674f1033010e378e1cea78fb12872b61cad63337cf2801'
    tmpbase = OUT / ".work"
    tmpbase.mkdir(exist_ok=True)
    external = restore_inputs(dependencies(OUT.parent), wanted_inputs(OUT.parent/CLOCK), tmpbase/'objects')
    with tempfile.TemporaryDirectory(prefix="build-",dir=tmpbase) as temp:
        temp = Path(temp); store = temp / "store"; store.mkdir()
        objects = store / 'objects'; objects.mkdir()
        raw_dir = temp / 'raw'; raw_dir.mkdir()
        ix = dict(schema=1, source=COMMIT, phases=stages['phases'], files={}, objects={}, directories=[SHAPE, MODEL, CROSS, CLOCK])
        cache = tmpbase / 'objects'
        def body(raw, dictionary=None):
            h=sha(raw)
            if h in ix['objects']:return h
            if h in external:
                ix['objects'][h]=dict(kind='shared',path=external[h],bytes=len(raw))
            else:
                (raw_dir/h).write_bytes(raw)
                if dictionary and h!=dictionary:
                    dest=objects/(h+'.delta')
                    anchor=cache/dictionary if (cache/dictionary).is_file() else raw_dir/dictionary
                    subprocess.run(['zstd','-q','--single-thread','-15','--long=26','--patch-from='+str(anchor),str(raw_dir/h),'-o',str(dest)],check=True)
                    ix['objects'][h]=dict(kind='delta',bytes=len(raw),base=dictionary,path='objects/'+dest.name,delta_sha256=sha(dest.read_bytes()))
                else:
                    dest=objects/(h+'.bin');os.link(raw_dir/h,dest)
                    ix['objects'][h]=dict(kind='literal',bytes=len(raw),path='objects/'+dest.name)
            return h
        body((cache/BASE).read_bytes())
        anchors={'source-x86-linux-musl.test.gz':BASE,'source-aarch64-linux-musl.test.gz':None,'source-wasm32-wasi.wasm.gz':None,'zstd-safe.gz':BASE}
        for name in ix['directories']:
            folder=OUT.parent/name
            for path in sorted(folder.rglob('*')):
                if not path.is_file():continue
                assert not path.is_symlink()
                rel=path.relative_to(folder).as_posix();key=name+'/'+rel
                data=path.read_bytes();recipe=dict(sha256=sha(data),bytes=len(data))
                if name==CROSS and rel in ('source.tar.gz','tools/zig-x86_64-linux-0.16.0.tar.xz','tools/runtimes.tar.xz'):
                    recipe['form'] = 'source' if rel=='source.tar.gz' else 'optional-tool'
                elif name==SHAPE and rel=='frozen-fixtures.tar.gz':
                    raw=gzip.decompress(data);pieces=[];last=0
                    with tarfile.open(fileobj=io.BytesIO(raw)) as tar:
                        for f in tar:
                            if not f.isfile():continue
                            pos=f.offset_data; payload=raw[pos:pos+f.size];digest=body(payload, BASE if payload.startswith(b'\x7fELF') else None)
                            assert ix['objects'][digest]['kind']=='shared' or f.name=='f48-probe'
                            pieces.append([raw[last:pos].hex(),digest]);last=pos+f.size
                    recipe.update(form='shared-tar-gzip',parts=pieces,tail=raw[last:].hex(),tar_sha=sha(raw),**gzip_settings(data,raw,3))
                elif name==SHAPE and rel.startswith('retry-results/') and rel.endswith('.stderr.gz'):
                    recipe.update(form='prefix-file',path='shape/retry/'+path.name)
                elif rel.endswith('.gz') and len(data)>180_000:
                    raw=gzip.decompress(data)
                    if raw.startswith((b'\x7fELF', b'\x00asm')):
                        anchor=BASE
                        if name==CROSS and rel.startswith('binaries/'):
                            if path.name.startswith('diagnostic-'):
                                sibling=folder/'binaries'/path.name.replace('diagnostic-','source-')
                                plain=gzip.decompress(sibling.read_bytes())
                                anchor=body(plain,BASE if 'x86-' in sibling.name else None)
                            else:anchor=anchors.get(path.name)
                        if name==SHAPE and rel=='root-safe.gz':
                            anchor=body(gzip.decompress((folder/'zstd-safe.gz').read_bytes()),BASE)
                        if name==SHAPE and rel in ['public-contract-driver.gz','initial/probe.gz']:
                            anchor=body(gzip.decompress((folder/'probe.gz').read_bytes()),BASE)
                        recipe.update(form='gzip',object=body(raw,anchor),**gzip_settings(data,raw,3))
                    else:recipe.update(form='original',object=body(data))
                else:
                    recipe.update(form='original',object=body(data))
                ix['files'][key]=recipe
        (store/'index.json').write_text(json.dumps(ix,sort_keys=True,separators=(',',':'))+'\n')
        rawtar=temp/'payload.tar'
        subprocess.run(['tar','--sort=name','--mtime=@0','--owner=0','--group=0','--numeric-owner','-cf',str(rawtar),'-C',str(store),'index.json','objects'],check=True)
        target=OUT/'observations.tar.zst'
        subprocess.run(['zstd','-q','--long=26','-10','--single-thread','-f',str(rawtar),'-o',str(target)],check=True)
        target.chmod(0o644)
        (tmpbase/'index.json').write_text(json.dumps(ix,indent=1)+'\n')
        print('files',len(ix['files']),'objects',len(ix['objects']),'archive bytes',target.stat().st_size)


if __name__ == '__main__':
    main()
