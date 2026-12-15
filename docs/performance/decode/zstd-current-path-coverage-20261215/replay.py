#!/usr/bin/env python3
"""Pure offline replay of recorded diagnostic calls and existing profile evidence.

Mapping kernel reuse is explicit; separate ELF/PT_LOAD and every-IP audits are
performed. No build, codec, perf/profile capture, or new sampling is invoked.
"""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import sys

ROOT=Path(__file__).resolve().parent
sys.dont_write_bytecode=True
RAW_SHA='4abec7a0562372fa565ea727781f0ea5738adf3699e02e29148b5ed846c8afc4'
HELPERS={'archive_support.py': 'ca35c35760bcf893316033b611f0cb890540a77434b45950d1dc23dab69c8592', 'benchmark_support.py': 'e7b7bcb37ffc353ab770d5ed5c73118eacf8784490798c9b47f5c61900a38c64', 'mapping_kernel.py': 'd9a3958c92a15e35b9dd63835e6591333e9542316466e6601535335ffc537a80', 'coverage_replay.py': '17623a3daa01ec0e92e12b91055c3ecb78780b0f532581435b1e39bd7fa0f8c6', 'attribution_replay.py': '61c9e2a3242175357bd6dcfce365ba07bd01f7421afd73fcd5fe18d96a0a0343', 'profile_audit.py': '1735f5235b58cb14205009af7d006a8fa105ca1951fde006f48f245958b02a80', 'negative_replay.py': '637b8984f79f9208de840d28e7b731a344faa99f0a18f4d839745070b06cff26'}


def local(name):
    file=ROOT/name
    if hashlib.sha256(file.read_bytes()).hexdigest()!=HELPERS[name]:raise ValueError('local helper SHA: '+name)
    spec=importlib.util.spec_from_file_location(name[:-3],file);module=importlib.util.module_from_spec(spec);sys.modules[name[:-3]]=module;spec.loader.exec_module(module);return module

s=local('archive_support.py');b=local('benchmark_support.py');k=local('mapping_kernel.py');c=local('coverage_replay.py');a=local('attribution_replay.py');p=local('profile_audit.py');n=local('negative_replay.py')


def part(files,prefix):return {key[len(prefix):]:value for key,value in files.items() if key.startswith(prefix)}


def source_code(files):
    ids=s.document(files,'source-identity.json');s.require(s.sha(files['source-identity.json'])=='3598e92fe148635506f5dfe8cd56d1c8babbfd8ff3eefb75eeb50feb05ffb6ef' and len(ids)==7,'frozen seven source identities')
    s.require(set(part(files,'source/'))==set(ids),'all seven archived source files')
    for name,v in ids.items():s.require(s.sha(files['source/'+name])==v['sha256'] and len(files['source/'+name])==v['bytes'],'exact source SHA/byte extent')
    stability=s.document(files,'source-stability.json');s.require(stability['files']==ids and stability['unchanged_since_full_gate_start'] is True,'source stability receipt without claiming raw full-gate completion')
    native=k.Elf(files['profiles/native.elf']);ordinary=k.Elf(files['ordinary-root.elf']);proof=s.document(files,'disabled-code-proof.json')
    s.require(proof['baseline_executable_sha256']==p.BASELINE==s.sha(files['profiles/native.elf']) and proof['current_executable_sha256']==s.sha(files['ordinary-root.elf'])=='c44362f990b2a82fe4da56009b566e0e3ea797366f2a9f9a52c884fc4d6866d4','original native and ordinary-root ELF identity')
    s.require(set(proof['functions'])=={'zstd.decodeFourStreamHuffmanReservoirNative','zstd.decodeLargeFourStreamHuffmanNative','zstd.tryDecodeGenericSplitHuffmanSequences'},'three selected disabled-observer function proof scope')
    current_nm=k.nm_symbols(files['ordinary-root.nm.stdout']);facts={}
    for name,record in proof['functions'].items():
        original=[v for v in native.symbols if v['name']==name];current=[v for v in ordinary.symbols if v['name']==name];s.require(len(original)==len(current)==1,'unique selected ELF function');x,y=original[0],current[0]
        s.require(x['size']==y['size']==record['bytes'] and current_nm[name]==(y['address'],y['size']),'complete sized function/nm range')
        old,new=native.code(x['address'],x['address']+x['size']),ordinary.code(y['address'],y['address']+y['size']);s.require(old==new and record['equal_code'] is True and s.sha(old)==record['baseline_code_sha256']==record['current_code_sha256'],'complete selected ordinary function bytes equal original f49')
        facts[name]={'bytes':len(old),'sha256':s.sha(old)}
    return {'archived_source_files':7,'exact_source_identities_verified':True,'selected_function_code':facts,'scope':'Source byte identities and three complete ordinary-root function machine-code equivalences; no claim of an independent full source audit or full-program byte identity'}


def verify(blobs):
    indexed=s.check_inventory(blobs);files=part(blobs,'records/') if 'records/coverage-summary.json' in blobs else blobs
    source=source_code(files);plan=s.document(files,'plan.json');s.require(plan['goal_status']=='active' and plan['expected_reports']==144 and plan['fixtures']==72 and plan['max_records']==4096 and plan['diagnostic_CPU']==0 and plan['noninstrumented_timing_probe_sha256']==p.BASELINE and plan['reference_sha256']==p.REFERENCE,'current diagnostic plan and preserved f49/default ASM reference')
    coverage,headers=c.analyze(files,s);profiles=part(files,'profiles/');s.require(s.sha(profiles['elf_map.py'])==p.KERNEL_SHA and s.sha(profiles['attribute.py'])==p.ATTRIBUTE_SHA,'archived mapping/attribute source provenance')
    p.receipts(profiles,s,b);attribution,linked=a.analyze(profiles);s.require(attribution==s.document(profiles,'attribution.json') and linked==s.document(profiles,'linked-samples.json'),'all attribution and linked raw samples independently replayed')
    mapping=p.audit(profiles,attribution,linked,s,k)
    for stage in ('headers','profiles'):
        prefix='analysis-verification/'+stage+'.';s.require(files[prefix+'exit'].strip()==b'0','existing analysis --check terminal exit')
    profile_summary={'planned_rows':4,'qualified_rows':4,'all_attempts_preserved':True,'throughput_or_leadership_claim':False,'no_source_line_mapping_or_debug_library_build':True,'native_reference_DSO_self_periods_separate':True,'no_cross_denominator_causal_inference':True};s.require(s.document(profiles,'summary.json')==profile_summary and attribution['performance_claim'] is False,'profile scope preserves separate DSO sampled-event denominators')
    return {'schema':'vort.zstd-current-path-coverage-replay.v1','complete_replay':True,'raw_members_verified':indexed,'sources':source,'diagnostic_coverage':coverage,'wire_headers':headers,'profile_attribution':attribution,'profile_mapping_audit':mapping,'mapping_kernel_reused':True,'independent_full_source_audit':False,'validation_execution_scope':'Report hashes, exact counts and guard declarations checked semantically; omitted original input/output payloads are not re-decoded or independently authenticated','performance_claim':False,'full144_timing_claim':False,'adopted':False,'goal_status':'active','build_executions':0,'codec_executions':0,'profile_capture_executions':0,'sampling_executions':0}


def main():
    parser=argparse.ArgumentParser(description=__doc__);group=parser.add_mutually_exclusive_group();group.add_argument('--root',type=Path,default=ROOT);group.add_argument('--records',type=Path,help='development-only pure read of a producer directory');parser.add_argument('--negative-tests',action='store_true');parser.add_argument('--check',type=Path);args=parser.parse_args();os.sched_setaffinity(0,{0})
    if args.records:
        blobs={str(file.relative_to(args.records)):file.read_bytes() for file in args.records.rglob('*') if file.is_file() and '__pycache__' not in file.parts and 'verification' not in file.parts};s.reseal(blobs)
    else:
        s.require(s.sha((args.root/'raw.tar.xz').read_bytes())==RAW_SHA,'frozen raw external SHA');blobs=s.load(args.root)
    result=verify(blobs);output={'result':result,'negative_tests':n.run(blobs,result,verify,s)} if args.negative_tests else result
    if args.check:s.check_result(output,s.parse_json(args.check.read_bytes()))
    print(json.dumps(output,indent=2,sort_keys=True))


if __name__=='__main__':
    try:main()
    except (ValueError,KeyError,TypeError,IndexError,StopIteration,OSError,RuntimeError,s.tarfile.TarError) as error:print('replay rejected: '+str(error),file=sys.stderr);sys.exit(1)
