"""Offline source, wire and measurement checks for the three independent push studies."""
import argparse,collections,csv,gzip,hashlib,io,json,re,statistics,struct,subprocess,tempfile
from pathlib import Path
from materialize import Assets,sha
from elf_object import compare
here=Path(__file__).resolve().parent
def decoded(data):return subprocess.check_output(['zstd','-qd','-c'],input=data)
def gitobj(kind,b):return hashlib.sha1(kind+b' '+str(len(b)).encode()+b'\0'+b).digest()
def listing(data):
    out={}
    for entry in data.rstrip(b'\0').split(b'\0'):
        a,name=entry.split(b'\t');mode,t,h=a.split();assert t==b'blob' and name not in out
        out[name]=(mode,bytes.fromhex(h.decode()))
    return out
def tree(entries):
    root={}
    for path,item in entries.items():
        parts=path.split(b'/');p=root
        for k in parts[:-1]:p=p.setdefault(k,{})
        p[parts[-1]]=item
    def build(p):
        vals=[]
        for k,v in p.items():
            if isinstance(v,dict):vals.append((k+b'/',b'40000 '+k+b'\0'+build(v)))
            else:vals.append((k,v[0]+b' '+k+b'\0'+v[1]))
        return gitobj(b'tree',b''.join(v for _,v in sorted(vals)))
    return build(root).hex()
def sources(a,tmp,restore=None):
    expected=a.m['trees'];trees={k:listing(a(n)) for k,n in [('base','source/parent.src.ls-tree'),('ring','source/ring.src.ls-tree'),('tables','source/combined.src.ls-tree')]}
    for k,items in trees.items():assert tree(items)==expected[k]
    current={'zstd.zig':a('source/baseline-zstd.zig'),'zstd/decode/stable_driver.zig':a('source/ring-stable-driver.zig'),'zstd/incremental/decoder_tests.zig':a('source/parent-decoder-tests.zig')}
    def apply(src,patch):
        with tempfile.TemporaryDirectory(dir=tmp) as t:
            dst=Path(t)/'src'
            for n,b in src.items():
                f=dst/n;f.parent.mkdir(parents=True,exist_ok=True);f.write_bytes(b)
            subprocess.run(['patch','--batch','--fuzz=0','-p1'],input=patch,cwd=t,check=True,stdout=subprocess.DEVNULL)
            return {str(f.relative_to(dst)):f.read_bytes() for f in dst.rglob('*') if f.is_file()}
    def check(before,after,prior,nxt):
        diff={k for k in set(prior)|set(nxt) if prior.get(k)!=nxt.get(k)}
        actual={n.encode() for n in set(before)|set(after) if before.get(n)!=after.get(n)}
        assert diff==actual
        for k in diff:
            if k in prior:assert prior[k][1]==gitobj(b'blob',before[k.decode()])
            if k in nxt:assert nxt[k][1]==gitobj(b'blob',after[k.decode()])
    for n,b in current.items():assert trees['base'][n.encode()][1]==gitobj(b'blob',b)
    rp=apply(current,gzip.decompress(a('source/ring.patch.gz')));check(current,rp,trees['base'],trees['ring'])
    tp=apply(rp,a('source/tables-over-ring.patch'));check(rp,tp,trees['ring'],trees['tables'])
    hashes={}
    for name,src,prior,file in [('block-loop',current,'base','block-loop.patch.gz'),('grouped',tp,'tables','grouped.patch.gz')]:
        patch=gzip.decompress((here/file).read_bytes());assert sha(patch)==a.m['patches'][name]
        result=apply(src,patch);assert [k for k in src if src[k]!=result[k]]==['zstd.zig']
        if restore:
            for role,files in [('base',src),('candidate',result)]:
                for k,data in files.items():
                    dest=restore/name/role/'src'/k;dest.parent.mkdir(parents=True,exist_ok=True);dest.write_bytes(data)
        n=trees[prior].copy();n[b'zstd.zig']=(n[b'zstd.zig'][0],gitobj(b'blob',result['zstd.zig']));hashes[name]={'base_tree':expected[prior],'derived_candidate_src_tree':tree(n),'baseline_zstd_zig':sha(src['zstd.zig']),'candidate_zstd_zig':sha(result['zstd.zig'])}
    b=a.json('loop/original/build.json');before=b['before'];g=a.json('grouped/original/source.json')
    assert before['zstd_zig_sha256']==hashes['block-loop']['baseline_zstd_zig'] and b['source_sha']==hashes['block-loop']['candidate_zstd_zig']
    assert [g['parent_source'],g['candidate_source']]==[hashes['grouped']['baseline_zstd_zig'],hashes['grouped']['candidate_zstd_zig']]
    assert before['revision']=='273cc7a4f2e99630d2b5badda60684e8ca07103d' and g['rev']=='028c24930ed9f8a97dc72ae27889fb20c5d37748'
    second=a.json('capture/builds/candidate.json');assert second['revision']==g['rev'] and second['src_tree']==expected['tables'] and second['zstd_zig_sha256']==g['parent_source']
    assert sha(a('capture/bridge.zig'))==before['bridge_sha256']==second['bridge_sha256']
    assert sha(a('loop/base-huffman.o'))==before['object_sha256'] and sha(a('loop/candidate-huffman.o'))==second['object_sha256']
    assert compare(a('loop/base-huffman.o'),a('loop/candidate-huffman.o'))==json.loads((here/'huffman-objects.json').read_bytes())
    assert compare(a('loop/base-huffman.o'),a('grouped/huffman.o'))==json.loads((here/'huffman-grouped.json').read_bytes())
    assert before['sha256']==sha(a('loop/base.so'))==sha(a('cycle/base.so')) and b['elf']==sha(a('loop/candidate.so')) and second['sha256']==sha(a('cycle/candidate.so'))
    identities=a.json('grouped/original/identities.json')
    for k,d in identities['archive_files'].items():assert sha(a('grouped/'+k))==d
    assert identities['root_tree']==expected['tables']
    su=a.json('source/refs.json')
    for name,part,lines in [('facebook','facebook/lib/decompress/zstd_decompress_block.c',[(1712,'ZSTD_decompressSequences_body'),(1756,'nbSeq'),(1757,'ZSTD_decodeSequence'),(1758,'ZSTD_execSequence'),(1770,'nbSeq')]),('klauspost','klauspost/zstd/seqdec_generic.go',[(18,'decode(seqs'),(36,'range seqs'),(165,'executeSimple(seqs'),(182,'range seqs')])]:
        b=a('source/'+name);assert su['files'][part]['sha256']==sha(b)
        for i,needle in lines:assert needle in b.decode().splitlines()[i-1]
    return hashes
def wires(a,restore=None):
    st=a.json('sibling/wire-storage.json');physical={}
    for c in ['dickens','ooffice']:
        name=c+'-full.zst';physical[name]=a('sibling/wires/'+name)
    for n,v in st['deltas'].items():physical[n]=a.delta(physical[v['against']],a('sibling/wires/'+v['delta']))
    raw={c:decoded(physical[c+'-full.zst']) for c in ['dickens','ooffice']}
    cap=a.json('capture/fixtures.json');w={};plain={}
    for k,v in cap['rows'].items():
        w[k]=a('wire/'+k) if k.endswith('-slice') else physical[k+'.zst'];plain[k]=decoded(w[k])
        assert sha(w[k])==v['wire_sha'] and sha(plain[k])==v['raw_sha'] and len(plain[k])==v['size'] and len(w[k])==v['wire_bytes']
    reg=a.json('grouped/original/real-fixtures.json')
    for r in reg['rows']:
        k=r['case']
        if k.endswith('-dict'):
            w[k]=physical[k+'.zst'];d=raw[r['corpus']];assert sha(d)==r['original']
            plain[k]=d[r['offset']:r['offset']+r['size']]
            dic=a.tmp/'fixture.dict';dic.write_bytes(d[:r['dictionary_len']])
            assert subprocess.check_output(['zstd','-qd','-D',str(dic),'-c'],input=w[k])==plain[k]
        elif k in ('seam-a','rle-sequences'):w[k]=a('grouped/original/fixtures/'+k+'.wire');plain[k]=decoded(w[k])
        elif k=='raw-control':w[k]=a('wire/raw-control');plain[k]=decoded(w[k])
        assert sha(w[k])==r['wire_sha'] and sha(plain[k])==r['raw_sha'] and len(plain[k])==r['size']
    if restore:
        restore.mkdir(parents=True,exist_ok=True)
        for k,b in w.items():
            (restore/(k+'.wire')).write_bytes(b);(restore/(k+'.plain')).write_bytes(plain[k])
        for r in reg['rows']:
            if r['dictionary_len']:(restore/(r['case']+'.dict')).write_bytes(raw[r['corpus']][:r['dictionary_len']])
    return {k:(sha(w[k]),sha(plain[k]),len(w[k]),len(plain[k])) for k in w}
def block(a,ws):
    p=a.json('loop/row-plan.json');raw=a.json('loop/original/pmu.json')
    assert len(p)==16 and len(raw)==64
    inds=[]
    for ep,roles in [(0,['base','candidate']),(1,['candidate','base'])]:
        for i in (range(16) if ep==0 else reversed(range(16))):
            for role in roles:inds.append((i,ep,role))
    assert [(v['row'],v['epoch'],v['role']) for v in raw]==inds
    out=[]
    for i,row in enumerate(p):
        k=row['case'];contract=None;med={}
        for role in ['base','candidate']:
            counts=[]
            for v in raw:
                if (v['row'],v['role'])!=(i,role):continue
                assert v['driver']==sha(a('loop/pmu-runner.so')) and v['wire']==ws[k][0] and len(v['samples'])==3
                shape=[]
                for s in v['samples']:
                    assert s['ns']==s['cpu_ns']==s['result']==0 and s['enabled']==s['running']>0 and s['instructions']>0
                    assert (s['read'],s['written'])==ws[k][2:];counts.append(s['instructions'])
                    shape.append(tuple(s[z] for z in ['read','written','steps','live','peak','fixed']))
                if contract is None:contract=shape
                assert shape==contract
            assert len(counts)==6;med[role]=statistics.median(counts)
        out.append(dict(row=i,**row,baseline=med['base'],candidate=med['candidate'],candidate_over_base=med['candidate']/med['base'],wire=ws[k][0],raw=ws[k][1]))
    return out

def profiles(a,ws,tmp):
    p=a.json('cycle/original/plan.json');expected=a.json('cycle/original/attribution.json')
    visits=[json.loads(l) for l in a('cycle/original/visits.jsonl').splitlines()]
    assert p['physical_cpu']==1 and p['event']=='cycles:u' and p['period']==200003 and len(visits)==len(expected)==12
    assert p['fixtures']==sha(a('capture/fixtures.json'))
    recorded={s['name']:s for s in visits}; exp={(x['role'],x['case']):x for x in expected}
    assert len(recorded)==len(exp)==12
    rex=re.compile(r'\s*(\d+)\s+([a-f0-9]+) (.*?) \((.*)\)$');offset=re.compile(r'^(.*)\+0x([a-f0-9]+)$')
    answer=[]
    for role in p['roles']:
        name={'base':'base.so','candidate':'candidate.so','ref':'libzstd.so.1.6.0'}[role]
        path='cycle/'+('libzstd.so' if role=='ref' else role+'.so');elf=tmp/name;elf.write_bytes(a(path))
        sh=sha(a(path));assert sh==(p['libzstd'] if role=='ref' else p['images'][role])
        syms={}
        for line in subprocess.check_output(['nm','-n',str(elf)],text=True).splitlines():
            k=line.split(maxsplit=2)
            if len(k)==3 and k[1].lower()=='t':syms[k[2]]=int(k[0],16)
        for case,ic,oc,reps in p['cases']:
            key=case+'-'+role;prefix='cycle/original/'+key;run=a.json(prefix+'.json');rec=recorded[key]
            assert (run['role'],run['case'],run['ic'],run['oc'],run['mode'],run['life'])==(role,case,ic,oc,'owned','warm') and run['affinity']==[1]
            assert run['wire_sha']==ws[case][0] and run['plain_sha']==ws[case][1] and run['sha256']==sh and run['runner_sha']==sha(a('cycle/runner.so'))
            assert run['full_output_equal'] and run['guard_and_input_unchanged'] and len(run['samples'])==reps and all(s['result']==0 and (s['read'],s['written'])==ws[case][2:] for s in run['samples'])
            argv=rec['cmd'];assert argv[:5]==['taskset','-c','1','perf','record'] and argv[argv.index('-e')+1]==p['event'] and int(argv[argv.index('-c',5)+1])==p['period']
            raw=gzip.decompress(a(prefix+'.perf.gz'));assert raw[:8]==b'PERFILE2'
            ai=struct.unpack_from('<Q',raw,24)[0];at,_,config,per,mask,_,flags=struct.unpack_from('<IIQQQQQ',raw,ai)
            assert at==config==0 and per==p['period'] and mask&1 and flags&32
            i,n=struct.unpack_from('<QQ',raw,40);end=i+n;kind=collections.Counter();ips=collections.Counter()
            while i<end:
                t,unused,s=struct.unpack_from('<IHH',raw,i);assert s>=8 and i+s<=end;kind[t]+=1
                if t==9:ips[struct.unpack_from('<Q',raw,i+8)[0]]+=1
                i+=s
            assert i==end
            dsos=collections.Counter();symbols=collections.Counter();addresses=collections.Counter();decoded_ips=collections.Counter()
            for line in gzip.decompress(a(prefix+'.samples.gz')).decode().splitlines():
                if not line.strip():continue
                m=rex.fullmatch(line);assert m and int(m[1])==p['period']
                decoded_ips[int(m[2],16)]+=1;dso=Path(m[4]).name;dsos[dso]+=1
                if dso!=name:continue
                hit=offset.match(m[3]);sym=hit[1] if hit else m[3];symbols[sym]+=1
                if sym in syms:addresses[syms[sym]+(int(hit[2],16) if hit else 0)]+=1
            assert ips==decoded_ips and kind[9]==sum(dsos.values())==rec['samples']
            lines=collections.Counter()
            if role!='ref' and addresses:
                res=subprocess.check_output(['addr2line','-e',str(elf)],input=''.join(f'{ip:x}\n' for ip in addresses),text=True).splitlines()
                assert len(res)==len(addresses)
                for ip,loc in zip(addresses,res):lines[loc.split('/src/',1)[-1]]+=addresses[ip]
            old=exp[role,case]
            assert dict(dsos)==old['dsos'] and dict(symbols)==old['symbols'] and dict(lines)==old['lines']
            own=sum(symbols.values());assert own==old['image_samples'] and kind[9]==old['total']
            methods=sorted(symbols.items(),key=lambda t:(-t[1],t[0]))
            answer.append(dict(case=case,role=role,image_sha256=sh,raw_samples=kind[9],own_samples=own,throttles=kind[5],unthrottles=kind[6],lost_records=kind[2]+kind[13],top=[{'symbol':sym,'samples':n,'percent_own':100*n/own} for sym,n in methods[:5]]))
    return answer
def group(a,ws,restore=None):
    pref='grouped/original/'
    ids=a.json(pref+'identities.json')
    raw=lambda kind:[json.loads(l) for part in [kind,kind+'-rle'] for l in a(pref+part+'/rows.jsonl').splitlines()]
    stats=raw('pmu');counts=raw('counts');assert len(stats)==60 and len(counts)==36
    visits=collections.defaultdict(lambda:collections.defaultdict(list));diags={}
    for r in counts+stats:
        key=r['case'],r['mode'],r['cap'];is_diag=r['role']=='diag'
        assert r['elf']==ids['roles'][r['role']]['public_elf'] and (r['wire'],r['plain'])==ws[r['case']][:2]
        assert r['warm']==(not is_diag) and len(r['samples'])==(1 if is_diag else 3)
        for s in r['samples']:
            assert s['result']==s['ns']==s['cpu_ns']==0 and s['instructions']>0 and s['enabled']==s['running']>0
            assert (s['read'],s['written'])==ws[r['case']][2:]
        if is_diag:
            c=r['counts'];assert c['emitted']==sum(c[n] for n in ['grouped','physical_tail','field_width','terminal','trial_error','checked_unbound'])
            assert key not in diags;diags[key]=c
        else:visits[key][r['role']].append(r)
    assert len(visits)==15 and len(diags)==36
    orig={(x['case'],x['mode'],x['cap']):x for x in a.json(pref+'summary.json')};rows=[]
    for key,groups in visits.items():
        old=orig[key];contract=set();med={}
        for role in ['base','candidate']:
            arr=groups[role];assert len(arr)==2
            med[role]=statistics.median(statistics.median(s['instructions'] for s in r['samples']) for r in arr)
            contract.update(tuple(s[k] for k in ['read','written','steps','live','peak','fixed']) for r in arr for s in r['samples'])
        assert len(contract)==1 and med['base']==old['baseline_instructions'] and med['candidate']==old['candidate_instructions'] and old['counts']==diags[key]
        rows.append(dict(case=key[0],mode=key[1],cap=key[2],baseline=med['base'],candidate=med['candidate'],candidate_over_base=med['candidate']/med['base'],counts=diags[key]))
    base=a.json(pref+'base-report.json');cand=a.json(pref+'candidate-report.json')
    assert base['cases']==cand['cases'] and base['decoder_size']==cand['decoder_size']==21344 and len(base['cases'])==80
    contracts=base['cases']
    for case,r in contracts.items():assert sha(gzip.decompress(a(pref+'observations/'+case+'.jsonl.gz')))==r['trace_sha256']
    stack=a.json(pref+'stack.json');assert len(stack)==6
    for r in stack:
        assert r['elf']==ids['roles'][r['role']]['public_elf'] and r['exit']==0 and r['live_decode'] and r['wire_sha']==ws[r['case']][0]
        assert len(r['records'])==4 and all(q[1:]==[0,0] for q in r['records'])
    txt=a(pref+'logs/focused-tests.log').decode()
    case=re.search(r'GROUP CONTRACT total=(\d+) errors=(\d+) advanced_bits_on_error=(\d+) changed_rep_on_error=(\d+) grouped_success=(\d+) grouped_error_replay=(\d+) physical=(\d+) wide=(\d+) rejected_index=(\d+)',txt)
    assert case and list(map(int,case.groups()))==[288000,235194,49965,37956,6822,288,12000,90,33600]
    assert 'MOVED PUBLIC DECODER steps=3528 input=27128 output=65536' in txt and 'MOVED PUBLIC DECODER steps=3528 input=27128 output=65536' in a(pref+'logs/base-move.log').decode()
    # Verify every original grouped-package file, including the byte-identical gzip/tar envelope.
    import base64,zlib
    layout=json.loads((here/'grouped-image-layout.json').read_bytes())
    unpack=lambda b:zlib.decompress(base64.b64decode(b))
    tar=b''.join(unpack(head)+a('grouped/'+name) for name,head in layout['tar_prefixes'])+unpack(layout['tar_suffix'])
    z=zlib.compressobj(layout['gzip_level'],zlib.DEFLATED,-15)
    wrapper=bytes.fromhex(layout['gzip_header'])+z.compress(tar)+z.flush()+struct.pack('<II',zlib.crc32(tar),len(tar)&0xffffffff)
    assert sha(wrapper)==layout['sha256']
    extras={'images.tar.gz':wrapper,'candidate.patch':gzip.decompress((here/'grouped.patch.gz').read_bytes())}
    if restore:
        dest=restore/'grouped/original'
        dest.mkdir(parents=True,exist_ok=True)
        for n,b in extras.items():(dest/n).write_bytes(b)
    original=a(pref+'SHA256SUMS').decode().splitlines()
    assert len(original)==154
    for row in original:
        h,n=row.split('  ',1)
        assert h==sha(extras[n] if n in extras else a(pref+n)),n
    return rows,dict(cases=len(contracts),steps=sum(r['steps'] for r in contracts.values()),allocation_events=sum(r['allocation_events'] for r in contracts.values()),stack={role:[r['records'][2][0] for r in stack if r['role']==role] for role in ['base','candidate']})
def csvtext(rows,grouped=False):
    out=io.StringIO();w=csv.writer(out,lineterminator='\n');w.writerow(['case','mode','input_cap','output_cap','lifecycle','baseline_instructions','candidate_instructions','change_percent'])
    for r in rows:w.writerow([r['case'],r['mode'],r['cap'] if grouped else r['ic'],r['cap'] if grouped else r['oc'],'warm' if grouped else r['life'],r['baseline'],r['candidate'],format(100*(r['candidate_over_base']-1),'.6f')])
    return out.getvalue().encode()
def main():
    ap=argparse.ArgumentParser();ap.add_argument('--siblings',type=Path);ap.add_argument('--restore',type=Path,help='restore the exact logical inputs and archives into an empty directory');ap.add_argument('--emit',action='store_true',help=argparse.SUPPRESS);opt=ap.parse_args()
    with tempfile.TemporaryDirectory(prefix='verify-push-loop-') as d:
        tmp=Path(d);a=Assets(here,opt.siblings,tmp)
        for h in a.m['objects']:a.get(h)
        src=sources(a,tmp);ww=wires(a);b=block(a,ww);cy=profiles(a,ww,tmp);g,contracts=group(a,ww)
        genuine=[x for x in g if x['mode']=='owned' and x['cap']==4096 and x['case'] in ['dickens-1m','dickens-full','dickens-dict','ooffice-1m','ooffice-full','ooffice-dict']]
        out=dict(block=dict(rows=len(b),visits=64,samples=192,declines=sum(x['candidate_over_base']<1 for x in b),gm_candidate_over_base=statistics.geometric_mean(x['candidate_over_base'] for x in b),minimum_reduction_percent=100*(1-max(x['candidate_over_base'] for x in b)),maximum_reduction_percent=100*(1-min(x['candidate_over_base'] for x in b))),cycles=cy,grouped=dict(rows=len(g),pmu_visits=60,diagnostic_decodes=36,real_owned_gm_candidate_over_base=statistics.geometric_mean(x['candidate_over_base'] for x in genuine),contracts=contracts),source_trees=src)
        assert out['block']['declines']==16 and len(genuine)==6
        bundle={'block-loop.csv':csvtext(b),'grouped.csv':csvtext(g,True),'results.json':(json.dumps(out,indent=2)+'\n').encode()}
        for name,data in bundle.items():
            if opt.emit:(here/name).write_bytes(data)
            else:assert (here/name).read_bytes()==data,name
        if opt.restore:
            opt.restore.mkdir(parents=True,exist_ok=True)
            if any(opt.restore.iterdir()):raise ValueError('restore destination must be empty')
            a.unpack(opt.restore);group(a,ww,opt.restore)
            sources(a,tmp,opt.restore/'derived/source-views');wires(a,opt.restore/'derived/fixtures')
        print(json.dumps({'status':'ok','original_grouped_files_verified':154,'block':out['block'],'cycle_profiles':len(cy),'cycle_sample_records':sum(r['raw_samples'] for r in cy),'grouped':out['grouped'],'wire_sets':len(ww),'assets':len(a.m['objects'])},indent=2))
if __name__=='__main__':main()
