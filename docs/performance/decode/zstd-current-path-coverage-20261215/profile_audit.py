"""Independent bounded ELF/PT_LOAD audit plus passive profile receipt verification.

The attribution replay reuses the archived mapping kernel. This module separately
parses ELF tables and checks raw target IPs, code bytes, sized functions and totals.
"""
import bisect
from collections import Counter
import math
import re
import struct

BASELINE='f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c'
REFERENCE='8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b'
KERNEL_SHA='d9a3958c92a15e35b9dd63835e6591333e9542316466e6601535335ffc537a80'
ATTRIBUTE_SHA='db26b14ee17b3b2b39492b2de839dce701e39bf80a7aeb31350e7cfcaf7e02bb'


class IndependentElf:
    def __init__(self,data,s):
        self.data,self.s=data,s;s.require(len(data)>=64 and data[:6]==b'\x7fELF\x02\x01','bounded ELF64 header');h=struct.unpack_from('<HHIQQQIHHHHHH',data,16)
        s.require(h[0] in (2,3) and h[1]==62 and h[2]==1 and h[7]==64 and h[8]==56 and h[10]==64,'ELF kind, machine and table sizes');phoff,shoff,phnum,shnum=h[4],h[5],h[9],h[11];s.require(0<phnum<1024 and 0<shnum<65536 and phoff+56*phnum<=len(data) and shoff+64*shnum<=len(data),'bounded ELF table extents')
        self.loads=[]
        for i in range(phnum):
            p=struct.unpack_from('<IIQQQQQQ',data,phoff+56*i)
            if p[0]==1:
                s.require(p[2]+p[5]<=len(data) and p[5]<=p[6],'PT_LOAD file/memory bounds');self.loads.append(dict(flags=p[1],offset=p[2],address=p[3],size=p[5],memory=p[6]))
        sections=[struct.unpack_from('<IIQQQQIIQQ',data,shoff+64*i) for i in range(shnum)];self.symbols=[]
        for section in sections:
            if section[1]!=2:continue
            s.require(section[9]==24 and section[5]%24==0 and section[4]+section[5]<=len(data) and section[6]<shnum,'bounded symbol table');names=sections[section[6]];s.require(names[1]==3 and names[4]+names[5]<=len(data),'bounded symbol string table');strings=data[names[4]:names[4]+names[5]]
            for at in range(section[4],section[4]+section[5],24):
                name,info,other,owner,address,size=struct.unpack_from('<IBBHQQ',data,at)
                if not owner or info&15!=2 or not size:continue
                s.require(name<len(strings),'symbol name offset');end=strings.find(b'\0',name);s.require(end>=name,'terminated symbol name');self.symbols.append(dict(name=strings[name:end].decode(),address=address,size=size))
        self.symbols.sort(key=lambda v:(v['address'],v['name']));groups={}
        for v in self.symbols:groups.setdefault((v['address'],v['size']),[]).append(v['name'])
        self.ranges=sorted((at,at+size,names) for (at,size),names in groups.items());self.starts=[v[0] for v in self.ranges]
        self.prefix_max=[]
        for v in self.ranges:self.prefix_max.append(max(v[1],self.prefix_max[-1] if self.prefix_max else 0))

    def code(self,start,end):
        hits=[p for p in self.loads if p['flags']&1 and p['address']<=start<end<=p['address']+p['size']];self.s.require(len(hits)==1,'unique executable file range');p=hits[0];at=p['offset']+start-p['address'];return self.data[at:at+end-start]

    def function(self,ip,symbol):
        i=bisect.bisect_right(self.starts,ip)-1;hits=[]
        while i>=0 and self.prefix_max[i]>ip:
            if ip<self.ranges[i][1]:hits.append(self.ranges[i])
            i-=1
        self.s.require(len(hits)<=1,'no overlapping distinct sized ranges at actual target IP')
        if not hits:return None
        names=hits[0][2];matches=[name for name in names if symbol==name or symbol.startswith(name+'+0x')];self.s.require(len(matches)<=1,'exact sized symbol aliases');return matches[0] if matches else names[0]



def selected_map(sample,maps,s):
    choices=[m for m in maps if m['pid']==sample['pid'] and m['dso']==sample['dso'] and m['time']<=sample['time'] and 'x' in m['flags'] and m['base']<=sample['ip']<m['base']+m['length']];s.require(choices,'preceding executable MMAP contains original IP');return max(choices,key=lambda m:(m['time'],m['ordinal']))


def bias(m,elf,s):
    candidates=[]
    for p in elf.loads:
        if p['flags']&1 and (p['offset']//4096)*4096<=m['offset']<((p['offset']+p['size']+4095)//4096)*4096:candidates.append(m['base']-(p['address']+m['offset']-p['offset']))
    s.require(len(set(candidates))==1,'independent unique PT_LOAD load bias');return candidates[0]


def receipts(files,s,b):
    plan=s.document(files,'plan.json');frozen=s.document(files,'frozen-manifest.json');selection=s.document(files,'selection.json');s.require(s.sha(files['frozen-manifest.json'])==plan['manifest_sha256']=='9600fb0ae6861cd1e6d098a24084dabb83b0a70984a8a4577d160eea4685405d','original profile manifest')
    s.require(plan['schema']=='vort.zstd.current-path-weak-profiles.v1' and plan['codec_cpu_choices']==[11,2,13,4,6] and plan['sibling_busy_limit']==.01 and plan['profile_probe_sha256']==BASELINE and plan['reference']['file_sha256'][plan['reference']['path']]==REFERENCE and plan['profile_probe_instrumented'] is False and plan['throughput_or_leadership_claim'] is False,'fixed uninstrumented original f49/default ASM profiles')
    s.require(plan['event']=='cycles:u' and plan['frequency']==997 and plan['call_graph']=='lbr' and plan['measured_rounds']==6 and plan['warmup']==2 and plan['perf_script_sample_fields']=='pid,tid,time,period,ip,sym,dso' and plan['new_debug_library_build'] is False and plan['performance_selected_retries'] is False,'fixed profile capture and raw field policy')
    expected={plan['profile_probe']:BASELINE,plan['reference']['path']:REFERENCE}
    for row in plan['rows']:
        f=row['task']['fixture'];expected[f['input_path']]=f['input_sha256'];expected[f['encoded_input_path']]=f['encoded_sha256']
    s.require(s.document(files,'identity-before.json')==s.document(files,'identity-after.json')==expected,'all uninstrumented/wire before-after watch receipts');closure=s.document(files,'static-closure.json');s.require(closure['before_sha256']==closure['after_sha256']==closure['expected_sha256']==expected and closure['all_before_after_equal'] is True,'frozen profile watch closure')
    s.require(set(selection)=={r['label'] for r in plan['rows']} and len(selection)==4,'four exact planned profile rows');used=set()
    for row in plan['rows']:
        item=selection[row['label']];s.require(1<=len(item['attempts'])<=5,'bounded profile CPU attempts')
        for i,attempt in enumerate(item['attempts']):
            cpu=plan['codec_cpu_choices'][i];label=row['label']+'-'+str(cpu);s.require(label==attempt['label'] and s.document(files,label+'/receipt.json')==attempt and label not in used,'preserved attempt and fixed CPU order');used.add(label)
            before,after=attempt['sibling_ticks_before'],attempt['sibling_ticks_after'];s.require(len(before)==len(after)==8 and all(type(x) is int and x>=0 for x in before+after),'all eight raw sibling ticks');delta=[a-z for z,a in zip(before,after)];s.require(all(x>=0 for x in delta) and sum(delta)>0,'monotone nonempty SMT interval');busy=sum(delta[:3]+delta[5:])/sum(delta);s.require(attempt['sibling']==(cpu+8)%16 and attempt['sibling_busy']==busy and attempt['qualified'] is (busy<=.01),'raw SMT-only qualification')
            s.require(attempt['cpu']==cpu and attempt['row']==row['label'] and attempt['capture_exit']==0 and attempt['validated_full_output_and_guards'] is True and attempt['scope']==plan['scope'] and s.sha(files[label+'/perf.data'])==attempt['perf_data_sha256'],'profile identity/full output validation and scope')
            config=frozen['config']|{'cpu':cpu,'rounds':6,'warmup':2};argv=['taskset','-c',str(cpu),'perf','record','-F','997','-e','cycles:u','--call-graph','lbr','-o','/tmp/vort-zstd-current-path-coverage-20261215/profiles/'+label+'/perf.data','--']+b.arguments(plan['profile_probe'],row['task'],frozen['references'],config)
            s.require(s.document(files,label+'/record.command.json')==argv and files[label+'/record.exit'].strip()==b'0' and s.parse_json(files[label+'/record.stdout'])==s.document(files,label+'/report.json'),'exact existing profile command/stdout/exit')
            b.validate_report(s.document(files,label+'/report.json'),row['task'],frozen|{'config':config},verify_files=False)
            for stem,mmap in [('raw-samples',False),('raw-mmap-events',True)]:
                command=['perf','script','-G']+(['--show-mmap-events'] if mmap else [])+['-i',argv[12],'-F',plan['perf_script_sample_fields']];s.require(s.document(files,label+'/'+stem+'.command.json')==command and files[label+'/'+stem+'.exit'].strip()==b'0','existing raw sample/MMAP script extraction receipt')
            if i+1<len(item['attempts']):s.require(attempt['qualified'] is False,'no performance-selected retries')
        s.require(item['first_qualified']==item['attempts'][-1]['label'] and item['attempts'][-1]['qualified'] is True,'first qualified profile selected')
    s.require({n.split('/')[0] for n in files if n.endswith('/receipt.json')}==used,'all captured profile attempts retained');return plan


def audit(files,result,linked,s,kernel):
    elves={};shared_elves={};checks=0;unsized=0
    for role,identity in [('native',BASELINE),('libzstd',REFERENCE)]:
        data=files[role+'.elf'];s.require(s.sha(data)==identity,'original offline ELF SHA');ind=IndependentElf(data,s);shared=kernel.Elf(data);s.require(ind.loads==shared.loads and ind.symbols==shared.symbols,'independent ELF/PT_LOAD/sized symbols agree with reused kernel');elves[role]=ind;shared_elves[role]=shared
        nm={}
        for line in files[role+'-symbols.stdout'].decode().splitlines():
            match=re.fullmatch(r'([0-9a-f]+) ([0-9a-f]+) [tT] (.+)',line)
            if match:nm[match[3]]=(int(match[1],16),int(match[2],16))
        for v in ind.symbols:s.require(nm.get(v['name'])==(v['address'],v['size']),'independent exact nm sized range')
    for r in result['machine_ranges']:s.require(s.sha(elves[r['role']].code(r['start'],r['end']))==r['code_sha256'],'complete machine range bytes from independent ELF')
    paths={'native':s.document(files,'plan.json')['profile_probe'],'libzstd':s.document(files,'plan.json')['reference']['path']}
    for label,values in linked.items():
        samples=kernel.samples(files[label+'/raw-samples.stdout']);maps=kernel.mappings(files[label+'/raw-mmap-events.stdout']);expected=[v for v in samples if v['dso'] in paths.values()];s.require(len(values)==len(expected),'all raw target IPs retain the DSO denominator')
        for value,raw in zip(values,expected):
            s.require(all(value[key]==v for key,v in raw.items()) and type(raw['period']) is int and raw['period']>0 and math.isfinite(raw['time']),'raw IP/period/time/sample identity');role=next(role for role,path in paths.items() if path==raw['dso']);elf=elves[role];m=selected_map(raw,maps,s);load_bias=bias(m,elf,s);ip=raw['ip']-load_bias;s.require(value['load_bias']==load_bias and value['linked_ip']==ip and value['role']==role,'independent MMAP/PT_LOAD original linked IP')
            s.require(elf.code(ip,ip+1)==shared_elves[role].code(ip,ip+1) and len(elf.code(ip,ip+1))==1,'independent original target byte agrees with shared kernel')
            function=elf.function(ip,raw['reported_symbol']);regions=[r for r in result['machine_ranges'] if r['role']==role and r['start']<=ip<r['end']];s.require(len(regions)<=1,'independent machine range membership')
            if function is None and regions:function=regions[0]['name']
            s.require(value['exact_function']==function and value['machine_range']==(regions[0]['name'] if regions else None),'independent sized function and ASM alias/range membership');unsized+=function is None;checks+=1
        row=result['rows'][next(key for key,v in result['rows'].items() if v['profile']==label)];s.require(row['samples']==len(samples) and row['period']==sum(v['period'] for v in samples),'all process raw sample/period denominator retained')
        for role,path in paths.items():
            values_for_role=[v for v in expected if v['dso']==path];s.require(row['targets'][role]['samples']==len(values_for_role) and row['targets'][role]['period']==sum(v['period'] for v in values_for_role),'separate exact target DSO sample/period denominator')
    return {'independent_ELF_tables_verified':True,'independent_MMAP_bias_IP_function_ranges_verified':True,'target_IPs_verified':checks,'unsized_target_samples_retained':unsized,'mapping_kernel_reused':True,'independent_full_source_audit':False,'scope':'Reused producer mapping kernel, plus separate bounded ELF/PT_LOAD parser and every archived target IP/period/function/range check; producer perf.data decoding is a receipt; no new profiling or codec execution'}
