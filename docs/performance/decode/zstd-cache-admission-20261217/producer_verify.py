"""Verify final and failed producer receipts plus bounded-stack IPC."""
import hashlib, json, re, struct
from archive_io import require,protocol
ADMISSION='7f298cc686e10053bfefbf168c7de98f87600687188aec459c52cba1a0ffd0f6'
FAILED='f305dee18a6f27f82b81b5bc4a87a78ad1552603f9c0027772413820abadc818'
IMAGES=dict(main='826521879408888ba24e5fca1d328d1d19299c886b2ae739fa9376694a4370b0',ring='d78607bfd69bc27be25de86b883863a0b59415dd9a46c569c64d52bb2bc9a24e',admission='e3197446612a1fefaca8297e15f9a6a9f84c1b742a93fe5effe15f243c806d5c')

def verify(c):
 states=c.manifest['source_states'];names=[]
 for role,cpu,affinity in (('baseline','x86_64','0,8'),('skylake','skylake+pku+sgx','1,9')):
  for suffix,expected,count,state,image in (('',1,'33/34','failed',role+'-failed-tests.elf'),('-attempt-2',0,'34/34','admission',role+'-tests.elf')):
   prefix='producer/final-'+role+suffix+'/';t=c.doc(prefix+'terminal.json')
   require(t['exit_code']==t['child_returncode']==expected and t['waited_terminal'] and c.data(prefix+'exit')==(str(expected)+'\n').encode(),'True RS terminal')
   require(t['argv']==c.doc(prefix+'argv.json') and t['argv'][:7]==['taskset','-c',affinity,'zig','build','-j2','test-zstd'] and '-Dcpu='+cpu in t['argv'] and '-Doptimize=ReleaseSafe' in t['argv'] and '-Dzstd-test-filter=decode cache' in t['argv'],'RS flags')
   for stream in ('stdout','stderr'):require(t[stream+'_sha256']==c.sha(prefix+stream),'RS stdio SHA')
   require(c.doc(prefix+'source-before.json')==c.doc(prefix+'source-after.json')==states[state] and t['source_equal'] and t['source_digest']==states[state]['digest'] and t['source_files']==3333 and t['dependency_files']==18,'RS source/Vail binding')
   require(c.doc(prefix+'immutable-before.json')==c.doc(prefix+'immutable-after.json') and t['immutable_inputs_equal'],'RS immutable equality')
   require(t['recorder_sha256']==('84aa91dc7ceb960bf5b0841672127795fa99a25fc74d99eeb194db84bbb3708b' if expected else c.sha('producer/verify_build.py')),'Exact early/final producer recorder identities')
   require(t['images'][0]['sha256']==c.sha('images/'+image),'RS ELF exact identity')
   stderr=c.data(prefix+'stderr').decode()
   require((count+' tests passed') in stderr,'RS counts')
   if expected==0:
    d=c.doc(prefix+'discovery.json');require(d['exit_code']==0 and d['discovery_only'] and d['count']==34 and d['test_elf']['sha256']==c.sha('images/'+image),'Discovery ELF/terminal')
    for stream in ('stdout','stderr'):require(d[stream+'_sha256']==c.sha(prefix+'discovery.'+stream),'Discovery IPC hashes')
    raw=[b for tag,b in protocol(c.data(prefix+'discovery.stdout')) if tag==3];require(len(raw)==1,'Discovery metadata')
    sl,n=struct.unpack_from('<II',raw[0]);indices=struct.unpack_from('<'+'I'*n,raw[0],8);strings=raw[0][8+n*8:]
    observed=[strings[i:].split(b'\0',1)[0].decode() for i in indices];require(len(strings)==sl and observed==d['names'],'Raw34 discovery entries')
    expected_names=re.findall(r'^test "(Zstd (?:decode cache admission|compact decode cache|ring decode cache)[^"]*)"',c.data('source/admission/src/zstd.zig').decode(),re.M)
    require(len(expected_names)==19 and d['expected_contract_names']==expected_names and sorted(expected_names)==sorted(n.removeprefix('zstd.test.') for n in observed if any(x in n for x in ('Zstd decode cache admission','Zstd compact decode cache','Zstd ring decode cache'))),'All19 contracts')
    names.append(observed)
 require(names[0]==names[1],'Same CPU discovery names')
 prefix='producer/release/';t=c.doc(prefix+'terminal.json')
 require(t['exit_code']==t['child_returncode']==0 and t['waited_terminal'] and c.data(prefix+'exit')==b'0\n' and 'Build Summary: 11/11 steps succeeded' in c.data(prefix+'stderr').decode(),'Unique RF actual0')
 require(t['argv']==c.doc(prefix+'argv.json') and t['argv'][:7]==['taskset','-c','0,8','zig','build','-j2','build-decode-compare'] and '-Dcpu=skylake+pku+sgx' in t['argv'] and '-Doptimize=ReleaseFast' in t['argv'],'RF flags')
 for stream in ('stdout','stderr'):require(t[stream+'_sha256']==c.sha(prefix+stream),'RF stdio hashes')
 require(c.doc(prefix+'source-before.json')==c.doc(prefix+'source-after.json')==states['admission'] and t['source_digest']==ADMISSION and t['source_equal'] and t['immutable_inputs_equal'] and c.doc(prefix+'immutable-before.json')==c.doc(prefix+'immutable-after.json'),'RF source/immutable')
 require(t['images'][0]['sha256']==IMAGES['admission']==c.sha('images/admission.elf') and t['images'][0]['bytes']==10267288,'RF image binding')
 prefix='producer/stack-256k/';t=c.doc(prefix+'terminal.json')
 require(t['exit_code']==0 and c.data(prefix+'exit')==b'0\n' and t['stack_soft_limit_bytes']==262144 and t['source_digest']==ADMISSION and t['source_equal'] and t['images_unchanged'] and t['images_before']==t['images_after'],'Bounded stack true terminal')
 for stream in ('stdout','stderr'):require(t[stream+'_sha256']==c.sha(prefix+stream),'Stack stdio')
 indices=[3,4,5,6,15,16,17,18,19];records=[]
 for tag,b in protocol(c.data(prefix+'stdout')):
  if tag==4:
   index,flags=struct.unpack('<IQ',b);records.append(dict(flags=flags,index=index,name=names[1][index]))
 require(records==t['tests'] and t['selected_indices']==indices and [r['index'] for r in records]==indices and all(r['flags']==0 for r in records),'Nine stack contracts zero flags')
 require(c.data(prefix+'stdin')==b''.join(struct.pack('<III',5,4,i) for i in indices)+struct.pack('<II',0,0),'Exact stack request')
 diag=c.doc('producer/diagnostic-1/scope.json');require(diag['source_digest']==FAILED and diag['test_elf_sha256']==c.sha('images/baseline-failed-tests.elf') and b'33 passed; 0 skipped; 1 failed.' in c.data('producer/diagnostic-1/stderr'),'Original failed diagnostic preserved')
 recovery=c.doc('producer/failed-source/recovery-manifest.json');require(recovery['all_recovered_hashes_match'] and recovery['original_digest']==FAILED and recovery['current_digest']==ADMISSION and recovery['original_snapshots_unchanged'] and recovery['current_three_source_files_unchanged'],'Exact failed-source recovery')
 draft=c.doc('producer/draft-metadata-only/source-state.json');require('no compilation' in draft['stage'] and draft['source']==states['draft'],'Unbuilt draft separate')
 return dict(final_tests=[34,34],named_contracts=19,stack_limit_bytes=262144,stack_contracts=9,failed_tests=[33,33],failed_diagnostic_coordinator_returncode=1,release_builds=1,release_steps=11,source_digest=ADMISSION)
