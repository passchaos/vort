"""Standalone byte/receipt verification; never execute archived images or scripts."""
import argparse, hashlib, json, re, sys, tarfile
from pathlib import Path, PurePosixPath
ORIGIN='6fd8b654e688459639d51fe7bf4dd2dc5c69dcffde2878a82ccb5952228bbcc5'
GIT='d479208a8a1c7cfffbb746fd378c99365f149d938f68254447a09c130ce572d0'
RF='72ece7f42e484ae4918b617cea1afff59bc546aa94efa601beeb0c2baec9a07a'
sha=lambda b:hashlib.sha256(b).hexdigest()
def need(ok,msg):
    if not ok:raise ValueError(msg)
def safe(name):
    p=PurePosixPath(name);need(name and not p.is_absolute() and '..' not in p.parts and str(p)==name,'unsafe name')
def body(source):
    start=source.index(b'noinline fn tryDecodeGenericSplitHuffmanSequences(');at=source.index(b'{',start);level=0
    for end in range(at,len(source)):
        if source[end]==123:level+=1
        elif source[end]==125:
            level-=1
            if level==0:return source[start:end+2]
    raise ValueError('Generic body endpoint')
def verify(package):
    m=json.loads((package/'manifest.json').read_bytes());a=m['archive'];safe(a['path'])
    need(sha((package/a['path']).read_bytes())==a['sha256'] and (package/a['path']).stat().st_size==a['bytes']<64*1024*1024,'archive identity')
    data={}
    with tarfile.open(package/a['path'],'r:xz') as t:
        for member in t:
            safe(member.name);need(member.isfile() and member.name not in data,'unique regular member')
            need(member.size<64*1024*1024,'member bound');data[member.name]=t.extractfile(member).read()
    ib=data.pop('artifact-index.json');need(sha(ib)==m['index']['sha256'] and len(ib)==m['index']['bytes'],'index identity')
    need(json.loads(ib)['files']==m['files'],'index mapping')
    need(set(data)==set(m['files']) and len(data)==m['records_count'],'all payload members')
    for n,r in m['files'].items():need(len(data[n])==r['bytes'] and sha(data[n])==r['sha256'],'payload '+n)
    j=lambda n:json.loads(data[n])
    origin=j('worker/release/source-before.json');plan=j('public/plan.json');live=plan['source_states']['generic']
    need(origin['digest']==ORIGIN==m['origin_digest'] and sha(json.dumps(origin['sha256'],sort_keys=True).encode())==ORIGIN,'custom source schema digest')
    need(live['digest']==GIT==m['full_git_digest'] and sha(json.dumps({k:v for k,v in live.items() if k!='digest'},sort_keys=True).encode())==GIT,'full Git source schema digest')
    need(origin['sha256']==live['sha256'] and origin['vail_inputs']==live['dependency']['sha256'] and origin['base']==live['revision']==m['worker_head'],'two distinct provenance schemas same bytes')
    need(len(origin['sha256'])==3339 and len(origin['vail_inputs'])==18,'source/Vail counts')
    for n,h in origin['sha256'].items():need(sha(data['source/'+n])==h,'complete source '+n)
    for n,h in origin['vail_inputs'].items():need(sha(data['vail/'+n])==h,'complete Vail '+n)
    need(len([n for n in data if n.startswith('source/')])==3339 and len([n for n in data if n.startswith('vail/')])==18,'exact source member coverage')
    # All original absolute paths below are inert receipt labels. No old roots are read.
    def reject_events(event,args):
        if event.startswith(('subprocess.','ctypes.','socket.')) or event in ('os.kill','os.killpg'):raise ValueError('forbidden execution event')
        if event=='open' and args and isinstance(args[0],str):
            if any(args[0].startswith(root+'/') for root in (live['root'],live['dependency']['root'],'/tmp/vort-zstd-generic-retain-flag-public-20261217')):raise ValueError('historical path read')
    sys.addaudithook(reject_events)
    old=data['worker/generic-original-body.zig'];candidate=body(data['source/src/zstd.zig']);control=body(data['control/census-zstd.zig'])
    guard=b'        if (frame_state.retain_sequence_tables) frame_state.previous_tables = state.spec.tables();'
    need(candidate.count(guard)==1 and candidate.replace(guard,b'        frame_state.previous_tables = state.spec.tables();')==old==control,'only one nested table-retention guard')
    bv=j('worker/production-body-verification.json');need(sha(candidate)==bv['candidate_function_sha256'] and sha(old)==bv['original_function_sha256'],'production body identities')
    need(sha(data['control/census-zstd.zig'])==plan['source_states']['census']['sha256']['src/zstd.zig'],'selected Census source bytes')
    names=None
    for gate in ('baseline','skylake'):
        prefix='worker/'+gate+'/';term=j(prefix+'terminal.json');d=j(prefix+'runtime-discovery.json')
        need(term['returncode']==0 and data[prefix+'exit']==b'0\n','native terminal '+gate)
        need(term['argv']==j(prefix+'argv.json'),'native argv')
        for stream in ('stdout','stderr'):need(sha(data[prefix+stream])==term[stream+'_sha256'],'native stdio')
        need(j(prefix+'source-before.json')==j(prefix+'source-after.json')==origin,'native source before/after')
        need(j(prefix+'watches-before.json')==j(prefix+'watches-after.json'),'native watch maps')
        need(re.search(rb'22/22 tests passed',data[prefix+'stderr']) is not None,'native passed22')
        need(d['runtime_total']==d['runtime_passed']==22 and len(d['entries'])==22 and d['root_named_count']==6,'native exact discovery')
        local=[x['name'] for x in d['entries']];blob=''.join(local).encode();image=data[m['images'][gate]['member']]
        need(blob in image and sha(blob)==d['test_name_blob_sha256'] and sha(image)==d['elf_sha256']==m['images'][gate]['sha256'],'native ELF/name blob')
        need(names is None or local==names,'both native name lists');names=local
        for entry in d['entries']:
            source=data['source/'+entry['source']].decode().splitlines();line=source[entry['line']-1]
            if entry['kind']=='root_named':need(line.startswith('test "'+entry['name'].removeprefix('zstd.test.')+'"'),'named source line')
            else:need(re.match(r'^test\s*\{',line) is not None,'anonymous source line')
    p='worker/wasm-round-01/';w=j(p+'terminal.json');wasm=data[m['images']['wasi']['member']]
    need(w['exit_code']==w['child_returncode']==w['runtime_exit_code']==0 and data[p+'exit']==b'0\n','WASI actual terminal')
    need(w['compiled_tests']==w['ran_tests']==w['passed_tests']==22 and w['skipped_tests']==w['failed_tests']==w['unknown_tests']==0,'WASI22/22/0skip')
    need(w['argv']==j(p+'argv.json') and w['native_names_match'] is True,'WASI argv/name reconciliation')
    need(w['compiled_runtime_names']==names and len(w['runtime_statuses'])==22 and all(r['status']=='passed' for r in w['runtime_statuses']),'WASI exact runtime names')
    need([r['name'] for r in w['runtime_statuses']]==names and [r['index'] for r in w['runtime_statuses']]==list(range(1,23)),'WASI ordered statuses')
    need(wasm[:8]==b'\0asm\x01\0\0\0' and ''.join(names).encode() in wasm,'WASM image/names')
    wr=w['runtime_gate']['results'][0];need(wr['exit_code']==0 and sha(wasm)==wr['wasm_sha256']==m['images']['wasi']['sha256'],'WASI binary SHA')
    need(j(p+'source-before.json')==j(p+'source-after.json')==origin and j(p+'external-before.json')==j(p+'external-after.json'),'WASI identities')
    for stream in ('stdout','stderr'):need(sha(data[p+stream])==w[stream+'_sha256'],'WASI stdio')
    r=j('worker/release/terminal.json');need(r['argv']==j('worker/release/argv.json'),'RF argv');rf=data[m['images']['generic']['member']]
    need(r['exit_code']==r['child_returncode']==0 and r['release_build_invocations']==1 and r['build_steps']==dict(succeeded=11,total=11),'unique RF11/11')
    need(len(rf)==10276592 and sha(rf)==RF==r['image']['sha256'],'RF actual bytes')
    need(j('worker/release/source-after.json')==origin and j('worker/release/external-before.json')==j('worker/release/external-after.json'),'RF identities')
    for stream in ('stdout','stderr'):need(sha(data['worker/release/'+stream])==r[stream+'_sha256'],'RF stdio')
    need(r['source_digest']==ORIGIN and r['source_binding']['source_head']==origin['base'],'RF source binding')
    for role in ('main','census','generic'):need(sha(data[m['images'][role]['member']])==plan['probes'][role]['sha256'],'included public role image '+role)
    post=j('public/post/summary.json');need(post['actual_returncode']==0 and post['complete'] and post['total_new_reports']==156,'public reconciliation')
    need(post['origin_build_digest']==ORIGIN and post['live_git_digest']==GIT and post['origin_live_fullbytes_equal'],'post two-source-schemas')
    total=0;schemas={};short_totals=[];diag_totals={}
    for stage,count in [('normal',144),('short',6),('repeated',6)]:
        receipt=j('public/'+stage+'-public.json');term=j('public/'+stage+'-public-terminal.json')
        need(term['returncode']==0 and term['waited_terminal'] and term['old_scope_execution_count']==0 and term['foreign_signals_sent']==0,'public stage actual terminal')
        need(term['receipt_sha256']==sha(data['public/'+stage+'-public.json']) and receipt['report_count']==count and receipt['complete'] and receipt['expected_error'] is None,'public receipt count/hash')
        need(term['plan_sha256']==sha(data['public/plan.json']) if 'plan_sha256' in term else receipt['plan_sha256']==sha(data['public/plan.json']),'public plan hash')
        before=data['public/'+stage+'-before.json'];after=data['public/'+stage+'-after.json']
        need(before==after and sha(before)==term['before_sha256']==term['after_sha256'],'public stage before/after')
        for stream in ('stdout','stderr'):need(sha(data['public/'+stage+'.'+stream])==term[stream+'_sha256'],'public stage stdio')
        actual={n.removeprefix('public/') for n in data if n.startswith('public/'+stage+'-public/') and n.endswith('.json')}
        need(actual==set(receipt['reports']) and len(actual)==count,'exact new stage reports')
        for key in sorted(actual):
            raw=j('public/'+key);need(raw['returncode']==0 and raw['stdout_sha256']==sha(raw['stdout'].encode()) and not raw['stderr'],'public child actual0/stdout')
            need(sha(data['public/'+key])==receipt['reports'][key]==post['reports'][key]['sha256'],'public raw hashes')
            report=json.loads(raw['stdout']);condition=raw['condition'];role=key.split('/')[1];schemas[report['schema']]=schemas.get(report['schema'],0)+1
            need(report['schema']=='vort.decode-compare.v1' and report['codec']=='zstd' and report['reference_version']=='1.6.0','actual single report schema/version')
            need(report['iterations']==1 and report['warmup']==0 and report['rounds']==(6 if stage=='short' else 2),'public native budget')
            life=report['lifecycle'];prime=1 if life=='prepared' else 0;calls=report['rounds']+prime
            need(condition['native_lifecycle']==life and condition['declared_native_prime']==prime and condition['additional_native_prime']==0 and condition['total_vort_decodes']==calls,'condition prime budget')
            need(condition==post['reports'][key]['condition'],'post condition identity')
            if stage=='short':need(life=='prepared' and calls==7,'short7');short_totals.append(calls)
            if stage=='repeated':need(calls==(2 if life=='cold' else 3),'diagnostic2/3');diag_totals[life]=calls
            need(all(report['validation'][k] is True for k in ('every_iteration_count','full_output_per_batch','guards_per_batch','input_unchanged_per_batch')),'recorded full validation')
            need(report['validation']['prepared_priming']==bool(prime) and report['alignment']['guard_bytes']==64,'guards/prime')
            prov=report['provenance'];need(prov['executable_sha256']==plan['probes'][role]['sha256'] and prov['cpu_affinity']=='0','public included image/CPU')
            expected=['taskset','-c','0',plan['probes'][role]['path'],'--codec','zstd','--input',report['input_path'],'--encoded-input',report['encoded_input_path'],'--iterations','1','--rounds',str(report['rounds']),'--warmup','0','--lifecycle',life,'--reference',report['reference_paths'][0]]
            need(raw['argv']==expected and len(report['pairs'])==report['rounds'],'exact native argv/pairs')
            if stage=='repeated':
                need(report['input_sha256']==sha(data['diagnostic/repeated.plain']) and report['encoded_sha256']==sha(data['diagnostic/repeated.wire']),'included diagnostic bytes')
            else:
                f=plan['fixture_reference'];need(report['input_sha256']==f[report['input_path']]['sha256'] and report['encoded_sha256']==f[report['encoded_input_path']]['sha256'],'omitted fixture identity receipts')
            total+=1
        need(receipt['timing_eligible'] is False and term['timing_eligible'] is False,'all public durations ineligible')
    need(total==156 and schemas=={'vort.decode-compare.v1':156} and short_totals==[7]*6 and diag_totals==dict(cold=2,prepared=3),'public functional total')
    pt=j('public/post/reconcile-terminal.json');need(pt['returncode']==0 if 'returncode' in pt else pt['exit_code']==0,'post actual terminal')
    need(pt['summary_sha256']==sha(data['public/post/summary.json']),'post summary receipt')
    for stream in ('stdout','stderr'):need(pt[stream+'_sha256']==sha(data['public/post/reconcile.'+stream]),'post stdio receipt')
    need(post['adopted'] is False and post['industry_best_proven'] is False and post['all_durations_eligible'] is False,'no adoption/gain')
    need(m['full_gate_completed'] is False and m['adopted'] is False and m['gain_proven'] is False,'full gate remains pending')
    return dict(schema='vort.generic-retain-functional-verification.v1',verified=True,payload_records=len(data),complete_source_files=3339,complete_vail_files=18,origin_build_digest=ORIGIN,full_git_digest=GIT,provenance_schemas=2,full_source_bytes_equal=True,production_single_nested_guard=True,native_baseline_passed=22,native_skylake_passed=22,WASI_passed=22,WASI_skipped=0,RF_bytes=10276592,RF_sha256=RF,public_reports=156,public_schema_counts=schemas,short_total_decodes=7,diagnostic_total_decodes=dict(cold=2,prepared=3),all_durations_eligible=False,native_execution=False,decoder_rerun=False,full_gate_completed=False,adopted=False,gain_proven=False,timing_supplement_complete=False,omitted_bytes_not_revalidated=m['omitted_bytes'])
if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--package',type=Path,default=Path(__file__).resolve().parent);p.add_argument('--output',type=Path);a=p.parse_args();text=json.dumps(verify(a.package),indent=2,sort_keys=True)+'\n'
    if a.output:a.output.write_text(text)
    print(text,end='')
