"""Package a sealed 16-condition push clock, restoring its exact assets from the published owned-history screen."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile

import dependencies as dep

HERE = Path(__file__).resolve().parent
SCHEMA = 'vort.zstd.push-ring-block-loop.clock-archive.v1'
REGISTRATION = 'e1715f76282add8a4ca91741a6306ecd68bb50c7e66cdfdbe32b4efee6be8b88'
ARCHIVE = 'observations.tar.zst'
INDEX = 'index.json'
SHA = {'base': '273cc7a4f2e99630d2b5badda60684e8ca07103d',
       'candidate': 'd282c8fdd6fc8934c3e1a92be35df90a221726d7',
       'src': '7013c1f4294f6bea1f8d08a791b01a9d19b0a758'}
LIMIT = 384 * 1024**2
REQUIRED = {'identity.json','candidate.patch.gz','source-proof.tar.zst','build.py','builds/base.json',
            'builds/candidate.json','builds/candidate.log','bridge.zig','runner.c','fixtures.json','child.py',
            'plan.json','plan.sha256','samples-start.json','confirmation-selection.json','clock.py','analyze.py',
            'main/start.json','main/terminal.json','main/visits.jsonl',
            'main/idle.jsonl','main/sessions.jsonl','initial-registration.json','previous-finish.json','summary.json','per-row.csv','core-survey.json'}
check = dep.expect


def identity(path):
    return {'sha256':dep.sha(path), 'bytes':path.stat().st_size}


def capture(source):
    # Private compiled trees and caches can exceed gigabytes. The self-contained
    # identity proof and measured ELF/object assets are restored independently.
    paths = [p for p in source.iterdir() if p.is_file() and p.name not in (ARCHIVE,INDEX)]
    for folder in ('main','confirm','builds','memory'):
        paths.extend(p for p in (source/folder).rglob('*') if p.is_file() and '__pycache__' not in p.parts)
    files = {p.relative_to(source).as_posix():p for p in paths}
    check(REQUIRED <= files.keys(), f'Missing sealed records: {sorted(REQUIRED-files.keys())}')
    for name,path in files.items():
        dep.relative(name)
        check(path.resolve()==path and path.stat().st_size <= LIMIT, name)
    return files


def delta(target, anchor, out):
    subprocess.run(['zstd','-q','--single-thread','--long=26','-10','--patch-from='+str(anchor),
                    str(target),'-o',str(out)],check=True)


def replay_checks(evidence):
    ids=dep.load(evidence/'identity.json')
    fx=dep.load(evidence/'fixtures.json')
    plan=dep.load(evidence/'plan.json')
    check(ids['baseline']==SHA['base'] and ids['candidate']==SHA['candidate'] and
          ids['target_src_tree']==SHA['src'] and ids['baseline']==plan['baseline'] and
          ids['candidate']==plan['candidate'] and ids['target_src_tree']==plan['target_src_tree'],'Registered source')
    check(plan['roles']==['base','candidate','ref'] and len(plan['rows'])==16 and
          {r['case'] for r in plan['rows']}==fx['rows'].keys(), 'Registered roles and rows')
    images = {k:dep.load(evidence/'builds'/(k+'.json'))['sha256'] for k in ('base','candidate')}
    images['ref']=fx['library_sha']
    check(dep.sha(evidence/'plan.json')==REGISTRATION, 'Unrecognized frozen registration')
    dep.exact(evidence/'initial-registration.json',plan['preclock_recovery_amendment']['original_registration_sha256'])
    for name,h in plan['source_artifacts'].items():
        dep.exact(evidence/dep.relative(name),h)
    start=dep.load(evidence/'samples-start.json')
    check(start['plan_sha']==dep.sha(evidence/'plan.json')==(evidence/'plan.sha256').read_text().split()[0],
          'Preregistered plan')
    for name,expected in start['files'].items():
        dep.exact(evidence/dep.relative(name),expected)
    selection=dep.load(evidence/'confirmation-selection.json')
    check((evidence/'confirm').is_dir()==bool(selection['indices']), 'Unsealed confirmation')
    counts = {}
    for phase in ('main','confirm'):
        folder=evidence/phase
        if not folder.is_dir():
            continue
        end=dep.load(folder/'terminal.json')
        assigned=list(range(16)) if phase=='main' else selection['indices']
        goal=plan['primary_visits_per_row'] if phase=='main' else plan['confirmation']['visits']
        check(end['complete'] and end['goal']==goal and end['indices']==assigned and
              end['qualified']=={str(i):goal for i in assigned}, f'Unsealed {phase}')
        counters={i:0 for i in assigned}
        if phase=='main':
            check(selection['first_phase_hash']==end['visits_sha256'], 'Confirmation selection ledger')
        dep.exact(folder/'visits.jsonl',end['visits_sha256'])
        dep.exact(folder/'idle.jsonl',end['idle_sha256'])
        observed=set()
        visits=0
        with (folder/'visits.jsonl').open() as ledger:
            for line in ledger:
                visit=json.loads(line)
                visits+=1
                check(visit['row'] in counters and visit['slot']==counters[visit['row']], 'Registered slot')
                if visit['qualified']:
                    check({c['role'] for c in visit['children']}==set(images) and len(visit['children'])==3 and
                          all(c['exit_code']==0 and c['qualified'] for c in visit['children']), 'Incomplete qualified visit')
                    counters[visit['row']]+=1
                cond=plan['rows'][visit['row']]
                fixture=fx['rows'][cond['case']]
                for receipt in visit['children']:
                    rel=dep.relative(receipt['file'])
                    check(rel.parts[0]=='children' and len(rel.parts)==2 and rel not in observed, str(rel))
                    observed.add(rel)
                    raw=dep.exact(folder/rel,receipt['sha256'])
                    if receipt['exit_code']==0:
                        r=dep.load(raw)
                        check(r['sha256']==images[r['role']] and r['role']==receipt['role'] and
                              r['plain_sha']==fixture['raw_sha'] and r['wire_sha']==fixture['wire_sha'] and
                              r['runner_sha']==fx['runner_sha'] and r['full_output_equal'] and r['guard_and_input_unchanged'],
                              str(rel))
        actual={p.relative_to(folder) for p in (folder/'children').glob('*.json')}
        check(actual==observed and visits==end['attempted_visits'],phase+' raw coverage')
        check(counters=={i:goal for i in assigned}, 'Accepted slot count')
        with (folder/'idle.jsonl').open() as log:
            prechecks=sum(1 for entry in log if json.loads(entry))
        with (folder/'sessions.jsonl').open() as log:
            sessions=sum(1 for entry in log if json.loads(entry))
        check(sessions>0, 'Missing coordinator sessions')
        counts[phase]={'coordinator_sessions':sessions,'visits':visits,'qualified_visits':sum(counters.values()),'rejected_visits':visits-sum(counters.values()),
                       'children':len(actual),'prechecks_and_lock_events':prechecks}
    return counts


def record_images(evidence, prior, cache, tmp, payload, by_hash, prepared=None):
    fixtures=dep.load(evidence/'fixtures.json')
    runner=fixtures['runner_sha']; ref=fixtures['library_sha']
    records={}
    dep.exact(evidence/'private/runner.so',runner)
    dep.exact(Path(fixtures['library']),ref)
    for name,digest in [('runner.so',runner),('libzstd.so.1.6.0',ref)]:
        check(digest in by_hash, 'Unrecognized shared '+name)
        records[name]=dict(identity(by_hash[digest]),kind='prior-image',member=by_hash[digest].name)
    anchor=cache/'images/base.so'
    for role in ('base','candidate'):
        receipt=dep.load(evidence/'builds'/(role+'.json'))
        image=dep.exact(evidence/'private'/(role+'.so'),receipt['sha256'])
        obj=dep.exact(evidence/'private'/(role+'-huffman.o'),receipt['object_sha256'])
        for recorded,expected in [(receipt['image'],receipt['sha256']),(receipt['commands'][1][2],receipt['object_sha256'])]:
            if Path(recorded).is_file():
                dep.exact(Path(recorded),expected)
        if role=='base':
            old=dep.exact(prior/'builds/base.json',receipt['source_build_receipt_sha256'])
            payload['provenance/baseline-build.json']=old
            if (prior/'builds/base.log').is_file():
                payload['provenance/baseline-build.log']=prior/'builds/base.log'
        for label,path,base in [(role+'.so',image,anchor),
                                (role+'-huffman.o',obj,None if role=='base' else old_obj)]:
            ident=identity(path)
            borrowed = prepared.image_recipe(ident['sha256']) if prepared else None
            if ident['sha256'] in by_hash:
                detail=dict(kind='prior-image',member=by_hash[ident['sha256']].name)
            elif borrowed is not None:
                check(prepared.image(borrowed, ident['sha256']) == path.read_bytes(), label)
                detail = borrowed
            elif base is None:
                member='images/'+label
                payload[member]=path
                detail=dict(kind='whole',member=member)
            else:
                member='deltas/'+label+'.zst'
                diff=tmp/('delta-'+label)
                delta(path,base,diff)
                payload[member]=diff
                detail=dict(kind='delta',member=member,base_sha256=dep.sha(base))
            records[label]=dict(ident,**detail)
        anchor=image
        if role=='base':
            old_obj=obj
    return records


def record_inputs(evidence, prior, cache, tmp, payload, prepared=None):
    fixtures=dep.load(evidence/'fixtures.json')
    if prepared is None:
        stored=dep.load(prior/'frozen/manifest.json')['additional-inputs.tar.xz']
        extra=dep.exact(prior/'frozen/additional-inputs.tar.xz',stored['sha256'])
        dep.untar(extra,tmp/'extra')
    rows={}
    for key,f in fixtures['rows'].items():
        check(key==f['case'] and dep.relative(key).name==key,key)
        dep.exact(evidence/'private/inputs'/(key+'.raw'),f['raw_sha'])
        dep.exact(evidence/'private/inputs/wire'/(key+'.zst'),f['wire_sha'])
        pair=dep.original_pair(f,cache)
        if pair is not None:
            rows[key]={'kind':'prior','wire_member':'wire/'+key+'.zst','corpus_member':'raw/'+f['corpus']}
        elif prepared is not None:
            wire_name, plain_name = 'wire/'+key+'.zst', key+'.raw'
            for name, expected, size in [(wire_name,f['wire_sha'],f['wire_bytes']), (plain_name,f['raw_sha'],f['size'])]:
                check(name in prepared.inputs and len(prepared.member(name, expected)) == size, name)
            rows[key] = {'kind':'prepared-input','wire_member':wire_name,'plain_member':plain_name}
        else:
            name='wire/'+key+'.zst'
            wire=dep.exact(tmp/'extra'/name,f['wire_sha'])
            plain=dep.exact(tmp/'extra'/(key+'.raw'),f['raw_sha'])
            check(stored['members'][name]==f['wire_sha'] and plain.stat().st_size==f['size'],key)
            payload['fixtures/'+key+'.zst']=wire
            rows[key]={'kind':'stored-wire','member':'fixtures/'+key+'.zst',
                       'original_archive_sha256':stored['sha256'],'original_member':name}
    return rows


def pack(source, out, primary, prior, prepared_path=None):
    source,prior=source.resolve(),prior.resolve()
    visits=replay_checks(source)
    files=capture(source)
    subprocess.run([sys.executable,'-B',str(source/'analyze.py')],cwd=source,check=True)
    out.mkdir(parents=True,exist_ok=True)
    check(not (out/ARCHIVE).exists() and not (out/INDEX).exists(),'Refusing to replace a sealed bundle')
    with tempfile.TemporaryDirectory(dir=out) as directory:
        tmp=Path(directory)
        cache=tmp/'prior'
        by_hash=dep.previous_assets(primary,cache)
        dep.verify_source(source,cache,tmp/'source-check')
        payload={'producer/'+name:path for name,path in files.items() if name!='source-proof.tar.zst'}
        prepared=dep.prepared_assets(primary,prepared_path,tmp/'prepared')
        images=record_images(source,prior,cache,tmp,payload,by_hash,prepared)
        inputs=record_inputs(source,prior,cache,tmp,payload,prepared)
        predecessor=dep.load(source/'previous-finish.json')
        check(predecessor['prior_registration_sha256']==dep.load(source/'plan.json')['previous_registration_sha256'],
              'Predecessor registration')
        bound={'plan.json':predecessor['prior_registration_sha256'],
               'confirmation-selection.json':predecessor['selection_sha256']}
        for phase,item in predecessor['phases'].items():
            check(phase in ('main','confirm'),phase)
            bound[phase+'/terminal.json']=item['terminal_sha256']
        for name,digest in bound.items():
            payload['provenance/ring-tables/'+name]=dep.exact(prior/name,digest)
        # The original source proof contains a 2.6 MiB shared preimage. Keep
        # the complete original tar bytes via a delta and reproduce its zstd frame.
        archive=tmp/'source-proof.tar'
        dep.expand(source/'source-proof.tar.zst',archive)
        proof_base=cache/'source/src/zstd.zig'
        diff=tmp/'proof.diff'
        delta(archive,proof_base,diff)
        encoded=subprocess.check_output(['zstd','-q','--single-thread','-8','-c'],input=archive.read_bytes())
        check(dep.digest(encoded)==dep.sha(source/'source-proof.tar.zst'),'Source proof compression recipe')
        payload['deltas/source-proof.zst']=diff
        proof=dict(raw=identity(archive),original=identity(source/'source-proof.tar.zst'),anchor_sha256=dep.sha(proof_base))
        members={name:identity(path) for name,path in sorted(payload.items())}
        check(sum(i['bytes'] for i in members.values())<=LIMIT,'Archive budget')
        raw=tmp/'observations.tar'
        with tarfile.open(raw,'w',format=tarfile.USTAR_FORMAT) as archive:
            for name,info in members.items():
                header=tarfile.TarInfo(name);header.size=info['bytes']
                with payload[name].open('rb') as f:
                    archive.addfile(header,f)
        merged=tmp/ARCHIVE
        subprocess.run(['zstd','-q','--single-thread','--long=26','-10',str(raw),'-o',str(merged)],check=True)
        index={'schema':SCHEMA,'archive':identity(merged),'primary_sha256sums':dep.PRIOR_SEAL,
               'members':members,'producer_files':len(files),
               'images':images,'inputs':inputs,'proof':proof,'phase_counts':visits}
        if prepared is not None:
            index['prepared_dependency'] = prepared.receipt
        (tmp/INDEX).write_text(json.dumps(index,indent=2,sort_keys=True)+'\n')
        os.link(merged,out/ARCHIVE)
        try:
            os.link(tmp/INDEX,out/INDEX)
        except BaseException:
            (out/ARCHIVE).unlink()
            raise
        print(f"Packed {len(files)} original records; {merged.stat().st_size} archive bytes")


def restore_images(root, target, by_hash, records, prepared=None):
    target.mkdir(parents=True)
    for name in ('runner.so','libzstd.so.1.6.0','base.so','base-huffman.o','candidate.so','candidate-huffman.o'):
        info=records[name]
        dest=target/name
        if info['kind']=='prior-image':
            src=by_hash[info['sha256']]
            check(src.name==info['member'],name)
            shutil.copyfile(src,dest)
        elif info['kind'] in ('prepared-image','prepared-loop-object'):
            check(prepared is not None, 'Missing registered prepared dependency')
            dest.write_bytes(prepared.image(info,info['sha256']))
        elif info['kind']=='whole':
            shutil.copyfile(root/dep.relative(info['member']),dest)
        else:
            check(info['kind']=='delta',name)
            base=by_hash[info['base_sha256']]
            dep.expand(root/dep.relative(info['member']),dest,base,info['bytes'])
        check(identity(dest)=={k:info[k] for k in ('sha256','bytes')},name)
        with dest.open('rb') as elf:
            header=elf.read(20)
        check(header.startswith(b'\x7fELF\x02\x01') and int.from_bytes(header[18:20],'little')==62 and
              int.from_bytes(header[16:18],'little')==(1 if name.endswith('.o') else 3),name+' ELF type')
        by_hash[info['sha256']]=dest
    return target


def restore_inputs(root, target, fx, records, cache, prepared=None):
    (target/'wire').mkdir(parents=True)
    check(fx['rows'].keys()==records.keys(),'Fixture set')
    for key,f in fx['rows'].items():
        dep.relative(key)
        rec=records[key]
        wire=target/'wire'/(key+'.zst')
        plain=target/(key+'.raw')
        if rec['kind']=='prior':
            pair=dep.original_pair(f,cache)
            check(pair is not None and rec['wire_member']=='wire/'+key+'.zst' and rec['corpus_member']=='raw/'+f['corpus'],key)
            data,src=pair;shutil.copyfile(src,wire);plain.write_bytes(data)
        elif rec['kind']=='prepared-input':
            check(prepared is not None and rec['wire_member']=='wire/'+key+'.zst' and rec['plain_member']==key+'.raw',key)
            for member, path, expected in [(rec['wire_member'],wire,f['wire_sha']), (rec['plain_member'],plain,f['raw_sha'])]:
                check(member in prepared.inputs, member)
                path.write_bytes(prepared.member(member,expected))
        else:
            check(rec['kind']=='stored-wire' and rec['member']=='fixtures/'+key+'.zst',key)
            shutil.copyfile(root/dep.relative(rec['member']),wire)
            dep.expand(wire,plain,expected_bytes=f['size'])
        dep.exact(wire,f['wire_sha']);dep.exact(plain,f['raw_sha'])
        check(wire.stat().st_size==f['wire_bytes'] and plain.stat().st_size==f['size'],key)


def verify(bundle, primary, dest, replay, prepared_path=None):
    index=dep.load(bundle/INDEX)
    check(index['schema']==SCHEMA and index['primary_sha256sums']==dep.PRIOR_SEAL,'Unknown schema or dependency')
    check(identity(bundle/ARCHIVE)==index['archive'],ARCHIVE)
    members=index['members']
    check(len(members)<200000 and all(type(v['bytes'])==int and 0<=v['bytes']<=LIMIT for v in members.values()) and
          sum(v['bytes'] for v in members.values())<=LIMIT,'Archive budget')
    blocks=sum(1+(info['bytes']+511)//512 for info in members.values())
    tar_size=((blocks+2+19)//20)*10240
    dest.mkdir(parents=True)
    with tempfile.TemporaryDirectory(dir=dest) as td:
        tmp=Path(td)
        raw=tmp/'observations.tar'
        dep.expand(bundle/ARCHIVE,raw,expected_bytes=tar_size)
        stage=tmp/'stage';dep.untar(raw,stage,indexed=members)
        got={p.relative_to(stage).as_posix():identity(p) for p in stage.rglob('*') if p.is_file()}
        check(got==members,'Original archive members')
        cache=tmp/'prior'
        by_hash=dep.previous_assets(primary,cache)
        evidence=dest/'producer'
        (stage/'producer').rename(evidence)
        assets=dest/'assets'
        prepared=None
        if 'prepared_dependency' in index:
            expected={'package':dep.PREPARED_NAME,'sha256sums':dep.PREPARED_SEAL}
            check(index['prepared_dependency']==expected,'Unexpected prepared dependency')
            prepared=dep.prepared_assets(primary,prepared_path,tmp/'prepared',required=True)
        images=restore_images(stage,assets/'images',by_hash,index['images'],prepared)
        fx=dep.load(evidence/'fixtures.json')
        dep.exact(images/'runner.so',fx['runner_sha']);dep.exact(images/'libzstd.so.1.6.0',fx['library_sha'])
        restore_inputs(stage,assets/'inputs',fx,index['inputs'],cache,prepared)
        dep.exact(stage/'provenance/baseline-build.json',dep.load(evidence/'builds/base.json')['source_build_receipt_sha256'])
        (stage/'provenance').rename(assets/'provenance')
        previous=dep.load(evidence/'previous-finish.json')
        sealed=assets/'provenance/ring-tables'
        dep.exact(sealed/'plan.json',previous['prior_registration_sha256'])
        dep.exact(sealed/'confirmation-selection.json',previous['selection_sha256'])
        for phase,receipt in previous['phases'].items():
            path=dep.exact(sealed/dep.relative(phase)/'terminal.json',receipt['terminal_sha256'])
            term=dep.load(path)
            check(term['complete'] and sum(term['qualified'].values())==receipt['qualified_slots'] and
                  term['end_ns']==receipt['end_ns'],phase+' predecessor terminal')
        proof=index['proof']
        before=dep.exact(cache/'source/src/zstd.zig',proof['anchor_sha256'])
        source_tar=tmp/'source-proof.tar'
        dep.expand(stage/'deltas/source-proof.zst',source_tar,before,proof['raw']['bytes'])
        check(identity(source_tar)==proof['raw'],'Source proof tar')
        with (evidence/'source-proof.tar.zst').open('xb') as out:
            subprocess.run(['zstd','-q','--single-thread','-8','-c'],input=source_tar.read_bytes(),stdout=out,check=True)
        files=capture(evidence)
        expected={n.removeprefix('producer/'):v for n,v in members.items() if n.startswith('producer/')}
        expected['source-proof.tar.zst']=proof['original']
        check(len(files)==index['producer_files'] and {name:identity(p) for name,p in files.items()}==expected,
              'Unexpected producer records')
        ids=dep.verify_source(evidence,cache,tmp/'source-check')
        for role,prefix in [('base','baseline'),('candidate','candidate')]:
            dep.exact(images/(role+'.so'),ids[role+'_sha256'])
            dep.exact(images/(role+'-huffman.o'),ids[prefix+'_object_sha256'])
        counts=replay_checks(evidence)
        check(counts==index['phase_counts'],'Phase coverage')
        if replay:
            subprocess.run([sys.executable,'-B',str(evidence/'analyze.py')],cwd=evidence,check=True)
    print(json.dumps({'verified_records':len(files),'phase_counts':counts,'fixture_pairs':len(index['inputs']),
                      'elf_objects':len(index['images']),'candidate_src':SHA['src'],'statistical_replay':replay},sort_keys=True))


def main():
    cli=argparse.ArgumentParser(description=__doc__)
    modes=cli.add_subparsers(dest='mode',required=True)
    write=modes.add_parser('pack')
    write.add_argument('--source',type=Path,default=HERE)
    write.add_argument('--previous',type=Path,help='Previous ring+tables producer; used only while packing')
    write.add_argument('--out',type=Path,required=True)
    read=modes.add_parser('verify')
    read.add_argument('bundle',type=Path)
    read.add_argument('--replay',action='store_true',help='Recompute statistics from frozen children without timing any decoder')
    read.add_argument('--extract-to',type=Path,help='Keep producer/ and reconstructed assets/ in a fresh directory')
    for mode in (write,read):
        mode.add_argument('--primary',type=Path,required=True,help='Published push-owned-history-screen package or its parent')
        mode.add_argument('--prepared',type=Path,help='Explicit prepared-table study or sibling root; default discovers it beside --primary')
    args=cli.parse_args()
    if args.mode=='pack':
        pack(args.source,args.out,args.primary,args.previous or args.source.resolve().parent/'zstd-push-ring-tables-clock-20261222',args.prepared)
        return
    destination=args.extract_to.resolve() if args.extract_to else None
    if destination:
        check(not destination.exists(),'Extraction destination exists')
        destination.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent if destination else None) as directory:
        out=Path(directory)/'result'
        verify(args.bundle.resolve(),args.primary,out,args.replay,args.prepared)
        if destination:
            out.rename(destination)


if __name__=='__main__':
    main()
