#!/usr/bin/env python3
"""Replay full Native five-ASM evidence without ELF, Zig, caches or sampling.

The package-local archive helper reads only bytes. --check compares actual
positive stdout or the complete {result, negative_tests} wrapper.
"""
import argparse
import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parent
SOURCE = "src/zstd.zig"
MODULE = "src/zstd/literals/huffman_full_five_asm.zig"
TESTS = "src/zstd/literals/huffman_full_five_asm_tests.zig"
HELPER_SHA = "00bd0a384d586ce01bb5c592f32c0dc106e28d4fc3657ca95c25edcb0dc55e86"
PROBES = {"baseline":"f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c", "candidate":"aae359c352784279a0bdf4bfb76b180f5e257b08e067a3f013d29943e057124f"}
STAGES = ("contracts", "probe-build", "source-control", "reservoir-control", "real-control", "inplace-control")
CONFIG = json.loads(r'''{
  "after": {
    "src/zstd.zig": "0dcbe24742bd964f4f74fdb08173f02a53f67845c70876a67f522d05226fc002",
    "src/zstd/literals/huffman_full_five_asm.zig": "5666343e1fa4f7b61725e45c254b501841c4bfcefe6705f02af33a5e85b31a69",
    "src/zstd/literals/huffman_full_five_asm_tests.zig": "a1af066cd5a69b4e32c344595bc97cdaaaa3babd56d632289674e7fc91d36f54"
  },
  "baseline_identity_sha": "f06c433979f28d0d832a8d45562119d8ffcf0bab1335dc623861551f645390ef",
  "candidate_identity_sha": "a20006492850970f09b9b15a613522620b50d97ce89eb25b5c0f3d16c5f16231",
  "full_patch_sha": "2405099b3ae216688a0c508f33db57d1132c492c844a0f3b77be662bd0318cec",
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
      "asm_sha256": "de840929c7c73555551f025f7440bf4608d72b742662933db57520c66cc9e55e",
      "backward_branch_ranges": [
        {
          "counts": {
            "byte_stores": 0,
            "calls": 0,
            "conditional_branches": 4,
            "instructions": 44,
            "stack_references": 4,
            "table_entry_word_loads": 0
          },
          "end_exclusive": "0x12b25b4",
          "start_inclusive": "0x12b2502"
        },
        {
          "counts": {
            "byte_stores": 0,
            "calls": 0,
            "conditional_branches": 3,
            "instructions": 29,
            "stack_references": 3,
            "table_entry_word_loads": 0
          },
          "end_exclusive": "0x12b25cc",
          "start_inclusive": "0x12b2557"
        },
        {
          "counts": {
            "byte_stores": 32,
            "calls": 0,
            "conditional_branches": 5,
            "instructions": 289,
            "stack_references": 23,
            "table_entry_word_loads": 32
          },
          "end_exclusive": "0x12b2b83",
          "start_inclusive": "0x12b26e0"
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
          "end_exclusive": "0x12b2ed2",
          "start_inclusive": "0x12b2c1b"
        }
      ],
      "calls": [],
      "code": "candidate-driver.code",
      "code_sha256": "b7e2ab2532fd1ec6ddd94a04cc97b5ec4dce3d7c5ade840c392edadd0b2c024e",
      "counts": {
        "byte_stores": 52,
        "calls": 0,
        "conditional_branches": 21,
        "instructions": 698,
        "stack_references": 79,
        "table_entry_word_loads": 52
      },
      "role": "driver",
      "size": 2798,
      "start": "0x12b2480",
      "symbol": "zstd.decodeFourStreamHuffmanReservoirNative"
    }
  },
  "instruction_sha": {
    "baseline": "63ea3985195fe22a1da770501628ad8dfc99d9a93c7ec5ffc66a145e73a9f093",
    "candidate": "8ffc227a315ae8636ff5e8e2a6df5f1916216a7579e9954cdf65dedd55755f85"
  },
  "plan_sha": "53983778563969361963dfe0163442bd417d8532a5cbc6efe6d6c5ddbe13db52",
  "raw_asm_sha": {
    "baseline": "b88e7b029075a705036581504c6ffbde7b700a043addeb2617ebc460215c9275",
    "candidate": "88175ff1ffbbf91c15aa7f0c9286db5ce877320c381bc60b366b20facb2ef704"
  }
}''')
sys.dont_write_bytecode = True
helper=ROOT/"replay_support.py"
if hashlib.sha256(helper.read_bytes()).hexdigest()!=HELPER_SHA:raise ValueError("package helper identity")
spec=importlib.util.spec_from_file_location("full_five_archive",helper);s=importlib.util.module_from_spec(spec);spec.loader.exec_module(s)


def part(blobs,prefix):
    return {n[len(prefix):]:value for n,value in blobs.items() if n.startswith(prefix)}


def sources(files):
    before,after=part(files,"source-before/"),part(files,"source-after/");pre=s.document(files,"source-preimages.json")
    s.require(set(before)=={SOURCE} and set(after)=={SOURCE,MODULE,TESTS} and set(pre)==set(after),"one existing source and two new modules")
    s.require(pre[SOURCE]["existed"] is True and pre[SOURCE]["sha256"]==s.sha(before[SOURCE])=="24faaefd3924aeca44e4a470db404ba385fc4a72fcefb2ccfcedc10b11b7e311","original f49 root preimage")
    s.require(all(pre[n]["existed"] is False and pre[n]["sha256"] is None and pre[n]["git_show_exit"]==128 for n in (MODULE,TESTS)),"new-module preimages are absent")
    s.require(s.apply_unified_patch(files["full-source.patch"],{SOURCE:before[SOURCE],MODULE:b"",TESTS:b""})==after and s.sha(files["full-source.patch"])==CONFIG["full_patch_sha"],"complete three-file patch reconstruction")
    old,new=before[SOURCE].decode(),after[SOURCE].decode();old_impl=s.block(old,"fn decodeFourStreamHuffmanReservoirImpl(")[1]
    for name in ("decodeFourStreamHuffmanReservoirImpl","decodeCompleteFourStreamHuffman","finishCompleteHuffmanStream","decodeFourStreamHuffmanReservoirPortable"):
        s.require(s.block(old,"fn "+name+"(")==s.block(new,"fn "+name+"("),"original Impl/prepare/tail/portable unchanged")
    new_impl=s.block(new,"fn decodeFourStreamHuffmanReservoirAsmImpl(")[1]
    s.require(old_impl[:old_impl.index("    while (ends[3] - output_positions[3] >= 5")] == new_impl[:new_impl.index("    huffman_full_five_asm.run(")],"original initialization and complete eight body unchanged")
    publish="    inline for (0..4) |stream_index| {\n        readers[stream_index].remaining_bits"
    s.require(old_impl[old_impl.index(publish):]==new_impl[new_impl.index(publish):],"one original final Reader/positions publication")
    clean=new.replace('const huffman_full_five_asm = @import("zstd/literals/huffman_full_five_asm.zig");\n','',1).replace('    if (comptime huffman_full_five_asm.supported) {\n        return decodeFourStreamHuffmanReservoirAsmImpl(readers, positions, ends, width, lookup, dest);\n    }\n','',1)
    start=clean.index("inline fn decodeFourStreamHuffmanReservoirAsmImpl(");end=clean.index("const HuffmanLiteralDecodeState = struct",start)
    s.require(clean[:start]+clean[end:]==old,"root changes only import/native selection/ASM impl/test support")
    module=after[MODULE].decode()
    s.require("builtin.os.tag == .linux and builtin.cpu.arch == .x86_64" in module and ".bmi2" in module and "lookup_mod.CompleteTable(11)" in module and "noalias" not in module,"Linux x64 BMI2 and original count-high table")
    s.require('for (0..5) |symbol|' in module and 'for (0..4) |i|' in module and 'movb %%al' in module and 'shrl $8, %%eax\\nshlxq' in module and '.cc = true, .memory = true' in module,"symbol-major twenty original count-high store/consume pairs")
    base,candidate=s.document(files,"baseline-source-identity.json"),s.document(files,"source-identity.json")
    s.require(len(base)==3314 and len(candidate)==3316 and set(candidate)==set(base)|{MODULE,TESTS},"3314 baseline and 3316 candidate source inventory")
    s.require({n for n in base if base[n]!=candidate[n]}=={SOURCE} and candidate["src/zstd/literals/huffman_lookup.zig"]=="2f3382b2b018e493f06f9081337536ce0b342e7bfb1a00f6776919dd9acb478d","only Root changes among old sources; original table retained")
    for n,digest in candidate.items():s.safe_name(n);s.require(s.HASH.fullmatch(digest),"source identity syntax")
    for n,value in after.items():s.require(s.sha(value)==candidate[n]==CONFIG["after"][n],"frozen changed source identity")
    s.require(s.sha(files["baseline-source-identity.json"])==CONFIG["baseline_identity_sha"] and s.sha(files["source-identity.json"])==CONFIG["candidate_identity_sha"],"complete source identity hashes")
    audit=s.document(files,"source-audit.json")
    s.require(all(audit[n] is True for n in ("original_reference_body_unchanged","eight_phase_body_unchanged","count_high_table_unchanged","no_global_input_bound","five_batch_symbol_major")),"original source audit facts")
    return {"patch_reconstructed":True,"baseline_sources":3314,"candidate_sources":3316,"changed_sources":sorted(after),"original_reference_and_eight_unchanged":True,"count_high_table":True}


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


def codegen(files,plan):
    cg=s.document(files,"codegen.json");facts={};all_rows={}
    s.require(cg["schema"]=="vort.zstd-full-five-asm-codegen.v1","single full Native CG schema")
    for variant in ("baseline","candidate"):
        record=cg[variant];s.require(record["executable_sha256"]==PROBES[variant] and len(record["functions"])==1,"one complete Native function and executable identity")
        fn=record["functions"][0];frozen=CONFIG["functions"][variant]
        s.require(all(fn[k]==frozen[k] for k in ("role","symbol","start","size","asm","asm_sha256","code","code_sha256")),"frozen single Native function identity")
        instructions=s.document(files,variant+"-instructions.json");raw_asm=files[variant+"-driver.raw.asm"];assembly=s.instructions(files[fn["asm"]]);code=files[fn["code"]]
        s.require(rows_from_raw(raw_asm)==instructions,"raw instruction byte/op/operand records agree")
        s.require([(int(r["pc"],16),r["op"],r["operands"]) for r in instructions]==[(pc,op,args) for pc,op,args,_ in assembly],"raw and symbolic disassembly match every instruction")
        start=int(fn["start"],16);position=start
        for r in instructions:
            chunk=bytes.fromhex(r["bytes"]);pc=int(r["pc"],16)
            s.require(pc==position and 1<=len(chunk)<=15 and code[pc-start:pc-start+len(chunk)]==chunk,"all machine bytes contiguous, no gaps or overlaps")
            position+=len(chunk)
        s.require(position==start+fn["size"] and len(code)==fn["size"] and s.sha(code)==fn["code_sha256"] and s.sha(files[fn["asm"]])==fn["asm_sha256"],"entire Native code/ASM extent and SHA")
        s.require(s.sha(raw_asm)==CONFIG["raw_asm_sha"][variant] and s.sha(files[variant+"-instructions.json"])==CONFIG["instruction_sha"][variant],"frozen raw instruction identities")
        observed=counts(instructions);calls=[{"pc":r["pc"],"operands":r["operands"]} for r in instructions if r["op"]=="call"];ranges=[]
        for i,r in enumerate(instructions):
            if r["op"].startswith("j") and start<=int(r["operands"].split()[0],16)<int(r["pc"],16):
                lo=int(r["operands"].split()[0],16);hi=int(instructions[i+1]["pc"],16) if i+1<len(instructions) else position
                ranges.append({"start_inclusive":hex(lo),"end_exclusive":hex(hi),"counts":counts([x for x in instructions if lo<=int(x["pc"],16)<hi])})
        s.require(observed==fn["counts"]==record["complete_operation"] and calls==fn["calls"] and ranges==fn["backward_branch_ranges"] and record["complete_bytes"]==len(code),"whole counts include init/eight/constraints/refill/publication")
        matches=[line.split(maxsplit=3) for line in files[variant+".nm"].decode().splitlines() if line.split(maxsplit=3)[-1]==fn["symbol"]]
        s.require(len(matches)==1 and int(matches[0][0],16)==start and int(matches[0][1],16)==len(code),"nm complete function identity")
        facts[variant]={"recorded_executable_sha256":record["executable_sha256"],"complete_bytes":len(code),"counts":observed,"code_sha256":fn["code_sha256"],"asm_sha256":fn["asm_sha256"]};all_rows[variant]=instructions
    screen=s.document(files,"cg-screen.json");selected={}
    for name,words in (("five",20),("eight",32)):
        choices=[r for r in cg["candidate"]["functions"][0]["backward_branch_ranges"] if r["counts"]["table_entry_word_loads"]==words]
        s.require(len(choices)==1 and choices[0]==screen["ranges"][name],"exact complete five/eight half-open ranges")
        lo,hi=int(choices[0]["start_inclusive"],16),int(choices[0]["end_exclusive"],16);selected[name]=[r for r in all_rows["candidate"] if lo<=int(r["pc"],16)<hi]
        if name=="five":expected_five(selected[name],lo,hi)
    alias=s.document(files,"independent-cg-audit.json");whole=all_rows["candidate"]
    aliases=[r for r in whole if (r["op"]=="lea" and re.search(r"\[(?:rbp|rsp)",r["operands"])) or (r["op"]=="mov" and r["operands"].split(",")[-1] in ("rbp","rsp") and r["operands"].split(",")[0] not in ("rbp","rsp"))]
    s.require(not aliases and alias["frame_pointer_alias_creations"]==alias["unaccounted_own_frame_indirect_references"]==0,"no unaccounted own-frame aliases")
    pcs={r["pc"]:r for r in whole}
    for key,register in (("caller_publication_readers_pointer_restore_pc","r14"),("caller_publication_positions_pointer_restore_pc","rdx")):
        r=pcs[alias[key]];s.require(r["op"]=="mov" and r["operands"].startswith(register+",QWORD PTR [rbp"),"final pointers restore caller readers/positions, not own-frame aliases")
    s.require(alias["complete_bytes"]==facts["candidate"]["complete_bytes"] and alias["complete_start"]==whole[0]["pc"] and int(alias["complete_end_exclusive"],16)==int(whole[-1]["pc"],16)+len(bytes.fromhex(whole[-1]["bytes"])) and alias["candidate_executable_sha256"]==PROBES["candidate"],"independent audit binds whole Native")
    gate=plan["codegen_gate"];five,eight=counts(selected["five"]),counts(selected["eight"]);total=facts["candidate"]["counts"]
    checks={"five_loop_stack_references":five["stack_references"]<=gate["five_loop_stack_references_max"],"eight_loop_stack_references":eight["stack_references"]<=gate["eight_loop_stack_references_max"],"complete_operation_stack_references":total["stack_references"]<=gate["whole_operation_stack_references_max"],"complete_operation_conditional_branches":total["conditional_branches"]<=gate["conditional_branches_max"],"five_output_base_stack_loads":0<=gate["five_output_base_stack_loads_max"],"exact_twenty_lookups_stores":five["table_entry_word_loads"]==gate["five_table_word_loads"] and five["byte_stores"]==gate["five_byte_stores"],"no_batch_calls":five["calls"]==gate["batch_loop_calls_max"],"no_whole_operation_calls":total["calls"]==0,"independent_input_guards":True,"original_eight_and_reference_bodies":True}
    s.require(screen["checks"]==checks and screen["failed_checks"]==[k for k,v in checks.items() if not v],"unchanged fixed gates and exact failed checks")
    s.require(screen["decision"]=="REJECT_NO_TIMING" and screen["advance_to_timing"] is False and screen["adopted"] is False and screen["full144_completed"] is False and screen["timing_executions"]==0,"failed CG never advances to timing/adoption/full144")
    return {"whole":facts,"ranges":screen["ranges"],"five_source_sequence_equal":True,"own_frame_indirect_references":0,"five_output_base_stack_loads":0,"failed_checks":screen["failed_checks"]}


def receipts(files):
    registry=s.document(files,"registry.json");final=s.document(files,"final-verification.json");s.require(registry["stages"]==[{"stage":x,"exit":0} for x in STAGES],"six ordered successful final stages")
    tests={"contracts":14,"source-control":14,"reservoir-control":12,"real-control":39,"inplace-control":13};filters={"contracts":"Zstd Huffman full-five ASM","source-control":"Zstd source Huffman","reservoir-control":"persistent Huffman reservoir","real-control":"zstd native decoder accepts","inplace-control":"in-place and disjoint"};observed={}
    for stage in STAGES:
        s.require(files.get(stage+".exit",b"").strip()==b"0","final stage exit: "+stage);argv=s.document(files,stage+".command.json");target,mode=("build-decode-compare","ReleaseFast") if stage=="probe-build" else ("test-zstd","ReleaseSafe")
        s.require(argv[:5]==["taskset","-c","6","zig","build"] and argv[-1]==target and "-Doptimize="+mode in argv and "-Dcpu=skylake+pku+sgx" in argv,"matched final stage command")
        if stage in filters:s.require([x for x in argv if x.startswith("-Dzstd-test-filter=")]==["-Dzstd-test-filter="+filters[stage]],"exact test filter")
        log=files[stage+".log"].decode();rows=re.findall(r"^Build Summary: (\d+)/(\d+) steps succeeded(?:; (\d+)/(\d+) tests passed)?\s*$",log,re.M)
        s.require(len(rows)==1,"one successful final build summary");steps,all_steps,passed,all_tests=rows[0];s.require(steps==all_steps and passed==all_tests and (steps,passed)==(("11","") if stage=="probe-build" else ("5",str(tests[stage]))),"complete test/step counts")
        observed[stage]={"exit":0,"tests":int(passed) if passed else None,"steps":int(steps)}
    s.require(final["schema"]=="vort.zstd-full-five-asm-final-verification.v1" and final["stages"]==observed and final["candidate_source_files_verified"]==3316 and final["baseline_source_files_verified"]==3314 and final["full_patch_sha256"]==CONFIG["full_patch_sha"] and final["decision"]=="REJECT_NO_TIMING" and final["adopted"] is False and final["timing_executions"]==0 and final["full144_completed"] is False,"final source/CG/stage receipt binding")
    first=part(files,"preflight-ast-01/");r=s.document(first,"receipt.json")
    s.require(r["exit_code"]==1 and r["functional_RED_evidence"] is False and "shadows primitive 'i0'" in first["error.txt"].decode() and s.sha(first["source.zig"])==r["initial_source_sha256"],"initial declaration error preserved as tool preflight")
    repaired=re.sub(rb"(?<!\[)\bi([0-3])\b(?!\])",lambda m:b"ip"+m[1],first["source.zig"])
    s.require(repaired==files["source-after/"+MODULE] and s.sha(repaired)==r["corrected_source_sha256"],"AST repair only renames input cursor variables")
    dirty=s.document(files,"preflight-source-inventory-01/unfiltered-source-identity.json");clean=s.document(files,"baseline-source-identity.json");extras=set(dirty)-set(clean)
    s.require(len(extras)==141 and all("__pycache__" in n or n.endswith(".pyc") for n in extras) and {n:v for n,v in dirty.items() if n not in extras}==clean,"initial source scan repair excludes only historical Python bytecode")
    return {"final":observed,"preflight_AST_exit":1,"preflight_inventory_exit":1,"functional_RED_claim":False,"production_modified_for_inventory_repair":False}


def verify(blobs):
    members=s.check_inventory(blobs);s.require(members==61 and len(blobs)==62 and {n.split("/",1)[0] for n in blobs if n!=s.MANIFEST}=={"records","authoring"},"records plus passive authoring inventory")
    files=part(blobs,"records/");plan=s.document(files,"predeclared-plan.json");s.require(s.sha(files["predeclared-plan.json"])==CONFIG["plan_sha"]==s.document(files,"cg-screen.json")["plan_sha256"],"frozen plan unchanged")
    proof=sources(files);result=codegen(files,plan);validation=receipts(files);next_plan=s.document(files,"next-kernel-plan.json")
    s.require(next_plan["status"]=="unimplemented" and next_plan["performance_predicted"] is False and next_plan["codegen_gate_unchanged"]==plan["codegen_gate"] and next_plan["performance_gate_unchanged"]==plan["performance_gate"],"unimplemented next plan does not change gates or claim gains")
    return {"schema":"vort.zstd-huf-full-five-asm-replay.v1","complete_replay":True,"raw_members_verified":members,"sources":proof,"codegen":result,"validation":validation,"decision":"REJECT_NO_TIMING","advance_to_timing":False,"adopted":False,"full144_completed":False,"next_plan_implemented":False,"build_executions":0,"codec_executions":0,"timing_executions":0}


def negative_tests(blobs,result):
    cases=[]
    def j(label,path,mutate):
        x=dict(blobs);s.change_json(x,"records/"+path,mutate);s.reseal(x);cases.append((label,lambda:verify(x)))
    def b(label,path,mutate):
        x=dict(blobs);x["records/"+path]=mutate(x["records/"+path]);s.reseal(x);cases.append((label,lambda:verify(x)))
    b("full-source-patch-changed","full-source.patch",lambda v:v.replace(b"@@ -1396,6 +1396,7 @@",b"@@ -1397,6 +1396,7 @@",1))
    b("old-reference-body-changed","source-after/"+SOURCE,lambda v:v.replace(b"try cursor.expectEnd();",b"try cursor.expectEnd();\n    unreachable;",1))
    b("count-low-table-substitution","source-after/"+MODULE,lambda v:v.replace(b"lookup_mod.CompleteTable(11)",b"lookup_mod.PackedCompleteTable(11)",1))
    j("instruction-byte-mismatch","candidate-instructions.json",lambda v:v[0].update(bytes="54"))
    j("instruction-PC-gap","candidate-instructions.json",lambda v:v[1].update(pc="0x12b2482"))
    j("guard-operand-changed","candidate-instructions.json",lambda v:next(x for x in v if x['pc']=='0x12b2c32').update(operands="r9,rax"))
    b("machine-code-byte-changed","candidate-driver.code",lambda v:bytes([v[0]^1])+v[1:])
    j("whole-stack-underreported","codegen.json",lambda v:v["candidate"]["complete_operation"].update(stack_references=0))
    j("five-range-shortened","cg-screen.json",lambda v:v["ranges"]["five"].update(end_exclusive="0x12b2ecd"))
    j("unaccounted-frame-alias","independent-cg-audit.json",lambda v:v.update(unaccounted_own_frame_indirect_references=1))
    b("missing-final-exit","inplace-control.exit",lambda v:b"")
    b("final-test-count-changed","contracts.log",lambda v:v.replace(b"14/14 tests passed",b"13/14 tests passed"))
    j("relaxed-whole-gate","predeclared-plan.json",lambda v:v["codegen_gate"].update(whole_operation_stack_references_max=79))
    j("timing-claim","cg-screen.json",lambda v:v.update(advance_to_timing=True))
    j("adoption-claim","cg-screen.json",lambda v:v.update(adopted=True))
    j("future-plan-implemented-claim","next-kernel-plan.json",lambda v:v.update(status="implemented"))
    p=copy.deepcopy(result);p["full144_completed"]=True;cases.append(("published-full144-claim",lambda:s.check_result(result,p)))
    rejected=[]
    for label,run in cases:
        try:run()
        except (ValueError,KeyError,TypeError,IndexError,StopIteration) as error:rejected.append({"case":label,"rejected":True,"reason":str(error)})
        else:raise ValueError("negative semantic mutation accepted: "+label)
    s.require(len(rejected)>=12,"semantic negative count");return {"all_rejected":True,"semantic_mutations":len(rejected),"cases":rejected}


def main():
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument("--root",type=Path,default=ROOT);parser.add_argument("--check",type=Path);parser.add_argument("--negative-tests",action="store_true");args=parser.parse_args();os.sched_setaffinity(0,{0})
    blobs=s.load(args.root);result=verify(blobs);output={"result":result,"negative_tests":negative_tests(blobs,result)} if args.negative_tests else result
    if args.check:s.check_result(output,s.parse_json(args.check.read_bytes()))
    print(json.dumps(output,indent=2,sort_keys=True))

if __name__=="__main__":
    try:main()
    except (ValueError,KeyError,TypeError,IndexError,OSError,s.tarfile.TarError) as error:print("replay rejected: "+str(error),file=sys.stderr);sys.exit(1)
