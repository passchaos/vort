"""Restore and independently replay the physical gate without starting a timer."""
import argparse,hashlib,json,os,shutil,subprocess,sys,tarfile,tempfile
from pathlib import Path
HERE=Path(__file__).resolve().parent
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()

def repo_root():
    for p in HERE.parents:
        if (p/'docs/performance/zstd/go-whole-frame-study-20261223').is_dir():return p
    raise RuntimeError('Use --repo to supply the checkout containing the referenced Zstd performance packages.')

def unpack(out):
    with tarfile.open(HERE/'observations.tar.xz') as t:
        for m in t:
            rel=Path(m.name)
            if not m.isfile() or rel.is_absolute() or '..' in rel.parts:raise ValueError(m.name)
            p=out/rel;p.parent.mkdir(parents=True,exist_ok=True);p.write_bytes(t.extractfile(m).read())

def verify(out,repo,smoke):
    for line in (HERE/'SHA256SUMS').read_text().splitlines():
        h,n=line.split('  ',1)
        assert sha(HERE/n)==h,n
    unpack(out)
    for name in ('fixtures.json','identity.json','plan.json','analysis-registration.json'):
        assert (out/name).read_bytes()==(HERE/name).read_bytes(),name
    # Use the already published byte-level restoration code without running its optional timing or host-affinity CLI.
    subprocess.run([sys.executable,'-B','-c','from pathlib import Path; from artifacts import restore_published; import sys; restore_published(Path(sys.argv[1]),Path(sys.argv[2]))',str(out/'private'),str(repo)],cwd=out,check=True)
    base=out/'private/bin/base.so';cand=out/'private/bin/candidate.so'
    subprocess.run(['zstd','-dq','--long=26','--patch-from='+str(base),HERE/'candidate-image.delta.zst','-o',cand],check=True)
    cand.chmod(0o444)
    subprocess.run([sys.executable,'-B','-c','from artifacts import validate, verify_records; from pathlib import Path; validate(Path("private")); verify_records()'],cwd=out,check=True)
    if smoke:subprocess.run([sys.executable,'-B',out/'artifacts.py','smoke'],cwd=out,check=True,stdout=subprocess.DEVNULL)
    subprocess.run([sys.executable,'-B',out/'report.py'],cwd=out,check=True)
    for name in ('README.md','summary.json','rows.csv'):
        assert (out/name).read_bytes()==(HERE/name).read_bytes(),name
    info=json.loads((HERE/'validation.json').read_bytes())
    assert sha(out/'full-audit.json')==info['full_audit_sha256'] and sha(out/'audit.py')==info['audit_sha256']
    s=json.loads((out/'summary.json').read_bytes())
    print(json.dumps({'gate':s['gate'],'main_visits':s['phase_summary']['main']['attempted'],'confirmation_rows':s['confirm_rows'],'images':4,'frozen_wires':8,'physical_audit_recomputed':True,'replayed_smoke_visits':24 if smoke else 0},sort_keys=True))
def main():
    arg=argparse.ArgumentParser(description=__doc__);arg.add_argument('--repo',type=Path);arg.add_argument('--restore',type=Path)
    arg.add_argument('--smoke',action='store_true');args=arg.parse_args();repo=(args.repo or repo_root()).resolve()
    if args.restore:
        out=args.restore.resolve();out.mkdir(parents=True,exist_ok=True)
        if any(out.iterdir()):arg.error('--restore requires an empty directory')
        verify(out,repo,args.smoke)
    else:
        with tempfile.TemporaryDirectory(prefix='vort-whole-release-') as temp:verify(Path(temp),repo,args.smoke)
if __name__=='__main__':main()
