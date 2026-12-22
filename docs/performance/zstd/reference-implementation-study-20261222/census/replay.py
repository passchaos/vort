"""Re-run the original bitwise census on the complete frozen input cohort."""
import argparse
import gzip
import hashlib
import importlib.util
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE=Path(__file__).resolve().parent
CONTRACT_ARCHIVE='3e45eaf50e488a0eff89a2b7c6004b15f92eaaa1fc47bebe1e3e597dc62133f2'
OBSERVED='574e60f70b59dde54bebbfa8eaf489ff3bfd1d9d62804340f86a457c72a4d25b'
INPUTS='aba4a43a2a47619bed671c96e9d75f2a4fe5a629a214fce93eb4ce436ea576b2'
SHARED='c1b9a2c1648208af93b6600c6b390d402462fefa038c40a5b46bba81214f7903'

def sha(data):
    return hashlib.sha256(data).hexdigest()

def replay(siblings,work):
    shared_py=siblings/'source-segment-fse-20261222/shared.py'
    assert sha(shared_py.read_bytes())==SHARED
    spec=importlib.util.spec_from_file_location('fse_shared_census',shared_py)
    shared=importlib.util.module_from_spec(spec)
    spec.loader.exec_module(shared)
    inputs=gzip.decompress((HERE/'inputs.json.gz').read_bytes());assert sha(inputs)==INPUTS
    inputs=json.loads(inputs);assert len(inputs['cases'])==78
    inputs_dir=work/'zstd-stream-first-block-clock-20261222';inputs_dir.mkdir()
    observed_dir=work/'zstd-stream-first-block-fse-20261222';observed_dir.mkdir()
    archive=siblings/'source-first-block-fse-20261222/contracts.tar.zst'
    assert sha(archive.read_bytes())==CONTRACT_ARCHIVE
    # The sibling emits a regular tar. Reading only this named member avoids
    # reconstructing unrelated clocks, executables and the multi-GB retry text.
    with subprocess.Popen(['zstd','-q','-dc',archive],stdout=subprocess.PIPE) as decoder:
        result=subprocess.run(['tar','-xOf','-','original/observed.json'],stdin=decoder.stdout,stdout=subprocess.PIPE,check=True)
        decoder.stdout.close()
        assert decoder.wait()==0
    assert sha(result.stdout)==OBSERVED
    (observed_dir/'observed.json').write_bytes(result.stdout)
    reference=inputs['reference']
    lib,=reference['file_sha256'].values()
    wanted={lib}
    for case in inputs['cases'].values():
        f=case['fixture'];wanted.update((f['encoded_sha256'],f['input_sha256']))
    bodies=work/'bodies'
    locations=shared.restore_inputs(shared.dependencies(siblings),wanted,bodies)
    assert locations.keys()==wanted
    for ident in wanted:assert sha((bodies/ident).read_bytes())==ident
    reference['path']=str(bodies/lib)
    reference['file_sha256']={str(bodies/lib):lib}
    for case in inputs['cases'].values():
        f=case['fixture']
        for prefix,key,size in [('input','input_path','input_bytes'),('encoded','encoded_input_path','encoded_bytes')]:
            obj=bodies/f[prefix+'_sha256'];assert obj.stat().st_size==f[size]
            f[key]=str(obj)
    (inputs_dir/'inputs.json').write_text(json.dumps(inputs))
    dest=work/'census';dest.mkdir();shutil.copyfile(HERE/'census.py',dest/'census.py')
    out=subprocess.check_output([sys.executable,'-B',dest/'census.py'],cwd=dest)
    assert out==(HERE/'census.log').read_bytes()
    assert (HERE/'census.json').read_bytes()==(dest/'census.json').read_bytes()
    records=json.loads((dest/'census.json').read_bytes())
    targets={k for k,v in records.items() if v['eligible']}
    assert len(targets)==9 and sum(v['eligible'] for v in records.values())==9
    new=[b['new_tree_reference_selector'] for k in targets for b in records[k]['blocks'] if b['gate']]
    assert new==[1]*9
    d=records['dickens.65536.L3.cap65536']
    assert (d['pairs'],d['literals'])==(6042,14392)
    print(f'Recomputed the bitwise census from 78 original wires and their recorded kernel offsets; 9 targets, {len(wanted)} verified shared objects. The pinned upstream selector returned 1 for all 9 selected literal sections.')

if __name__=='__main__':
    if not __debug__:raise SystemExit('Run without -O')
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--siblings',type=Path,required=True)
    args=parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:replay(args.siblings.resolve(),Path(tmp))
