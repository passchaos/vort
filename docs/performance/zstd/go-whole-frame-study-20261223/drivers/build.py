import concurrent.futures,hashlib,json,os,shutil,subprocess
from pathlib import Path
r=Path(__file__).resolve().parent;w=Path((r/'scratch').read_text().strip());repo=r.parents[3]
clock=r.parent/'zstd-push-ring-tables-clock-20261222'
base=json.loads((clock/'builds/base.json').read_bytes())
assert subprocess.check_output(['git','-C',repo,'rev-parse','HEAD:src'],text=True).strip()==base['src_tree']
sha=lambda p:hashlib.sha256(Path(p).read_bytes()).hexdigest()
def go_build():
    go=w/'go/bin/go';src=w/'probe';src.mkdir(exist_ok=True)
    env=dict(os.environ,GOMODCACHE=str(w/'modules'),GOCACHE=str(w/'gocache'),GOTOOLCHAIN='local',GOAMD64='v3',GOMAXPROCS='2',CGO_ENABLED='0')
    (src/'go.mod').write_text('module vort-compare\n\ngo 1.25\n\nrequire github.com/klauspost/compress v1.21.0\n')
    shutil.copy2(r/'probe.go',src/'main.go')
    def run(args):
        return subprocess.check_output(['taskset','-c','4,12',go,*args],cwd=src,env=env,text=True)
    meta=json.loads(run(['mod','download','-json','github.com/klauspost/compress@v1.21.0']))
    if 'Origin' in meta:assert meta['Origin']['Hash']=='b2f84ef9461aa8e944dfe8c6a9d6494a419de451'
    # Verify the source files used for the design comparison against the published archive.
    import tarfile
    matched=[]; absent=[]
    with tarfile.open(repo/'docs/performance/zstd/reference-implementation-study-20261222/upstream/source-files.tar.xz') as tar:
        for member in tar.getmembers():
            if member.isfile() and member.name.startswith('klauspost/') and member.name.endswith('.go'):
                file=Path(meta['Dir'])/member.name.removeprefix('klauspost/')
                if not file.exists():
                    assert member.name=='klauspost/huff0/_generate/gen.go'
                    absent.append(member.name);continue
                assert tar.extractfile(member).read()==file.read_bytes(),member.name
                matched.append(member.name)
    run(['build','-p','2','-trimpath','-o',str(w/'go-probe'),'.'])
    (r/'go-build.json').write_text(json.dumps(dict(module=meta,matched_source_files=matched,omitted_generator=absent,toolchain=run(['version']),target='GOAMD64=v3',compiler_metadata=run(['version','-m',str(w/'go-probe')]),elf=sha(w/'go-probe'),go_sum=(src/'go.sum').read_text()),indent=2)+'\n')
def zig_build():
    cmd=base['commands'][1].copy()
    cmd[cmd.index('--cache-dir')+1]=str(w/'zcache')
    cmd=[('-Mroot='+str(r/'bridge.zig')) if x.startswith('-Mroot=') else ('-femit-bin='+str(w/'vort.so')) if x.startswith('-femit-bin=') else x for x in cmd]
    subprocess.run(['taskset','-c','2,10',*cmd],check=True)
    (r/'zig-build.json').write_text(json.dumps(dict(source=base['revision'],tree=base['src_tree'],argv=cmd,elf=sha(w/'vort.so'),bridge=sha(r/'bridge.zig')),indent=2)+'\n')
with concurrent.futures.ThreadPoolExecutor() as ex:
    futures=[ex.submit(fn) for fn in (go_build,zig_build)]
    for f in futures:f.result()
