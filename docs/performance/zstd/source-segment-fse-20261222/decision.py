"""Derive the primary decision and the independent long-batch checks from complete row sets."""
import csv
import json

def result(clock, long_batch):
    load = lambda p: json.loads(p.read_bytes())
    def read_run(path):
        phases = load(path/'completed-phases.json')
        summary = load(path/'summary.json')
        with (path/'per-row.csv').open() as src:
            rows = {r['condition']:r for r in csv.DictReader(src)}
        attempts = sum(n[0] for n in summary['counts'].values())
        children = sum(n[2] for n in summary['counts'].values())
        assert children == 2*attempts and not summary['incomplete'] and summary['sampled']==summary['planned']
        return rows,summary,dict(phases=phases['phases'],rows=len(rows),qualified_slots=summary['sampled'],
                                 attempted_pairs=attempts,child_reports=children,rejected_pairs=attempts-summary['sampled'])
    rows,summary,primary=read_run(clock)
    xr,xs,confirmation=read_run(long_batch)
    groups=summary['groups']
    target='dickens.65536.L3.cap65536-staging'
    guards=[k for k,r in rows.items() if r['group']=='history']
    primary.update(primary_group_pass={k:groups[k]['direct'][0]>=1.03 and groups[k]['direct'][1]>1.0
                                       for k in ('original-64k','independent-offset')},
                   dickens_pass=float(rows[target]['direct'])>=1.20,history_pass=all(float(rows[k]['direct'])>=.98 for k in guards),
                   below_floor=summary['below_floor'])
    reg=load(long_batch/'registration.json')['groups']
    confirmation.update(original_flagged={k:float(xr[k]['direct']) for k in reg['below-floor']},
                        all_fixed_controls_pass=all(float(xr[k]['direct'])>=.98 for k in reg['fixed-anchors']),
                        dickens_anchor_pass=float(xr[target]['direct'])>=1.20,below_floor=xs['below_floor'])
    ok=all(primary['primary_group_pass'].values()) and primary['dickens_pass'] and primary['history_pass']
    ok=ok and all(confirmation[k] for k in ('all_fixed_controls_pass','dickens_anchor_pass')) and not confirmation['below_floor']
    return {'base':'f48ce57ea4dc59a4d22bde23fb50b1183c8e4dc8','candidate_patch':'513226c086f8eeebcfe90b098d1d73a3a5bbb448a413cda796700fa773e04027',
            'meets_primary_and_confirmation_release_conditions':ok,'primary':primary,'confirmation':confirmation}
