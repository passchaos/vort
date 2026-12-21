"""Recheck the production timing, retained control failure, diagnostics and public contracts."""
from pathlib import Path
import hashlib
import json
import subprocess
import tarfile
import tempfile

pkg=Path(__file__).resolve().parent
def hash_file(file):
    return hashlib.sha256(file.read_bytes()).hexdigest()
def verify_list(root,name):
    for line in (root/name).read_text().splitlines():
        digest,path=line.split(maxsplit=1)
        file=(root/path.lstrip('*')).resolve()
        if not file.is_relative_to(root) or hash_file(file)!=digest:raise ValueError(path)
verify_list(pkg,'SHA256SUMS')
with tempfile.TemporaryDirectory() as tmp:
    for label in ('current-source','contracts','cross','coverage','broad-clock','broad-control-confirm','stack-lifetimes'):
        root=Path(tmp)/label
        root.mkdir()
        with tarfile.open(pkg/(label+'.tar.xz')) as archive:
            for item in archive:
                dest=(root/item.name).resolve()
                if not item.isfile() or not dest.is_relative_to(root):raise ValueError(item.name)
                dest.parent.mkdir(parents=True,exist_ok=True)
                with dest.open('xb') as f:f.write(archive.extractfile(item).read())
        if (root/'SHA256SUMS').is_file():verify_list(root,'SHA256SUMS')
        if label in ('current-source','contracts','cross','coverage'):
            subprocess.run(['python3','-B','verify.py'],cwd=root,check=True)
        if label=='current-source':
            ids=json.loads((root/'identity.json').read_text())
            binaries=ids['binary_sha256']
            assert ids['sources']['candidate']['tree']=='e9d1e24f6ebe66d75abf1f4c300c37fa52a4104f'
            for name in ['base.so','candidate.so','confirm/triplet']:
                assert hash_file(root/'binaries'/name)==binaries[name]
        if label=='broad-clock':
            subprocess.run(['python3','-B','analyze.py'],cwd=root,check=True)
            subprocess.run(['python3','-B','report.py'],cwd=root,check=True)
            verify_list(root,'derived.sha256')
        if label=='broad-control-confirm':
            import statistics
            plan=json.loads((root/'plan.json').read_text())
            result=json.loads((root/'summary.json').read_text())
            slots={};attempts={};count=0
            for item in map(json.loads,(root/'raw.jsonl').read_text().splitlines()):
                count+=1
                key=(item['row'],item['epoch'])
                assert key not in slots and item['order']==plan['orders'][key[1]]
                attempts[key]=attempts.get(key,0)+1
                assert item['attempt']==attempts[key]<=plan['attempts_per_slot']
                sides={}
                for role,child in item['children'].items():
                    samples=child['samples'][2:]
                    n=int(child['cmd'][-3]);assert len(samples)==8 and n>0
                    dt=child['sibling_ticks'];total=sum(dt)
                    busy=1-(dt[3]+dt[4])/total if total else None
                    spread=max(max(r[k] for r in samples)/min(r[k] for r in samples) for k in ['vort_ns','ref_ns'])
                    qualified=child['cpu_fraction']>=.95 and busy is not None and busy<=.01 and spread<=1.2
                    assert busy==child['sibling_busy'] and spread==child['spread'] and qualified==child['qualified']
                    sides[role]=(qualified,statistics.median(r['vort_ns']/n for r in samples),
                                 statistics.geometric_mean(r['ref_ns']/r['vort_ns'] for r in samples))
                good=all(x[0] for x in sides.values());assert item['qualified']==good
                if good:slots[key]=(sides['B'][1]/sides['C'][1],sides['C'][2]/sides['B'][2])
            assert len(slots)==24 and result['attempts']==count
            for k in plan['rows']:
                direct=[slots[k,i][0] for i in range(12)]
                normalized=[slots[k,i][1] for i in range(12)]
                assert direct==result['rows'][k]['direct']['ratios'] and normalized==result['rows'][k]['normalized']['ratios']
                assert statistics.geometric_mean(direct)<.98
            print('Replayed both independent x-ray 4 KiB nonhit regressions')
        if label=='stack-lifetimes':
            folder=root/'deferred-paired'
            raw=(folder/'raw.jsonl').read_bytes().splitlines(keepends=True)
            for name in ['initial-wave-plan.json','wave-plan.json']:
                plan=json.loads((folder/name).read_text())
                assert hashlib.sha256(b''.join(raw[:plan['original_records']])).hexdigest()==plan['initial_raw_sha256']
                assert plan['original_plan_sha256']==hash_file(folder/'plan.json')
            swap=json.loads((folder/'handoff.json').read_text())
            assert hashlib.sha256(b''.join(raw[:swap['records']])).hexdigest()==swap['raw_sha256']
            assert all(not json.loads(line)['accepted'] for line in raw[swap['first_boundary']:swap['records']])
            stopped=json.loads((root/'superseded.json').read_text())
            original=list(map(json.loads,(root/'paired/raw.jsonl').read_bytes().splitlines()))
            assert len(original)==stopped['at_stop_rows'] and not any(r['accepted'] for r in original)
            print('Preserved intermediate windows and both coordinator handoff boundaries')
