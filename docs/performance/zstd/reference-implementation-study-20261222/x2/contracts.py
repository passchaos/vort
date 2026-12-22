"""Pack or recreate every byte of the sealed resident-X2 public contract producer."""
import argparse
import hashlib
import io
import json
import lzma
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile


HERE = Path(__file__).resolve().parent
ANCHORS = {
    'clock-base': None, 'clock-candidate': None,
    'api-base': 'clock-base', 'api-candidate': 'api-base', 'api-counts': 'api-candidate',
    'strict-first': 'api-base', 'strict-expanded': 'strict-first',
    'resource-probe': None, 'allocation-probe': None,
}
CLOCK = {'clock-base': 'contract_base.elf', 'clock-candidate': 'candidate.elf'}
TEST_ARCHIVE = 'tested-images.tar.xz'

def sha(b):
    return hashlib.sha256(b).hexdigest()

def put(tar, name, content):
    f=tarfile.TarInfo(name)
    f.size=len(content)
    tar.addfile(f,io.BytesIO(content))

def difference(base, data, decode=False):
    with tempfile.NamedTemporaryFile() as f:
        f.write(base)
        f.flush()
        cmd=['zstd','-q','--single-thread','--long=26','--patch-from='+f.name]
        cmd += ['-d'] if decode else ['-10','--stream-size='+str(len(data))]
        return subprocess.check_output(cmd+['-c'],input=data)

def pack(source):
    manifest=(source/'SHA256SUMS').read_bytes()
    expected={n:h for h,n in [line.split(maxsplit=1) for line in manifest.decode().splitlines()]}
    for n,h in expected.items():
        assert sha((source/n).read_bytes())==h,n
    orig=(source/TEST_ARCHIVE).read_bytes()
    raw=lzma.decompress(orig)
    assert sha(lzma.compress(raw,preset=1))==sha(orig)
    items={}
    parts=[]
    stop=0
    with tarfile.open(fileobj=io.BytesIO(raw)) as tar:
        for f in tar:
            assert f.isfile() and f.name in ANCHORS and f.name not in items
            start=f.offset_data
            items[f.name]=raw[start:start+f.size]
            parts.append([raw[stop:start].hex(),f.name])
            stop=start+f.size
    assert set(items)==set(ANCHORS)
    output=io.BytesIO()
    with tarfile.open(fileobj=output,mode='w') as tar:
        put(tar,'producer/SHA256SUMS',manifest)
        for name in expected:
            if name!=TEST_ARCHIVE:
                put(tar,'producer/'+name,(source/name).read_bytes())
        for key,base in ANCHORS.items():
            if key not in CLOCK:
                put(tar,'binaries/'+key,difference(items[base],items[key]) if base else items[key])
        put(tar,'archive.json',json.dumps(dict(parts=parts,tail=raw[stop:].hex(),original_sha256=sha(orig),
            tar_sha256=sha(raw),files={name:sha(content) for name,content in items.items()}),sort_keys=True).encode())
    path=HERE/'contracts.tar.zst'
    path.write_bytes(subprocess.check_output(['zstd','--single-thread','-q','-10','-c'],input=output.getvalue()))
    print('Packed',len(expected),'original contract objects, bytes',path.stat().st_size)

def restore(images, dest):
    dest.mkdir()
    raw=subprocess.check_output(['zstd','-q','-dc',HERE/'contracts.tar.zst'])
    with tarfile.open(fileobj=io.BytesIO(raw)) as tar:
        seen=set()
        for f in tar:
            assert f.isfile() and f.name not in seen and '..' not in Path(f.name).parts and not Path(f.name).is_absolute()
            seen.add(f.name)
            if f.name.startswith('producer/'):
                out=dest/f.name[len('producer/'):]
                out.parent.mkdir(parents=True,exist_ok=True)
                out.write_bytes(tar.extractfile(f).read())
        spec=json.load(tar.extractfile('archive.json'))
        binaries={}
        for key,anchor in ANCHORS.items():
            if key in CLOCK:content=(images/CLOCK[key]).read_bytes()
            else:
                body=tar.extractfile('binaries/'+key).read()
                content=difference(binaries[anchor],body,decode=True) if anchor else body
            assert sha(content)==spec['files'][key],key
            binaries[key]=content
    data=b''.join(bytes.fromhex(header)+binaries[name] for header,name in spec['parts'])+bytes.fromhex(spec['tail'])
    assert sha(data)==spec['tar_sha256']
    compressed=lzma.compress(data,preset=1)
    assert sha(compressed)==spec['original_sha256']
    (dest/TEST_ARCHIVE).write_bytes(compressed)
    for line in (dest/'SHA256SUMS').read_text().splitlines():
        digest,name=line.split(maxsplit=1)
        assert sha((dest/name).read_bytes())==digest,name
    subprocess.run([sys.executable,'-B',dest/'verify.py'],cwd=dest,check=True)

if __name__=='__main__':
    if not __debug__:raise SystemExit('Run without -O')
    cli=argparse.ArgumentParser(description=__doc__)
    args=cli.add_mutually_exclusive_group(required=True)
    args.add_argument('--pack',type=Path,metavar='ORIGINAL_CONTRACT_DIR')
    args.add_argument('--images',type=Path,metavar='RESTORED_PILOT_IMAGES')
    cli.add_argument('--output',type=Path)
    options=cli.parse_args()
    if options.pack:pack(options.pack.resolve())
    elif options.output:restore(options.images.resolve(),options.output.resolve())
    else:
        with tempfile.TemporaryDirectory() as tmp:restore(options.images.resolve(),Path(tmp)/'producer')
