"""Verify failed fullgate evidence offline; successful verification does not pass the gate."""
import argparse,hashlib,io,json,os,re,sys,tarfile
from pathlib import Path
SOURCE='7f298cc686e10053bfefbf168c7de98f87600687188aec459c52cba1a0ffd0f6'
RF='e3197446612a1fefaca8297e15f9a6a9f84c1b742a93fe5effe15f243c806d5c'
TERMINAL='8e042829f45b9b3b8be9cd7810b627c847402bea0c683824d9b62a9fa512575f'
MONITOR='9dbbb189400e58d7417ba737c6234731905f499467d539958da50d6b994dfa10'
SUMMARY='Build Summary: 569/573 steps succeeded (1 failed); 259/259 tests passed'
def require(ok,message):
 if not ok:raise ValueError(message)
def pairs(xs):
 d={}
 for k,v in xs:require(k not in d,'Duplicate JSON key');d[k]=v
 return d
def parse(b):return json.loads(b,object_pairs_hook=pairs)
def ident(b):return dict(bytes=len(b),sha256=hashlib.sha256(b).hexdigest())
def file(p):require(p.is_file() and not p.is_symlink(),'Nonregular file');return p.read_bytes()
def safe(n):require(n and not n.startswith('/') and '\\' not in n and all(p not in ('','.','..') for p in n.split('/')),'Unsafe member')
def main():
 a=argparse.ArgumentParser(description=__doc__);a.add_argument('--package',type=Path,default=Path(__file__).resolve().parent);a.add_argument('--base-package',type=Path);args=a.parse_args();os.sched_setaffinity(0,{0})
 package=args.package.resolve();metadata=parse(file(package/'archive.json'));require(metadata['schema']=='vort.admission-fullgate-failure-archive.v1' and metadata['original_gate_actual_returncode']==1 and metadata['artifact_verification_is_not_gate_success'] and not metadata['raw_source_bytes_included'] and not metadata['rf_elf_bytes_included'],'Failure-only package scope')
 for line in file(package/'SHA256SUMS').decode().splitlines():
  h,n=line.split('  ',1);safe(n);require('/' not in n and ident(file(package/n))['sha256']==h,'Top-level checksum mismatch')
 raw=file(package/'raw.tar.xz');require(ident(raw)==metadata['archive'],'Archive checksum')
 members={}
 with tarfile.open(fileobj=io.BytesIO(raw),mode='r:xz') as bundle:
  for m in bundle:
   safe(m.name);require(m.isfile() and not m.issparse() and m.name not in members and m.size<4<<20,'Nonregular/duplicate/oversized payload');members[m.name]=bundle.extractfile(m).read()
 index=parse(members['artifact-index.json']);require(set(members)==set(index)|{'artifact-index.json'} and len(index)==metadata['indexed_members']==13 and len(members)==metadata['tar_members']==14,'Exact13 payload members')
 for n,d in index.items():require(ident(members[n])==d,'Every payload byte SHA')
 expected={'gate/'+n for n in ('argv.json','source-before.json','source-after.json','stdout','stderr','terminal.json','exit','monitor-summary.json')}|{'recorders/full_gate.py','recorders/source_state.py','kernel/evidence.json','kernel/kernel-evidence.txt','base-link.json'}
 require(set(index)==expected,'Only exact gate/recorder/kernel/link files')
 doc=lambda n:parse(members[n]);sha=lambda n:ident(members[n])['sha256']
 t=doc('gate/terminal.json');before=doc('gate/source-before.json');after=doc('gate/source-after.json');monitor=doc('gate/monitor-summary.json');evidence=doc('kernel/evidence.json')
 require(sha('gate/terminal.json')==TERMINAL and sha('gate/monitor-summary.json')==MONITOR,'Original terminal and monitor identities')
 require(before==after and members['gate/source-before.json']==members['gate/source-after.json'] and t['source_equal'] and t['source_digest']==before['digest']==SOURCE,'Original source before/after exact')
 require(len(before['sha256'])==3333 and len(before['dependency']['sha256'])==18 and all(re.fullmatch('[0-9a-f]{64}',h) for h in [*before['sha256'].values(),*before['dependency']['sha256'].values()]),'Complete3333/Vail18 metadata maps')
 body={k:v for k,v in before.items() if k!='digest'};require(hashlib.sha256(json.dumps(body,sort_keys=True).encode()).hexdigest()==SOURCE,'Original source metadata digest')
 require(t['exit_code']==t['child_returncode']==1 and t['waited_terminal'] is True and members['gate/exit']==b'1\n' and t['release_elf_unchanged'] and t['release_elf_sha256']==RF,'True FAILED gate1 and unchanged RF receipt')
 require(t['recorder_sha256']==sha('recorders/full_gate.py') and t['argv']==doc('gate/argv.json') and t['argv'][:9]==['taskset','-c','1-6,9-14','zig','build','-j12','test','check','check-wasm'] and '-Doptimize=ReleaseSafe' in t['argv'],'Exact original recorder/argv')
 for stream in ('stdout','stderr'):require(t[stream+'_sha256']==sha('gate/'+stream),'Original stdout/stderr SHA')
 stderr=members['gate/stderr'].decode();lines=stderr.splitlines();kills=[i for i,x in enumerate(lines) if x=='error: process terminated with signal KILL'];require(len(kills)==1 and kills[0]+1==325,'Exact SIGKILL failure line')
 i=kills[0];require(lines[i-1]=='+- compile test vort-tests ReleaseSafe native failure' and '-Mroot=/home/passchaos/project-z/vort-zstd-cache-admission-20261217/src/root.zig' in lines[i+1] and '--name vort-tests ' in lines[i+1],'Failed native Root test compile command')
 require(SUMMARY in stderr and '+- run test vort-tests transitive failure' in stderr and not re.search(r'run test vort-tests(?: |\n).*?(?:[0-9]+ pass| success)',stderr),'Root tests not executed;259 applies to completed children')
 require(monitor['actual_exit_code']==monitor['actual_child_returncode']==1 and monitor['original_terminal']==t and monitor['gate_complete_green'] is False and monitor['gate_restarted'] is False and monitor['original_captured_records_rewritten'] is False and monitor['rf_elf_sha256_actual']==RF,'Monitor failure/no restart/source identity')
 require(monitor['build_summary_counts']==[dict(line=SUMMARY,steps_succeeded=569,steps_total=573,tests_passed=259,tests_skipped=0,tests_total=259)] and monitor['source_snapshots_equal'] and monitor['stdio_sha256_matches_terminal'],'Exact monitor counts and identities')
 kernel=members['kernel/kernel-evidence.txt'].decode().splitlines();require(len(kernel)==2 and all(x.startswith('2026-12-17T09:05:57+0800 ') for x in kernel),'Exact kernel timestamp/two lines')
 require('global_oom' in kernel[0] and 'constraint=CONSTRAINT_NONE' in kernel[0] and 'task=zig,pid=2331474,uid=1000' in kernel[0],'Global OOM victim identity')
 match=re.search(r'Killed process (\d+) \(zig\) total-vm:(\d+)kB, anon-rss:(\d+)kB, file-rss:(\d+)kB, shmem-rss:(\d+)kB',kernel[1]);require(match and tuple(map(int,match.groups()))==(2331474,25865324,20337944,0,0),'Exact kernel memory fields')
 require(evidence['evidence_sha256']==sha('kernel/kernel-evidence.txt') and evidence['journal_actual_returncode']==0 and evidence['original_terminal_sha256']==TERMINAL and evidence['original_tool_session']==41176 and evidence['original_gate_actual_returncode']==1 and evidence['root_tests_executed'] is False and evidence['retry_executed'] is False and evidence['source_or_original_records_modified'] is False,'Kernel evidence command/terminal linkage')
 require(evidence['cause']=='kernel global OOM kill' and evidence['kernel_timestamp']=='2026-12-17T09:05:57+0800' and type(evidence['victim_pid']) is int and evidence['victim_pid']==2331474 and type(evidence['victim_total_vm_kib']) is int and evidence['victim_total_vm_kib']==25865324 and type(evidence['victim_anon_rss_kib']) is int and evidence['victim_anon_rss_kib']==20337944,'Kernel numeric dtype and KiB interpretation')
 link=doc('base-link.json');require(link['package_name']=='zstd-cache-admission-20261217','Exact base package name');require(link==metadata['base_link'] and link['source_digest']==SOURCE and link['source_state_sha256']==sha('gate/source-before.json'),'Historical base source linkage')
 base=args.base_package.resolve() if args.base_package else package.parent/link['package_name'];require(ident(file(base/'archive.json'))['sha256']==link['archive_manifest_sha256'] and ident(file(base/'manifest.json'))['sha256']==link['source_manifest_sha256'],'Existing base metadata bytes unchanged')
 base_meta=parse(file(base/'archive.json'));base_manifest=parse(file(base/'manifest.json'));require(base_meta['archive']['sha256']==link['base_archive_sha256']=='8a72d8a70b2aa82ff16670a3acf18bc293672a8065b6c4caa203d79c4a22e1d7' and base_manifest['source_states']['admission']==before,'Existing base full3333 source map; no canonical rescan')
 result=dict(verified=True,artifact_verifier_returncode=0,original_fullgate_returncode=1,original_child_returncode=1,root_test_compile_failed=True,root_tests_executed=False,completed_child_tests=259,completed_child_tests_total=259,build_steps_succeeded=569,build_steps_total=573,build_steps_failed=1,cause='kernel global OOM kill',victim_pid=2331474,kernel_timestamp=evidence['kernel_timestamp'],victim_anon_rss_kib=20337944,victim_anon_rss_bytes=20337944*1024,victim_total_vm_kib=25865324,victim_total_vm_bytes=25865324*1024,source_digest=SOURCE,source_map_entries=3333,vail_map_entries=18,source_before_after_equal=True,rf_elf_sha256=RF,rf_elf_bytes_included=False,source_code_bytes_included=False,base_historical_pending_unchanged=True,base_archive_sha256=link['base_archive_sha256'],archive_sha256=metadata['archive']['sha256'],indexed_members=13,native_execution=False,new_gate_execution=False,source_publication_authorized=False)
 print(json.dumps(result,sort_keys=True));return 0
if __name__=='__main__':raise SystemExit(main())
