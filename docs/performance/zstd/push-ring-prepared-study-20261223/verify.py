"""Verify all original bytes and replay the independent paired analysis; native decoder replay is optional."""
import argparse
import csv
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from materialize import Assets, HERE, checked, safe, siblings_at


def validate_package():
    manifest=HERE/'SHA256SUMS'
    if manifest.is_file():
        for line in manifest.read_text().splitlines():
            digest,name=line.split('  ',1)
            checked((HERE/safe(name)).read_bytes(),digest,name)


def run(siblings, scratch, replay):
    validate_package()
    assets=Assets(siblings,scratch)
    for dep in assets.spec['published_dependencies']:
        assets.dependency(dep)
    original=scratch/'original'
    count=assets.export('original',original)
    prior=scratch/'ring-inputs'
    prior.mkdir()
    assets.prior_inputs(prior)
    env=dict(os.environ,TMPDIR=str(scratch))
    command=[sys.executable,'-B',str(original/'verify.py'),'--prior',str(prior)]
    if replay:
        command.append('--replay')
    check=subprocess.check_output(command,env=env,text=True).strip()
    fixed=json.loads((HERE/'results.json').read_bytes())
    comparison=json.loads((original/'summary.json').read_bytes())
    assert fixed['status']=='sealed' and fixed['first_pass_acceptance'] is False
    assert fixed['main']['qualified']==96 and fixed['confirmation']['qualified']==32
    assert fixed['first_pass_below_floor']==fixed['confirmation_flagged_still_below_floor']==[5,11]
    assert fixed['primary']==comparison['main']['primary']
    assert fixed['memory_lifecycles']==fixed['second_frames_without_new_events']==64
    assert [row['index'] for row in comparison['long_confirmation']['rows']]==[0,4,5,11]
    rejected={}
    rows=list(csv.DictReader(io.StringIO((HERE/'rows.csv').read_text())))
    assert len(rows)==20
    for i in (5,11):
        row=next(r for r in rows if int(r['index'])==i and r['phase']=='confirm')
        interval=[float(row['candidate_over_base_ci95_lo']),float(row['candidate_over_base_ci95_hi'])]
        assert interval[1]<.98
        rejected[str(i)]={'candidate_over_base':float(row['candidate_over_base']),'ci95':interval}
    return dict(original_manifest_entries=count,original_manifest_sha256=assets.spec['original_manifest_sha256'],
                original_files_including_manifest=count+1,exact_fixtures=8,qualified_main=96,qualified_confirmation=32,
                observed_timed_frames=fixed['main']['decode_frames']+fixed['confirmation']['decode_frames'],
                reproduced_statistics=fixed['primary'],first_pass_acceptance=False,
                independent_rejected_controls=rejected,allocator_lifecycles=64,
                reexecuted_native_clock_conditions=(64 if replay else 0),
                reexecuted_native_allocation_lifecycles=(64 if replay else 0),verifier=check)


if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('--siblings',type=Path)
    parser.add_argument('--scratch',type=Path)
    parser.add_argument('--replay',action='store_true',help='execute the original x86-64 Linux decoder and allocator images for functional comparison')
    args=parser.parse_args()
    with tempfile.TemporaryDirectory(dir=args.scratch) as temp:
        result=run(siblings_at(args.siblings),Path(temp),args.replay)
    print(json.dumps(result,indent=2))
