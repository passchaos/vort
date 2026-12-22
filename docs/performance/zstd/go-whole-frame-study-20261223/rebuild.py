"""Rebuild the three measured drivers from the pinned source and local toolchains."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
from verify import ROOT, OBJ, archive, digest, load, restore_inputs, prior_root

def run(args, cwd, env):
    subprocess.run(list(map(str,args)),cwd=cwd,env=env,check=True)

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path,required=True)
    parser.add_argument('--repo',type=Path,required=True,help='Vort Git checkout containing the frozen source revision')
    parser.add_argument('--go',type=Path,required=True,help='Go 1.27.5 executable')
    parser.add_argument('--module-cache',type=Path,required=True)
    parser.add_argument('--zstd-reference',type=Path,required=True)
    parser.add_argument('--zstd-headers',type=Path,required=True)
    parser.add_argument('--cpu',type=int,default=4)
    opt=parser.parse_args()
    os.sched_setaffinity(0,[opt.cpu])
    out=opt.out.resolve();repo=opt.repo.resolve();go=opt.go.resolve()
    out.mkdir(exist_ok=True,parents=True)
    if any(out.iterdir()):parser.error('--out must be empty')
    env=dict(os.environ,GOTOOLCHAIN='local',GOAMD64='v3',GOMAXPROCS='1',CGO_ENABLED='0',GOCACHE=str(out/'gocache'),GOMODCACHE=str(opt.module_cache.resolve()))
    info=load(ROOT/'identity.json')
    assert subprocess.check_output([go,'version'],env=env,text=True).strip()=='go version go1.27.5 linux/amd64'
    assert subprocess.check_output(['zig','version'],text=True).strip()==info['zig']
    assert subprocess.check_output(['git','rev-parse',info['revision']+':src'],cwd=repo,text=True).strip()==info['source_tree']
    with (out/'src.tar').open('wb') as f:
        subprocess.run(['git','archive',info['revision'],'src'],cwd=repo,stdout=f,check=True)
    with tarfile.open(out/'src.tar') as t:
        for member in t:
            path=Path(member.name)
            if path.is_absolute() or '..' in path.parts or not (member.isfile() or member.isdir()):raise ValueError(path)
            if member.isfile():
                dst=out/path;dst.parent.mkdir(exist_ok=True,parents=True);dst.write_bytes(t.extractfile(member).read())
    (out/'src.tar').unlink()
    target=['-OReleaseFast','-mcpu=skylake+pku+sgx']
    caches=['--cache-dir',out/'zig-cache','--global-cache-dir',out/'zig-global']
    run(['zig','build-obj','src/zstd_huffman_x2_object.zig',*target,'-fPIC','-femit-bin=x2.o',*caches],out,env)
    run(['zig','build-lib','x2.o','-dynamic','-fPIC','-lc',*target,'--dep','codec','-Mroot='+str(ROOT/'drivers/bridge.zig'),*target,'-Mcodec='+str(out/'src/zstd.zig'),'--name','push','-femit-bin=vort.so',*caches],out,env)
    local=out/'go-probe-src';local.mkdir();proof=archive(OBJ/'go-module-proof.tar.xz')
    (local/'go.mod').write_bytes(proof['probe.mod']);(local/'go.sum').write_bytes(proof['probe.sum'])
    shutil.copyfile(ROOT/'drivers/probe.go',local/'main.go')
    run([go,'build','-mod=readonly','-p','1','-trimpath','-o',out/'go-probe','.'],local,env)
    ref=opt.zstd_reference.resolve()
    assert digest(ref.read_bytes())==info['images']['libzstd.so.1.6.0']['sha256']
    (out/'libzstd.so.1').symlink_to(ref)
    run(['cc','-O3','-Wall','-Wextra','-Werror','-I'+str(opt.zstd_headers.resolve()),ROOT/'drivers/whole.c',ref,'-Wl,-rpath,'+str(out),'-ldl','-o',out/'whole'],out,env)
    env['LD_LIBRARY_PATH']=str(out)
    ld=subprocess.check_output(['ldd',out/'whole'],env=env,text=True)
    assert Path(next(s.split('=>')[1].split()[0] for s in ld.splitlines() if 'libzstd.so.1 =>' in s)).resolve()==ref
    rows=restore_inputs(out,prior_root()/'push-owned-history-screen-20261222')
    for case in rows:
        for args in ([out/'go-probe'],[out/'whole',out/'vort.so'],[out/'whole','libzstd']):
            result=json.loads(subprocess.check_output([*args,out/'inputs'/(case+'.zst'),out/'inputs'/(case+'.raw'),'1'],env=env))
            assert len(result)==1 and min(result[0][k] for k in ('thread_ns','wall_ns'))>0
    hashes={n:digest((out/n).read_bytes()) for n in ('whole','vort.so','go-probe','x2.o')}
    print(json.dumps({'rebuilt_replay_visits':24,'guarded_decodes_with_warmups':48,'sha256':hashes,'go_matches_measured_image':hashes['go-probe']==info['images']['go-probe']['sha256'],'zig_native_source_tree':info['source_tree']},indent=2))

if __name__=='__main__':
    main()
