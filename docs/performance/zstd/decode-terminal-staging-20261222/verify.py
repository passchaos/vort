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
    for label in ('current-source','contracts','cross','coverage','broad-clock','stack-lifetimes'):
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
