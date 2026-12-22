"""Compact the two closed acquisitions. All timing and diagnostic observations are retained."""
import base64,gzip,hashlib,io,json,lzma,shutil,subprocess,tarfile,tempfile,zlib
from pathlib import Path

ROOT=Path(__file__).resolve().parent
DATA=ROOT.parent
CLOCK='zstd-history-single-span-clock-20261222'
PMU='zstd-history-single-span-20261222'
CONT='zstd-stream-continuation-cost-20261222'
ADMISSION=DATA/'zstd-stream-admission-handoff-20261222/observations.tar.xz'
ANCHOR='8a94cc7e2c75eec9db0867d0d90d10f4d08a495564f0e3098fe8d6bd15556934'
def sha(b):return hashlib.sha256(b).hexdigest()
def get(p):return json.loads(p.read_bytes())
def blob(b):return base64.b64encode(b).decode()
def level(b,raw):
    assert b[:4]==bytes.fromhex('1f8b0800')
    for n in (6,5,4,3,9,1,2,7,8):
        o=zlib.compressobj(n,zlib.DEFLATED,-15)
        if o.compress(raw)+o.flush()==b[10:-8]:
            return ['zlib',n,b[:10].hex(),b[-8:].hex()]
    for n in (6,5,4,3,9,1,2,7,8):
        packed=subprocess.check_output(['gzip','-n','-'+str(n),'-c'],input=raw)
        if packed[10:-8]==b[10:-8]:
            return ['gzip',n,b[:10].hex(),b[-8:].hex()]
    raise ValueError('different gzip encoding')
pilot=DATA/CLOCK;pmu=DATA/PMU
assert get(pilot/'finish-receipt.json')['verified_offline']
idx=dict(version=1,admission_sha256=sha(ADMISSION.read_bytes()),anchor=ANCHOR,stored={},omitted={},deltas={},gzip={},duplicates={})
paths=sorted(p for p in pilot.rglob('*') if p.is_file() and p.relative_to(pilot).parts[0] not in ('observations.tar.xz',))
sources=[(CLOCK+'/'+p.relative_to(pilot).as_posix(),p) for p in paths]
sources.extend((PMU+'/'+p.relative_to(pmu).as_posix(),p) for p in sorted(pmu.rglob('*')) if p.is_file() and '__pycache__' not in p.parts)
for name in ['counts-1048576.json','counts-full.json']:
    sources.append((CONT+'/'+name,DATA/CONT/name))
shape=get(pilot/'identity.json');inputs=get(pilot/'inputs.json');ld=inputs['reference']['file_sha256']
for name in ('single-span.patch','candidate-f48.patch'):
    b=(pmu/name).read_bytes()
    (ROOT/(name+'.gz')).write_bytes(gzip.compress(b,compresslevel=9,mtime=0))
(ROOT/'rows.csv').write_bytes((pilot/'per-row.csv').read_bytes().replace(b'\r\n',b'\n'))
(ROOT/'instructions.csv').write_bytes((pmu/'per-row.csv').read_bytes().replace(b'\r\n',b'\n'))
with tempfile.TemporaryDirectory(dir=ROOT) as dirname:
    tmp=Path(dirname);candidate=pilot/'frozen/bin/candidate';base=pilot/'frozen/bin/base';anchor=tmp/'anchor'
    with tarfile.open(ADMISSION,'r|xz') as outer:
        for m in outer:
            if m.name=='dense/frozen.tar':
                with tarfile.open(fileobj=io.BytesIO(outer.extractfile(m).read())) as inner:
                    anchor.write_bytes(inner.extractfile('bin/base').read());break
    assert sha(anchor.read_bytes())==ANCHOR
    for name,original,target in [('base',anchor,base),('candidate',base,candidate)]:
        delta=tmp/(name+'.delta')
        subprocess.run(['zstd','-q','-f','--single-thread','--long=26','-15','--patch-from='+str(original),str(target),'-o',str(delta)],check=True)
        assert sha(subprocess.check_output(['zstd','-q','-d','--long=26','--patch-from='+str(original),str(delta),'-c']))==shape['sha256'][name]
        idx['deltas'][name]={'from':sha(original.read_bytes()),'to':sha(target.read_bytes()),'payload_sha256':sha(delta.read_bytes())}
    seen={}
    def add(tar,name,b):
        m=tarfile.TarInfo(name);m.size=len(b);m.mode=0o644;tar.addfile(m,io.BytesIO(b))
    with tarfile.open(ROOT/'observations.tar.xz','w:xz',preset=6) as out:
        for tag in ('base','candidate'):add(out,'deltas/'+tag+'.delta',(tmp/(tag+'.delta')).read_bytes())
        for name,p in sources:
            b=p.read_bytes();h=sha(b)
            if name.startswith(CLOCK+'/frozen/'):
                idx['omitted'][name]=dict(sha256=h,bytes=len(b),recipe='hash-bound binary, pinned reference or fixed Silesia recipe')
            elif p.name in ('single-span.patch','candidate-f48.patch'):
                idx['omitted'][name]=dict(sha256=h,bytes=len(b),recipe='top-level annotated gzip patch')
            elif name in [PMU+'/probe.gz',PMU+'/baseline-probe.gz',PMU+'/no-hit-controls.tar.gz']:
                raw=gzip.decompress(b);gzspec=level(b,raw)
                item=dict(sha256=h,bytes=len(b),raw_sha256=sha(raw),gzip=gzspec)
                if p.name=='no-hit-controls.tar.gz':
                    pieces=[];last=0
                    with tarfile.open(fileobj=io.BytesIO(raw)) as ar:
                        for f in ar:
                            assert f.isfile();i=f.offset_data
                            pieces.append([f.name,blob(raw[last:i]),sha(raw[i:i+f.size])]);last=i+f.size
                    item.update(pieces=pieces,tail=blob(raw[last:]))
                idx['gzip'][name]=item
            elif h in seen:
                idx['duplicates'][name]=dict(of=seen[h],sha256=h)
            else:
                add(out,'files/'+name,b);seen[h]=name;idx['stored'][name]=h
        add(out,'index.json',json.dumps(idx,separators=(',',':'),sort_keys=True).encode()+b'\n')
    print('archive_bytes', (ROOT/'observations.tar.xz').stat().st_size, 'stored',len(idx['stored']),'duplicate',len(idx['duplicates']),'omitted',len(idx['omitted']))
