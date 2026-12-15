"""Pure replay of successful, SMT-rejected and failed fixed-screen windows."""
import json
import math
import re
import statistics
from functools import lru_cache

BASELINE="f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c"
CANDIDATE="05cba3cc807bd75eba90b60c71efcc5b93c8a3e0ba76bb2d0cad2dbbea828066"
REFERENCE="8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b"


def part(files,prefix):return {n[len(prefix):]:v for n,v in files.items() if n.startswith(prefix)}


def gm(values):return math.exp(statistics.mean(math.log(x) for x in values))


@lru_cache(maxsize=64)
def bootstrap(serialized):return b.bootstrap_log_mean(json.loads(serialized),0x20261214,2000)


def task(frozen,name):
    ids={'sao-full-cold':'zstd_sao_full_3_cold','sao-full-prepared':'zstd_sao_full_3_prepared','dickens-1m-prepared':'zstd_dickens_1048576_3_prepared','mozilla-full-prepared':'zstd_mozilla_full_3_prepared','nci-64k-cold':'zstd_nci_65536_19_cold','x-ray-64k-prepared':'zstd_x-ray_65536_3_prepared','xml-64k-cold':'zstd_xml_65536_19_cold'}
    candidates=[t for t in frozen['tasks'] if '_'.join((t['fixture']['codec'],t['fixture']['name'],t['fixture']['size'],str(t['fixture']['level']),t['lifecycle']))==ids[name]];s.require(len(candidates)==1,'exact frozen lifecycle task');return candidates[0]


def perf_window(files,label,frozen,candidate):
    summary=s.document(files,label+'/summary.json');match=re.fullmatch(r'(.+)-(\d+)-throughput',label);name,cpu=match[1],int(match[2]);t=task(frozen,name);cfg=frozen['config']|{'cpu':cpu};host=summary['host_before']
    s.require(summary['cpu']==cpu and summary['fixture']==t['fixture']['key'] and host==summary['host_after'] and host['logical_cpu']==cpu,'window task and stable host')
    before,after=summary['sibling_ticks_before'],summary['sibling_ticks_after'];s.require(len(before)==len(after)==8 and all(type(x) is int and x>=0 for x in before+after),'eight original SMT ticks');delta=[a-z for z,a in zip(before,after)];s.require(all(x>=0 for x in delta) and sum(delta)>0 and summary['sibling']==(cpu+8)%16 and summary['sibling_busy']==sum(delta[:3]+delta[5:])/sum(delta),'exact physical sibling qualification')
    expected={'base':{'path':frozen['probe'],'sha256':BASELINE},'trial':{'path':candidate['executable'],'sha256':CANDIDATE}};s.require(summary['probes']==expected and len(summary['paired'])==8,'matched probe identities and eight AB/BA outer rounds')
    s.require(files[label+'.exit'].strip()==b'0','window producer terminal exit');expected_files={f'pair{i}-{role}-{n}.json' for i in range(8) for role in ('base','trial') for n in range(3)};s.require({p[len(label)+1:] for p in files if p.startswith(label+'/') and p!=label+'/summary.json'}==expected_files,'all 48 fresh child records retained')
    strata=[];ratios=[];refs=[]
    for i,outer in enumerate(summary['paired']):
        s.require(outer['order']==(['base','trial'] if i%2==0 else ['trial','base']),'outer AB/BA order');selected={}
        for role in outer['order']:
            reports=[]
            for n in range(3):
                raw=s.document(files,f'{label}/pair{i}-{role}-{n}.json');report=s.parse_json(raw['stdout']);s.require(raw['exit_code']==0 and raw['probe']==report and s.sha(raw['stdout'].encode())==raw['stdout_sha256'],'child stdout/report/hash/exit binding')
                s.require(raw['argv']==['taskset','-c',str(cpu)]+b.arguments(expected[role]['path'],t,frozen['references'],cfg),'exact matched lifecycle argv');b.validate_report(report,t,frozen|{'config':cfg,'environment':host,'probe_sha256':expected[role]['sha256']},verify_files=False);reports.append(report)
            choice=b.least_delayed_child(reports);s.require(outer['child_times'][role]=={'selected':choice,'vort_median_ns':[r['summary']['vort_median_ns'] for r in reports],'combined_measured_ns':[b.child_total_ns(r) for r in reports]},'child minimum combined time only');selected[role]=reports[choice]
        base,trial=selected['base'],selected['trial'];s.require([(p['pair_id'],p['first']) for p in base['pairs']]==[(p['pair_id'],p['first']) for p in trial['pairs']],'all six inner pair identities match');strata.append({'pairs':[{'first':p['first'],'vort_ns':q['vort_ns'],'reference_ns':p['vort_ns']} for p,q in zip(base['pairs'],trial['pairs'])]});ratio=base['summary']['vort_median_ns']/trial['summary']['vort_median_ns'];ref=base['summary']['reference_median_ns']/trial['summary']['reference_median_ns'];s.require(outer['candidate_over_baseline']==ratio and outer['co_timed_libzstd']==ref,'selected complete medians');ratios.append(ratio);refs.append(ref)
    stat=bootstrap(json.dumps(strata,separators=(',',':')));s.require(summary['geomean_median_ratio']==gm(ratios) and summary['reference_ratio']==gm(refs) and summary['bootstrap']==stat,'window median GM and paired bootstrap separately replayed')
    return summary,strata



def performance(records,identities,support,benchmark,fixed_gate):
    global s,b
    s,b=support,benchmark
    files=part(records,'perf-preparation/');plan=s.document(files,'plan.json');frozen=s.document(files,'native-frozen.json');original=s.document(files,'original-fixture-manifest.json');candidate=s.document(files,'candidate.json');registry=s.document(files,'registry.json');ready=s.document(files,'ready.json');gate=plan['gate']
    s.require(plan['schema']=='vort.zstd.stream-pack-reset-seven-screen.v1' and plan['partial_screen_has_no_target_aggregate'] is True and plan['all_seven_rows_attempted'] is True and plan['no_performance_selected_retries'] is True,'predeclared complete/partial seven-row screen')
    s.require(plan['baseline_sha256']==BASELINE and plan['reference_sha256']==REFERENCE and plan['candidate']['sha256']==CANDIDATE and plan['batch_iterations']=={'65536':100,'1048576':20,'full':1} and plan['bootstrap']=={'seed':0x20261214,'resamples':2000,'target_strata':32,'scope':'four fixed target rows x eight selected outer draws; resample measured pairs within AB/BA order only'},'fixed identity/iteration/32-stratum method')
    s.require(frozen['probe_sha256']==BASELINE and frozen['references']['zstd']['version']=='1.6.0' and frozen['references']['zstd']['asm_enabled'] is True and frozen['references']['zstd']['file_sha256'][frozen['references']['zstd']['path']]==REFERENCE and frozen['fixtures']==[f for f in original['fixtures'] if f['codec']=='zstd'] and len(frozen['fixtures'])==72 and len(frozen['tasks'])==144,'same f49/default ASM reference and borrowed 72 wires')
    s.require(frozen['config']['rounds']==6 and frozen['config']['warmup']==2 and frozen['config']['children']==3 and frozen['config']['iterations']==plan['batch_iterations'] and frozen['fixed_cpu_order']==gate['cpu_choices'] and frozen['sibling_busy_max']==.01,'fixed six measured/two warm/three children lifecycle')
    s.require(s.sha(files['original-fixture-manifest.json'])==plan['original_fixture_manifest_sha256']==frozen['original_fixture_manifest_sha256'] and s.sha(files['source-preview.json'])==plan['source_preview_file_sha256'],'exact borrowed manifests/source-preview')
    s.require(candidate['executable_sha256']==CANDIDATE and candidate['source_identity']==registry['source_identity']==registry['sources']==identities and s.sha(files['source-preview.json'])==candidate['source_identity_file_sha256'],'same frozen source and exact source-preview bytes')
    expected={registry['source']+'/'+n:v for n,v in identities.items()};expected[frozen['probe']]=BASELINE;expected[candidate['executable']]=CANDIDATE;expected[frozen['references']['zstd']['path']]=REFERENCE
    for fixture in frozen['fixtures']:expected[fixture['input_path']]=fixture['input_sha256'];expected[fixture['encoded_input_path']]=fixture['encoded_sha256']
    s.require(len(expected)==3427 and registry['before_sha256']==registry['after_sha256']==registry['expected_watches']==expected and registry['all_before_after_equal'] is True and registry['final_source_frozen'] is True,'all source/108fixture/probe/library watches remain identical')
    equivalence=registry['baseline_source_equivalence'];s.require(equivalence['exit_code']==equivalence['stdout_bytes']==equivalence['stderr_bytes']==0 and registry['base_revision']==plan['base_revision']==plan['baseline_source'] and registry['production_epoch']==plan['production_epoch'],'source-equivalent f49 baseline receipts')
    s.require(ready['approval_complete'] is True and ready['cg_passed'] is True and ready['independent_cg_passed'] is True and ready['source_frozen'] is True and ready['candidate_sha256']==CANDIDATE and ready['required_stage_exits']=={n:0 for n in plan['required_stages']},'all validation and independent CG passed before sampling')
    s.require(gate==registry['gate']==fixed_gate,'unchanged fixed performance thresholds')
    s.require(s.sha(files['helpers/evidence.py'])==b.EVIDENCE_SOURCE_SHA and s.sha(files['helpers/matrix.py'])==b.MATRIX_SOURCE_SHA,'pure report/statistics helpers match actual sampler imports')
    selection=s.document(files,'selection.json');workloads=gate['pilot_targets']+gate['pilot_controls'];s.require(set(selection)==set(workloads),'all seven planned rows attempted even when unqualified/failed')
    state=s.document(files,'state.json');s.require(state['terminal'] is True and state['planned_rows']==workloads,'final terminal screen preserves seven planned rows')
    attempts={};used=set();rejected=[];failed=[];windows={};rows={};strata=[];failed_child_reports=0
    labels={n.removesuffix('/summary.json') for n in files if n.endswith('-throughput/summary.json')}
    exits={n.removesuffix('.exit') for n in files if n.endswith('-throughput.exit')}
    commands={n.removesuffix('.command.json') for n in files if n.endswith('-throughput.command.json')}
    logs={n.removesuffix('.log') for n in files if n.endswith('-throughput.log')}
    child_labels={n.split('/')[0] for n in files if re.fullmatch(r'.+-\d+-throughput/pair\d+-(?:base|trial)-\d+\.json',n)}
    for name in workloads:
        item=selection[name];s.require(type(item['producer_failed']) is bool and 1<=len(item['attempts'])<=5,'bounded attempt count and explicit failure flag');previous_failed=False
        for i,attempt in enumerate(item['attempts']):
            label=name+'-'+str(gate['cpu_choices'][i])+'-throughput';s.require(attempt['window']==label and label not in used and type(attempt['producer_exit']) is int and type(attempt['qualified']) is bool,'fixed CPU order, unique attempt and typed exit');used.add(label);attempts[label]=attempt
            s.require(label in exits and label in commands and label in logs and files[label+'.exit'].strip()==str(attempt['producer_exit']).encode(),'attempt command/log/terminal exit all retained')
            argv=s.document(files,label+'.command.json');s.require(argv==['/usr/bin/python3','-B','/tmp/vort-zstd-stream-pack-reset-20261215/perf-preparation/measure.py',str(gate['cpu_choices'][i]),name],'exact attempt producer argv')
            if attempt['producer_exit']:
                s.require(i+1==len(item['attempts']) and attempt['qualified'] is False and item['producer_failed'] is True and item['selected'] is None,'failed producer stops retries and cannot qualify');failed.append(label);previous_failed=True
                failed_child_reports+=sum(n.startswith(label+'/pair') and n.endswith('.json') for n in files)
                continue
            s.require(label in labels,'successful attempt retains complete summary');windows[label]=perf_window(files,label,frozen,candidate);qualified=windows[label][0]['sibling_busy']<=.01;s.require(attempt['qualified'] is qualified,'qualification only from raw SMT')
            if i+1<len(item['attempts']):s.require(not qualified,'no performance-selected retries')
            if not qualified:rejected.append(label)
        s.require(item['producer_failed'] is previous_failed,'producer_failed matches actual terminal exit')
        label=item['selected']
        if label is None:
            s.require(previous_failed or len(item['attempts'])==5 and all(a['qualified'] is False for a in item['attempts']),'unselected row exhausted all CPUs or failed');rows[name]={'qualified':False,'window':None,'candidate_over_baseline':None};continue
        s.require(label==item['attempts'][-1]['window'] and item['attempts'][-1]['qualified'] is True and label in windows,'first qualified CPU selected');summary,draws=windows[label];stat=summary['bootstrap'];lo,hi=stat['ci95'];rows[name]={'qualified':True,'window':label,'candidate_over_baseline':summary['geomean_median_ratio'],'conditional_throughput_ci95':[1/hi,1/lo],'paired_log_bootstrap':stat,'cpu':summary['cpu'],'sibling_busy':summary['sibling_busy']}
        if name in gate['pilot_targets']:strata.extend(draws)
    s.require(used==exits==commands==logs and labels|child_labels<=used,'all successful/SMT-rejected/failed windows retained without extras')
    # A failed producer may leave a partial summary; it is passive SHA-checked evidence.
    s.require(labels-set(failed)==set(windows),'every successful summary replayed')
    s.require(state['errors']==failed,'all failures remain declared in producer state')
    complete=not failed and all(rows[n]['qualified'] for n in workloads)
    aggregate={'complete':complete,'planned_rows':7,'adopted':False,'full144_completed':False,'rows':rows,'target_geomean':None,'control_geomean':None,'target_time_bootstrap':None,'target_throughput_ci95':None,'screen_can_advance':False,'scope':'fixed seven-row filter; complete whole/full144 3percent and all floors stillrequired'}
    if complete:
        s.require(len(strata)==32,'all four targets times eight outer strata');targets=[rows[n]['candidate_over_baseline'] for n in gate['pilot_targets']];controls=[rows[n]['candidate_over_baseline'] for n in gate['pilot_controls']];stat=bootstrap(json.dumps(strata,separators=(',',':')));lo,hi=stat['ci95'];aggregate.update(target_geomean=gm(targets),control_geomean=gm(controls),target_time_bootstrap=stat,target_throughput_ci95=[1/hi,1/lo]);aggregate['screen_can_advance']=gm(targets)>=1.03 and hi<1 and rows['sao-full-cold']['candidate_over_baseline']>=1.2 and rows['sao-full-prepared']['candidate_over_baseline']>=1.2 and min(controls)>=.98 and min(targets+controls)>=.98
    s.require(s.document(files,'aggregate.json')==aggregate,'actual complete/partial aggregate with null totals for every partial screen')
    code=1 if failed else 0 if complete else 2;phase='failed' if failed else 'complete' if complete else 'partial';s.require(state['phase']==phase and state['exit']==code and files['pilot.exit'].strip()==str(code).encode() and records['pilot-runner.exit'].strip()==str(code).encode(),'matching actual complete/partial/failed terminal receipts')
    decision='SCREEN_PASS_FULL144_REQUIRED' if aggregate['screen_can_advance'] else 'REJECT_PERFORMANCE' if complete else 'PARTIAL_SCREEN_NO_ADVANCE'
    child_count=48*len(windows)
    return {'windows_retained':len(used),'windows_verified':len(windows),'child_reports_verified':child_count,'failed_child_reports_retained':failed_child_reports,'qualified_rows':sum(r['qualified'] for r in rows.values()),'SMT_rejected_windows':rejected,'producer_failed_windows':failed,'unqualified_rows':[n for n in workloads if not rows[n]['qualified']],'target_strata':len(strata) if complete else None,'aggregate':aggregate,'decision':decision}
