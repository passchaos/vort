"""Restore exact evidence and recompute outcomes without running a timing campaign."""
import argparse
import base64
import ctypes
import csv
import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tarfile
import tempfile
import zlib

HERE = Path(__file__).resolve().parent
ADMISSION_SHA = 'e89de01679bd1fb05082bfa199333977f5ecdf6986e2ec3d6600eb1ec58a34e5'
SHAPE = 'zstd-stream-prefix-shape-20261222'
CLOCK = 'zstd-stream-prefix-clock-20261222'
PARENT = 'zstd-stream-segment-execution-20261222'

def sha(data): return hashlib.sha256(data).hexdigest()
def load(path): return json.loads(path.read_bytes())
def rel(name):
    p=Path(name)
    if p.is_absolute() or '..' in p.parts:raise ValueError(name)
    return p

def archive_objects(package, work):
    with tarfile.open(package,'r|xz') as tar:
        for member in tar:
            assert member.isfile()
            target=work/rel(member.name)
            assert not target.exists()
            target.parent.mkdir(parents=True,exist_ok=True)
            with target.open('xb') as w:shutil.copyfileobj(tar.extractfile(member),w)

def shared_objects(package, objects, paths):
    assert sha(package.read_bytes())==ADMISSION_SHA
    wanted={k:v for k,v in objects.items() if v['kind']=='admission'}
    shards={v['container'] for v in wanted.values()}
    member_table={}
    with tarfile.open(package,'r|xz') as outer:
        for m in outer:
            if m.name in ('dense/frozen-files.json','reservoir/frozen-hashes.json'):
                member_table[m.name.split('/')[0]]=json.load(outer.extractfile(m))
            elif m.name in shards:
                with tarfile.open(fileobj=io.BytesIO(outer.extractfile(m).read())) as inner:
                    for key,item in wanted.items():
                        if item['container']!=m.name:continue
                        data=inner.extractfile(item['member']).read()
                        assert sha(data)==key and len(data)==item['bytes']
                        (paths/key).write_bytes(data)
    for key,item in wanted.items():
        assert member_table[item['container'].split('/')[0]][item['member']]==key

def restore(package, admission, tree, scratch):
    store=scratch/'store';store.mkdir();cache=scratch/'cache';cache.mkdir()
    archive_objects(package,store)
    ix=load(store/'index.json')
    assert ix['schema']==1 and ix['admission_sha256']==ADMISSION_SHA
    specs=ix['objects']
    shared_objects(admission,specs,cache)
    for key,item in specs.items():
        dest=cache/key;kind=item['kind']
        if kind=='literal':
            os.link(store/rel(item['payload']),dest)
        elif kind=='delta':
            delta=store/rel(item['payload'])
            assert specs[item['base']]['kind']=='admission' and sha(delta.read_bytes())==item['payload_sha']
            subprocess.run(['zstd','-dq','--long=26','--patch-from='+str(cache/item['base']),
                            str(delta),'-o',str(dest)],check=True)
        else:assert kind=='admission'
        assert dest.stat().st_size==item['bytes'] and sha(dest.read_bytes())==key
    for name,r in ix['files'].items():
        group,relative=name.split('/',1)
        folder={'shape':SHAPE,'clock':CLOCK,'parent':PARENT}[group]
        dest=tree/folder/rel(relative);dest.parent.mkdir(parents=True,exist_ok=True)
        assert not dest.exists()
        if r['form']=='original':
            shutil.copyfile(cache/r['body'],dest)
        elif r['form']=='gzip':
            data=(cache/r['body']).read_bytes()
            compressor=zlib.compressobj(r['level'],zlib.DEFLATED,-15)
            with dest.open('xb') as w:
                w.write(bytes.fromhex(r['header']));w.write(compressor.compress(data));w.write(compressor.flush())
                w.write(struct.pack('<II',zlib.crc32(data),len(data)%2**32))
        else:
            assert r['form']=='tar-xz-1'
            tar=scratch/'temporary.tar'
            with tar.open('wb') as w:
                for part in r['prefix_and_body']:
                    w.write(base64.b64decode(part['header'],validate=True))
                    with (cache/part['body']).open('rb') as f:shutil.copyfileobj(f,w)
                w.write(base64.b64decode(r['tail'],validate=True))
            assert sha(tar.read_bytes())==r['tar_sha']
            with dest.open('xb') as w:subprocess.run(['xz','-1','-T1','-c',str(tar)],stdout=w,check=True)
            tar.unlink()
        assert dest.stat().st_size==r['bytes'] and sha(dest.read_bytes())==r['sha256'],name
    return cache,specs

def check_wires(clock,cache,specs,origins,source_root):
    reg=load(clock/'registration.json'); inputs=load(clock/'inputs.json')
    sites=reg['baseline_rows']+reg['disjoint_rows']
    assert len(set(sites))==80 and len(reg['disjoint_rows'])==48 and len(reg['baseline_rows'])==32
    identities=load(clock/'clock/plan.json')['sha256']
    assert load(clock/'makeup/plan.json')['sha256']==identities
    assert specs[identities['base']]['kind']=='admission'
    assert identities['candidate']==load(clock/'freeze.json')['plain_sha256']
    assert specs[identities['candidate']]['kind'] in ('literal','delta')
    library_hash=next(iter(inputs['reference']['file_sha256'].values()))
    lib=ctypes.CDLL(str(cache/library_hash))
    lib.ZSTD_versionString.restype=ctypes.c_char_p
    assert lib.ZSTD_versionString()==b'1.6.0'
    lib.ZSTD_decompress.argtypes=[ctypes.c_void_p,ctypes.c_size_t,ctypes.c_char_p,ctypes.c_size_t]
    lib.ZSTD_decompress.restype=ctypes.c_size_t
    lib.ZSTD_compressBound.argtypes=[ctypes.c_size_t];lib.ZSTD_compressBound.restype=ctypes.c_size_t
    lib.ZSTD_compress.argtypes=[ctypes.c_void_p,ctypes.c_size_t,ctypes.c_char_p,ctypes.c_size_t,ctypes.c_int]
    lib.ZSTD_compress.restype=ctypes.c_size_t
    unique=set();offset_wires=set();plains={};cohort=set(reg['disjoint_rows'])
    for row in sites:
        f=inputs['cases'][row.rsplit('-',1)[0]]['fixture']
        wire_hash=f['encoded_sha256'];plain_hash=f['input_sha256']
        wire=(cache/wire_hash).read_bytes();plain=(cache/plain_hash).read_bytes()
        assert (len(wire),len(plain))==(f['encoded_bytes'],f['input_bytes'])
        buf=ctypes.create_string_buffer(len(plain))
        n=lib.ZSTD_decompress(buf,len(buf),wire,len(wire))
        assert n==len(plain) and buf.raw==plain,row
        unique.add(wire_hash)
        if row in cohort:
            assert specs[wire_hash]['kind']=='literal' and specs[plain_hash]['kind']=='literal'
            assert (clock/'fixtures'/Path(f['encoded_input_path']).name).read_bytes()==wire
            assert (clock/'fixtures'/Path(f['input_path']).name).read_bytes()==plain
            offset_wires.add(wire_hash)
            origin=origins[f['name']]
            assert f['offset_in_source']==origin['offset']==2097152 and f['source_sha256']==origin['full_sha256']
            assert origin['slices'][str(len(plain))]==plain_hash
            plains[f['name'],len(plain)]=plain
            out=ctypes.create_string_buffer(lib.ZSTD_compressBound(len(plain)))
            n=lib.ZSTD_compress(out,len(out),plain,len(plain),f['level'])
            assert n==len(wire) and out.raw[:n]==wire,row
        else:
            assert specs[wire_hash]['kind']=='admission' and specs[plain_hash]['kind']=='admission'
    assert len(unique)==78 and len(offset_wires)==48 and len(plains)==24 and len(origins)==12
    for name,origin in origins.items():
        assert plains[name,32768]==plains[name,131072][:32768]
        if source_root:
            data=(source_root/origin['registry_filename']).read_bytes()
            assert sha(data)==origin['full_sha256'] and len(data)==origin['full_bytes']
            for size in (32768,131072):assert data[2097152:2097152+size]==plains[name,size]
    return len(unique)

def audit(tree,cache,specs,full_sources):
    shape,clock=tree/SHAPE,tree/CLOCK
    for name,original in [('rows.csv',clock/'per-row.csv'),
                          ('geometry.md',shape/'geometry.md')]:
        assert (HERE/name).read_bytes()==original.read_bytes()
    patch = gzip.decompress((HERE/'candidate.patch.gz').read_bytes())
    assert (clock/'candidate.patch').read_bytes() == (shape/'shape-over-f48.patch').read_bytes() == patch
    subprocess.run(['sha256sum','--quiet','-c','SHA256SUMS'],cwd=shape,check=True)
    env=dict(os.environ,PYTHONDONTWRITEBYTECODE='1')
    subprocess.run([sys.executable,'-B','verify.py'],cwd=shape,env=env,check=True)
    subprocess.run([sys.executable,'-B','analyze.py','clock','makeup'],cwd=clock,env=env,check=True)
    s=load(clock/'summary.json');reg=load(clock/'registration.json')
    assert s['sampled']==s['planned']==320 and not s['incomplete']
    assert s['counts']=={'clock':[944,314,1888],'makeup':[21,6,42]} and len(s['below_floor'])==61
    all_rows=list(csv.DictReader((clock/'per-row.csv').open()))
    assert {r['condition'] for r in all_rows}==set(reg['disjoint_rows']+reg['baseline_rows'])
    assert all(int(r['slots'])==4 for r in all_rows)
    wires=check_wires(clock,cache,specs,load(HERE/'offset-origins.json'),full_sources)
    print(f"Verified all {len(all_rows)} conditions, 320/320 accepted slots, 965 attempted pairs, 1,930 child reports and {wires} full-byte reference decodes; regenerated all 48 offset wires.")

if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--admission',type=Path,default=HERE.parent/'source-segment-admission-20261222')
    parser.add_argument('--full-fixtures',type=Path,help='Optional original registry fixtures/ directory for full-file hash and byte-offset checks.')
    parser.add_argument('--extract-to',type=Path,help='Keep the restored original acquisition directories inside a new directory.')
    opts=parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='vort-prefix-verify-') as temp:
        scratch=Path(temp)
        target=opts.extract_to or (scratch/'evidence')
        target.mkdir(parents=True,exist_ok=False)
        artifacts,storage=restore(HERE/'observations.tar.xz',opts.admission/'observations.tar.xz',target,scratch)
        archive_objects(HERE/'replay-support.tar.xz',target)
        audit(target,artifacts,storage,opts.full_fixtures)
