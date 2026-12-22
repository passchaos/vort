"""Describe the checked and unchecked cohorts with the primary bootstrap estimator."""
import argparse
import json
import math
from pathlib import Path
import random

ROOT=Path(__file__).resolve().parent
def gm(values):
    return math.exp(math.fsum(math.log(x) for x in values)/len(values))
def bounds(values):
    values=sorted(values);return [values[249],values[9749]]
def group(rows,seed):
    metrics=('candidate_over_base','candidate_over_ref')
    all_draws={m:[] for m in metrics}
    for row in rows:
        visits=row['accepted_visits'];n=len(visits);assert n==6
        rng=random.Random(seed+row['index']);columns={m:[math.log(v[m]) for v in visits] for m in metrics}
        drawn={m:[] for m in metrics}
        for _ in range(10000):
            indices=rng.choices(range(n),k=n)
            for m in metrics:drawn[m].append(math.exp(math.fsum(columns[m][j] for j in indices)/n))
        for m in metrics:all_draws[m].append(drawn[m])
    return {m:dict(gm=gm([row['estimates'][m]['gm'] for row in rows]),ci95=bounds([gm(point) for point in zip(*all_draws[m])])) for m in metrics}
def weakest(rows):
    row=min(rows,key=lambda r:r['estimates']['candidate_over_base']['gm'])
    return dict(index=row['index'],case=row['case'],mode=row['mode'],life=row['life'],candidate_over_base=row['estimates']['candidate_over_base'],
                candidate_over_ref=row['estimates']['candidate_over_ref'])
def main():
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('--write',action='store_true');a=parser.parse_args()
    summary=json.loads((ROOT/'summary.json').read_bytes());plan=json.loads((ROOT/'plan.json').read_bytes())
    out=dict(scope='Descriptive checksum-off group interval and weakest control intervals from the main phase. Each column resamples complete three-role visits. The registered per-control floor uses point estimates.',
             available=summary['main']['complete'],bootstrap_draws=plan['bootstrap_resamples'],decision=summary['decision'])
    if out['available']:
        rows=summary['main']['rows'];on=group(rows[:8],plan['bootstrap_seed']);off=group(rows[8:16],plan['bootstrap_seed'])
        primary=summary['main']['primary']
        assert on['candidate_over_base']==dict(gm=primary['candidate_over_base'],ci95=primary['ci95'])
        assert on['candidate_over_ref']==dict(gm=primary['candidate_over_ref'],ci95=primary['ref_ci95'])
        assert off['candidate_over_base']['gm']==summary['checksum_comparison']['off_candidate_over_base']
        out.update(checksum_on=on,checksum_off=off,weakest_off=weakest(rows[8:16]),weakest_additional=weakest(rows[16:]))
    data=(json.dumps(out,indent=2)+'\n').encode()
    dest=ROOT/'control-intervals.json'
    if a.write:dest.write_bytes(data)
    else:assert dest.read_bytes()==data
if __name__=='__main__':main()
