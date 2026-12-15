"""In-memory semantic mutations, including valid partial-screen controls."""
import copy
import json
import re


def negative_tests(blobs,result,verify,s):
    root='records/' if 'records/codegen.json' in blobs else '';cases=[]
    def j(label,path,mutate,source=blobs):
        data=dict(source);s.change_json(data,root+path,mutate);s.reseal(data);cases.append((label,lambda:verify(data)))
    def value(label,path,mutate):
        data=dict(blobs);before=data[root+path];data[root+path]=mutate(before);s.require(data[root+path]!=before,'negative mutation changed bytes');s.reseal(data);cases.append((label,lambda:verify(data)))
    def child(label,path,mutate):
        def change(raw):
            mutate(raw['probe']);raw['stdout']=json.dumps(raw['probe'],sort_keys=True);raw['stdout_sha256']=s.sha(raw['stdout'].encode())
        j(label,path,change)
    selection=s.document(blobs,root+'perf-preparation/selection.json');cold=selection['sao-full-cold'];successful=[a['window'] for item in selection.values() for a in item['attempts'] if a['producer_exit']==0];label=cold['selected'] or (successful[0] if successful else None);p='perf-preparation/'+label+'/' if label else None
    value('source-patch-offset','full-source.patch',lambda x:re.sub(rb'@@ -(\d+)',lambda m:b'@@ -'+str(int(m[1])+1).encode(),x,count=1))
    value('source-preimage','source-before/src/zstd.zig',lambda x:x.replace(b'const std',b'const bad',1))
    value('previous-GPR-control','previous-gpr-source.zig',lambda x:x.replace(b'%%xmm6',b'%%xmm7',1))
    j('instruction-bytes','candidate-instructions.json',lambda v:v[0].update(bytes='54'))
    j('eight-packing-opcode','candidate-instructions.json',lambda v:next(r for r in v if r['op']=='pinsrb').update(op='pinsrw'))
    j('GPR-refill-dead-register','candidate-instructions.json',lambda v:next(r for i,r in enumerate(v) if i and v[i-1]['op']=='bsf').update(operands='rax,rdx'))
    j('CG-pass-falsified','cg-screen.json',lambda v:v.update(failed_checks=['whole']))
    j('whole-stack-count','codegen.json',lambda v:v['candidate']['complete_operation'].update(stack_references=0))
    j('PXOR-placement-claim','independent-cg-audit.json',lambda v:v['four_PXOR_pcs'].__setitem__(0,'0x12b26cd'))
    j('PXOR-opcode','candidate-instructions.json',lambda v:next(r for r in v if r['op']=='pxor').update(op='xorps'))
    j('five-phase-byte-identity','independent-cg-audit.json',lambda v:v.update(five_machine_bytes_equal_to_previous_GPR_control=False))
    j('refill-transfer-claim','independent-cg-audit.json',lambda v:v.update(GP_XMM_refill_transfers_per_batch=4))
    value('missing-validation-exit','inplace-control.exit',lambda x:b'')
    j('source-watch-identity','perf-preparation/registry.json',lambda v:v['after_sha256'].update({next(iter(v['after_sha256'])):'0'*64}))
    j('ready-without-CG','perf-preparation/ready.json',lambda v:v.update(independent_cg_passed=False))
    if p:
        child('child-warmup-dropped',p+'pair0-base-0.json',lambda v:v.update(warmup_pairs=v['warmup_pairs'][1:]))
        child('child-reference-mixed',p+'pair0-trial-0.json',lambda v:v.update(reference_version='1.5.7'))
        child('child-measured-duration',p+'pair0-base-0.json',lambda v:v['pairs'][0].update(vort_ns=0))
        j('minimum-ratio-child-selection',p+'summary.json',lambda v:v['paired'][0]['child_times']['base'].update(selected=(v['paired'][0]['child_times']['base']['selected']+1)%3))
        j('ABBA-order',p+'summary.json',lambda v:v['paired'][0].update(order=['trial','base']))
        j('SMT-tick-value',p+'summary.json',lambda v:v['sibling_ticks_after'].__setitem__(0,v['sibling_ticks_after'][0]+1))
    rejected_attempts=[a['window'] for a in cold['attempts'] if not a['qualified']]
    if rejected_attempts and cold['selected']:j('qualified-window-replaced','perf-preparation/selection.json',lambda v:v['sao-full-cold'].update(selected=rejected_attempts[0]))
    if p:j('bootstrap-CI',p+'summary.json',lambda v:v['bootstrap'].update(ci95=[.9,.99]))
    j('performance-target-relaxed','perf-preparation/plan.json',lambda v:v['gate'].update(target_geomean_min=.95))
    j('advance-despite-regression','perf-preparation/aggregate.json',lambda v:v.update(screen_can_advance=not v['screen_can_advance']))
    j('full144-claim','perf-preparation/aggregate.json',lambda v:v.update(full144_completed=True))
    j('published-decision-promotion','decision.json',lambda v:v.update(decision='ADOPT'))
    published=copy.deepcopy(result);published['decision']='ADOPT';cases.append(('published-positive-adoption',lambda:s.check_result(result,published)))
    wrapper={'result':result,'negative_tests':{'all_rejected':True}};cases.append(('published-negative-check-shape',lambda:s.check_result(wrapper,result)))

    # Derive two internally consistent terminal partial controls entirely in memory.
    # This never changes the producer or the archive, and retains every child.
    controls=[]
    def partial_control(failed,row):
        data=dict(blobs);sel=copy.deepcopy(selection);label=sel[row]['selected'];attempt=sel[row]['attempts'][-1]
        if not failed:
            s.require(len(sel[row]['attempts'])==5,'partial exhaustion control has all five original CPU attempts')
            summary=s.document(data,root+'perf-preparation/'+label+'/summary.json');before=summary['sibling_ticks_before'];after=summary['sibling_ticks_after'];after[0]+=sum(a-z for z,a in zip(before,after));delta=[a-z for z,a in zip(before,after)];summary['sibling_busy']=sum(delta[:3]+delta[5:])/sum(delta);data[root+'perf-preparation/'+label+'/summary.json']=json.dumps(summary).encode()
        attempt.update(qualified=False,producer_exit=1 if failed else 0);sel[row].update(selected=None,producer_failed=failed);data[root+'perf-preparation/selection.json']=json.dumps(sel).encode()
        if failed:data[root+'perf-preparation/'+label+'.exit']=b'1\n'
        aggregate=s.document(data,root+'perf-preparation/aggregate.json');aggregate.update(complete=False,target_geomean=None,control_geomean=None,target_time_bootstrap=None,target_throughput_ci95=None,screen_can_advance=False);aggregate['rows'][row]={'qualified':False,'window':None,'candidate_over_baseline':None};data[root+'perf-preparation/aggregate.json']=json.dumps(aggregate).encode()
        code=1 if failed else 2;state=s.document(data,root+'perf-preparation/state.json');state.update(phase='failed' if failed else 'partial',terminal=True,exit=code,errors=[label] if failed else []);data[root+'perf-preparation/state.json']=json.dumps(state).encode()
        for path in ['perf-preparation/pilot.exit','pilot-runner.exit']:data[root+path]=str(code).encode()+b'\n'
        post=s.document(data,root+'source-after-screen.json');post.update(pilot_exit=code,runner_exit=code);data[root+'source-after-screen.json']=json.dumps(post).encode()
        decision=s.document(data,root+'decision.json');decision.update(decision='PARTIAL_SCREEN_NO_ADVANCE',complete_screen=False,qualified_rows=6,target_geomean=None,control_geomean=None,target_throughput_ci95=None,SMT_rejected_windows=decision['SMT_rejected_windows']+(0 if failed else 1),measured_pairs=None if failed else decision['measured_pairs'],warmup_pairs=None if failed else decision['warmup_pairs'])
        if row=='sao-full-cold':decision['SAO_cold']=None
        if row=='sao-full-prepared':decision['SAO_prepared']=None
        if row in ('nci-64k-cold','x-ray-64k-prepared','xml-64k-cold'):decision['weakest_control']=None
        data[root+'decision.json']=json.dumps(decision).encode();s.reseal(data)
        observed=verify(data);s.require(observed['performance']['aggregate']['complete'] is False and observed['decision']=='PARTIAL_SCREEN_NO_ADVANCE' and observed['performance']['aggregate']['target_time_bootstrap'] is None,'valid terminal partial control accepted without target aggregates')
        controls.append({'case':'valid-producer-failure' if failed else 'valid-five-CPU-exhaustion','accepted':True,'qualified_rows':6,'aggregate_totals_null':True,'all_children_retained':True})
        return data
    exhaustive=[row for row,item in selection.items() if item['selected'] and len(item['attempts'])==5 and not item['producer_failed']]
    selected=[row for row,item in selection.items() if item['selected']]
    if result['performance']['aggregate']['complete']:
        partial=partial_control(False,exhaustive[0]) if exhaustive else partial_control(True,selected[0])
        failure_row='mozilla-full-prepared' if 'mozilla-full-prepared' in selected else selected[0]
        failure=partial_control(True,failure_row)
    else:
        partial=failure=blobs;failure_row=next((row for row,item in selection.items() if item['producer_failed']),None)
        controls.append({'case':'archived-terminal-partial','accepted':True,'qualified_rows':result['performance']['qualified_rows'],'aggregate_totals_null':True,'all_children_retained':True})
    j('partial-target-GM-claim','perf-preparation/aggregate.json',lambda v:v.update(target_geomean=1.1),partial)
    j('partial-control-GM-claim','perf-preparation/aggregate.json',lambda v:v.update(control_geomean=1.1),partial)
    j('partial-target-bootstrap-claim','perf-preparation/aggregate.json',lambda v:v.update(target_time_bootstrap={'ci95':[.9,.99]}),partial)
    j('partial-screen-promotion','perf-preparation/aggregate.json',lambda v:v.update(screen_can_advance=True),partial)
    if failure_row:
        failed_label=selection[failure_row]['attempts'][-1]['window']
        j('failed-row-selection','perf-preparation/selection.json',lambda v:v[failure_row].update(selected=failed_label),failure)
    rejected=[]
    for label,run in cases:
        try:run()
        except (ValueError,KeyError,TypeError,IndexError,StopIteration) as error:rejected.append({'case':label,'rejected':True,'reason':str(error)})
        else:raise ValueError('negative semantic mutation accepted: '+label)
    return {'all_rejected':True,'semantic_mutations':len(rejected),'cases':rejected,'partial_controls':controls}
