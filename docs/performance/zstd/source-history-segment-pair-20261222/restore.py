"""Restore and verify the published measurement folder from exact external object hashes."""
import argparse,hashlib,json,shutil,subprocess,sys,tarfile,tempfile
from pathlib import Path
R=Path(__file__).resolve().parent
def sha(b):return hashlib.sha256(b).hexdigest()
def data(p):return json.loads(p.read_bytes())
def pathok(p):return not Path(p).is_absolute() and '..' not in Path(p).parts
def restore(bundle,previous,dest,scratch):
    with tarfile.open(bundle,'r|xz') as t:
        for m in t:
            assert m.isfile() and pathok(m.name)
            if m.name.startswith('records/'):p=dest/m.name[8:]
            elif m.name in ('restore-index.json','candidate.delta'):p=scratch/m.name
            else:raise ValueError(m.name)
            p.parent.mkdir(parents=True,exist_ok=True);assert not p.exists()
            with p.open('xb') as out:shutil.copyfileobj(t.extractfile(m),out)
    ix=data(scratch/'restore-index.json')
    assert sha(previous.read_bytes())==ix['previous_archive_sha256']
    hashes={v['sha256'] for v in ix['refs'].values()};stored={}
    with tarfile.open(previous,'r|xz') as t:
        for m in t:
            if not m.name.startswith('frozen/') or not m.isfile():continue
            b=t.extractfile(m).read();h=sha(b)
            if h in hashes:stored[h]=b
    for rel,ent in ix['refs'].items():
        assert pathok(rel);p=dest/rel;p.parent.mkdir(parents=True,exist_ok=True)
        b=stored[ent['sha256']];assert len(b)==ent['bytes'];p.write_bytes(b)
    for rel,v in ix['direct'].items():assert sha((dest/rel).read_bytes())==v
    if 'candidate' in ix:
        spec=ix['candidate'];p=dest/'frozen/bin/candidate';delta=scratch/'candidate.delta'
        assert sha(delta.read_bytes())==spec['delta_sha256'] and sha((dest/'frozen/bin/base').read_bytes())==spec['anchor']
        subprocess.run(['zstd','-dq','--long=26','--patch-from='+str(dest/'frozen/bin/base'),str(delta),'-o',str(p)],check=True)
        assert sha(p.read_bytes())==spec['sha256']
    for name in ('base','candidate'):(dest/'frozen/bin'/name).chmod(0o755)
    subprocess.run([sys.executable,'-B','verify.py'],cwd=dest,check=True)
    return ix
if __name__=='__main__':
    parser=argparse.ArgumentParser();parser.add_argument('--previous',type=Path,default=R.parent/'zstd-history-single-span-clock-20261222'/'observations.tar.xz')
    parser.add_argument('--extract-to',type=Path);a=parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='vort-pair-clock-replay-') as t:
        w=Path(t);dest=a.extract_to or w/'pilot';dest.mkdir(parents=True,exist_ok=False)
        ix=restore(R/'observations.tar.xz',a.previous,dest,w);print('Exact frozen payloads and all measured attempts rechecked.',len(ix['refs']),'objects reused.')
