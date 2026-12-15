"""In-memory semantic mutations; no producer bytes or archived files are changed."""
import copy
import re


def run(blobs,result,verify,s):
    root='records/' if 'records/coverage-summary.json' in blobs else '';cases=[]
    def j(label,path,mutate):
        data=dict(blobs);s.change_json(data,root+path,mutate);s.reseal(data);cases.append((label,lambda:verify(data)))
    def byte(label,path,mutate):
        data=dict(blobs);original=data[root+path];data[root+path]=mutate(original);s.require(data[root+path]!=original,'negative changed bytes');s.reseal(data);cases.append((label,lambda:verify(data)))
    path='reports/sao-full-L3-cold/report.json'
    j('decoded-output-hash',path,lambda v:v.update(decoded_sha256='0'*64))
    j('incomplete-observer',path,lambda v:v.update(complete=False))
    j('actual-eight-batch-count',path,lambda v:v['records'][0].update(eight_batches=1))
    j('actual-five-position-count',path,lambda v:v['records'][0].update(five_batches=v['records'][0]['five_batches']+1))
    j('Huffman-width',path,lambda v:v['records'][0]['header'].update(width=0))
    j('initial-five-guard',path,lambda v:v['records'][0].update(initial_five=False))
    j('reservoir-offset',path,lambda v:v['records'][0]['reservoir_offsets'].__setitem__(0,0))
    j('public-call-scope',path,lambda v:v.update(scope='Includes Source and X2 reservoirs'))
    j('prepared-priming-recorded','reports/sao-full-L3-prepared/report.json',lambda v:v.update(recorded_decode_count=2))
    j('input-guard-validation',path,lambda v:v['validation'].update(prefix_guard_unchanged=False))
    j('diagnostic-provenance',path,lambda v:v['provenance'].update(cpu_affinity='11'))
    for name in sorted(blobs):
        if name.startswith(root+'reports/') and name.endswith('/report.json'):
            q=s.document(blobs,name)
            if any(r['route']!='x1' for r in q['records']):
                j('X2-null-reservoirs',name[len(root):],lambda v:next(r for r in v['records'] if r['route']!='x1').update(reader_bits_initial=[1]*4));break
    j('fixed7-summary-promotion','coverage-summary.json',lambda v:v.update(all_eight_batches=0))
    j('header-witness-byte','wire-header-witnesses.json',lambda v:v['wires'][0]['blocks'][0].update(header_hex='000000'))
    j('omitted-payload-authentication','wire-header-witnesses.json',lambda v:v.update(original_payload_bytes_archived=True))
    j('disabled-code-sized-range','disabled-code-proof.json',lambda v:next(iter(v['functions'].values())).update(bytes=1))
    selection=s.document(blobs,root+'profiles/selection.json');row=sorted(selection)[0];label=selection[row]['first_qualified'];prefix='profiles/'+label+'/'
    data=dict(blobs);receipt=s.document(data,root+prefix+'receipt.json');receipt['sibling_ticks_after'][0]+=1;s.change_json(data,root+'profiles/selection.json',lambda v:v[row]['attempts'].__setitem__(0,receipt));data[root+prefix+'receipt.json']=s.json.dumps(receipt).encode();s.reseal(data);cases.append(('SMT-eight-raw-ticks',lambda:verify(data)))
    j('profile-scope',prefix+'receipt.json',lambda v:v.update(scope='Per-operation causal cycles'))
    byte('profile-binary-identity',prefix+'perf.data',lambda v:bytes([v[0]^1])+v[1:])
    plan=s.document(blobs,root+'profiles/plan.json');target=plan['profile_probe']
    def change_sample(raw,period=False):
        lines=raw.decode().splitlines(True)
        for i,line in enumerate(lines):
            if line.rstrip().endswith('('+target+')'):
                m=re.fullmatch(r'(\s*\d+/\d+\s+\d+\.\d+:\s+)(\d+)(\s+)([0-9a-f]+)(.*)',line.rstrip('\n'));s.require(m is not None,'negative raw sample parse');lines[i]=m[1]+(str(int(m[2])+1) if period else m[2])+m[3]+(m[4] if period else format(int(m[4],16)+1,'x'))+m[5]+'\n';return ''.join(lines).encode()
        raise ValueError('no target raw sample')
    byte('original-IP-period',prefix+'raw-samples.stdout',lambda v:change_sample(v,True))
    byte('original-IP-address',prefix+'raw-samples.stdout',change_sample)
    def change_map(raw):
        lines=raw.decode().splitlines(True)
        for i,line in enumerate(lines):
            if 'PERF_RECORD_MMAP2' in line and line.rstrip().endswith(target):
                lines[i]=re.sub(r' @ (?:0x)?([0-9a-f]+) ',lambda m:' @ 0x'+format(int(m[1],16)+4096,'x')+' ',line,count=1);return ''.join(lines).encode()
        raise ValueError('no target MMAP')
    byte('MMAP-PT_LOAD-bias',prefix+'raw-mmap-events.stdout',change_map)
    def change_nm(raw):
        lines=raw.decode().splitlines(True)
        for i,line in enumerate(lines):
            if line.rstrip().endswith(' zstd.decodeFourStreamHuffmanReservoirNative'):
                fields=line.split(maxsplit=3);fields[1]=format(int(fields[1],16)+1,'016x');lines[i]=' '.join(fields).rstrip()+'\n';return ''.join(lines).encode()
        raise ValueError('no sized native nm')
    byte('nm-sized-function-range','profiles/native-symbols.stdout',change_nm)
    j('machine-range-endpoint','profiles/attribution.json',lambda v:v['machine_ranges'][0].update(end=v['machine_ranges'][0]['end']+1))
    byte('ELF-code-byte','profiles/native.elf',lambda v:v[:4096]+bytes([v[4096]^1])+v[4097:])
    def drop_unsized(v):
        for r in v['rows'].values():
            functions=r['targets']['libzstd']['functions'];matches=[f for f in functions if f['name']=='<no-sized-ELF-function>']
            if matches:functions.remove(matches[0]);return
        raise ValueError('no unsized denominator sample')
    j('unsized-PLT-denominator-dropped','profiles/attribution.json',drop_unsized)
    j('goal-marked-complete','plan.json',lambda v:v.update(goal_status='complete'))
    published=copy.deepcopy(result);published['performance_claim']=True;cases.append(('published-performance-claim',lambda:s.check_result(result,published)))
    cases.append(('negative-check-output-shape',lambda:s.check_result({'result':result,'negative_tests':{}},result)))
    rejected=[]
    for label,call in cases:
        try:call()
        except (ValueError,KeyError,TypeError,IndexError,StopIteration,RuntimeError) as error:rejected.append({'case':label,'rejected':True,'reason':str(error)})
        else:raise ValueError('negative semantic mutation accepted: '+label)
    s.require(len(rejected)>=12,'required independent semantic negative count')
    return {'all_rejected':True,'semantic_mutations':len(rejected),'cases':rejected,'producer_or_archive_files_mutated':False}
