"""Verify the original Git source tree and the exact candidate and diagnostic changes."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile

COMMIT='f48ce57ea4dc59a4d22bde23fb50b1183c8e4dc8'
TREE='efc64c92d4f2119e4103783d78bb13cd732f41f3'
def oid(kind, body):
    return hashlib.sha1(kind+b' '+str(len(body)).encode()+b'\0'+body).digest()
def entries(tree):
    pos=0;result={}
    while pos<len(tree):
        end=tree.index(0,pos);mode,name=tree[pos:end].split(b' ',1)
        assert name not in result and b'/' not in name and end+21<=len(tree)
        result[name]=(mode,tree[end+1:end+21]);pos=end+21
    return result
def source_proof(path, cross):
    with tarfile.open(path) as ar:
        get=lambda name:ar.extractfile(name).read()
        commit=get('commit');root=get('root.tree');tools=get('tools.tree')
        assert oid(b'commit',commit).hex()==COMMIT
        assert commit.splitlines()[0]==b'tree '+oid(b'tree',root).hex().encode()
        root_entries=entries(root)
        assert root_entries[b'src']==(b'40000',bytes.fromhex(TREE))
        assert entries(tools)[b'wasi_test_gate.js'][1]==oid(b'blob',(cross/'tools/wasi_test_gate.js').read_bytes())
        assert root_entries[b'tools'][1]==oid(b'tree',tools)
        tree={};leaves={}
        for row in get('src.ls-tree').split(b'\0'):
            if not row:continue
            attr,key=row.split(b'\t',1);mode,kind,h=attr.split();assert kind==b'blob' and key.startswith(b'src/')
            keys=key[4:].split(b'/');cur=tree
            for n in keys[:-1]:cur=cur.setdefault(n,{})
            assert keys[-1] not in cur
            cur[keys[-1]]=(mode,bytes.fromhex(h.decode()));leaves[key.decode()]=h.decode()
        def walk(t):
            items=[]
            for n,v in t.items():
                if isinstance(v,dict):items.append((n+b'/',b'40000 '+n+b'\0'+walk(v)))
                else:items.append((n,v[0]+b' '+n+b'\0'+v[1]))
            return oid(b'tree',b''.join(x for _,x in sorted(items)))
        assert walk(tree).hex()==TREE
        ids=json.loads((cross/'identities.json').read_bytes());changed=ids['changed_files']
        assert ids['baseline']==COMMIT and ids['baseline_src_tree']==TREE and hashlib.sha256((cross/'candidate.patch').read_bytes()).hexdigest()==ids['patch_sha256']
        with tempfile.TemporaryDirectory() as tmp:
            tmp=Path(tmp)
            for name in changed:
                if name not in leaves:
                    assert name=='src/zstd/source/compressed_block/short_copy_shape.zig';continue
                data=get('preimages/'+name)
                assert oid(b'blob',data).hex()==leaves[name]
                dst=tmp/name;dst.parent.mkdir(parents=True,exist_ok=True);dst.write_bytes(data)
            env={**os.environ,'GIT_CEILING_DIRECTORIES':str(tmp.parent)}
            for mode in [['--check'],[]]:
                subprocess.run(['git','apply',*mode,str(cross/'candidate.patch')],cwd=tmp,env=env,check=True)
            assert {n:hashlib.sha256((tmp/n).read_bytes()).hexdigest() for n in changed}==changed
            shutil.copyfile(cross/'contract_events.zig',tmp/'contract_events.zig')
            (tmp/'receipt').mkdir()
            subprocess.run([sys.executable,'-B',str(cross/'instrument.py'),str(tmp),str(tmp/'receipt')],check=True)
            assert json.loads((tmp/'receipt/diagnostic-sources.json').read_bytes())==json.loads((cross/'diagnostic-sources.json').read_bytes())
