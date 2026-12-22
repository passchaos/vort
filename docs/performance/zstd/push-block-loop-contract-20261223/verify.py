"""Restore the tested images, verify source and cost, and optionally execute the public test binaries."""
import argparse
import csv
import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import statistics
import subprocess
import sys
import tarfile
import tempfile

here = Path(__file__).resolve().parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--repo', type=Path, help='Vort checkout containing the published history comparator')
parser.add_argument('--scratch', type=Path)
parser.add_argument('--replay', action='store_true')
opt=parser.parse_args()
repo=opt.repo or Path(subprocess.check_output(['git','-C',here,'rev-parse','--show-toplevel'],text=True).strip())
ring=repo/'docs/performance/zstd/push-owned-history-screen-20261222'
def sha(data):return hashlib.sha256(data).hexdigest()
def read(path):return json.loads(path.read_bytes())
def unpack(archive, stage, expected):
    with tarfile.open(archive) as t:
        names=t.getnames()
        assert len(names)==len(set(names)) and set(names)==set(expected)
        for m in t:
            name=Path(m.name)
            assert not name.is_absolute() and '..' not in name.parts and m.isfile()
            out=stage/name;out.parent.mkdir(parents=True,exist_ok=True)
            data=t.extractfile(m).read()
            assert sha(data)==expected[m.name]
            out.write_bytes(data)

def check_tree(stage,source):
    objects=stage/'objects';objects.mkdir()
    common=subprocess.check_output(['git','-C',repo,'rev-parse','--path-format=absolute','--git-common-dir'],text=True).strip()
    env=dict(os.environ,GIT_INDEX_FILE=str(stage/'index'),GIT_OBJECT_DIRECTORY=str(objects),GIT_ALTERNATE_OBJECT_DIRECTORIES=str(Path(common)/'objects'))
    def git(*args,raw=None):
        return subprocess.check_output(['git','-C',repo,*args],env=env,input=raw).decode().strip()
    assert git('rev-parse',source['base']+':src')==source['base_src']
    patch=gzip.decompress((here/'combined.patch.gz').read_bytes())
    assert sha(patch)==source['patch_sha256'] and patch.count(b'diff --git a/src/')==len(source['paths'])==5
    git('read-tree',source['base'])
    git('apply','--cached','--whitespace=error','-',raw=patch)
    assert git('diff','--cached','--name-only',source['base']).splitlines()==source['paths']
    assert git('rev-parse',git('write-tree')+':src')==source['candidate_src']

def check_pmu(p):
    plan=read(p/'plan.json');samples=read(p/'pmu.json')
    series={};dimensions={}
    assert len(samples)==96 and len(plan['rows'])==16
    for rec in samples:
        idx,role=rec['row'],rec['role']
        key=(idx,rec['epoch'],role)
        assert key not in series and role in plan['roles'] and len(rec['samples'])==3
        frame=[]
        for obs in rec['samples']:
            assert obs['result']==obs['ns']==obs['cpu_ns']==0 and obs['enabled']==obs['running']>0 and obs['instructions']>0
            dims=tuple(obs[k] for k in ('read','written','steps','live','peak'))
            assert dims==dimensions.setdefault(idx,dims)
            frame.append(obs['instructions'])
        series[key]=frame
    assert len(dimensions)==16
    ratios=[]
    with (here/'instructions.csv').open(newline='') as csv_file:
        rows=list(csv.DictReader(csv_file))
    assert len(rows)==len(plan['rows'])==16
    for idx in range(16):
        med={role:statistics.median(series[idx,0,role]+series[idx,1,role]) for role in plan['roles']}
        rec=rows[idx]; origin=plan['rows'][idx]
        assert all(rec[k]==origin[k] for k in ('case','mode','life'))
        assert int(rec['input_chunk'])==origin['ic'] and int(rec['output_chunk'])==origin['oc']
        assert all(float(rec[k])==med[role] for k,role in [('baseline_instructions','base'),('prepared_instructions','prepared'),('block_loop_instructions','loop')])
        assert rec['loop_div_baseline']==format(med['loop']/med['base'],'.7f')
        assert rec['loop_div_prepared']==format(med['loop']/med['prepared'],'.7f')
        ratios.append(med['loop']/med['prepared'])
    return dict(visits=len(series),samples=3*len(series),comparisons=len(ratios),gm_loop_over_prepared=statistics.geometric_mean(ratios),min=min(ratios),max=max(ratios))

with tempfile.TemporaryDirectory(dir=opt.scratch) as td:
    stage=Path(td);img=stage/'images';img.mkdir();rec=stage/'records';rec.mkdir()
    unpack(here/'records.tar.xz',rec,read(here/'records.json'))
    ids=read(here/'images.json');expect={}
    for name,donor in ids['donors'].items():
        obj=ring/'objects'/donor['archive']
        assert sha(obj.read_bytes())==donor['archive_sha256']
        with tarfile.open(obj) as tar:b=tar.extractfile(donor['member']).read()
        assert sha(b)==donor['sha256'];(img/name).write_bytes(b)
    with tarfile.open(here/'images.tar.xz') as tar:
        for it in ids['images']:
            name=it['name'];assert Path(name).name==name and name not in expect
            base=it['base'];b=tar.extractfile(name+'.zst' if base else name).read()
            if base:
                assert (img/base).is_file()
                b=subprocess.check_output(['zstd','-qd','--long=26','--patch-from='+str(img/base),'-c'],input=b)
            assert len(b)==it['size'] and sha(b)==it['sha256']
            (img/name).write_bytes(b);expect[name]=it['sha256']
    (rec/'executed-images.json').write_text(json.dumps(expect,sort_keys=True,indent=2)+'\n')
    original=rec/'executed-images.tar.xz'
    with tarfile.open(original,'w:xz',preset=4) as tar:
        for name in sorted(expect):
            b=(img/name).read_bytes();m=tarfile.TarInfo(name);m.mtime=0;m.size=len(b);m.mode=0o755
            tar.addfile(m,io.BytesIO(b))
    assert sha(original.read_bytes())=='62cffcd0e7f7c0aaa3e7b055d37a57207f0a90dd53107b50ae8e9387f8056cdf'
    source=read(rec/'source.json');check_tree(stage,source)
    pmu=check_pmu(rec/'pmu')
    cmd=[sys.executable,'-B',str(rec/'verify.py'),'--ring-package',str(ring),'--scratch',str(stage)]
    if opt.replay:cmd.append('--replay')
    expected=here/('verified-replay.json' if opt.replay else 'verified-default.json')
    actual=subprocess.check_output(cmd)
    assert actual==expected.read_bytes()
    print(json.dumps(dict(source=source['candidate_src'],contract=json.loads(actual),pmu=pmu),indent=2))
