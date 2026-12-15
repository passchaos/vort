#!/usr/bin/env python3
"""Replay Whole X1 source/CG and the fixed seven-row performance screen.

CG approval is distinct from measured benefit. Only package-local pure helpers
and archived bytes are read; no build, codec, profile capture or new timing runs.
"""
import argparse
import copy
from functools import lru_cache
import hashlib
import importlib.util
import json
import math
import os
from pathlib import Path
import re
import statistics
import sys

ROOT=Path(__file__).resolve().parent
SOURCE="src/zstd.zig"
MODULE="src/zstd/literals/huffman_whole_x1_asm.zig"
TESTS="src/zstd/literals/huffman_whole_x1_asm_tests.zig"
BASELINE="f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c"
CANDIDATE="f96107fc723349271192c92b323d48fa6049249a39847362a7e1341c96fc726b"
REFERENCE="8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b"
HELPERS={"replay_support.py":"00bd0a384d586ce01bb5c592f32c0dc106e28d4fc3657ca95c25edcb0dc55e86","benchmark_support.py":"e7b7bcb37ffc353ab770d5ed5c73118eacf8784490798c9b47f5c61900a38c64"}
CONFIG=json.loads(r'''{
  "after": {
    "src/zstd.zig": "ada9ab9b1fea1ab19855bcf773f8b0f6adc39d46a2527f95ea95f70240b7cd7a",
    "src/zstd/literals/huffman_whole_x1_asm.zig": "07f5617f335c8274fea9e176ca36dee888e43272867c9bd940d5d2d1385472a9",
    "src/zstd/literals/huffman_whole_x1_asm_tests.zig": "a1af066cd5a69b4e32c344595bc97cdaaaa3babd56d632289674e7fc91d36f54"
  },
  "functions": {
    "baseline": {
      "asm": "baseline-driver.asm",
      "asm_sha256": "52b33929ed3518020b08f25b6bd6362dfdd78ebb7846f1a7cdfa3217f4fa5652",
      "backward_branch_ranges": [
        {
          "counts": {
            "byte_stores": 0,
            "calls": 0,
            "conditional_branches": 2,
            "instructions": 23,
            "stack_references": 2,
            "table_entry_word_loads": 0
          },
          "end_exclusive": "0x12b2564",
          "start_inclusive": "0x12b2506"
        },
        {
          "counts": {
            "byte_stores": 32,
            "calls": 0,
            "conditional_branches": 5,
            "instructions": 293,
            "stack_references": 28,
            "table_entry_word_loads": 32
          },
          "end_exclusive": "0x12b2bc5",
          "start_inclusive": "0x12b2700"
        },
        {
          "counts": {
            "byte_stores": 20,
            "calls": 0,
            "conditional_branches": 5,
            "instructions": 180,
            "stack_references": 14,
            "table_entry_word_loads": 20
          },
          "end_exclusive": "0x12b2f45",
          "start_inclusive": "0x12b2c40"
        }
      ],
      "calls": [],
      "code": "baseline-driver.code",
      "code_sha256": "cd6e39fa8e6961ea5e61576d174513b3c870176a8ddbb0203015e316e85622c5",
      "counts": {
        "byte_stores": 52,
        "calls": 0,
        "conditional_branches": 21,
        "instructions": 698,
        "stack_references": 100,
        "table_entry_word_loads": 52
      },
      "role": "driver",
      "size": 2919,
      "start": "0x12b2480",
      "symbol": "zstd.decodeFourStreamHuffmanReservoirNative"
    },
    "candidate": {
      "asm": "candidate-driver.asm",
      "asm_sha256": "b9dc8468abc568787d6fed07d3ff3dd000240a51c07cc64bda9fd82ac4e29cc3",
      "backward_branch_ranges": [
        {
          "counts": {
            "byte_stores": 0,
            "calls": 0,
            "conditional_branches": 5,
            "instructions": 253,
            "stack_references": 0,
            "table_entry_word_loads": 32
          },
          "end_exclusive": "0x12b2b0c",
          "start_inclusive": "0x12b26cd"
        },
        {
          "counts": {
            "byte_stores": 20,
            "calls": 0,
            "conditional_branches": 5,
            "instructions": 177,
            "stack_references": 0,
            "table_entry_word_loads": 20
          },
          "end_exclusive": "0x12b2dc3",
          "start_inclusive": "0x12b2b0c"
        }
      ],
      "calls": [],
      "code": "candidate-driver.code",
      "code_sha256": "49ebbf86a4a279d3a73e59d57086979d62c3690c38bb97b9839fbc583b4dd69b",
      "counts": {
        "byte_stores": 20,
        "calls": 0,
        "conditional_branches": 19,
        "instructions": 628,
        "stack_references": 33,
        "table_entry_word_loads": 52
      },
      "role": "driver",
      "size": 2520,
      "start": "0x12b2480",
      "symbol": "zstd.decodeFourStreamHuffmanReservoirNative"
    }
  },
  "identity_sha": "eb89a767953f663164a17e6931e0c949d6c1ea1d7116d5c02cca9bbc8148c0ae",
  "instruction_sha": {
    "baseline": "63ea3985195fe22a1da770501628ad8dfc99d9a93c7ec5ffc66a145e73a9f093",
    "candidate": "135ef07b17190c22c57a28bcfc7ad0dbeddac9aa4b5830705a40aafa7581781b"
  },
  "patch_sha": "c183b107a7fcbe8a257894976b8e34ff314fee343855ccd6f70d1356038a0a05",
  "plan_sha": "940ac29d7bbbd7843309b5f53fdc04a13183734c6e5e7b504f17d10c84ad2441",
  "raw_asm_sha": {
    "baseline": "b88e7b029075a705036581504c6ffbde7b700a043addeb2617ebc460215c9275",
    "candidate": "05281f816d2529fb6ac82a8d19f3b7a5c36340cc533d9d429455cccc1f4db235"
  }
}''')
sys.dont_write_bytecode=True

def local(name):
    file=ROOT/name
    if hashlib.sha256(file.read_bytes()).hexdigest()!=HELPERS[name]:raise ValueError("local helper identity")
    sp=importlib.util.spec_from_file_location(name.removesuffix('.py'),file);m=importlib.util.module_from_spec(sp);sp.loader.exec_module(m);return m

PERFORMANCE_GATE = {'children_per_side': 3, 'cpu_choices': [11, 2, 13, 4, 6], 'every_control_min': 0.98, 'every_row_min': 0.98, 'full_ci_excludes_parity': True, 'full_geomean_min': 1.03, 'full_rows': 144, 'measured': 6, 'no_performance_selected_retries': True, 'outer_rounds': 8, 'pilot_controls': ['nci-64k-cold', 'x-ray-64k-prepared', 'xml-64k-cold'], 'pilot_targets': ['sao-full-cold', 'sao-full-prepared', 'dickens-1m-prepared', 'mozilla-full-prepared'], 'resamples': 2000, 'sao_cold_and_prepared_min': 1.2, 'sibling_busy_max': 0.01, 'target_geomean_min': 1.03, 'target_time_ci_high_max': 1.0, 'warmup': 2}

s=local('replay_support.py');b=local('benchmark_support.py')


def part(files,prefix):return {n[len(prefix):]:v for n,v in files.items() if n.startswith(prefix)}

def gm(values):return math.exp(statistics.mean(math.log(x) for x in values))

@lru_cache(maxsize=64)
def bootstrap(serialized):return b.bootstrap_log_mean(json.loads(serialized),0x20261214,2000)


def rows_from_raw(blob):
    rows=[]
    for line in blob.decode().splitlines():
        match=re.match(r"^\s*([0-9a-f]+):\s+((?:[0-9a-f]{2}\s+)+)(\S+)\s*(.*)$",line)
        if match:rows.append({"pc":hex(int(match[1],16)),"bytes":bytes.fromhex(match[2]).hex(),"op":match[3],"operands":match[4]})
    return rows


def counts(rows):
    return {"instructions":len(rows),"conditional_branches":sum(r["op"].startswith("j") and r["op"]!="jmp" for r in rows),
            "stack_references":sum(bool(re.search(r"\[(?:r|e)(?:sp|bp)[^]]*\]",r["operands"])) for r in rows),"calls":sum(r["op"]=="call" for r in rows),
            "table_entry_word_loads":sum(r["op"]=="movzx" and "WORD PTR [" in r["operands"] for r in rows),"byte_stores":sum(r["op"]=="mov" and r["operands"].startswith("BYTE PTR [") for r in rows)}


def expected_five(rows,lo,hi):
    expected=[("movq","rax,xmm1"),("sub","rax,rdi"),("cmp","rax,0x5"),("jb",hex(hi))]
    bits=("rdx","r12","r13","r15");outputs=("rsi","rbx","rcx","rdi");inputs=("r8","r9","r10","r11")
    for i,input in enumerate(inputs):expected += [("movq","rax,xmm"+str(i+2)),("cmp",input+",rax"),("jb",hex(hi))]
    for symbol in range(5):
        for bit,out in zip(bits,outputs):
            address=out+("+"+hex(symbol) if symbol else "")
            expected += [("mov","rax,"+bit),("shr","rax,0x35"),("movzx","eax,WORD PTR [r14+rax*2]"),("mov","BYTE PTR ["+address+"],al"),("shr","eax,0x8"),("shlx",bit+","+bit+",rax")]
    for bit,input,out in zip(bits,inputs,outputs):
        expected += [("bsf","rax,"+bit),("movq","xmm0,rax"),("shr","rax,0x3"),("sub",input+",rax"),("mov",bit+",QWORD PTR ["+input+"]"),("or",bit+",0x1"),("movq","rax,xmm0"),("and","eax,0x7"),("shlx",bit+","+bit+",rax"),("add",out+",0x5")]
    expected += [("jmp",hex(lo))]
    actual=[(r["op"],hex(int(r["operands"].split()[0],16)) if r["op"].startswith("j") else r["operands"]) for r in rows]
    s.require(actual==expected and len(rows)==177,"complete five guard/store/count-high consume/refill/backedge matches source expansion")


def sources(files):
    before,after=part(files,'source-before/'),part(files,'source-after/')
    s.require(set(before)=={SOURCE} and set(after)=={SOURCE,MODULE,TESTS},'one original Root and two new modules')
    s.require(s.apply_unified_patch(files['full-source.patch'],{SOURCE:before[SOURCE],MODULE:b'',TESTS:b''})==after and s.sha(files['full-source.patch'])==CONFIG['patch_sha'],'three-file source patch reconstruction')
    old,new=before[SOURCE].decode(),after[SOURCE].decode()
    for name in ('decodeFourStreamHuffmanReservoirImpl','decodeCompleteFourStreamHuffman','finishCompleteHuffmanStream','decodeFourStreamHuffmanReservoirPortable'):
        s.require(s.block(old,'fn '+name+'(')==s.block(new,'fn '+name+'('),'old Impl/prepare/tail/portable unchanged')
    original=s.block(old,'fn decodeFourStreamHuffmanReservoirImpl(')[1];whole=s.block(new,'fn decodeFourStreamHuffmanReservoirWholeAsmImpl(')[1]
    s.require(original[:original.index('    if (width <= 7)')]==whole[:whole.index('    huffman_whole_x1_asm.run(')],'original one-time initialization retained')
    publication='    inline for (0..4) |stream_index| {\n        readers[stream_index].remaining_bits'
    s.require(original[original.index(publication):]==whole[whole.index(publication):],'one original final Reader/positions publication')
    clean=new.replace('const huffman_whole_x1_asm = @import("zstd/literals/huffman_whole_x1_asm.zig");\n','',1).replace('    if (comptime huffman_whole_x1_asm.supported) {\n        return decodeFourStreamHuffmanReservoirWholeAsmImpl(readers, positions, ends, width, lookup, dest);\n    }\n','',1)
    start=clean.index('inline fn decodeFourStreamHuffmanReservoirWholeAsmImpl(');end=clean.index('const HuffmanLiteralDecodeState = struct',start)
    s.require(clean[:start]+clean[end:]==old,'Root changes only import/native/ASM/Test support')
    identities=s.document(files,'source-identity.json');s.require(len(identities)==3316 and s.sha(files['source-identity.json'])==CONFIG['identity_sha'],'complete candidate source identity')
    for name,digest in identities.items():s.safe_name(name);s.require(s.HASH.fullmatch(digest),'source digest syntax')
    for name,data in after.items():s.require(s.sha(data)==identities[name]==CONFIG['after'][name],'frozen source identity')
    s.require(identities['src/zstd/literals/huffman_lookup.zig']=='2f3382b2b018e493f06f9081337536ce0b342e7bfb1a00f6776919dd9acb478d','original count-high lookup')
    module=after[MODULE].decode();s.require('lookup_mod.CompleteTable(11)' in module and '.bmi2' in module and '.sse4_1' in module and 'noalias' not in module,'Linux x64 BMI2/SSE4.1 local control')
    s.require(s.sha(after[TESTS])=='a1af066cd5a69b4e32c344595bc97cdaaaa3babd56d632289674e7fc91d36f54','reused independent frozen tests')
    return identities


def expected_eight(rows,lo,hi):
    bits=('rdx','r12','r13','r15');outputs=('rsi','rbx','rcx','rdi');inputs=('r8','r9','r10','r11')
    expected=[('movq','rax,xmm1'),('sub','rax,rdi'),('cmp','rax,0x8'),('jb',hex(hi))]
    for i,reg in enumerate(inputs):expected += [('movq','rax,xmm'+str(i+2)),('cmp',reg+',rax'),('jb',hex(hi))]
    for bit,out in zip(bits,outputs):
        for symbol in range(8):expected += [('mov','rax,'+bit),('shr','rax,0x35'),('movzx','eax,WORD PTR [r14+rax*2]'),('pinsrb','xmm6,eax,'+hex(symbol)),('shr','eax,0x8'),('shlx',bit+','+bit+',rax')]
        expected += [('movq','QWORD PTR ['+out+'],xmm6')]
    for bit,reg,out in zip(bits,inputs,outputs):expected += [('bsf','rax,'+bit),('movq','xmm0,rax'),('shr','rax,0x3'),('sub',reg+',rax'),('mov',bit+',QWORD PTR ['+reg+']'),('or',bit+',0x1'),('movq','rax,xmm0'),('and','eax,0x7'),('shlx',bit+','+bit+',rax'),('add',out+',0x8')]
    expected += [('jmp',hex(lo))]
    actual=[(r['op'],hex(int(r['operands'].split()[0],16)) if r['op'].startswith('j') else r['operands'].replace('+0x0]',']')) for r in rows]
    s.require(actual==expected and len(rows)==253,'eight 32 lookups/PINSRB then four stream stores and ordered refills')


def cg(files,plan):
    metadata=s.document(files,'codegen.json');facts={};variant_rows={}
    s.require(metadata['schema']=='vort.zstd-whole-x1-asm-codegen.v1','Whole X1 CG schema')
    for variant,identity in (('baseline',BASELINE),('candidate',CANDIDATE)):
        record=metadata[variant];s.require(record['executable_sha256']==identity and len(record['functions'])==1,'one complete Native/executable identity')
        fn=record['functions'][0];frozen=CONFIG['functions'][variant]
        s.require(all(fn[k]==frozen[k] for k in ('role','symbol','start','size','asm','asm_sha256','code','code_sha256')),'frozen Native code identity')
        rows=s.document(files,variant+'-instructions.json');raw=files[variant+'-driver.raw.asm'];symbolic=s.instructions(files[fn['asm']]);code=files[fn['code']]
        s.require(rows_from_raw(raw)==rows and [(int(r['pc'],16),r['op'],r['operands']) for r in rows]==[(pc,op,args) for pc,op,args,_ in symbolic],'raw/symbolic/byte instruction agreement')
        start=int(fn['start'],16);pos=start
        for row in rows:
            chunk=bytes.fromhex(row['bytes']);pc=int(row['pc'],16);s.require(pc==pos and 1<=len(chunk)<=15 and code[pc-start:pc-start+len(chunk)]==chunk,'contiguous complete code bytes');pos+=len(chunk)
        s.require(pos==start+fn['size'] and len(code)==fn['size'] and s.sha(code)==fn['code_sha256'] and s.sha(files[fn['asm']])==fn['asm_sha256'],'all Native bytes and SHA')
        s.require(s.sha(raw)==CONFIG['raw_asm_sha'][variant] and s.sha(files[variant+'-instructions.json'])==CONFIG['instruction_sha'][variant],'frozen instruction inputs')
        ranges=[]
        for i,row in enumerate(rows):
            if row['op'].startswith('j') and start<=int(row['operands'].split()[0],16)<int(row['pc'],16):
                lo=int(row['operands'].split()[0],16);hi=int(rows[i+1]['pc'],16) if i+1<len(rows) else pos;ranges.append({'start_inclusive':hex(lo),'end_exclusive':hex(hi),'counts':counts([r for r in rows if lo<=int(r['pc'],16)<hi])})
        s.require(counts(rows)==fn['counts']==record['complete_operation'] and ranges==fn['backward_branch_ranges'] and record['complete_bytes']==len(code) and fn['calls']==[],'complete operation counts, backedges and no calls')
        facts[variant]={'bytes':len(code),'counts':counts(rows),'executable_sha256':identity,'code_sha256':fn['code_sha256']};variant_rows[variant]=rows
    screen=s.document(files,'cg-screen.json');selected={}
    for role,words in (('eight',32),('five',20)):
        match=[r for r in metadata['candidate']['functions'][0]['backward_branch_ranges'] if r['counts']['table_entry_word_loads']==words]
        s.require(len(match)==1 and screen['ranges'][role]==match[0],'exact full phase ranges')
        lo,hi=int(match[0]['start_inclusive'],16),int(match[0]['end_exclusive'],16);selected[role]=[r for r in variant_rows['candidate'] if lo<=int(r['pc'],16)<hi]
        (expected_eight if role=='eight' else expected_five)(selected[role],lo,hi)
    rows=variant_rows['candidate'];eight_index=next(i for i,r in enumerate(rows) if r['pc']==screen['ranges']['eight']['start_inclusive'])
    prefix=rows[eight_index-3:eight_index];s.require([(r['op'],r['operands'].split()[0] if r['op']=='ja' else r['operands']) for r in prefix]==[('movq','rax,xmm7'),('cmp','rax,0x7'),('ja',screen['ranges']['five']['start_inclusive'].removeprefix('0x'))],'one initial width gate before eight/five')
    s.require(len(prefix)+len(selected['eight'])+len(selected['five'])==screen['whole_source_sequence_instructions']==433,'complete source ASM sequence has 433 instructions')
    s.require(all(v is True for v in screen['checks'].values()) and screen['failed_checks']==[] and screen['decision']=='CG_PASS_READY_FOR_SCREEN' and screen['advance_to_timing'] is True and screen['adopted'] is False,'CG pass permits only the later screen')
    gate=plan['codegen_gate'];total=facts['candidate']['counts']
    s.require(total['stack_references']<=gate['whole_operation_stack_references_max'] and total['conditional_branches']<=gate['conditional_branches_max'] and total['calls']==0 and counts(selected['eight'])['stack_references']<=gate['eight_loop_stack_references_max'] and counts(selected['five'])['stack_references']<=gate['five_loop_stack_references_max'],'fixed whole/loop CG gates pass')
    audit=s.document(files,'independent-cg-audit.json');aliases=[r for r in rows if r['op']=='lea' and re.search(r'\[(?:rbp|rsp)',r['operands']) or r['op']=='mov' and r['operands'].split(',')[-1] in ('rbp','rsp') and r['operands'].split(',')[0] not in ('rbp','rsp')]
    s.require(not aliases and audit['frame_pointer_alias_creations']==audit['unaccounted_own_frame_references']==0 and audit['complete']==total and audit['candidate_executable_sha256']==CANDIDATE and audit['all_fixed_CG_gates_pass'] is True and audit['original_433_instruction_sequence_equal'] is True,'complete independent own-frame/source audit')
    return {'whole':facts,'ranges':screen['ranges'],'source_ASM_instructions':433,'CG_passed':True,'own_frame_indirect_references':0}


def validate(files):
    stages=('contracts','probe-build','source-control','reservoir-control','real-control','inplace-control');tests={'contracts':14,'source-control':14,'reservoir-control':12,'real-control':39,'inplace-control':13};filters={'contracts':'Zstd Huffman whole-X1 ASM','source-control':'Zstd source Huffman','reservoir-control':'persistent Huffman reservoir','real-control':'zstd native decoder accepts','inplace-control':'in-place and disjoint'};observed={}
    s.require(s.document(files,'registry.json')['stages']==[{'stage':x,'exit':0} for x in stages],'all ordered validation stages')
    for stage in stages:
        s.require(files[stage+'.exit'].strip()==b'0','final validation exit');argv=s.document(files,stage+'.command.json');target,mode=('build-decode-compare','ReleaseFast') if stage=='probe-build' else ('test-zstd','ReleaseSafe')
        s.require(argv[:5]==['taskset','-c','6','zig','build'] and argv[-1]==target and '-Doptimize='+mode in argv,'matched validation build')
        if stage in filters:s.require([v for v in argv if v.startswith('-Dzstd-test-filter=')]==['-Dzstd-test-filter='+filters[stage]],'exact validation filter')
        summaries=re.findall(r'^Build Summary: (\d+)/(\d+) steps succeeded(?:; (\d+)/(\d+) tests passed)?\s*$',files[stage+'.log'].decode(),re.M);s.require(len(summaries)==1,'one terminal successful summary');steps,total,passed,all_tests=summaries[0];s.require(steps==total and passed==all_tests and (steps,passed)==(('11','') if stage=='probe-build' else ('5',str(tests[stage]))),'full validation counts');observed[stage]={'exit':0,'tests':int(passed) if passed else None,'steps':int(steps)}
    final=s.document(files,'final-verification.json');s.require(final['stages']==observed and final['candidate_executable_sha256']==CANDIDATE and final['independent_cg_passed'] is True and final['adopted'] is False and final['full144_completed'] is False,'final validation/CG identity receipt')
    return observed


def task(frozen,name):
    ids={'sao-full-cold':'zstd_sao_full_3_cold','sao-full-prepared':'zstd_sao_full_3_prepared','dickens-1m-prepared':'zstd_dickens_1048576_3_prepared','mozilla-full-prepared':'zstd_mozilla_full_3_prepared','nci-64k-cold':'zstd_nci_65536_19_cold','x-ray-64k-prepared':'zstd_x-ray_65536_3_prepared','xml-64k-cold':'zstd_xml_65536_19_cold'}
    candidates=[t for t in frozen['tasks'] if '_'.join((t['fixture']['codec'],t['fixture']['name'],t['fixture']['size'],str(t['fixture']['level']),t['lifecycle']))==ids[name]];s.require(len(candidates)==1,'exact frozen lifecycle task');return candidates[0]


def perf_window(files,label,frozen,candidate):
    summary=s.document(files,label+'/summary.json');match=re.fullmatch(r'(.+)-(\d+)-throughput',label);name,cpu=match[1],int(match[2]);t=task(frozen,name);cfg=frozen['config']|{'cpu':cpu};host=summary['host_before']
    s.require(summary['cpu']==cpu and summary['fixture']==t['fixture']['key'] and host==summary['host_after'] and host['logical_cpu']==cpu,'window task and stable host')
    before,after=summary['sibling_ticks_before'],summary['sibling_ticks_after'];s.require(len(before)==len(after)==8 and all(type(x) is int and x>=0 for x in before+after),'eight original SMT ticks');delta=[a-z for z,a in zip(before,after)];s.require(all(x>=0 for x in delta) and sum(delta)>0 and summary['sibling']==(cpu+8)%16 and summary['sibling_busy']==sum(delta[:3]+delta[5:])/sum(delta),'exact physical sibling qualification')
    expected={'base':{'path':frozen['probe'],'sha256':BASELINE},'trial':{'path':candidate['executable'],'sha256':CANDIDATE}};s.require(summary['probes']==expected and len(summary['paired'])==8,'matched probe identities and eight AB/BA outer rounds')
    s.require(files[label+'.exit'].strip()==b'0','window producer terminal exit');expected_files={f'pair{i}-{role}-{n}.json' for i in range(8) for role in ('base','trial') for n in range(3)};s.require({p[len(label)+1:] for p in files if p.startswith(label+'/') and p!=label+'/summary.json'}==expected_files,'all 48 fresh child records retained')
    strata=[];ratios=[];refs=[]
    for i,outer in enumerate(summary['paired']):
        s.require(outer['order']==(['base','trial'] if i%2==0 else ['trial','base']),'outer AB/BA order');selected={}
        for role in outer['order']:
            reports=[]
            for n in range(3):
                raw=s.document(files,f'{label}/pair{i}-{role}-{n}.json');report=s.parse_json(raw['stdout']);s.require(raw['exit_code']==0 and raw['probe']==report and s.sha(raw['stdout'].encode())==raw['stdout_sha256'],'child stdout/report/hash/exit binding')
                s.require(raw['argv']==['taskset','-c',str(cpu)]+b.arguments(expected[role]['path'],t,frozen['references'],cfg),'exact matched lifecycle argv');b.validate_report(report,t,frozen|{'config':cfg,'environment':host,'probe_sha256':expected[role]['sha256']},verify_files=False);reports.append(report)
            choice=b.least_delayed_child(reports);s.require(outer['child_times'][role]=={'selected':choice,'vort_median_ns':[r['summary']['vort_median_ns'] for r in reports],'combined_measured_ns':[b.child_total_ns(r) for r in reports]},'child minimum combined time only');selected[role]=reports[choice]
        base,trial=selected['base'],selected['trial'];s.require([(p['pair_id'],p['first']) for p in base['pairs']]==[(p['pair_id'],p['first']) for p in trial['pairs']],'all six inner pair identities match');strata.append({'pairs':[{'first':p['first'],'vort_ns':q['vort_ns'],'reference_ns':p['vort_ns']} for p,q in zip(base['pairs'],trial['pairs'])]});ratio=base['summary']['vort_median_ns']/trial['summary']['vort_median_ns'];ref=base['summary']['reference_median_ns']/trial['summary']['reference_median_ns'];s.require(outer['candidate_over_baseline']==ratio and outer['co_timed_libzstd']==ref,'selected complete medians');ratios.append(ratio);refs.append(ref)
    stat=bootstrap(json.dumps(strata,separators=(',',':')));s.require(summary['geomean_median_ratio']==gm(ratios) and summary['reference_ratio']==gm(refs) and summary['bootstrap']==stat,'window median GM and paired bootstrap separately replayed')
    return summary,strata


def performance(records,identities):
    files=part(records,'perf-preparation/');plan=s.document(files,'plan.json');frozen=s.document(files,'native-frozen.json');original=s.document(files,'original-fixture-manifest.json');candidate=s.document(files,'candidate.json');registry=s.document(files,'registry.json');ready=s.document(files,'ready.json');gate=plan['gate']
    s.require(frozen['probe_sha256']==BASELINE and frozen['references']['zstd']['file_sha256'][frozen['references']['zstd']['path']]==REFERENCE and frozen['fixtures']==[f for f in original['fixtures'] if f['codec']=='zstd'] and len(frozen['fixtures'])==72 and len(frozen['tasks'])==144,'same f49/default ASM reference and borrowed 72 wires')
    s.require(candidate['executable_sha256']==CANDIDATE and candidate['source_identity']==registry['source_identity']==registry['sources']==identities and s.sha(files['source-preview.json'])==candidate['source_identity_file_sha256'],'same frozen source and exact source-preview bytes')
    expected={registry['source']+'/'+n:v for n,v in identities.items()};expected[frozen['probe']]=BASELINE;expected[candidate['executable']]=CANDIDATE;expected[frozen['references']['zstd']['path']]=REFERENCE
    for fixture in frozen['fixtures']:expected[fixture['input_path']]=fixture['input_sha256'];expected[fixture['encoded_input_path']]=fixture['encoded_sha256']
    s.require(len(expected)==3427 and registry['before_sha256']==registry['after_sha256']==registry['expected_watches']==expected and registry['all_before_after_equal'] is True,'all source/108fixture/probe/library watches remain identical')
    s.require(registry['baseline_source_equivalence']['exit_code']==0 and ready['approval_complete'] is True and ready['cg_passed'] is True and ready['independent_cg_passed'] is True and ready['source_frozen'] is True and ready['candidate_sha256']==CANDIDATE and ready['required_stage_exits']=={n:0 for n in plan['required_stages']},'all validation and independent CG passed before sampling')
    s.require(gate==registry['gate']==PERFORMANCE_GATE and gate['cpu_choices']==[11,2,13,4,6] and gate['sibling_busy_max']==.01 and gate['target_geomean_min']==1.03 and gate['sao_cold_and_prepared_min']==1.2 and gate['every_control_min']==gate['every_row_min']==.98,'unchanged fixed performance thresholds')
    s.require(s.sha(files['helpers/evidence.py'])==b.EVIDENCE_SOURCE_SHA and s.sha(files['helpers/matrix.py'])==b.MATRIX_SOURCE_SHA,'pure report/statistics helpers match actual sampler imports')
    selection=s.document(files,'selection.json');workloads=gate['pilot_targets']+gate['pilot_controls'];s.require(set(selection)==set(workloads),'all seven planned rows');labels={n.removesuffix('/summary.json') for n in files if n.endswith('-throughput/summary.json')};s.require(len(labels)==11,'eleven retained qualified/SMT-rejected windows');windows={n:perf_window(files,n,frozen,candidate) for n in sorted(labels)};rows={};strata=[];used=set();rejected=[]
    for name in workloads:
        item=selection[name];s.require(item['producer_failed'] is False and 1<=len(item['attempts'])<=5,'no producer failures or extra attempts')
        for i,attempt in enumerate(item['attempts']):
            label=name+'-'+str(gate['cpu_choices'][i])+'-throughput';s.require(attempt['window']==label and label in windows and label not in used and attempt['producer_exit']==0,'fixed CPU order and terminal producer');used.add(label);qualified=windows[label][0]['sibling_busy']<=.01;s.require(attempt['qualified'] is qualified,'qualification only from raw SMT');
            if i+1<len(item['attempts']):s.require(not qualified,'no performance-selected retries')
            if not qualified:rejected.append(label)
        label=item['selected'];s.require(label==item['attempts'][-1]['window'] and item['attempts'][-1]['qualified'] is True,'first qualified CPU chosen');summary,draws=windows[label];stat=summary['bootstrap'];lo,hi=stat['ci95'];rows[name]={'qualified':True,'window':label,'candidate_over_baseline':summary['geomean_median_ratio'],'conditional_throughput_ci95':[1/hi,1/lo],'paired_log_bootstrap':stat,'cpu':summary['cpu'],'sibling_busy':summary['sibling_busy']}
        if name in gate['pilot_targets']:strata.extend(draws)
    s.require(used==labels and len(rejected)==4 and len(strata)==32,'all four rejected windows and all 32 target strata retained');target=[rows[n]['candidate_over_baseline'] for n in gate['pilot_targets']];control=[rows[n]['candidate_over_baseline'] for n in gate['pilot_controls']];stat=bootstrap(json.dumps(strata,separators=(',',':')));lo,hi=stat['ci95'];advance=gm(target)>=1.03 and hi<1 and rows['sao-full-cold']['candidate_over_baseline']>=1.2 and rows['sao-full-prepared']['candidate_over_baseline']>=1.2 and min(control)>=.98 and min(target+control)>=.98
    aggregate={'complete':True,'planned_rows':7,'adopted':False,'full144_completed':False,'rows':rows,'target_geomean':gm(target),'control_geomean':gm(control),'target_time_bootstrap':stat,'target_throughput_ci95':[1/hi,1/lo],'screen_can_advance':advance,'scope':'fixed seven-row filter; complete whole/full144 3percent and all floors stillrequired'};s.require(s.document(files,'aggregate.json')==aggregate and advance is False,'complete screen rejects measured performance under unchanged gates')
    state=s.document(files,'state.json');s.require(state['phase']=='complete' and state['terminal'] is True and state['exit']==0 and state['errors']==[] and state['planned_rows']==workloads and files['pilot.exit'].strip()==records['pilot-runner.exit'].strip()==b'0','complete serial screen receipts')
    return {'windows_verified':11,'child_reports_verified':528,'qualified_rows':7,'SMT_rejected_windows':rejected,'target_strata':32,'aggregate':aggregate,'decision':'REJECT_PERFORMANCE'}


def verify(blobs):
    member_count=s.check_inventory(blobs);records=part(blobs,'records/') if 'records/codegen.json' in blobs else blobs;plan=s.document(records,'predeclared-plan.json');s.require(s.sha(records['predeclared-plan.json'])==CONFIG['plan_sha'],'frozen source/CG plan');identity=sources(records);generated=cg(records,plan);validation=validate(records);perf=performance(records,identity)
    if 'records/codegen.json' in blobs:s.require(member_count==660 and len(blobs)==661,'final frozen records inventory')
    post=s.document(records,'source-after-screen.json');s.require(post=={'source_files':3316,'all_unchanged':True,'candidate_executable_sha256':CANDIDATE,'all_watched_inputs_unchanged':True,'pilot_exit':0,'runner_exit':0},'post-screen source/probe/input identity and terminal receipts')
    decision=s.document(records,'decision.json');aggregate=perf['aggregate']
    s.require(decision['schema']=='vort.zstd-whole-x1-asm-decision.v1' and decision['decision']=='REJECT_PERFORMANCE' and decision['CG_passed'] is True and decision['complete_screen'] is True
              and decision['qualified_rows']==7 and decision['windows']==11 and decision['child_reports']==528 and decision['SMT_rejected_windows']==4 and decision['measured_pairs']==3168 and decision['warmup_pairs']==1056,'CG pass remains distinct from complete performance rejection')
    s.require(decision['target_geomean']==aggregate['target_geomean'] and decision['control_geomean']==aggregate['control_geomean'] and decision['target_throughput_ci95']==aggregate['target_throughput_ci95']
              and decision['SAO_cold']==aggregate['rows']['sao-full-cold']['candidate_over_baseline'] and decision['SAO_prepared']==aggregate['rows']['sao-full-prepared']['candidate_over_baseline']
              and decision['weakest_control']==min(aggregate['rows'][n]['candidate_over_baseline'] for n in PERFORMANCE_GATE['pilot_controls'])
              and decision['adopted'] is False and decision['full144_completed'] is False and decision['no_performance_selected_retries'] is True and decision['cross_campaign_increment_claim'] is False,'declared rejection binds all actual ratios and preserved scope')
    next_plan=s.document(records,'next-kernel-plan.json');s.require(next_plan['status']=='unimplemented' and next_plan['performance_predicted'] is False and next_plan['codegen_gate_unchanged']==plan['codegen_gate'] and next_plan['performance_gate_unchanged']==plan['performance_gate'],'unimplemented refill control preserves both gates')
    followup=s.document(records,'followup-audit.json');s.require(records['baseline-caller.code']==records['candidate-caller.code'] and len(records['baseline-caller.code'])==2670
              and s.sha(records['baseline-caller.code'])=='fd9198305dd77dff7f79753657f78599b330680dbbb714fc9b2e867d13e5e93e' and followup['caller_raw_code_identical'] is True
              and followup['causal_cycles_or_throughput_attribution'] is False and followup['dirty_upper_state_or_assist_proven'] is False,'caller raw bytes unchanged without causal or assist claims')
    for variant in ('baseline','candidate'):
        caller=followup['caller_records'][variant];rows=[{'pc':hex(pc),'op':op,'operands':args} for pc,op,args,_ in s.instructions(records[variant+'-caller.asm']) if int(caller['start'],16)<=pc<int(caller['start'],16)+caller['size']]
        s.require(counts(rows)==caller['counts'] and caller['size']==2670 and caller['code_sha256']==s.sha(records[variant+'-caller.code']) and [r['pc'] for r in rows if r['op']=='call' and 'decodeFourStreamHuffmanReservoirNative' in r['operands']]==caller['Native_call_pcs'],'only direct caller static identity and call sites')
    return {'schema':'vort.zstd-whole-x1-asm-replay.v1','complete_replay':True,'raw_members_verified':member_count,'sources':{'files':3316,'full_patch_sha256':CONFIG['patch_sha'],'identity_sha256':CONFIG['identity_sha'],'original_Impl_init_publication_unchanged':True},'codegen':generated,'validation':validation,'performance':perf,'followup':{'caller_code_identical':True,'caller_bytes':2670,'causal_cost_claim':False,'assist_claim':False},'next_plan_implemented':False,'decision':'REJECT_PERFORMANCE','adopted':False,'full144_completed':False,'goal_status':'active','build_executions':0,'codec_executions':0,'timing_executions':0}


def negative_tests(blobs,result):
    root='records/' if 'records/codegen.json' in blobs else '';cases=[]
    def j(label,path,mutate):
        data=dict(blobs);s.change_json(data,root+path,mutate);s.reseal(data);cases.append((label,lambda:verify(data)))
    def value(label,path,mutate):
        data=dict(blobs);data[root+path]=mutate(data[root+path]);s.reseal(data);cases.append((label,lambda:verify(data)))
    value('source-patch-offset','full-source.patch',lambda x:x.replace(b'@@ -1396,6 +1396,7 @@',b'@@ -1397,6 +1396,7 @@',1))
    j('instruction-bytes','candidate-instructions.json',lambda v:v[0].update(bytes='54'))
    j('eight-packing-opcode','candidate-instructions.json',lambda v:next(r for r in v if r['op']=='pinsrb').update(op='pinsrw'))
    j('CG-pass-falsified','cg-screen.json',lambda v:v.update(failed_checks=['whole']))
    j('whole-stack-count','codegen.json',lambda v:v['candidate']['complete_operation'].update(stack_references=0))
    value('missing-validation-exit','inplace-control.exit',lambda x:b'')
    j('source-watch-identity','perf-preparation/registry.json',lambda v:v['after_sha256'].update({next(iter(v['after_sha256'])):'0'*64}))
    j('ready-without-CG','perf-preparation/ready.json',lambda v:v.update(independent_cg_passed=False))
    p='perf-preparation/sao-full-cold-2-throughput/'
    j('child-warmup-dropped',p+'pair0-base-0.json',lambda v:v['probe'].update(warmup_pairs=v['probe']['warmup_pairs'][1:]))
    j('minimum-ratio-child-selection',p+'summary.json',lambda v:v['paired'][0]['child_times']['base'].update(selected=(v['paired'][0]['child_times']['base']['selected']+1)%3))
    j('ABBA-order',p+'summary.json',lambda v:v['paired'][0].update(order=['trial','base']))
    j('SMT-tick-value',p+'summary.json',lambda v:v['sibling_ticks_after'].__setitem__(0,v['sibling_ticks_after'][0]+1))
    j('qualified-window-replaced','perf-preparation/selection.json',lambda v:v['sao-full-cold'].update(selected='sao-full-cold-11-throughput'))
    j('bootstrap-CI',p+'summary.json',lambda v:v['bootstrap'].update(ci95=[.9,.99]))
    j('performance-target-relaxed','perf-preparation/plan.json',lambda v:v['gate'].update(target_geomean_min=.95))
    j('advance-despite-regression','perf-preparation/aggregate.json',lambda v:v.update(screen_can_advance=True))
    j('full144-claim','perf-preparation/aggregate.json',lambda v:v.update(full144_completed=True))
    published=copy.deepcopy(result);published['decision']='ADOPT';cases.append(('published-adoption',lambda:s.check_result(result,published)))
    rejected=[]
    for label,run in cases:
        try:run()
        except (ValueError,KeyError,TypeError,IndexError,StopIteration) as error:rejected.append({'case':label,'rejected':True,'reason':str(error)})
        else:raise ValueError('negative semantic mutation accepted: '+label)
    s.require(len(rejected)>=15,'meaningful semantic negative count');return {'all_rejected':True,'semantic_mutations':len(rejected),'cases':rejected}


def main():
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('--root',type=Path,default=ROOT);parser.add_argument('--check',type=Path);parser.add_argument('--negative-tests',action='store_true');args=parser.parse_args();os.sched_setaffinity(0,{0});blobs=s.load(args.root);result=verify(blobs);output={'result':result,'negative_tests':negative_tests(blobs,result)} if args.negative_tests else result
    if args.check:s.check_result(output,s.parse_json(args.check.read_bytes()))
    print(json.dumps(output,indent=2,sort_keys=True))

if __name__=='__main__':
    try:main()
    except (ValueError,KeyError,TypeError,IndexError,OSError,s.tarfile.TarError) as error:print('replay rejected: '+str(error),file=sys.stderr);sys.exit(1)
