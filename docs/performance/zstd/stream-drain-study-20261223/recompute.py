"""Recheck every native public transition and classify attribution by actual progress."""
import collections
import gzip
import json
import statistics
import subprocess
import sys
from shared import CLOCK, checked, sha

CASES=['dickens-1m','dickens-full','ooffice-1m','ooffice-full','mr-slice','mozilla-slice','reymont-slice','samba-slice']
SWEEP=[*CASES[:4],'mozilla-slice']
CAPS=['4096','16384','65536','frame']


def load(path):
    return json.loads(path.read_bytes())


def native(folder,public,images):
    catalog=public.metadata(CLOCK,'index.json')['fixtures']
    clock=public.metadata(CLOCK,'plan.json')['rows'][:8]
    registries=[];cal=[];ordinary={};sweep={}
    for prefix in ('','sweep-'):
        identity=load(folder/(prefix+'identity.json'))
        assert identity['images']=={k:sha(images[k]) for k in ('vort','libzstd')}
        assert identity['cpu']==[7] and identity['source']==sha((folder/'calls.c').read_bytes()) and identity['observer']==sha((folder/'calls.so').read_bytes())
        assert identity['ref_revision']==public.metadata(CLOCK,'fixture-pairs.json')['source']
        assert identity['fields']==['kind','input','output','done','instructions','enabled_ns','running_ns']
        # Also reproduce the independent producer's every group, count, sum and shape hash.
        argv=[sys.executable,'-I','-B',folder/'study.py']+(['--sweep'] if prefix else [])
        subprocess.run(argv,check=True,stdout=subprocess.DEVNULL,cwd=folder)
        logged=load(folder/(prefix+'results.json'))
        raw=json.loads(gzip.decompress((folder/(prefix+'calls.json.gz')).read_bytes()))
        keys=[f'{k}-{c}' for k in SWEEP for c in CAPS] if prefix else CASES
        assert list(identity['cases'])==keys
        order=[(e,k,r) for e in (0,1) for k in (keys if not e else keys[::-1]) for r in (('vort','libzstd') if not e else ('libzstd','vort'))]
        assert len(logged)==len(order)==len(raw)
        matched={};ratios=collections.defaultdict(list);shares=collections.defaultdict(list);calibration=collections.Counter()
        windows=collections.Counter()
        for visit,table,expected in zip(raw,logged,order):
            epoch,k,role=expected
            assert tuple(visit[x] for x in ('epoch','case','role'))==expected==tuple(table[x] for x in ('epoch','case','role'))
            fx=identity['cases'][k];case=fx['pair'];c=catalog['on-'+case]
            assert (fx['wire_sha'],fx['raw_sha'],fx['size'],fx['wire_bytes'])==(c['wire_sha256'],c['plain_sha256'],c['plain_bytes'],c['wire_bytes'])
            op=clock[CASES.index(case)]
            assert op['case']==fx['case']=='on-'+case and fx['input_chunk']==op['ic'] and fx['checksum'] is True
            if prefix:
                original=registries[0][0]['cases'][case]
                assert {f:v for f,v in fx.items() if f!='output_chunk'}=={f:v for f,v in original.items() if f!='output_chunk'}
                cap=k[len(case)+1:]
                assert cap in CAPS and fx['output_chunk']==(fx['size'] if cap=='frame' else int(cap))
            else:assert fx['output_chunk']==op['oc']
            rows=visit['calls'];assert len(rows)>65
            assert all(len(r)==7 and all(type(i)==int and i>=0 for i in r) and r[4]>0 and r[5]==r[6]>0 for r in rows)
            assert all(r[:4]==[0,0,0,0] for r in rows[:64])
            calibration.update(r[4] for r in rows[:64])
            active=rows[64:];assert active[0][:4]==[1,0,0,0]
            steps=active[1:-1] if role=='vort' else active[1:]
            if role=='vort':assert active[-1][:4]==[3,0,0,0]
            assert all(r[0]==2 and r[3]==int(i==len(steps)-1) for i,r in enumerate(steps))
            current=[r[1:4] for r in steps];assert matched.setdefault(k,current)==current
            ip=opos=0
            for _,used,made,done,*_ in steps:
                assert (used or made or done) and used<=min(fx['wire_bytes']-ip,fx['input_chunk']-ip%fx['input_chunk'])
                assert made<=min(fx['size']-opos,fx['output_chunk']-opos%fx['output_chunk'])
                ip+=used;opos+=made
            assert ip==fx['wire_bytes'] and opos==fx['size']
            drains=[r for r in steps if r[1]==0 and r[2]>0]
            inst=sum(r[4] for r in active); share=100*sum(r[4] for r in drains)/inst
            assert inst==table['total_instructions'] and share==table['output_only_instructions_pct']
            assert 100*sum(r[2] for r in drains)/opos==table['output_only_plain_pct']
            windows.update(r[0] for r in rows)
            ratios[k,role].append(inst);shares[k,role].append(share)
        assert list(calibration)==[25]
        m=statistics.mean
        for k in keys:
            a,b=m(ratios[k,'vort']),m(ratios[k,'libzstd'])
            fx=identity['cases'][k]
            row=dict(input_offer=fx['input_chunk'],output_offer=fx['output_chunk'],plaintext_bytes=fx['size'],wire_bytes=fx['wire_bytes'],
                     output_only_plain_percent=100*sum(made for used,made,_ in matched[k] if used==0)/fx['size'],
                     vort_raw_instructions=a,libzstd_raw_instructions=b,vort_over_libzstd=a/b,
                     vort_drain_instruction_percent=m(shares[k,'vort']),libzstd_drain_instruction_percent=m(shares[k,'libzstd']),
                     public_steps_per_frame=len(matched[k]))
            (sweep if prefix else ordinary)[k]=row
        cal.append(dict(conditions=len(keys),visits=len(raw),empty_windows=windows[0],empty_window_instructions=25,
                        reset_windows=windows[1],step_windows=windows[2],finish_windows=windows[3]))
        registries.append((identity,raw))
    ends={}
    for k in SWEEP:
        small=sweep[k+'-4096'];frame=sweep[k+'-frame']
        ends[k]=dict(vort_instruction_reduction_percent=100*(1-frame['vort_raw_instructions']/small['vort_raw_instructions']),
                     frame_capacity_vort_over_libzstd=frame['vort_over_libzstd'])
    return dict(native_registered=ordinary,fixed_input_sweep=sweep,sweep_endpoints=ends,native_window_counts=cal),registries


def go_summary(run):
    all_=run['pooled'];d=all_['classes']['read_no_pull_output'];taking=all_['classes']['read_input_taken']
    assert all_['total']['multiplexed_intervals']==0 and run['measured_repeats']==24
    assert all(x['raw_instructions_per_call_min']==x['raw_instructions_per_call_max']==39 and x['samples']==768 for x in all_['calibration'].values())
    return dict(returns=all_['total']['calls'],instructions=all_['total']['instructions'],
                no_underlying_call_output_reads=d['calls'],no_pull_bytes=d['output_bytes'],
                no_pull_instructions=d['instructions'],no_pull_output_percent=100*d['output_byte_share'],
                no_pull_instruction_percent=100*d['instruction_share'],input_taking_reads=taking['calls'],
                input_taking_instruction_percent=100*taking['instruction_share'],all_underlying_reads=all_['total']['underlying_pulls'],
                nonempty_underlying_reads=all_['total']['nonempty_pulls'],underlying_pulls_per_input_taking_read=all_['input_taking_read_pulls']['average'],
                empty_windows=sum(c['samples'] for c in all_['calibration'].values()),empty_window_instructions=39)
