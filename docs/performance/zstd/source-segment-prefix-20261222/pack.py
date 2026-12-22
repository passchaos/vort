"""Losslessly compact the two acquisitions, sharing known bytes by SHA-256."""
import base64
import gzip
import hashlib
import io
import json
import lzma
from pathlib import Path
import shutil
import struct
import subprocess
import tarfile
import tempfile
import zlib

out = Path(__file__).resolve().parent
data = out.parent
shape = data / 'zstd-stream-prefix-shape-20261222'
clock = data / 'zstd-stream-prefix-clock-20261222'
parent = data / 'zstd-stream-segment-execution-20261222'
admission = data / 'zstd-stream-admission-handoff-20261222' / 'observations.tar.xz'
base_sha = '8a94cc7e2c75eec9db0867d0d90d10f4d08a495564f0e3098fe8d6bd15556934'
archive_sha = 'e89de01679bd1fb05082bfa199333977f5ecdf6986e2ec3d6600eb1ec58a34e5'
def sha(b): return hashlib.sha256(b).hexdigest()
def load(p): return json.loads(p.read_bytes())
def b64(b): return base64.b64encode(b).decode()
def deflate(body, level):
    c = zlib.compressobj(level, zlib.DEFLATED, -15)
    return c.compress(body) + c.flush()
assert sha(admission.read_bytes()) == archive_sha
assert load(clock/'summary.json')['sampled'] == load(clock/'summary.json')['planned'] == 320
assert load(clock/'makeup/terminal.json')['missing'] == []
with tempfile.TemporaryDirectory(prefix='.pack-', dir=out) as tmp:
    t=Path(tmp); objects=t/'objects'; objects.mkdir()
    known={}; external={}
    with tarfile.open(admission, 'r|xz') as outer:
        for m in outer:
            if m.name not in ('dense/frozen.tar','reservoir/frozen.tar'): continue
            with tarfile.open(fileobj=io.BytesIO(outer.extractfile(m).read())) as inner:
                for f in inner:
                    if not f.isfile(): continue
                    b=inner.extractfile(f).read(); key=sha(b)
                    if key not in known:
                        known[key]=dict(kind='admission',container=m.name,member=f.name,bytes=len(b))
                    if key==base_sha:(t/'dictionary').write_bytes(b)
    assert sha((t/'dictionary').read_bytes())==base_sha
    index=dict(schema=1,admission_sha256=archive_sha,objects={},files={})
    by_deflate={}
    def blob(b, label):
        h=sha(b)
        if h in index['objects']: return h
        if h in known:
            item=known[h]
        elif b.startswith(b'\x7fELF') and len(b)>2**20:
            source=t/'elf';source.write_bytes(b)
            dest=objects/(h+'.delta')
            subprocess.run(['zstd','-q','-17','--single-thread','--long=26','--patch-from='+str(t/'dictionary'),
                            str(source),'-o',str(dest)],check=True)
            item=dict(kind='delta',base=base_sha,payload='objects/'+dest.name,payload_sha=sha(dest.read_bytes()),bytes=len(b))
            index['objects'][base_sha]=known[base_sha]
        else:
            dest=objects/(h+'.bin');dest.write_bytes(b)
            item=dict(kind='literal',payload='objects/'+dest.name,bytes=len(b))
        index['objects'][h]=item
        return h
    def nested(blob_xz):
        raw=lzma.decompress(blob_xz); pieces=[];last=0
        with tarfile.open(fileobj=io.BytesIO(raw),mode='r:') as tar:
            for entry in tar:
                if entry.isfile():
                    i=entry.offset_data
                    body=raw[i:i+entry.size]
                    pieces.append(dict(header=b64(raw[last:i]),member=entry.name,body=blob(body,entry.name)))
                    last=i+entry.size
        assert lzma.compress(raw,preset=1)==blob_xz or subprocess.check_output(['xz','-1','-T1','-c'],input=raw)==blob_xz
        return dict(form='tar-xz-1',prefix_and_body=pieces,tail=b64(raw[last:]),tar_sha=sha(raw))
    def recipe(logical, raw):
        if logical.endswith('.gz'):
            plain=gzip.decompress(raw)
            flags=raw[3];i=10
            assert not flags&~8, (logical,flags)
            if flags&8:i=raw.index(0,i)+1
            key=sha(plain);compress_key=(key,sha(raw[i:-8]))
            guess=(4 if '/retry/' in logical else 3 if '/diagnostics/' in logical else
                   2 if logical.endswith('baseline.txt.gz') else 9)
            for level in dict.fromkeys([by_deflate.get(compress_key,guess),5,9,3,2,4,6,1,7,8,0]):
                if deflate(plain,level)==raw[i:-8]:break
            else:
                return dict(form='original',body=blob(raw,logical))
            by_deflate[compress_key]=level
            return dict(form='gzip',header=raw[:i].hex(),level=level,body=blob(plain,logical))
        if logical in ['shape/binaries.tar.xz','parent/frozen-wires-reference.tar.xz']:
            return nested(raw)
        return dict(form='original',body=blob(raw,logical))
    def add(logical,raw):
        r=recipe(logical,raw);index['files'][logical]=dict(sha256=sha(raw),bytes=len(raw),**r)
    # Freeze both complete acquisition directories, including failed-attempt and interruption logs.
    for label,root in [('shape',shape),('clock',clock)]:
        for f in sorted(root.rglob('*')):
            if f.is_file():
                add(label+'/'+f.relative_to(root).as_posix(),f.read_bytes())
    add('parent/frozen-wires-reference.tar.xz',(parent/'frozen-wires-reference.tar.xz').read_bytes())
    # Bind all measurement input and library bytes. Only the offset fixtures are in the clock's fixtures directory.
    reg=load(clock/'registration.json'); inputs=load(clock/'inputs.json'); plan=load(clock/'clock/plan.json')
    reused={}
    for row in reg['baseline_rows']+reg['disjoint_rows']:
        fx=inputs['cases'][row.rsplit('-',1)[0]]['fixture']
        for field in ('input','encoded'):
            h=fx[field+'_sha256']; size=fx['input_bytes' if field=='input' else 'encoded_bytes']
            if row in reg['baseline_rows']:
                assert h in known,(row,h);index['objects'][h]=known[h]
            else:assert index['objects'][h]['kind']=='literal' and fx['offset_in_source']==2*1024*1024
            assert index['objects'][h]['bytes']==size
    reference=list(inputs['reference']['file_sha256'].values())
    assert len(set(reference))==1
    index['objects'][reference[0]]=known[reference[0]]
    assert plan['sha256']['base']==base_sha and plan['sha256']['candidate']==load(shape/'freeze.json')['plain_sha256']
    assert plan['sha256']['candidate'] in index['objects']
    (t/'index.json').write_text(json.dumps(index,sort_keys=True,separators=(',',':'))+'\n')
    # Group similar byte content (including sequence and callback logs) under one dictionary.
    priority={}
    for path,item in index['files'].items():
        if 'body' in item:priority.setdefault(item['body'],path)
    def order(p):
        h=p.name.split('.')[0];bucket=priority.get(h,'ELF')
        return (bucket.split('/')[0],bucket.split('/')[1] if '/' in bucket else '',bucket)
    members=['index.json']+['objects/'+p.name for p in sorted(objects.iterdir(),key=order)]
    with (out/'observations.tar.xz').open('wb') as final:
        proc=subprocess.Popen(['xz','-6','-T1','--lzma2=dict=32MiB','-c'],stdin=subprocess.PIPE,stdout=final)
        try:
            with tarfile.open(fileobj=proc.stdin,mode='w|') as tar:
                for name in members:
                    p=t/name;info=tarfile.TarInfo(name);info.size=p.stat().st_size;info.mode=0o644
                    with p.open('rb') as src:tar.addfile(info,src)
        finally:proc.stdin.close()
        assert proc.wait()==0
    kinds={}
    for x in index['objects'].values():kinds[x['kind']]=kinds.get(x['kind'],0)+1
    print('source files',len(index['files']),'unique bytes objects',kinds,'xz bytes',(out/'observations.tar.xz').stat().st_size,flush=True)
