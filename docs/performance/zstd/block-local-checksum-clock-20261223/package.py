"""Pack or verify the isolated block-local XXH64 push wall clock offline.

    python3 -B package.py pack --out handoff --siblings /path/to/docs/performance/zstd
    python3 -B package.py verify handoff --siblings /path/to/docs/performance/zstd --extract-to NEW

Recovery verifies both published dependency identities, actual baseline and candidate
images, the source proof, all 16 wire fixtures, and both the raw acquisition and the
derived numerical report. No timed child is launched during verification.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile

import dependencies as shared

HERE = Path(__file__).resolve().parent
SCHEMA = 'vort.zstd.block-local-xxh64.push-clock.v1'
INDEX = 'index.json'
ARCHIVE = 'observations.tar.zst'
LIMIT = 384 * 1024 ** 2
PROTOCOL = '86b0672decbf6ce3ddeafe16ca515c5e44bc5d31262115aea518f139f28ef9a5'
PLAN = '107deca0393f0f89df51123c61ac725f046dd87e61bc60d205569cb1cdf4a4ff'
CORE = '2be4573bd009c4a7dfe77784331b087f7002d36328c5335d6d5242d62eb36869'
REQUIRED = {
    'plan.json', 'plan.sha256', 'samples-start.json', 'fixture-pairs.json', 'fixtures.json', 'bridge.zig', 'runner.c',
    'identity.json', 'candidate.patch.gz', 'source-proof.tar.zst', 'builds/base.json', 'builds/candidate.json',
    'clock.py', 'analyze.py', 'main/start.json', 'main/terminal.json', 'main/visits.jsonl',
    'main/sessions.jsonl', 'main/idle.jsonl', 'protocol.json', 'protocol.sha256', 'replay_core.py', 'summary.json', 'per-row.csv',
}
require = shared.require


def identity(path):
    return {'sha256': shared.sha(path), 'bytes': path.stat().st_size}


def producer_files(source):
    folders = ('main','confirm','builds','checks','contracts','mechanism','validation')
    files = [path for path in source.iterdir() if path.is_file() and path.name not in (INDEX,ARCHIVE)]
    for name in folders:
        files.extend(path for path in (source / name).rglob('*') if path.is_file() and '__pycache__' not in path.parts)
    out = {path.relative_to(source).as_posix(): path for path in files}
    require(REQUIRED <= out.keys(), f'Missing final producer files: {sorted(REQUIRED-out.keys())}')
    for name, path in out.items():
        require(path.resolve() == path and path.stat().st_size <= LIMIT, name)
    return out


def check_records(evidence):
    plan = shared.read(evidence/'plan.json')
    ids = shared.read(evidence/'identity.json')
    fx = shared.read(evidence/'fixtures.json')
    protocol=shared.read(evidence/'protocol.json')
    require(shared.sha(evidence/'protocol.json')==PROTOCOL==(evidence/'protocol.sha256').read_text().split()[0]
            and shared.sha(evidence/'replay_core.py')==CORE, 'Protocol or frozen numerical core')
    require(shared.sha(evidence/'fixtures.json')==protocol['fixtures_sha256'] and
            shared.sha(evidence/'fixture-pairs.json')==protocol['fixture_pairs_sha256'] and
            plan['rows']==protocol['rows'],'Protocol row and fixture identity')
    start = shared.read(evidence/'samples-start.json')
    require(shared.sha(evidence/'plan.json') == PLAN == start['plan_sha'] == (evidence/'plan.sha256').read_text().split()[0],
            'Registered plan')
    require(ids['candidate'] == '863e6b94cf928ea86ff0b374fff28e6025ea77f3' and
            ids['target_src_tree'] == 'ff6b9e12d6cdb4c5e6756ae6862ce84f39b64f64' and
            ids['candidate_sha256'] == '6bea97e5bad2f7630f9fcea8ff76dfcf0d01d118add6c5f82017de345c0d0e99',
            'Single frozen candidate')
    require(ids['baseline'] == plan['baseline'] == shared.BASE_COMMIT and ids['baseline_src_tree'] == shared.BASE_TREE
            and ids['base_sha256'] == shared.BASE_IMAGE and ids['baseline_object_sha256'] == shared.BASE_OBJECT
            and ids['candidate'] == plan['candidate'] and ids['target_src_tree'] == plan['target_src_tree'],
            'Frozen sources and timed ELF')
    require(len(plan['rows']) == 22 and {row['case'] for row in plan['rows']} == fx['rows'].keys(), 'Registered matrix')
    for record in (plan.get('source_artifacts', {}), start['files']):
        for name, expected in record.items():
            require(shared.sha(evidence/name) == expected, name)
    hashes = {'base':ids['base_sha256'], 'candidate':ids['candidate_sha256'], 'ref':fx['library_sha']}
    selection_path = evidence/'confirmation-selection.json'
    selection = shared.read(selection_path) if selection_path.is_file() else {}
    if (evidence/'confirm').is_dir():
        require(bool(selection.get('indices')), 'Unregistered confirmation phase')
    elif selection.get('indices'):
        raise ValueError('Registered confirmation has no terminal evidence')
    totals = {}
    for phase in ('main','confirm'):
        folder = evidence/phase
        if not folder.is_dir():
            continue
        end = shared.read(folder/'terminal.json')
        allowed = list(range(22)) if phase == 'main' else selection['indices']
        goal = plan['primary_visits_per_row'] if phase == 'main' else plan['confirmation']['visits']
        counts = {i: 0 for i in allowed}
        require(end['goal']==goal and end['indices']==allowed, phase+' registered slots')
        require(shared.sha(folder/'visits.jsonl')==end['visits_sha256'] and
                shared.sha(folder/'idle.jsonl')==end['idle_sha256'], phase+' ledgers')
        observed, visits, accepted = set(), 0, 0
        with (folder/'visits.jsonl').open() as ledger:
            for line in ledger:
                visit = json.loads(line)
                visits += 1
                accepted += int(visit['qualified'])
                require(visit['row'] in counts, 'Out-of-registration visit')
                counts[visit['row']] += int(visit['qualified'])
                row = plan['rows'][visit['row']]
                fixture = fx['rows'][row['case']]
                for receipt in visit['children']:
                    name = Path(receipt['file'])
                    require(name.parts[0]=='children' and len(name.parts)==2 and name not in observed, name)
                    observed.add(name)
                    path = folder/name
                    require(shared.sha(path)==receipt['sha256'], name)
                    if not receipt['exit_code']:
                        child = shared.read(path)
                        require(child['role']==receipt['role'] and child['case']==row['case'] and
                                child['sha256']==hashes[child['role']] and child['runner_sha']==fx['runner_sha'] and
                                child['wire_sha']==fixture['wire_sha'] and child['plain_sha']==fixture['raw_sha'] and
                                child['full_output_equal'] and child['guard_and_input_unchanged'], name)
        require(observed=={f.relative_to(folder) for f in (folder/'children').glob('*.json')} and
                visits==end['attempted_visits'] and all(0<=n<=goal for n in counts.values()) and
                {str(i):n for i,n in counts.items()}==end['qualified'] and
                bool(end['complete'])==(accepted==goal*len(allowed)), phase+' raw and terminal coverage')
        with (folder/'sessions.jsonl').open() as sessions, (folder/'idle.jsonl').open() as preflight:
            totals[phase] = {'complete':bool(end['complete']),'reason':end['reason'],'planned_slots':goal*len(allowed),'visits':visits,'qualified':accepted,'rejected':visits-accepted,'children':len(observed),
                             'sessions':sum(1 for l in sessions if json.loads(l)),
                             'idle_and_lock_events':sum(1 for l in preflight if json.loads(l))}
    return totals


def encode_delta(source, anchor, output):
    subprocess.run(['zstd','-q','--single-thread','--long=26','-10','--patch-from='+str(anchor),
                    str(source),'-o',str(output)],check=True)


def images(evidence):
    ids = shared.read(evidence/'identity.json')
    fx = shared.read(evidence/'fixtures.json')
    return {
        'base.so': ('candidate.so',ids['base_sha256']), 'base-huffman.o':('candidate-huffman.o',ids['baseline_object_sha256']),
        'runner.so': ('runner.so',fx['runner_sha']), 'libzstd.so.1.6.0':('libzstd.so.1.6.0',fx['library_sha']),
        'candidate.so': ('candidate.so',ids['candidate_sha256']),
        'candidate-huffman.o': ('candidate-huffman.o',ids['candidate_object_sha256']),
    }


def pack(source, out, siblings):
    source = source.resolve()
    files = producer_files(source)
    totals = check_records(source)
    subprocess.run([sys.executable,'-B',source/'analyze.py','--inputs',source/'private/inputs'],cwd=source,check=True)
    out.mkdir(parents=True,exist_ok=True)
    require(not (out/ARCHIVE).exists() and not (out/INDEX).exists(),'An archive or index already exists')
    with tempfile.TemporaryDirectory(dir=out) as directory:
        tmp = Path(directory)
        dep, prior_images, pairs, frames, prior_proof = shared.baseline(siblings,tmp)
        dep.verify_source(source,tmp,tmp/'source-check')
        certified = tmp/'block-loop/producer'
        require(shared.sha(certified/'builds/candidate.json') == shared.read(source/'builds/base.json')['source_build_receipt_sha256'],
                'Original baseline build receipt')
        dep.exact(certified/'analyze.py',CORE)
        fixtures = shared.fixture_pairs(source,pairs,frames,live=True)
        payload = {'producer/'+n:f for n,f in files.items() if n not in ('source-proof.tar.zst','replay_core.py')}
        assets = {}
        for name,(member,h) in images(source).items():
            actual = Path(shared.read(source/'fixtures.json')['library']) if name.startswith('libzstd') else source/'private'/name
            dep.exact(actual,h)
            anchor = prior_images/member
            entry = dict(identity(actual), prior_member=member, prior_sha256=dep.sha(anchor))
            if h==entry['prior_sha256']:
                entry['form']='published'
            else:
                require(name in ('candidate.so','candidate-huffman.o'),name+' differs from published runtime')
                delta=tmp/(name+'.delta')
                encode_delta(actual,anchor,delta)
                entry.update(form='delta',member='deltas/'+name+'.zst')
                payload[entry['member']]=delta
            assets[name]=entry
        proof_bytes=tmp/'source.tar'
        dep.expand(source/'source-proof.tar.zst',proof_bytes)
        diff=tmp/'source-delta.zst'
        encode_delta(proof_bytes,prior_proof,diff)
        original=source/'source-proof.tar.zst'
        packed=subprocess.check_output(['zstd','-q','--single-thread','-8','-c'],input=proof_bytes.read_bytes())
        if hashlib.sha256(packed).hexdigest()==shared.sha(original) and diff.stat().st_size<original.stat().st_size:
            proof=dict(form='delta',raw=identity(proof_bytes),original=identity(original),
                       basis_sha256=dep.sha(prior_proof),member='deltas/source-proof.zst')
            payload[proof['member']]=diff
        else:
            proof=dict(form='whole',original=identity(original))
            payload['producer/source-proof.tar.zst']=original
        entries={name:identity(path) for name,path in sorted(payload.items())}
        require(sum(item['bytes'] for item in entries.values())<=LIMIT,'Archive size budget')
        tar=tmp/'observations.tar'
        with tarfile.open(tar,'w',format=tarfile.USTAR_FORMAT) as stream:
            for name,info in entries.items():
                header=tarfile.TarInfo(name);header.size=info['bytes']
                with payload[name].open('rb') as data:
                    stream.addfile(header,data)
        file=tmp/ARCHIVE
        subprocess.run(['zstd','-q','--single-thread','--long=26','-10',str(tar),'-o',str(file)],check=True)
        index=dict(schema=SCHEMA,sibling_sha256sums=shared.SEALS,archive=identity(file),members=entries,
                   images=assets,fixtures=fixtures,source_proof=proof,producer_files=len(files),phases=totals,
                   shared_producer={'replay_core.py':{'old_member':'producer/analyze.py','original':identity(source/'replay_core.py')}})
        (tmp/INDEX).write_text(json.dumps(index,indent=2,sort_keys=True)+'\n')
        os.link(file,out/ARCHIVE)
        try:
            os.link(tmp/INDEX,out/INDEX)
        except BaseException:
            (out/ARCHIVE).unlink()
            raise
        print(f'Packed {len(files)} producer files in {file.stat().st_size} bytes')


def verify(bundle, siblings, destination):
    index=shared.read(bundle/INDEX)
    require(index['schema']==SCHEMA and index['sibling_sha256sums']==shared.SEALS,'Wrong package or dependency seal')
    require(identity(bundle/ARCHIVE)==index['archive'],'Bundle hash or bytes')
    destination.mkdir(parents=True)
    with tempfile.TemporaryDirectory(dir=destination) as directory:
        tmp=Path(directory)
        dep,prior_images,pairs,frames,prior_proof=shared.baseline(siblings,tmp)
        entries=index['members']
        require(len(entries)<200000 and all(type(i['bytes'])==int and 0<=i['bytes']<=LIMIT for i in entries.values())
                and sum(i['bytes'] for i in entries.values())<=LIMIT,'Archive expansion budget')
        blocks=sum(1+(i['bytes']+511)//512 for i in entries.values())
        tar=tmp/'observations.tar'
        dep.expand(bundle/ARCHIVE,tar,expected_bytes=((blocks+2+19)//20)*10240)
        stage=tmp/'staged'
        dep.untar(tar,stage,indexed=entries)
        require({p.relative_to(stage).as_posix():identity(p) for p in stage.rglob('*') if p.is_file()}==entries,
                'Archived members')
        producer=destination/'producer'
        (stage/'producer').rename(producer)
        original_core=dep.exact(tmp/'block-loop/producer/analyze.py', CORE)
        registry={'replay_core.py':{'old_member':'producer/analyze.py','original':identity(original_core)}}
        require(index['shared_producer']==registry,'Reused analysis source')
        shared.link_file(original_core,producer/'replay_core.py')
        dep.exact(tmp/'block-loop/producer/builds/candidate.json',shared.read(producer/'builds/base.json')['source_build_receipt_sha256'])
        recovered=destination/'assets/images';recovered.mkdir(parents=True)
        spec=images(producer)
        require(spec.keys()==index['images'].keys(),'Image roles')
        for name,(member,h) in spec.items():
            item=index['images'][name];anchor=prior_images/member;target=recovered/name
            require(type(item['bytes']) == int and 0 < item['bytes'] <= 64 * 1024**2, name+' size')
            require(item['prior_member']==member and item['prior_sha256']==dep.sha(anchor) and item['sha256']==h,name)
            if item['form']=='published':
                shared.link_file(anchor,target)
            else:
                require(item['form']=='delta' and name in ('candidate.so','candidate-huffman.o') and
                        item['member']=='deltas/'+name+'.zst',name)
                dep.expand(stage/dep.relative(item['member']),target,anchor,item['bytes'])
            require(identity(target)=={'sha256':h,'bytes':item['bytes']},name)
        require(shared.fixture_pairs(producer,pairs,frames,target=destination/'assets/inputs')==index['fixtures'],
                'Registered fixture identities')
        proof=index['source_proof']
        if proof['form']=='delta':
            require(proof['basis_sha256']==dep.sha(prior_proof) and proof['member']=='deltas/source-proof.zst','Source basis')
            require(type(proof['raw']['bytes']) == int and 0 < proof['raw']['bytes'] <= LIMIT,'Source proof size')
            restored=tmp/'current.tar'
            dep.expand(stage/proof['member'],restored,prior_proof,proof['raw']['bytes'])
            require(identity(restored)==proof['raw'],'Uncompressed source proof')
            with (producer/'source-proof.tar.zst').open('xb') as out:
                subprocess.run(['zstd','-q','--single-thread','-8','-c'],input=restored.read_bytes(),stdout=out,check=True)
        else:
            require(proof['form']=='whole','Source storage')
        require(identity(producer/'source-proof.tar.zst')==proof['original'],'Original source proof')
        dep.verify_source(producer,tmp,tmp/'source-check')
        files=producer_files(producer)
        expected={n.removeprefix('producer/'):i for n,i in entries.items() if n.startswith('producer/')}
        expected['source-proof.tar.zst']=proof['original']
        expected['replay_core.py']=registry['replay_core.py']['original']
        require(len(files)==index['producer_files'] and {n:identity(f) for n,f in files.items()}==expected,'Producer recovery')
        require(check_records(producer)==index['phases'],'Phase inventory')
        subprocess.run([sys.executable,'-B',producer/'analyze.py','--inputs',destination/'assets/inputs'],cwd=producer,check=True)
    print(json.dumps({'producer_files':len(files),'registered_fixture_pairs':8,'on_off_fixtures':16,
                      'runtime_images_and_objects':len(spec),'phases':index['phases']},sort_keys=True))


def main():
    require(__debug__,'Use Python without assertion optimization')
    parser=argparse.ArgumentParser(description=__doc__,formatter_class=argparse.RawDescriptionHelpFormatter)
    modes=parser.add_subparsers(dest='mode',required=True)
    write=modes.add_parser('pack')
    write.add_argument('--source',type=Path,default=HERE)
    write.add_argument('--out',type=Path,required=True)
    read=modes.add_parser('verify')
    read.add_argument('bundle',type=Path)
    read.add_argument('--extract-to',type=Path,help='Publish verified producer/ and assets/ in a new directory')
    read.add_argument('--replay',action='store_true',help='Accepted for compatibility; statistical replay is the default')
    for mode in (write,read):
        mode.add_argument('--siblings','--primary',type=Path,help='Published docs/performance/zstd sibling packages')
    args=parser.parse_args()
    root=shared.find_siblings(HERE,args.siblings)
    if args.mode=='pack':
        pack(args.source,args.out,root)
        return
    out=args.extract_to.resolve() if args.extract_to else None
    if out:
        require(not out.exists(),'Extraction directory already exists')
        out.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out.parent if out else None) as directory:
        stage=Path(directory)/'restore'
        verify(args.bundle.resolve(),root,stage)
        if out:
            stage.rename(out)


if __name__=='__main__':
    main()
