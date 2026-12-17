"""Stream-hash the existing timing archive and validate its original post receipts."""
import argparse,hashlib,json,tarfile
from pathlib import Path,PurePosixPath
SHA='eaa35579973ee91ef0bba4b28e6859712a91c83635ceff7cbd9cc48f20389dde'
sha=lambda b:hashlib.sha256(b).hexdigest()
def need(ok,msg):
    if not ok:raise ValueError(msg)
def verify(p):
    a=p/'timing-supplement.tar.gz';index_bytes=(p/'timing-supplement-index.json').read_bytes();index=json.loads(index_bytes);term=json.loads((p/'timing-supplement-terminal.json').read_bytes())
    need(a.stat().st_size==13802402 and sha(a.read_bytes())==SHA==term['archive_sha256'],'exact independent archive copy')
    need(index['file_count']==len(index['files'])==9880 and index['scope_returncode']==1,'original selection index')
    expected=index['files'];seen=set();retained={};verified={};content_by_sha={};total=0
    keep={'post/summary.json','post/metadata-terminal.json','post/reconcile-terminal.json','post/metadata.stdout','post/metadata.stderr','post/reconcile.stdout','post/reconcile.stderr'}
    keep_shas={expected[n]['sha256'] for n in keep if n in expected}
    with tarfile.open(a,'r|gz') as t:
        for member in t:
            path=PurePosixPath(member.name);need((member.isfile() or member.islnk()) and not path.is_absolute() and '..' not in path.parts and member.name not in seen,'safe unique file/hardlink member')
            seen.add(member.name)
            if member.islnk():
                target=PurePosixPath(member.linkname)
                need(not target.is_absolute() and '..' not in target.parts and member.linkname in verified,'safe verified preceding hardlink')
                size,digest=verified[member.linkname]
                content=content_by_sha.get(digest)
            else:
                h=hashlib.sha256();chunks=[];size=0
                collect=member.name=='archive-manifest.json' or member.name in keep or expected[member.name]['sha256'] in keep_shas
                src=t.extractfile(member)
                while True:
                    chunk=src.read(1024*1024)
                    if not chunk:break
                    h.update(chunk);size+=len(chunk)
                    if collect:chunks.append(chunk)
                digest=h.hexdigest();content=b''.join(chunks) if collect else None
            total+=size;verified[member.name]=(size,digest)
            if member.name=='archive-manifest.json':need(content==index_bytes,'original internal index bytes')
            else:
                r=expected[member.name];need(size==r['bytes'] and digest==r['sha256'],'timing member hash '+member.name)
            if content is not None:content_by_sha[digest]=content
            if member.name in keep:
                need(content is not None,'retained metadata hardlink target bytes');retained[member.name]=content
    need(seen==set(expected)|{'archive-manifest.json'} and len(seen)==term['archive_file_count']==9881,'all independent members')
    need(total==term['archive_input_bytes']==131835486,'logical archive bytes')
    j=lambda name:json.loads(retained[name]);summary=j('post/summary.json');metadata=j('post/metadata-terminal.json');first=j('post/reconcile-terminal.json')
    need(metadata['returncode']==0 and first['returncode']==1 and summary['actual_scope_returncode']==1,'preserve three distinct actual statuses')
    need(sha(retained['post/summary.json'])==term['summary_sha256']==metadata['summary_sha256']=='25f6f2b846fe633737cbb32278ee8ce55c0be827801a669bb2f04861d4b2823c','post summary SHA')
    need(sha(retained['post/metadata-terminal.json'])==term['metadata_terminal_sha256']=='d845bb8eb527f5f4b4372c162ce498bcd95b073b6572a86210c225eade3cd920','metadata terminal SHA')
    need(sha(retained['post/reconcile-terminal.json'])==term['raw_phase_terminal_sha256']=='3d22db431cb392cfbe769c3f92aed240131090ea09b3f8450fd1c85251bcddc2','first post actual1 retained')
    need(metadata['window_replay'] is False and metadata['child_replay'] is False and index['raw_replay_runs']==term['raw_replay_runs']==1,'no second replay')
    need(summary['raw_children']==399 and summary['last_verified_native']==398 and summary['complete_windows']==44 and summary['complete_window_children']==396 and len(summary['partial_window_children'])==3,'44 plus partial3')
    need(summary['qualified_windows']==4 and summary['complete_aggregate_rows']==0 and summary['diagnostic2_started'] is False and summary['complete'] is False,'incomplete original timing scope')
    need(summary['primary']['target_gm'] is None and summary['primary']['target_ci95'] is None and summary['primary']['control_floor'] is None and summary['primary']['gate_evaluable'] is False and summary['performance_pass'] is None,'no fabricated GM/CI/gate')
    need(summary['immutable_pin_count']==266 and summary['immutable_pins_equal'] and summary['source_before_after_equal'] and summary['cleanup_ok'] and summary['external_recovery_ok'],'original pins/source/recovery receipt')
    need(len(summary['owned_processes'])==3 and summary['owned_threads']==37 and summary['owned_checkpoint_count']==summary['affinity_checkpoint_count']==3552 and summary['pure_context_checkpoint_count']==1776,'original owned context receipt')
    need(summary['foreign_exit_observed_by_run'] is False and summary['foreign_pidfd_wait_after_abort'] is False and summary['foreign_signals_sent']==0,'foreign exit/wait/signal unknown preserved')
    need(summary['scope_permanently_ended'] and summary['adopted'] is False and summary['leadership_claim'] is False,'ended/not adopted')
    return dict(schema='vort.generic-timing-supplement-offline.v1',verified=True,archive_sha256=SHA,archive_bytes=a.stat().st_size,members=len(seen),logical_bytes=total,scope_exit_code=1,first_post_exit_code=1,metadata_post_exit_code=0,raw_children=399,last_verified_native=398,complete_windows=44,partial_children=3,qualified_windows=4,aggregate_rows=0,GM=None,CI=None,control_floor=None,timing_scope_complete=False,decoder_rerun=False,window_replay=False,child_replay=False,native_execution=False,signals_sent=False,adopted=False,gain_proven=False)
if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--package',type=Path,default=Path(__file__).resolve().parent);p.add_argument('--output',type=Path);a=p.parse_args();text=json.dumps(verify(a.package),indent=2,sort_keys=True)+'\n'
    if a.output:a.output.write_text(text)
    print(text,end='')
