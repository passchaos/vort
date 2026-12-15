#!/usr/bin/env python3
"""Replay GPR refill source/CG and the fixed seven-row performance screen.

CG approval is distinct from measured benefit. Only package-local pure helpers
and archived bytes are read; no build, codec, profile capture or new timing runs.
"""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import sys

ROOT=Path(__file__).resolve().parent
SOURCE="src/zstd.zig"
MODULE="src/zstd/literals/huffman_gpr_refill.zig"
TESTS="src/zstd/literals/huffman_gpr_refill_tests.zig"
BASELINE="f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c"
CANDIDATE="b3b01f51a3f25ef14922ce58c68e3209b0e808720da55d670585a0770ed0af42"
REFERENCE="8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b"
HELPERS={'replay_support.py': '00bd0a384d586ce01bb5c592f32c0dc106e28d4fc3657ca95c25edcb0dc55e86', 'benchmark_support.py': 'e7b7bcb37ffc353ab770d5ed5c73118eacf8784490798c9b47f5c61900a38c64', 'performance_replay.py': '0448912c4a8ecdd086db5519293142350d952517dc174ac93f3013f8b6336ec7', 'negative_replay.py': '5c8e6bec00a238796542141e5eb9eab500d405353fb94acfcb46a6db41e44d7c'}
CONFIG=json.loads(r'''{
  "after": {
    "src/zstd.zig": "c3480b5242e00318429d91ce433ced5a39a2fa03d2db64c2be38757f6b106211",
    "src/zstd/literals/huffman_gpr_refill.zig": "a1d2b4bfffdc1c2b5c00e8804b1d450db57a7c1dcaa5ab790f4cc3af9330a306",
    "src/zstd/literals/huffman_gpr_refill_tests.zig": "a1af066cd5a69b4e32c344595bc97cdaaaa3babd56d632289674e7fc91d36f54"
  },
  "functions": {
    "baseline": {
      "role": "driver",
      "symbol": "zstd.decodeFourStreamHuffmanReservoirNative",
      "start": "0x12b2480",
      "size": 2919,
      "asm": "baseline-driver.asm",
      "asm_sha256": "52b33929ed3518020b08f25b6bd6362dfdd78ebb7846f1a7cdfa3217f4fa5652",
      "code": "baseline-driver.code",
      "code_sha256": "cd6e39fa8e6961ea5e61576d174513b3c870176a8ddbb0203015e316e85622c5",
      "counts": {
        "instructions": 698,
        "conditional_branches": 21,
        "stack_references": 100,
        "calls": 0,
        "table_entry_word_loads": 52,
        "byte_stores": 52
      },
      "calls": [],
      "backward_branch_ranges": [
        {
          "start_inclusive": "0x12b2506",
          "end_exclusive": "0x12b2564",
          "counts": {
            "instructions": 23,
            "conditional_branches": 2,
            "stack_references": 2,
            "calls": 0,
            "table_entry_word_loads": 0,
            "byte_stores": 0
          }
        },
        {
          "start_inclusive": "0x12b2700",
          "end_exclusive": "0x12b2bc5",
          "counts": {
            "instructions": 293,
            "conditional_branches": 5,
            "stack_references": 28,
            "calls": 0,
            "table_entry_word_loads": 32,
            "byte_stores": 32
          }
        },
        {
          "start_inclusive": "0x12b2c40",
          "end_exclusive": "0x12b2f45",
          "counts": {
            "instructions": 180,
            "conditional_branches": 5,
            "stack_references": 14,
            "calls": 0,
            "table_entry_word_loads": 20,
            "byte_stores": 20
          }
        }
      ]
    },
    "candidate": {
      "role": "driver",
      "symbol": "zstd.decodeFourStreamHuffmanReservoirNative",
      "start": "0x12b2480",
      "size": 2464,
      "asm": "candidate-driver.asm",
      "asm_sha256": "c40f448a5a7c5607dbba74bfa9314e1457ac655d5fc357d77e284de856660a08",
      "code": "candidate-driver.code",
      "code_sha256": "b373685289181985553235cfb904b62cf1b48008b1910fcc579b8467f7e79857",
      "counts": {
        "instructions": 620,
        "conditional_branches": 19,
        "stack_references": 33,
        "calls": 0,
        "table_entry_word_loads": 52,
        "byte_stores": 20
      },
      "calls": [],
      "backward_branch_ranges": [
        {
          "start_inclusive": "0x12b26cd",
          "end_exclusive": "0x12b2af0",
          "counts": {
            "instructions": 249,
            "conditional_branches": 5,
            "stack_references": 0,
            "calls": 0,
            "table_entry_word_loads": 32,
            "byte_stores": 0
          }
        },
        {
          "start_inclusive": "0x12b2af0",
          "end_exclusive": "0x12b2d8b",
          "counts": {
            "instructions": 173,
            "conditional_branches": 5,
            "stack_references": 0,
            "calls": 0,
            "table_entry_word_loads": 20,
            "byte_stores": 20
          }
        }
      ]
    }
  },
  "identity_sha": "8bb914c29975d5c59a54819b119121103971bf005fcd604225935c89b108dc21",
  "instruction_sha": {
    "baseline": "63ea3985195fe22a1da770501628ad8dfc99d9a93c7ec5ffc66a145e73a9f093",
    "candidate": "d206e4825ce992b1e1f80010f53b88c88b819678eab738f30900ff9bf85ea20a"
  },
  "patch_sha": "e0710fdfc49336ed78bda102df15d947541278c44b1df564dc26bd665b6f70a8",
  "plan_sha": "2210cdaca242c6c558dec4a4ebae733b594cbce23597e74da5c4b3b73a6306ed",
  "raw_asm_sha": {
    "baseline": "b88e7b029075a705036581504c6ffbde7b700a043addeb2617ebc460215c9275",
    "candidate": "a763dc8b158dc98c45aaaf47e1271d30a4e313cc4e1541085eeb67ce6abece00"
  },
  "preimage_sha": "24faaefd3924aeca44e4a470db404ba385fc4a72fcefb2ccfcedc10b11b7e311",
  "previous_module_sha": "07f5617f335c8274fea9e176ca36dee888e43272867c9bd940d5d2d1385472a9"
}''')
sys.dont_write_bytecode=True

def local(name):
    file=ROOT/name
    if hashlib.sha256(file.read_bytes()).hexdigest()!=HELPERS[name]:raise ValueError("local helper identity")
    sp=importlib.util.spec_from_file_location(name.removesuffix('.py'),file);m=importlib.util.module_from_spec(sp);sp.loader.exec_module(m);return m

PERFORMANCE_GATE = {'children_per_side': 3, 'cpu_choices': [11, 2, 13, 4, 6], 'every_control_min': 0.98, 'every_row_min': 0.98, 'full_ci_excludes_parity': True, 'full_geomean_min': 1.03, 'full_rows': 144, 'measured': 6, 'no_performance_selected_retries': True, 'outer_rounds': 8, 'pilot_controls': ['nci-64k-cold', 'x-ray-64k-prepared', 'xml-64k-cold'], 'pilot_targets': ['sao-full-cold', 'sao-full-prepared', 'dickens-1m-prepared', 'mozilla-full-prepared'], 'resamples': 2000, 'sao_cold_and_prepared_min': 1.2, 'sibling_busy_max': 0.01, 'target_geomean_min': 1.03, 'target_time_ci_high_max': 1.0, 'warmup': 2}

s=local('replay_support.py');b=local('benchmark_support.py');p=local('performance_replay.py');n=local('negative_replay.py')


def part(files,prefix):return {n[len(prefix):]:v for n,v in files.items() if n.startswith(prefix)}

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
        expected += [("bsf","rax,"+bit),("mov",bit+",rax"),("shr",bit+",0x3"),("sub",input+","+bit),("mov",bit+",QWORD PTR ["+input+"]"),("or",bit+",0x1"),("and","eax,0x7"),("shlx",bit+","+bit+",rax"),("add",out+",0x5")]
    expected += [("jmp",hex(lo))]
    actual=[(r["op"],hex(int(r["operands"].split()[0],16)) if r["op"].startswith("j") else r["operands"]) for r in rows]
    s.require(actual==expected and len(rows)==173,"complete five guard/store/count-high consume/refill/backedge matches source expansion")


def sources(files):
    before,after=part(files,'source-before/'),part(files,'source-after/')
    s.require(set(before)=={SOURCE} and set(after)=={SOURCE,MODULE,TESTS},'one original Root and two new modules')
    s.require(s.apply_unified_patch(files['full-source.patch'],{SOURCE:before[SOURCE],MODULE:b'',TESTS:b''})==after and s.sha(files['full-source.patch'])==CONFIG['patch_sha'],'three-file source patch reconstruction')
    preimages=s.document(files,'source-preimages.json')
    s.require(preimages=={SOURCE:{'existed':True,'sha256':CONFIG['preimage_sha']},MODULE:{'existed':False,'sha256':None},TESTS:{'existed':False,'sha256':None}} and s.sha(before[SOURCE])==CONFIG['preimage_sha'],'true f49 Root preimage and two new-file preimages')
    previous=files['previous-whole-x1-source.zig'];s.require(s.sha(previous)==CONFIG['previous_module_sha'],'previous whole-X1 module identity')
    prior=previous.decode();module=after[MODULE].decode()
    old_refill='"bsfq %%{s}, %%rax\\nmovq %%rax, %%xmm0\\nshrq $3, %%rax\\nsubq %%rax, %%{s}\\n" ++\n                "movq (%%{s}), %%{s}\\norq $1, %%{s}\\nmovq %%xmm0, %%rax\\nandl $7, %%eax\\n" ++'
    new_refill='"bsfq %%{s}, %%rax\\nmovq %%rax, %%{s}\\nshrq $3, %%{s}\\nsubq %%{s}, %%{s}\\n" ++\n                "movq (%%{s}), %%{s}\\norq $1, %%{s}\\nandl $7, %%eax\\n" ++'
    old_args='.{ bits[i], input[i], input[i], bits[i], bits[i], bits[i], bits[i], output[i] }'
    new_args='.{ bits[i], bits[i], bits[i], bits[i], input[i], input[i], bits[i], bits[i], bits[i], bits[i], output[i] }'
    s.require(prior.count(old_refill)==prior.count(old_args)==2 and prior.replace(old_refill,new_refill).replace(old_args,new_args)==module,'exact two refill templates are the only change from whole-X1; all bounds/packing/clobbers/publication retained')
    old,new=before[SOURCE].decode(),after[SOURCE].decode()
    for name in ('decodeFourStreamHuffmanReservoirImpl','decodeCompleteFourStreamHuffman','finishCompleteHuffmanStream','decodeFourStreamHuffmanReservoirPortable'):
        s.require(s.block(old,'fn '+name+'(')==s.block(new,'fn '+name+'('),'old Impl/prepare/tail/portable unchanged')
    original=s.block(old,'fn decodeFourStreamHuffmanReservoirImpl(')[1];whole=s.block(new,'fn decodeFourStreamHuffmanReservoirGprRefillImpl(')[1]
    s.require(original[:original.index('    if (width <= 7)')]==whole[:whole.index('    huffman_gpr_refill.run(')],'original one-time initialization retained')
    publication='    inline for (0..4) |stream_index| {\n        readers[stream_index].remaining_bits'
    s.require(original[original.index(publication):]==whole[whole.index(publication):],'one original final Reader/positions publication')
    clean=new.replace('const huffman_gpr_refill = @import("zstd/literals/huffman_gpr_refill.zig");\n','',1).replace('    if (comptime huffman_gpr_refill.supported) {\n        return decodeFourStreamHuffmanReservoirGprRefillImpl(readers, positions, ends, width, lookup, dest);\n    }\n','',1)
    start=clean.index('inline fn decodeFourStreamHuffmanReservoirGprRefillImpl(');end=clean.index('const HuffmanLiteralDecodeState = struct',start)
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
    for bit,reg,out in zip(bits,inputs,outputs):expected += [('bsf','rax,'+bit),('mov',bit+',rax'),('shr',bit+',0x3'),('sub',reg+','+bit),('mov',bit+',QWORD PTR ['+reg+']'),('or',bit+',0x1'),('and','eax,0x7'),('shlx',bit+','+bit+',rax'),('add',out+',0x8')]
    expected += [('jmp',hex(lo))]
    actual=[(r['op'],hex(int(r['operands'].split()[0],16)) if r['op'].startswith('j') else r['operands'].replace('+0x0]',']')) for r in rows]
    s.require(actual==expected and len(rows)==249,'eight 32 lookups/PINSRB then four stream stores and ordered refills')


def cg(files,plan):
    metadata=s.document(files,'codegen.json');facts={};variant_rows={}
    s.require(metadata['schema']=='vort.zstd-gpr-refill-codegen.v1','GPR refill CG schema')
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
    s.require(len(prefix)+len(selected['eight'])+len(selected['five'])==screen['whole_source_sequence_instructions']==425,'complete source ASM sequence has 425 instructions')
    s.require(all(v is True for v in screen['checks'].values()) and screen['failed_checks']==[] and screen['decision']=='CG_PASS_READY_FOR_SCREEN' and screen['advance_to_timing'] is True and screen['adopted'] is False,'CG pass permits only the later screen')
    gate=plan['codegen_gate'];total=facts['candidate']['counts']
    s.require(total['stack_references']<=gate['whole_operation_stack_references_max'] and total['conditional_branches']<=gate['conditional_branches_max'] and total['calls']==0 and counts(selected['eight'])['stack_references']<=gate['eight_loop_stack_references_max'] and counts(selected['five'])['stack_references']<=gate['five_loop_stack_references_max'],'fixed whole/loop CG gates pass')
    audit=s.document(files,'independent-cg-audit.json');aliases=[r for r in rows if r['op']=='lea' and re.search(r'\[(?:rbp|rsp)',r['operands']) or r['op']=='mov' and r['operands'].split(',')[-1] in ('rbp','rsp') and r['operands'].split(',')[0] not in ('rbp','rsp')]
    s.require(not aliases and audit['frame_pointer_alias_creations']==audit['unaccounted_own_frame_references']==0 and audit['complete']==total and audit['candidate_executable_sha256']==CANDIDATE and audit['all_fixed_CG_gates_pass'] is True and audit['original_425_instruction_sequence_equal'] is True,'complete independent own-frame/source audit')
    s.require(screen['schema']=='vort.zstd-gpr-refill-cg-screen.v1' and screen['plan_sha256']==CONFIG['plan_sha'] and screen['GP_XMM_bounds_transfers_per_batch']==5 and screen['GP_XMM_refill_transfers_per_batch']==0 and audit['schema']=='vort.zstd-gpr-refill-independent-cg.v1' and audit['refill_reuses_dead_bits_register'] is True and audit['GP_XMM_refill_transfers_per_batch']==0,'GPR refill source/CG control without new registers')
    s.require(audit['readers_restore_pc']=='0x12b2dab' and audit['positions_restore_pc']=='0x12b2dba' and audit['readers_restore_slot']=='rbp-0x30' and audit['positions_restore_slot']=='rbp-0x98','exact original final pointers restore slots')
    for pc,operand in ((audit['readers_restore_pc'],'r14,QWORD PTR [rbp-0x30]'),(audit['positions_restore_pc'],'rdx,QWORD PTR [rbp-0x98]')):
        s.require(any(r['pc']==pc and r['op']=='mov' and r['operands']==operand for r in rows),'Reader/positions restore instruction')
    return {'whole':facts,'ranges':screen['ranges'],'source_ASM_instructions':425,'GP_XMM_refill_transfers_per_batch':0,'CG_passed':True,'own_frame_indirect_references':0}


def validate(files):
    stages=('contracts','probe-build','source-control','reservoir-control','real-control','inplace-control');tests={'contracts':14,'source-control':14,'reservoir-control':12,'real-control':39,'inplace-control':13};filters={'contracts':'Zstd Huffman GPR refill','source-control':'Zstd source Huffman','reservoir-control':'persistent Huffman reservoir','real-control':'zstd native decoder accepts','inplace-control':'in-place and disjoint'};observed={}
    s.require(s.document(files,'registry.json')['stages']==[{'stage':x,'exit':0} for x in stages],'all ordered validation stages')
    for stage in stages:
        s.require(files[stage+'.exit'].strip()==b'0','final validation exit');argv=s.document(files,stage+'.command.json');target,mode=('build-decode-compare','ReleaseFast') if stage=='probe-build' else ('test-zstd','ReleaseSafe')
        s.require(argv[:5]==['taskset','-c','6','zig','build'] and argv[-1]==target and '-Doptimize='+mode in argv,'matched validation build')
        if stage in filters:s.require([v for v in argv if v.startswith('-Dzstd-test-filter=')]==['-Dzstd-test-filter='+filters[stage]],'exact validation filter')
        summaries=re.findall(r'^Build Summary: (\d+)/(\d+) steps succeeded(?:; (\d+)/(\d+) tests passed)?\s*$',files[stage+'.log'].decode(),re.M);s.require(len(summaries)==1,'one terminal successful summary');steps,total,passed,all_tests=summaries[0];s.require(steps==total and passed==all_tests and (steps,passed)==(('11','') if stage=='probe-build' else ('5',str(tests[stage]))),'full validation counts');observed[stage]={'exit':0,'tests':int(passed) if passed else None,'steps':int(steps)}
    final=s.document(files,'final-verification.json');s.require(final['stages']==observed and final['candidate_executable_sha256']==CANDIDATE and final['independent_cg_passed'] is True and final['adopted'] is False and final['full144_completed'] is False,'final validation/CG identity receipt')
    return observed




def verify(blobs):
    member_count=s.check_inventory(blobs);records=part(blobs,'records/') if 'records/codegen.json' in blobs else blobs
    plan=s.document(records,'predeclared-plan.json');s.require(s.sha(records['predeclared-plan.json'])==CONFIG['plan_sha'],'frozen source/CG plan')
    identity=sources(records);generated=cg(records,plan);validation=validate(records);perf=p.performance(records,identity,s,b,PERFORMANCE_GATE);aggregate=perf['aggregate']
    audit=s.document(records,'source-audit.json')
    for key in ('original_reference_unchanged','root_equivalent_to_previous_control_after_names_only','initialization_publication_unchanged','guards_table_packing_clobbers_unchanged','refill_only_semantic_change','no_new_GPR'):
        s.require(audit[key] is True,'source-only control audit: '+key)
    s.require(audit['test_sha256']==CONFIG['after'][TESTS],'source audit reused tests')
    pilot_exit=1 if perf['producer_failed_windows'] else 0 if aggregate['complete'] else 2
    post=s.document(records,'source-after-screen.json');s.require(post=={'source_files':3316,'all_unchanged':True,'candidate_executable_sha256':CANDIDATE,'all_watched_inputs_unchanged':True,'pilot_exit':pilot_exit,'runner_exit':pilot_exit},'post-screen source/probe/input identity and actual terminal receipts')
    decision=s.document(records,'decision.json');retained=perf['child_reports_verified']+perf['failed_child_reports_retained']
    expected={'schema':'vort.zstd-gpr-refill-decision.v1','decision':perf['decision'],'CG_passed':True,'complete_screen':aggregate['complete'],'qualified_rows':perf['qualified_rows'],'windows':perf['windows_retained'],'child_reports':retained,'SMT_rejected_windows':len(perf['SMT_rejected_windows']),
              'target_geomean':aggregate['target_geomean'],'control_geomean':aggregate['control_geomean'],'target_throughput_ci95':aggregate['target_throughput_ci95'],
              'SAO_cold':aggregate['rows']['sao-full-cold']['candidate_over_baseline'],'SAO_prepared':aggregate['rows']['sao-full-prepared']['candidate_over_baseline'],
              'weakest_control':min([aggregate['rows'][n]['candidate_over_baseline'] for n in PERFORMANCE_GATE['pilot_controls']]) if all(aggregate['rows'][n]['qualified'] for n in PERFORMANCE_GATE['pilot_controls']) else None,
              'adopted':False,'full144_completed':False,'goal_status':'active','no_performance_selected_retries':True,'cross_campaign_increment_claim':False}
    s.require(all(decision[k]==v for k,v in expected.items()),'decision binds actual complete/partial statistics, CG/screen distinction and preserved scope')
    if not perf['producer_failed_windows']:
        s.require(decision['measured_pairs']==perf['child_reports_verified']*6 and decision['warmup_pairs']==perf['child_reports_verified']*2,'every complete child retains all six measured/two warm pairs')
    else:
        s.require(decision['measured_pairs'] is None and decision['warmup_pairs'] is None,'failed child timing totals are not asserted')
    return {'schema':'vort.zstd-gpr-refill-replay.v1','complete_replay':True,'raw_members_verified':member_count,
            'sources':{'files':3316,'full_patch_sha256':CONFIG['patch_sha'],'identity_sha256':CONFIG['identity_sha'],'original_Impl_init_publication_unchanged':True,'exact_two_refill_templates_changed':True,'no_new_GPR':True},
            'codegen':generated,'validation':validation,'performance':perf,'decision':perf['decision'],'adopted':False,'full144_completed':False,'goal_status':'active','build_executions':0,'codec_executions':0,'timing_executions':0}


def main():
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('--root',type=Path,default=ROOT);parser.add_argument('--check',type=Path);parser.add_argument('--negative-tests',action='store_true');args=parser.parse_args()
    os.sched_setaffinity(0,{0});blobs=s.load(args.root);result=verify(blobs)
    output={'result':result,'negative_tests':n.negative_tests(blobs,result,verify,s)} if args.negative_tests else result
    if args.check:s.check_result(output,s.parse_json(args.check.read_bytes()))
    print(json.dumps(output,indent=2,sort_keys=True))


if __name__=='__main__':
    try:main()
    except (ValueError,KeyError,TypeError,IndexError,StopIteration,OSError,s.tarfile.TarError) as error:print('replay rejected: '+str(error),file=sys.stderr);sys.exit(1)
