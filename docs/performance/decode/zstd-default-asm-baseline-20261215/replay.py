#!/usr/bin/env python3
"""Strict offline default-ASM caller-buffer baseline replay; no new measurements.

The final runner adapter is added only after its actual row/window schema is
frozen. Median-time geometric means and paired bootstrap results stay separate.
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

ROOT = Path(__file__).resolve().parent
PROBE_SHA = "f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c"
ASM_SHA = "8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b"
CONFIG = json.loads(r'''{"manifest_sha256": "9600fb0ae6861cd1e6d098a24084dabb83b0a70984a8a4577d160eea4685405d", "original_sha256": "637badafeff53f983b3acdf6337ac43321f28127a1ff2f4db3b511f4e57a2263", "source_identity_sha256": "50bcd44f48f13a0ba5d6cffb63b2db50f7912a2bc477d69313d64a56e7f4c108"}''')
HELPERS = {"replay_support.py":"c8ba693416439fc590a3be45c9fbf2303daf6690533982027d0bdff05f47f0e3", "benchmark_support.py":"e7b7bcb37ffc353ab770d5ed5c73118eacf8784490798c9b47f5c61900a38c64"}
sys.dont_write_bytecode = True

def local(name):
    file = ROOT / name
    if hashlib.sha256(file.read_bytes()).hexdigest() != HELPERS[name]: raise ValueError("local helper identity")
    spec = importlib.util.spec_from_file_location(name.removesuffix(".py"), file); module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
    return module

s = local("replay_support.py")
b = local("benchmark_support.py")


def verify_manifest(files):
    manifest, original = s.document(files,"manifest.json"), s.document(files,"original-frozen.json")
    s.require(s.sha(files["manifest.json"]) == CONFIG["manifest_sha256"] and s.sha(files["original-frozen.json"]) == CONFIG["original_sha256"], "frozen manifests unchanged")
    s.require(manifest["schema"] == "vort.zstd-default-asm-baseline.v1" and manifest["probe_sha256"] == original["probe_sha256"] == PROBE_SHA, "unmodified f49 probe identity")
    identities = s.document(files,"source-identity.json")
    s.require(len(identities) == manifest["source"]["files"] == 3314 and s.sha(files["source-identity.json"]) == manifest["source"]["identity_sha256"] == CONFIG["source_identity_sha256"], "whole unmodified source identity")
    for name, digest in identities.items(): s.safe_name(name); s.require(isinstance(digest,str) and s.HASH.fullmatch(digest), "source identity syntax")
    s.require(identities["tools/decode/evidence.py"] == b.EVIDENCE_SOURCE_SHA and identities["tools/decode/matrix.py"] == b.MATRIX_SOURCE_SHA, "report/statistical helper source equivalence")
    s.require(manifest["source"]["production_epoch"] == original["source"]["revision"] and files["source-equivalence.exit"].strip() == b"0" and files["source-equivalence.log"] == b"", "source-equivalent baseline receipt")
    s.require(s.document(files,"source-equivalence.command.json") == ["git","diff","--exit-code",original["source"]["revision"],"--","src","tools","build","build.zig","build.zig.zon"], "source equivalence command scope")
    s.require(manifest["fixtures"] == [f for f in original["fixtures"] if f["codec"] == "zstd"] and manifest["tasks"] == [t for t in original["tasks"] if t["fixture"]["codec"] == "zstd"], "72 borrowed wires and 144 unchanged lifecycle tasks")
    s.require(len(manifest["fixtures"]) == 72 and len(manifest["tasks"]) == manifest["expected_rows"] == 144, "complete matrix dimensions")
    dimensions = {(t["fixture"]["name"],t["fixture"]["size"],t["fixture"]["level"],t["lifecycle"]) for t in manifest["tasks"]}
    names = {f["name"] for f in manifest["fixtures"]}
    s.require(len(names) == 12 and dimensions == {(name,size,level,life) for name in names for size in ("65536","1048576","full") for level in (3,19) for life in ("cold","prepared")}, "all equal-row Silesia dimensions")
    config = manifest["config"]
    s.require(config["children"] == 3 and config["rounds"] == 6 and config["warmup"] == 2 and config["iterations"] == {"65536":100,"1048576":20,"full":1} and config["target_cpu"] == "skylake+pku+sgx", "matched fresh-child lifecycle schedule")
    s.require(manifest["fixed_cpu_order"] == [11,2,13,4,6] and manifest["sibling_busy_max"] == .01 and manifest["no_performance_selected_retries"] is True, "fixed first-qualified CPU policy")
    reference, build = manifest["references"]["zstd"], s.document(files,"asm-reference-build.json")
    s.require(reference["file_sha256"][reference["path"]] == ASM_SHA and reference["asm_enabled"] is True and reference["version"] == "1.6.0" and reference["source_revision"] == build["revision"] == "01b7154f1172432f8abe9b3bb9909e14a1176b7d", "default ASM library identity")
    s.require(build["library_path"] == reference["path"] and build["checksums_sha256"][reference["path"]] == ASM_SHA and build["build_exit_code"] == build["static_evidence_exit_code"] == 0 and build["ASM_enabled_static_proof"] is True and build["actual_make_switch"] == "ZSTD_NO_ASM=0", "default upstream Make ASM build proof")
    return manifest


def task_id(task):
    f=task["fixture"]
    return f"{f['codec']}_{f['name']}_{f['size']}_{f['level']}_{task['lifecycle']}"


def gm(values):
    return math.exp(statistics.mean(math.log(x) for x in values))


@lru_cache(maxsize=16)
def paired_bootstrap(serialized,seed):
    return b.bootstrap_log_mean(json.loads(serialized),seed,2000)


def window(files,label,task,manifest):
    epoch="completion-01/" if label.startswith("completion-01/") else ""
    key,cpu_label=label.removeprefix(epoch).rsplit("/",1);cpu=int(cpu_label.removeprefix("cpu"));prefix=epoch+"rows/"+key+"/"+cpu_label+"/"
    raw=s.document(files,prefix+"window.json")
    s.require(key==task_id(task) and cpu_label=="cpu"+str(cpu) and raw["cpu"]==cpu and raw["task"]==task,"window task/CPU identity")
    s.require(cpu in manifest["fixed_cpu_order"] and raw["sibling"]==(cpu+8)%16,"declared CPU and physical sibling")
    before,after=raw["ticks_before"],raw["ticks_after"]
    s.require(len(before)==len(after)==8 and all(type(x) is int and x>=0 for x in before+after),"eight original CPU tick fields")
    delta=[a-z for z,a in zip(before,after)]
    s.require(all(x>=0 for x in delta) and sum(delta)>0,"monotonic original tick interval")
    busy=sum(delta[:3]+delta[5:])/sum(delta)
    s.require(raw["sibling_busy"]==busy and raw["qualified"] is (busy<=manifest["sibling_busy_max"]),"SMT qualification from raw ticks only")
    host=raw["host_before"]
    s.require(host==raw["host_after"] and host["logical_cpu"]==cpu
              and all(host[k]==manifest["environment"][k] for k in ("platform","machine_id_sha256","cpu_model","zig_version")),"matched immutable per-window host snapshots")
    s.require(raw["rss_scope"]=="whole isolated child, including both codecs, libraries, validation and buffers","RSS whole-child scope")
    s.require(len(raw["children"])==3 and [x["index"] for x in raw["children"]]==[0,1,2],"three fresh child reports")
    cfg=manifest["config"]|{"cpu":cpu};child_manifest=manifest|{"config":cfg,"environment":host}
    for i,child in enumerate(raw["children"]):
        report=s.document(files,prefix+f"child{i}.stdout")
        s.require(child["probe"]==report and files[prefix+f"child{i}.exit"].strip()==b"0","raw child/report/terminal receipt")
        b.validate_report(report,task,child_manifest,verify_files=False)
        argv=s.document(files,prefix+f"child{i}.command.json")
        s.require(argv[:4]==["/usr/bin/time","-f","%M","-o"] and argv[4].endswith("/"+prefix+f"child{i}.rss.txt")
                  and argv[5:]==["taskset","-c",str(cpu)]+b.arguments(manifest["probe"],task,manifest["references"],cfg),"exact timed-child command and lifecycle")
        rss=files[prefix+f"child{i}.rss.txt"].strip()
        s.require(re.fullmatch(rb"[0-9]+",rss) and int(rss)>0 and child["rss_kib"]==int(rss),"measured whole-child peak RSS in KiB")
        s.require(child["total_ns"]==b.child_total_ns(report),"combined native+reference measured time")
    chosen=b.least_delayed_child([x["probe"] for x in raw["children"]])
    s.require(raw["selected_child"]==chosen,"least-delayed child, never minimum ratio or RSS")
    return raw


def groups(rows):
    output={}
    for index,life in enumerate(("all","cold","prepared")):
        selected=rows if life=="all" else [x for x in rows if x["task"]["lifecycle"]==life]
        if not selected:continue
        reports=[x["children"][x["selected_child"]]["probe"] for x in selected]
        ratios=[r["summary"]["reference_median_ns"]/r["summary"]["vort_median_ns"] for r in reports]
        minimal=[{"pairs":[{k:q[k] for k in ("first","vort_ns","reference_ns")} for q in r["pairs"]]} for r in reports]
        boot=paired_bootstrap(json.dumps(minimal,separators=(",",":")),0x20261215+index)
        rates={side:gm(x["task"]["fixture"]["input_bytes"]*x["task"]["iterations"]*1e9/
                      (x["children"][x["selected_child"]]["probe"]["summary"][side+"_median_ns"]*(1<<20)) for x in selected) for side in ("vort","reference")}
        weak=min(range(len(selected)),key=lambda i:ratios[i])
        output[life]={"rows":len(selected),"vort_over_reference":gm(ratios),"vort_mib_per_second":rates["vort"],"reference_mib_per_second":rates["reference"],
                      "paired_time_bootstrap":boot,"conditional_throughput_ci95":[1/boot["ci95"][1],1/boot["ci95"][0]],
                      "weakest_row":task_id(selected[weak]["task"]),"weakest_ratio":ratios[weak]}
    return output


def verify_records(files,prior=None,plan=None):
    manifest=verify_manifest(files);selection=s.document(files,"selection.json");tasks={task_id(t):t for t in manifest["tasks"]}
    s.require(len(tasks)==144 and set(selection)==set(tasks),"every planned row, including unqualified rows")
    observed={n.removeprefix("rows/").removesuffix("/window.json") for n in files if n.startswith("rows/") and n.endswith("/window.json")}
    if plan is not None:
        observed|={"completion-01/"+n.removeprefix("completion-01/rows/").removesuffix("/window.json") for n in files if n.startswith("completion-01/rows/") and n.endswith("/window.json")}
    visited=set();chosen=[];unqualified=[];rss=[]
    for task in manifest["tasks"]:
        key=task_id(task);item=selection[key];attempts=item["attempts"]
        missing=plan is not None and key in plan["missing_rows"]
        maximum=10 if missing else 5
        s.require(1<=len(attempts)<=maximum,"bounded fixed CPU attempts per declared epoch")
        if prior is not None:
            if missing:
                s.require(attempts[:5]==prior[key]["attempts"] and 1<=len(attempts[5:])<=5,"completion preserves all five initial rejects")
            else:s.require(item==prior[key],"qualified original rows are never remeasured or replaced")
        accepted=None
        for i,attempt in enumerate(attempts):
            label=("completion-01/" if i>=5 else "")+key+"/cpu"+str(manifest["fixed_cpu_order"][i%5])
            s.require(attempt["window"]==label and label in observed and label not in visited,"fixed CPU order and retained attempts")
            visited.add(label);raw=window(files,label,task,manifest)
            s.require(attempt["qualified"] is raw["qualified"],"selection qualification matches original window")
            rss.append({"window":label,"rss_kib":[c["rss_kib"] for c in raw["children"]],"selected_child":raw["selected_child"]})
            if raw["qualified"]:
                s.require(i==len(attempts)-1,"no performance-selected retry after qualification")
                accepted=raw
        if accepted is None:
            s.require(len(attempts)==maximum and item["selected"] is None,"all-five failure remains unqualified after its declared epochs")
            unqualified.append(key)
        else:
            s.require(item["selected"]==attempts[-1]["window"],"first qualified CPU selected")
            chosen.append(accepted)
    s.require(visited==observed,"no omitted or replacement windows")
    complete=len(chosen)==144
    expected={"schema":"vort.zstd-default-asm-baseline-result.v1","complete":complete,"expected_rows":144,"qualified_rows":len(chosen),
              "attempted_windows":len(visited),"child_reports":3*len(visited),"groups":groups(chosen),"leadership_claim":False,
              "codec_heap_or_RSS_comparison_claim":False,"selected_child_uncertainty_only":True}
    s.require(s.document(files,"result.json")==expected,"separate equal-row median and conditioned paired results")
    code=0 if complete else 2
    s.require(s.document(files,"state.json")=={"phase":"complete" if complete else "partial","terminal":True,"exit":code},"terminal complete/partial scope")
    exit_name="completion.exit" if plan is not None else "run.exit"
    s.require(files[exit_name].strip()==str(code).encode(),"actual serial-runner epoch exit receipt")
    s.require(s.document(files,"progress.json")=={"attempted_rows":144,"qualified_rows":len(chosen),"window_count":len(visited)},"complete attempted-row progress")
    protected={manifest["probe"]:PROBE_SHA,**manifest["references"]["zstd"]["file_sha256"]}
    for f in manifest["fixtures"]:
        protected[f["input_path"]]=f["input_sha256"];protected[f["encoded_input_path"]]=f["encoded_sha256"]
    s.require(len(protected)==110 and s.document(files,"protected-inputs.json")==protected,"108 borrowed input files plus immutable probe/library")
    return {"schema":"vort.zstd-default-asm-baseline-replay.v1","complete_replay":True,"baseline":expected,"unqualified_rows":unqualified,
            "whole_child_RSS":rss,"RSS_scope":"whole isolated child; no codec-owned memory attribution","leader_claim":False,"adopted":False,
            "cross_campaign_increment_claim":False,"build_executions":0,"probe_executions":0,"timing_executions":0}


def verify(blobs):
    members=s.check_inventory(blobs)
    files=blobs if "manifest.json" in blobs else {n[len("producer/"):]:v for n,v in blobs.items() if n.startswith("producer/")}
    s.require("manifest.json" in files,"actual baseline record prefix")
    if "completion-plan.json" in files:
        plan=s.document(files,"completion-plan.json");old=dict(files)
        for name,digest in plan["original_file_hashes"].items():
            s.require(s.sha(files["first-pass/"+name])==digest,"first epoch snapshots retain every original byte")
            if name not in ("result.json","state.json","selection.json","progress.json"):
                s.require(files[name]==files["first-pass/"+name],"immutable first-epoch root artifacts unchanged")
            old[name]=files["first-pass/"+name]
        initial=verify_records(old);prior=s.document(old,"selection.json")
        s.require(plan["schema"]=="vort.zstd-default-asm-baseline-completion-plan.v1" and plan["missing_rows"]==initial["unqualified_rows"]
                  and plan["maximum_completion_epochs"]==1 and plan["first_result_exit"]==2 and plan["first_qualified_rows"]==141
                  and plan["fixed_cpu_order"]==[11,2,13,4,6] and plan["sibling_busy_max"]==.01 and plan["children"]==3 and plan["warmup"]==2 and plan["rounds"]==6
                  and plan["only_SMT_qualification_selection"] is True and plan["performance_selected_retries"] is False and plan["qualified_original_rows_remeasured"] is False,"one predeclared completion for missing rows only")
        result=verify_records(files,prior,plan);result["first_epoch"]=initial
        result["completion_epoch"]={"maximum_epochs":1,"missing_rows":plan["missing_rows"],"added_windows":result["baseline"]["attempted_windows"]-initial["baseline"]["attempted_windows"],"original_qualified_rows_preserved":True}
    else:result=verify_records(files)
    if "asm-runtime-proof.json" in files:
        runtime=s.document(files,"asm-runtime-proof.json")
        s.require(runtime["schema"]=="vort.zstd-default-asm-runtime-proof.v1" and runtime["fixed_fixture"]=="zstd/sao/full/3" and runtime["reference_sha256"]==ASM_SHA
                  and runtime["ASM_X1_loop_observed"] is True and runtime["all_144_rows_dispatch_inferred"] is False and runtime["throughput_or_adoption_claim"] is False
                  and runtime["startup_warmup_validation_included"] is True,"fixed SAO runtime proof has no all-matrix dispatch or throughput claim")
        s.require(files["asm-runtime-sao.exit"].strip()==files["asm-runtime-sao-decoded.exit"].strip()==b"0"
                  and sum(x["samples"] for x in runtime["library_symbol_self_periods"])==runtime["library_samples"]
                  and any(x["symbol"]=="HUF_decompress4X1_usingDTable_internal_fast_asm_loop" and x["samples"]>0 for x in runtime["library_symbol_self_periods"]),"runtime ASM profile terminal receipts and fixed-symbol evidence")
        result["runtime_profile"]={"scope":"fixed single SAO draw; startup/warmup/validation included","ASM_X1_loop_observed":True,
                                   "library_samples":runtime["library_samples"],"all_144_rows_dispatch_inferred":False,"throughput_or_adoption_claim":False}
    result["raw_members_verified"]=members
    return result


def negative_tests(blobs,result):
    prefix="" if "manifest.json" in blobs else "producer/";files={n[len(prefix):]:v for n,v in blobs.items() if n.startswith(prefix)}
    first=next(n for n in sorted(files) if n.startswith("rows/") and n.endswith("/window.json"));raw=s.document(files,first)
    root=first.removesuffix("window.json");cases=[]
    def j(label,path,mutate):
        copy_blobs=dict(blobs);s.change_json(copy_blobs,prefix+path,mutate)
        child=re.fullmatch(r"(.*/)(?:child)([0-2])\.stdout",path)
        if child:
            changed_report=s.document(copy_blobs,prefix+path)
            s.change_json(copy_blobs,prefix+child[1]+"window.json",lambda v:v["children"][int(child[2])].update(probe=changed_report))
        s.reseal(copy_blobs);cases.append((label,lambda:verify(copy_blobs)))
    def value(label,path,data):
        copy_blobs=dict(blobs);copy_blobs[prefix+path]=data;s.reseal(copy_blobs);cases.append((label,lambda:verify(copy_blobs)))
    j("wrong-reference-library","manifest.json",lambda v:v["references"]["zstd"]["file_sha256"].update({v["references"]["zstd"]["path"]:"0"*64}))
    j("dropped-matrix-task","manifest.json",lambda v:v.update(tasks=v["tasks"][:-1]))
    j("wrong-lifecycle-config","manifest.json",lambda v:v["config"].update(warmup=0))
    value("source-equivalence-failed","source-equivalence.exit",b"1\n")
    j("SMT-tick-mutation",first,lambda v:v["ticks_after"].__setitem__(0,v["ticks_after"][0]+1))
    j("host-policy-changed",first,lambda v:v["host_after"].update(governor="performance"))
    j("wrong-selected-child",first,lambda v:v.update(selected_child=(v["selected_child"]+1)%3))
    j("whole-RSS-misattributed",first,lambda v:v.update(rss_scope="codec-owned heap"))
    value("missing-child-exit",root+"child0.exit",b"")
    value("RSS-unit-value-changed",root+"child0.rss.txt",str(raw["children"][0]["rss_kib"]+1).encode())
    j("omitted-warmup-pair",root+"child0.stdout",lambda v:v.update(warmup_pairs=v["warmup_pairs"][1:]))
    j("failed-output-validation",root+"child0.stdout",lambda v:v["validation"].update(full_output_per_batch=False))
    j("mixed-library-closure",root+"child0.stdout",lambda v:v["loaded_shared_library_paths"].append("/tmp/libzstd.so.invalid"))
    j("median-omits-a-sample",root+"child0.stdout",lambda v:v["summary"].update(vort_median_ns=v["summary"]["vort_median_ns"]+1))
    j("median-GM-replaced-by-bootstrap","result.json",lambda v:v["groups"]["all"].update(vort_over_reference=v["groups"]["all"]["paired_time_bootstrap"]["throughput_ratio_geomean"]+1e-6))
    j("conditioned-CI-reversed","result.json",lambda v:v["groups"]["all"].update(conditional_throughput_ci95=list(reversed(v["groups"]["all"]["conditional_throughput_ci95"]))))
    j("leadership-claim","result.json",lambda v:v.update(leadership_claim=True))
    if "completion-plan.json" in files:
        j("undeclared-extra-completion","completion-plan.json",lambda v:v.update(maximum_completion_epochs=2))
        j("completion-remeasures-qualified-rows","completion-plan.json",lambda v:v.update(missing_rows=v["missing_rows"]+[next(k for k in s.document(files,"first-pass/selection.json") if s.document(files,"first-pass/selection.json")[k]["selected"] is not None)]))
        value("first-epoch-byte-changed","first-pass/run.exit",b"0\n")
    published=copy.deepcopy(result);published["cross_campaign_increment_claim"]=True
    cases.append(("cross-campaign-gain-claim",lambda:s.check_result(result,published)))
    rejected=[]
    for label,run in cases:
        try:run()
        except (ValueError,KeyError,TypeError,IndexError) as error:rejected.append({"case":label,"rejected":True,"reason":str(error)})
        else:raise ValueError("negative semantic mutation accepted: "+label)
    s.require(len(rejected)>=12,"meaningful semantic negative count")
    return {"all_rejected":True,"semantic_mutations":len(rejected),"cases":rejected}


def main():
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument("--root",type=Path,default=ROOT);parser.add_argument("--check",type=Path);parser.add_argument("--negative-tests",action="store_true");args=parser.parse_args()
    os.sched_setaffinity(0,{0});blobs=s.load(args.root);result=verify(blobs)
    output={"result":result,"negative_tests":negative_tests(blobs,result)} if args.negative_tests else result
    if args.check: s.check_result(output,s.parse_json(args.check.read_bytes()))
    print(json.dumps(output,indent=2,sort_keys=True))

if __name__=="__main__":
    try: main()
    except (ValueError,KeyError,TypeError,IndexError,OSError,s.tarfile.TarError) as error:
        print("replay rejected: "+str(error),file=sys.stderr);sys.exit(1)
