"""Summarize the restored, hash-bound results for the publication overview."""
import csv
import gzip
import json
from pathlib import Path

def load(root,n):
    return json.loads((root/n).read_bytes())

def summarize(root):
    public=load(root,'tail-public/verification.json')
    with gzip.open(root/'tail-transitions/tail-traces.json.gz','rb') as f:
        sessions=json.load(f)
    by_kind=[[0]*22 for _ in range(4)]
    public_events=sum(sum(s['step_counts']) for s in sessions)
    early=[0,0,0]
    for s in sessions:
        for iteration in s['tail_counts']:
            for k,fields in enumerate(iteration):
                for i,val in enumerate(fields):
                    by_kind[k][i]+=val
        for iteration in s['tail_witness']:
            for event in iteration:
                if event['kind'] in (3,4,5):
                    early[event['kind']-3]+=1
    geo=load(root,'tail-cross/summary.json')
    cross={isa:{'baseline_public_sha256':rows['base']['public_sha256'],'candidate_public_sha256':rows['tail']['public_sha256'],'ordinary':rows['tail']['totals'],'extra_literal_tail':rows['literal_tests']['totals'],'extra_literal_pending':rows['literal_tests']['step_returns_by_literal_type'],'extra_public_sha256':rows['literal_tests']['public_sha256']} for isa,rows in sorted(geo.items())}
    frame={}
    for role in ('base','tail'):
        material=load(root,f'tail-resources/whole-{role}.json')
        frame[role]=[]
        for row in material:
            probes=row['counts'][2:]
            assert row['exit']==0 and len(probes)==2 and probes[0]==probes[1]
            frame[role].append({'input_index':row['index'],'stack_bytes':probes[0][0],'warm_alloc_calls':probes[0][1],'warm_free_calls':probes[0][2]})
    with (root/'tail-resources/stages.csv').open() as fi:
        stages=list(csv.DictReader(fi))
    resources=load(root,'tail-resources/identity.json')
    return {'baseline_git_src_tree':load(root,'tail-build.json')['src_tree'],'native_release_elf':resources['images'],'two_file_production_patch_sha256':resources['patch'],'public':public['tail'],'existing_huffman_control':public['existing_huffman_control'],'transition':{'paired_cases':len(sessions),'public_events_per_role':public_events,'complete_literal_preparations':sum(r[0] for r in by_kind),'forced_returns_after_tail_after_literal_after_match':early,'overlapping_nonterminal_moves':sum(r[3] for r in by_kind),'nonempty_same_address_trailing_moves':sum(r[5] for r in by_kind)},'cross_target':cross,'resources':{'whole_frame_painted_peaks':frame,'ordinary_4096_byte_schedules':6,'limit_bytes':262144,'highest_painted_stage_step_bytes':max(int(s['tail_max']) for s in stages if s['tail_max'])}}

def encoded(obj):
    return json.dumps(obj,indent=2,sort_keys=True,allow_nan=False)+'\n'
