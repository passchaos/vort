"""Capture frozen Generic functional evidence; never execute images or old scopes."""
from pathlib import Path
import hashlib, io, json, tarfile
P=Path(__file__).resolve().parent
W=Path('/home/passchaos/project-z/vort-zstd-generic-retain-flag-20261217')
R=Path('/tmp/vort-zstd-generic-retain-flag-public-20261217')
sha=lambda b:hashlib.sha256(b).hexdigest()

def main():
    origin=json.loads((W/'experiment/release/source-before.json').read_text())
    plan=json.loads((R/'plan.json').read_text())
    records={}; data={}
    def add(name,path,expected=None):
        b=Path(path).read_bytes();h=sha(b)
        if expected: assert h==expected,(name,h,expected)
        records[name]={'bytes':len(b),'sha256':h,'original_path':str(path),'member':name};data[name]=b
    for name,h in origin['sha256'].items():add('source/'+name,W/name,h)
    dep=W.parent/'vail/archive_crypto'
    for name,h in origin['vail_inputs'].items():add('vail/'+name,dep/name,h)
    for path in sorted((W/'experiment').rglob('*')):
        if path.is_file() and not any(n in ('cache','global','install') for n in path.relative_to(W/'experiment').parts):add('worker/'+str(path.relative_to(W/'experiment')),path)
    for path in sorted(R.rglob('*')):
        if path.is_file() and 'bin' not in path.relative_to(R).parts:add('public/'+str(path.relative_to(R)),path)
    images={}
    for gate in ('baseline','skylake'):
        discovery=json.loads((W/'experiment'/gate/'runtime-discovery.json').read_text())
        path=W/discovery['elf'];name='images/'+gate+'.elf';add(name,path,discovery['elf_sha256']);images[gate]={'member':name,'sha256':discovery['elf_sha256'],'original_path':str(path)}
    wasi=json.loads((W/'experiment/wasm-round-01/terminal.json').read_text());image=wasi['runtime_gate']['results'][0]
    name='images/wasi.wasm';add(name,image['wasm_path'],image['wasm_sha256']);images['wasi']={'member':name,'sha256':image['wasm_sha256'],'original_path':image['wasm_path']}
    release=json.loads((W/'experiment/release/terminal.json').read_text())['image']
    name='images/generic.elf';add(name,release['path'],release['sha256']);images['generic']={'member':name,**release}
    for role in ('main','census'):
        image=plan['probes'][role];name='images/'+role+'.elf';add(name,image['path'],image['sha256']);images[role]={'member':name,**image}
    census=plan['source_states']['census'];add('control/census-zstd.zig',Path(census['root'])/'src/zstd.zig',census['sha256']['src/zstd.zig'])
    for field,name in [('input_path','plain'),('encoded_input_path','wire')]:
        f=plan['phases']['repeated']['fixture'];add('diagnostic/repeated.'+name,f[field],f['input_sha256' if field=='input_path' else 'encoded_sha256'])
    index={'schema':'vort.generic-retain-functional-index.v1','files':records}
    ib=(json.dumps(index,indent=2,sort_keys=True)+'\n').encode()
    with tarfile.open(P/'raw.tar.xz','w:xz',preset=6) as t:
        for name,b in [('artifact-index.json',ib),*sorted(data.items())]:
            m=tarfile.TarInfo(name);m.size=len(b);m.mode=0o644;m.mtime=0;m.uid=m.gid=0;t.addfile(m,io.BytesIO(b))
    archive=P/'raw.tar.xz';assert archive.stat().st_size<64*1024*1024,'single-part limit exceeded; split without recompressing'
    manifest={'schema':'vort.generic-retain-functional-package.v1','files':records,'archive':{'path':'raw.tar.xz','bytes':archive.stat().st_size,'sha256':sha(archive.read_bytes())},'index':{'bytes':len(ib),'sha256':sha(ib)},'images':images,'source_count':len(origin['sha256']),'vail_count':len(origin['vail_inputs']),'origin_digest':origin['digest'],'full_git_digest':plan['live_git_digest'],'worker_head':origin['base'],'parent_reported_checkpoint':'4724a92','source_members':'source/','complete_source_bytes':True,'complete_vail_bytes':True,'source_bytes':sum(len(data[n]) for n in data if n.startswith('source/')),'records_count':len(records),'public_reports':{'normal':144,'short':6,'repeated':6},'omitted_bytes':['complete public 108-fixture collection','system/reference shared libraries','complete Main/Census source trees'],'all_durations_eligible':False,'full_gate_completed':False,'adopted':False,'gain_proven':False,'timing_scope':'separate incomplete supplement; no timing raw or statistics in this functional package'}
    (P/'manifest.json').write_text(json.dumps(manifest,indent=2,sort_keys=True)+'\n')
    print(json.dumps({k:manifest[k] for k in ('source_count','vail_count','records_count','source_bytes','archive')},indent=2))
if __name__=='__main__':main()
