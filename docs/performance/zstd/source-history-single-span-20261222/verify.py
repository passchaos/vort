"""Restore original ELF/receipt identities and recompute the PMU and matched wall-clock pilot offline."""
import argparse
import base64
import ctypes
import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile
import zipfile
import zlib

HERE=Path(__file__).resolve().parent
CLOCK='zstd-history-single-span-clock-20261222'
PMU='zstd-history-single-span-20261222'
ZIP_SHA='0626e25f45c0ffb5dc801f13b7c82a3b75743ba07e3a71835a41e3d9f63c77af'
BASE='765b4bc45f6d879372188a80a39387d952d442c8a5b868b8d79d494bc8a397f2'
CAND='6ea1dce1e7331caec86e8f719839bf9a14b307662a62ea09927f4b56097590b7'
def sha(b):return hashlib.sha256(b).hexdigest()
def read(p):return json.loads(p.read_bytes())
def rel(name):
    p=Path(name)
    if p.is_absolute() or '..' in p.parts:raise ValueError(name)
    return p
def save(dest,data,expected):
    assert sha(data)==expected,dest
    if dest.exists():
        # Some content-addressed files, including the mapped libzstd, recur
        # during fixture reconstruction. Preserve the original inode and map.
        assert sha(dest.read_bytes())==expected,dest
        return
    dest.parent.mkdir(parents=True,exist_ok=True)
    with dest.open('xb') as f:
        f.write(data)
def regzip(raw,item):
    engine,level,head,tail=item['gzip']
    if engine=='zlib':
        z=zlib.compressobj(level,zlib.DEFLATED,-15);body=z.compress(raw)+z.flush()
    else:
        assert engine=='gzip';body=subprocess.check_output(['gzip','-n','-'+str(level),'-c'],input=raw)[10:-8]
    return bytes.fromhex(head)+body+bytes.fromhex(tail)

def restore(archive,previous,work,scratch):
    with tarfile.open(archive,'r|xz') as t:
        for m in t:
            assert m.isfile()
            dest=(work/rel(m.name[len('files/'):])) if m.name.startswith('files/') else (scratch/rel(m.name))
            assert not dest.exists();dest.parent.mkdir(parents=True,exist_ok=True)
            with dest.open('xb') as out:shutil.copyfileobj(t.extractfile(m),out)
    ix=read(scratch/'index.json');assert ix['version']==1
    assert sha(previous.read_bytes())==ix['admission_sha256']
    for name,h in ix['stored'].items():assert sha((work/rel(name)).read_bytes())==h,name
    for name,r in ix['duplicates'].items():
        save(work/rel(name),(work/rel(r['of'])).read_bytes(),r['sha256'])
    clock=work/CLOCK;inputs=read(clock/'inputs.json');objects={}
    wanted={ix['anchor'],*inputs['reference']['file_sha256'].values()}
    for v in inputs['cases'].values():wanted.update(v['fixture'][k] for k in ('input_sha256','encoded_sha256'))
    for r in read(work/PMU/'plan.json')['rows'].values():wanted.update((r['wire_sha256'],r['plain_sha256']))
    found={}
    with tarfile.open(previous,'r|xz') as outer:
        for m in outer:
            if m.name=='dense/frozen.tar':
                with tarfile.open(fileobj=io.BytesIO(outer.extractfile(m).read())) as inner:
                    for f in inner:
                        if not f.isfile():continue
                        data=inner.extractfile(f).read();h=sha(data)
                        if h in wanted:objects[h]=data;found[f.name]=h
            if m.name=='dense/frozen-files.json':manifest=json.load(outer.extractfile(m))
    assert found and all(manifest[k]==v for k,v in found.items())
    anchor=scratch/'anchor';anchor.write_bytes(objects[ix['anchor']])
    for role,h in [('base',BASE),('candidate',CAND)]:
        spec=ix['deltas'][role];delta=scratch/'deltas'/(role+'.delta')
        assert spec['to']==h and sha(delta.read_bytes())==spec['payload_sha256'] and sha(anchor.read_bytes())==spec['from']
        raw=subprocess.check_output(['zstd','-q','-d','--long=26','--patch-from='+str(anchor),'-c',str(delta)])
        save(clock/'frozen/bin'/role,raw,h);objects[h]=raw;anchor.write_bytes(raw)
    for name,r in ix['omitted'].items():
        dest=work/rel(name);h=r['sha256']
        if dest.name in ('single-span.patch','candidate-f48.patch'):save(dest,gzip.decompress((HERE/(dest.name+'.gz')).read_bytes()),h)
        elif h in objects:save(dest,objects[h],h)
    return ix,objects

def load_library(path):
    lib=ctypes.CDLL(str(path));lib.ZSTD_versionString.restype=ctypes.c_char_p;assert lib.ZSTD_versionString()==b'1.6.0'
    lib.ZSTD_compressBound.argtypes=[ctypes.c_size_t];lib.ZSTD_compressBound.restype=ctypes.c_size_t
    lib.ZSTD_compress.argtypes=[ctypes.c_void_p,ctypes.c_size_t,ctypes.c_char_p,ctypes.c_size_t,ctypes.c_int];lib.ZSTD_compress.restype=ctypes.c_size_t
    lib.ZSTD_decompress.argtypes=[ctypes.c_void_p,ctypes.c_size_t,ctypes.c_char_p,ctypes.c_size_t];lib.ZSTD_decompress.restype=ctypes.c_size_t
    def encode(plain,level):
        buf=ctypes.create_string_buffer(lib.ZSTD_compressBound(len(plain)));n=lib.ZSTD_compress(buf,len(buf),plain,len(plain),level)
        assert n<=len(buf);return buf.raw[:n]
    def decode(wire,plain):
        buf=ctypes.create_string_buffer(len(plain));assert lib.ZSTD_decompress(buf,len(buf),wire,len(wire))==len(plain) and buf.raw==plain
    return encode,decode

def fixtures(work,ix,objects,source):
    c=work/CLOCK;p=work/PMU;recipes=read(p/'plan.json')['rows']
    inputs=read(c/'inputs.json');enc,dec=load_library(c/'frozen/lib/libzstd.so.1.6.0')
    if source:
        if source.is_file():assert sha(source.read_bytes())==ZIP_SHA
        for name in ('dickens','reymont'):
            if source.is_dir():
                file=next((v for v in (source/name,source/(name+'.full.plain')) if v.exists()),None)
                assert file, (source,name)
                b=file.read_bytes()
            else:
                with zipfile.ZipFile(source) as z:
                    member=next(m for m in z.namelist() if Path(m).name==name);b=z.read(member)
            fixture=next(v['fixture'] for v in inputs['cases'].values() if v['fixture']['name']==name and v['fixture']['size']=='full')
            assert sha(b)==fixture['input_sha256'] and len(b)==fixture['input_bytes'];objects[sha(b)]=b
    available=0
    for k,v in inputs['cases'].items():
        f=v['fixture'];h=f['input_sha256'];wh=f['encoded_sha256']
        if h not in objects:
            assert not source and f['size']=='full';continue
        plain=objects[h]
        if 'independent' in k:
            members=recipes[f"dickens.{f['size']}.single-block-members"]['no_hit_single_block_members']
            blocks=[];pos=0
            for m in members:
                piece=plain[pos:pos+m['plain']];block=enc(piece,3);assert (len(block),sha(block))==(m['wire'],m['sha256'])
                desc=block[4];single=bool(desc&32);a=5+(not single)+(0,1,2,4)[desc&3]+(int(single),2,4,8)[desc>>6]
                assert int.from_bytes(block[a:a+3],'little')&1;dec(block,piece);blocks.append(block);pos+=len(piece)
            assert pos==len(plain) and len(members) in (16,156);wire=b''.join(blocks)
        else:
            wire=enc(plain,f['level'])
        assert len(wire)==f['encoded_bytes'] and sha(wire)==wh
        if wh in objects:assert objects[wh]==wire
        dec(wire,plain);objects[wh]=wire;available+=1
    for name,r in ix['omitted'].items():
        if r['sha256'] in objects:save(work/rel(name),objects[r['sha256']],r['sha256'])
    for name,r in ix['gzip'].items():
        if 'pieces' in r:
            if any(h not in objects for _,_,h in r['pieces']):continue
            raw=b''.join(base64.b64decode(head)+objects[h] for _,head,h in r['pieces'])+base64.b64decode(r['tail'])
        else:raw=objects[r['raw_sha256']]
        assert sha(raw)==r['raw_sha256'];save(work/rel(name),regzip(raw,r),r['sha256'])
    for folder in (c,p):
        for l in (folder/'SHA256SUMS').read_text().splitlines():
            key,name=l.split('  ',1);dest=folder/rel(name)
            if dest.exists():assert sha(dest.read_bytes())==key,dest
            else:
                item=ix['omitted'].get(folder.name+'/'+name) or ix['gzip'].get(folder.name+'/'+name)
                assert not source and item and item['sha256']==key and ('full' in name or name=='no-hit-controls.tar.gz'),dest
    assert available==(10 if source else 7),available
    return available

def audit(work,n):
    clock=work/CLOCK;pmu=work/PMU;env={**os.environ,'PYTHONDONTWRITEBYTECODE':'1'}
    for name in ('summary.json','per-row.csv'):
        before=sha((pmu/name).read_bytes())
        if name=='summary.json':
            rows_before=sha((pmu/'per-row.csv').read_bytes());subprocess.run([sys.executable,'-B','analyze.py'],cwd=pmu,env=env,check=True,stdout=subprocess.PIPE)
            assert rows_before==sha((pmu/'per-row.csv').read_bytes())
        assert before==sha((pmu/name).read_bytes())
    subprocess.run([sys.executable,'-B','analyze.py'],cwd=clock,env=env,check=True)
    exposure=read(clock/'exposure/summary.json')
    for row,data in exposure.items():
        for role in ('base','candidate'):
            observed=data[role];log=gzip.decompress((clock/'exposure'/(row.removesuffix('-staging')+'-'+role+'.log.gz')).read_bytes()).splitlines()
            groups=json.loads(next(l[15:] for l in log if l.startswith(b'COPYBACK_SITES=')))
            j=json.loads(next(l for l in log if l.startswith(b'{"schema"')))
            assert j['provenance']['executable_sha256']==observed['binary'] and all(j['validation'].values()) and groups==observed['raw_counters']
            assert groups and all(en==ru>0 for _,en,ru in groups)
    assert (clock/'per-row.csv').read_bytes().replace(b'\r\n',b'\n')==(HERE/'rows.csv').read_bytes()
    assert (pmu/'per-row.csv').read_bytes().replace(b'\r\n',b'\n')==(HERE/'instructions.csv').read_bytes()
    s=read(clock/'summary.json');g=read(clock/'prerequisite/ready.json')
    assert g['observed_ns']>=g['source_mtime_ns'] and g['clock_elf']==BASE and g['previous_passed']
    lock_inodes=set()
    for phase in read(clock/'completed-phases.json')['phases']:
        for l in (clock/phase/'lock.jsonl').read_text().splitlines():
            v=json.loads(l);assert v['acquired_ns']>=v['requested_ns']>=g['observed_ns'];lock_inodes.add(v['inode'])
    assert len(lock_inodes)==1 and s['sampled']==s['planned']==80 and s['total_children']==944 and not s['passed'] and not s['below_control_floor']
    assert s['disqualifying_child_observations']['idle_preflight_misses']==1721
    if n==10:subprocess.run([sys.executable,'-B','verify.py'],cwd=clock,env=env,check=True)
    print(f'Reproduced 3 phases, all 472 attempted pairs and 944 children; 80 qualified, 392 unqualified, 1,721 idle preflight misses; PMU attribution and {n}/10 exact wire reproductions verified.')

if __name__=='__main__':
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--admission',type=Path,default=HERE.parent/'source-segment-admission-20261222')
    ap.add_argument('--silesia',type=Path,help='Pinned silesia.zip or a directory containing original dickens/reymont (or *.full.plain).')
    ap.add_argument('--extract-to',type=Path,help='Keep restored records inside a new directory.')
    args=ap.parse_args()
    with tempfile.TemporaryDirectory(prefix='vort-single-span-audit-') as td:
        scratch=Path(td);work=args.extract_to or scratch/'evidence';work.mkdir(parents=True,exist_ok=False)
        ix,objs=restore(HERE/'observations.tar.xz',args.admission/'observations.tar.xz',work,scratch)
        count=fixtures(work,ix,objs,args.silesia);audit(work,count)
