#!/usr/bin/env python3
"""Replay frozen phase-boundary source and whole-operation CG without executing code.

Default stdout is deterministic; --negative-tests emits {result, negative_tests}
and --check compares the actual selected output. Only pure archive/patch helpers
are imported from this package; no external source tree or evidence package is required.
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
HELPER = ROOT / "replay_support.py"
HELPER_SHA = "00bd0a384d586ce01bb5c592f32c0dc106e28d4fc3657ca95c25edcb0dc55e86"
SOURCE = "src/zstd.zig"
MODULE = "src/zstd/literals/huffman_four_phases.zig"
TESTS = "src/zstd/literals/huffman_four_phase_tests.zig"
STACK = re.compile(r"\[(?:r|e)(?:sp|bp)[^]]*\]")
STAGES = ("contracts", "probe-build", "reservoir-control", "real-control", "source-control", "inplace-control")
CONFIG = json.loads(r'''{
  "after": {
    "src/zstd.zig": "f3b7eedd6c58dc2e147ddf25a296d3600dc96db1b24f91e31c199c23bbcf7d4f",
    "src/zstd/literals/huffman_four_phase_tests.zig": "af144afe8f58228ab3e9db0a5bddc956afc72e931bbdfd70656fe17fbd5e55e4",
    "src/zstd/literals/huffman_four_phases.zig": "a946bd05b57b753b09c4d8d8e2c0f8ce3d382b14cd248cff322a0f5446c8c6aa"
  },
  "before_sha256": "24faaefd3924aeca44e4a470db404ba385fc4a72fcefb2ccfcedc10b11b7e311",
  "early_identity_sha256": "3c85a8879f6c2cb0916b049853b6a34fdb53bf6a4a985262a3e232ae825fb3d5",
  "early_patch_sha256": "322f4e6702d43ab0aa4a28e0e0ed3cfa21b1be5ebd9d7132937af0041a1790ba",
  "executables": {
    "baseline": "f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c",
    "candidate": "588f5762648e89062ec795cb13d4633f394fce6ab892d1bf2eac15f651a01670"
  },
  "functions": {
    "baseline": {
      "driver": {
        "asm": "baseline-driver.asm",
        "asm_sha256": "52b33929ed3518020b08f25b6bd6362dfdd78ebb7846f1a7cdfa3217f4fa5652",
        "code": "baseline-driver.code",
        "code_sha256": "cd6e39fa8e6961ea5e61576d174513b3c870176a8ddbb0203015e316e85622c5",
        "size": 2919,
        "start": "0x12b2480",
        "symbol": "zstd.decodeFourStreamHuffmanReservoirNative"
      }
    },
    "candidate": {
      "driver": {
        "asm": "candidate-driver.asm",
        "asm_sha256": "9ce510f5c5292a7949ea30cc3cd929b64998fef5afa792cb0533de10db0fe5ec",
        "code": "candidate-driver.code",
        "code_sha256": "8f41ee7abf9d6bacc090be231919fdb4f5d3a84c3f1b7436409f753569c8bfca",
        "size": 679,
        "start": "0x12b2e80",
        "symbol": "zstd.decodeFourStreamHuffmanReservoirNative"
      },
      "eight": {
        "asm": "candidate-eight.asm",
        "asm_sha256": "1fe59f602792b0b7fd99b19a3fa087c7851a9a3c5fbce85205e3e4b56b274213",
        "code": "candidate-eight.code",
        "code_sha256": "cd60c4fa313144d54e42ba6bf81b71617da968fa9e98bc11e4c0437e215f6b68",
        "size": 1400,
        "start": "0x124d550",
        "symbol": "zstd.literals.huffman_four_phases.phaseEight"
      },
      "five": {
        "asm": "candidate-five.asm",
        "asm_sha256": "a29415d23aff65952773724d09944af806e52776831268e1f9d38f62e085a1e6",
        "code": "candidate-five.code",
        "code_sha256": "e5121eb99029d4806be226710552ca23696b90efd1a6c44537c1fc8f61c976ff",
        "size": 959,
        "start": "0x124d190",
        "symbol": "zstd.literals.huffman_four_phases.phaseFive"
      }
    }
  },
  "identity_sha256": "95ed0e730c1c9760e49ce7fae0c65389ce50a44ec1e11ccfa1a81ddfddd86a16",
  "patch_sha256": "3ca5ddcbff876370e2bdb6b2a2e4b96f2b77ae7a496ac9be0852e74f5afa07f5",
  "plan_sha256": "523d14c301fc956a7073eeff96e423fce9ad4cafb3856c52c2596eb60cd7565e"
}''')
sys.dont_write_bytecode = True
if hashlib.sha256(HELPER.read_bytes()).hexdigest() != HELPER_SHA:
    raise ValueError("pure helper identity differs")
_spec = importlib.util.spec_from_file_location("phase_cg_pure_helpers", HELPER)
s = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(s)


def part(blobs, prefix):
    return {n[len(prefix):]: b for n, b in blobs.items() if n.startswith(prefix)}


def loop(text, anchor):
    head, body = s.block(text, anchor)
    return head + "{" + body + "}"


def normalized(text):
    text = re.sub(r"//[^\n]*", "", text).replace("ends[3]", "end").replace("CompleteHuffmanLiteralLookup", "Lookup")
    return re.sub(r"\s+", "", text)


def verify_sources(blobs):
    before, after = part(blobs, "source-before/"), part(blobs, "source-after/")
    s.require(set(before) == {SOURCE} and set(after) == {SOURCE, MODULE, TESTS}, "one preimage and three changed sources")
    s.require(s.apply_unified_patch(blobs["source.patch"], {SOURCE: before[SOURCE], MODULE: b"", TESTS: b""}) == after, "source patch reconstruction")
    old, new, module = before[SOURCE].decode(), after[SOURCE].decode(), after[MODULE].decode()
    clean = new.replace('const huffman_four_phases = @import("zstd/literals/huffman_four_phases.zig");\n', "", 1)
    clean = clean.replace('    if (builtin.cpu.arch == .x86_64) {\n        return huffman_four_phases.run(readers, positions, ends, width, lookup, dest);\n    }\n', "", 1)
    begin = clean.index("const HuffmanPhaseTestSupport = struct")
    end = clean.index("const HuffmanLiteralDecodeState = struct", begin)
    s.require(clean[:begin] + clean[end:] == old, "root changes only import, native selection and test support")
    for name in ("decodeFourStreamHuffmanReservoirImpl", "decodeCompleteFourStreamHuffman", "finishCompleteHuffmanStream", "decodeFourStreamHuffmanReservoirPortable"):
        s.require(s.block(old, "fn " + name + "(") == s.block(new, "fn " + name + "("), "unchanged reference/prepare/tail/portable: " + name)
    original = s.block(old, "fn decodeFourStreamHuffmanReservoirImpl(")[1]
    for name, width in (("eight", 8), ("five", 5)):
        a = loop(original, f"while (ends[3] - output_positions[3] >= {width} and")
        b = loop(module, f"while (end - output_positions[3] >= {width} and")
        s.require(a.encode() == blobs[name + "-old.zig"] and b.encode() == blobs[name + "-new.zig"], name + " archived source range")
        s.require(normalized(a) == normalized(b), name + " original schedule/guard/store/reload normalization")
    driver = s.block(module, "fn run(")[1]
    s.require(driver.count("Reservoir.init(") == 4 and driver.count("phaseEight(") == driver.count("phaseFive(") == 1
              and driver.index("phaseEight(") < driver.index("phaseFive(") < driver.index("remaining_bits ="), "one initialization and one complete call per phase before publication")
    s.require("Reader.init" not in module and "noalias" not in module and "const Lookup = huffman_lookup.CompleteTable(11);" in module, "old count-high complete table, no reinitialization/noalias")
    for name in ("phaseEight", "phaseFive"):
        head, body = s.block(module, "fn " + name + "(")
        s.require("noinline" in module[:module.index(head)][-16:] and body.rstrip().endswith("state.positions = output_positions;"), "complete machine phase owns its state publication")
    identities, registry = s.document(blobs, "source-identity.json"), s.document(blobs, "registry.json")
    s.require(len(identities) == registry["source_identity_count"] == 3316 and s.sha(blobs["source-identity.json"])
              == registry["source_identity_sha256"] == CONFIG["identity_sha256"], "whole frozen source identity")
    for n, digest in identities.items():
        s.safe_name(n); s.require(isinstance(digest, str) and s.HASH.fullmatch(digest), "source digest syntax")
    s.require(identities["src/zstd/literals/huffman_lookup.zig"] == "2f3382b2b018e493f06f9081337536ce0b342e7bfb1a00f6776919dd9acb478d", "original table layout identity")
    s.require(s.sha(before[SOURCE]) == CONFIG["before_sha256"] and registry["sources"] == CONFIG["after"], "source epoch binding")
    for n, blob in after.items():
        s.require(s.sha(blob) == CONFIG["after"][n] == identities.get(n), "changed source identity: " + n)
    s.require(s.sha(blobs["source.patch"]) == registry["source_patch_sha256"] == CONFIG["patch_sha256"], "frozen patch identity")
    audit = s.document(blobs, "source-audit.json")
    s.require(len(audit["facts"]) == 10 and all(x is True for x in audit["facts"].values())
              and audit["root_sha256"] == CONFIG["after"][SOURCE] and audit["module_sha256"] == CONFIG["after"][MODULE], "ten source audit receipts")
    s.require(len(module.splitlines()) == audit["module_lines"] == 106 and len(after[TESTS].splitlines()) == 462, "bounded production and independent test modules")
    return {"changed_sources": sorted(after), "patch_reconstructed": True, "source_identity_count": 3316,
            "source_identity_sha256": CONFIG["identity_sha256"], "patch_sha256": CONFIG["patch_sha256"], "source_audits": 10,
            "original_loops_normalized_equal": True, "default_table_layout_preserved": True}


def counts(rows):
    return {"instructions": len(rows), "conditional_branches": sum(op.startswith("j") and op != "jmp" for _, op, _, _ in rows),
            "stack_references": sum(bool(STACK.search(args)) for _, _, args, _ in rows), "calls": sum(op == "call" for _, op, _, _ in rows),
            "table_entry_word_loads": sum(op == "movzx" and "WORD PTR [" in args for _, op, args, _ in rows),
            "byte_stores": sum(op == "mov" and args.startswith("BYTE PTR [") for _, op, args, _ in rows)}


def backedges(rows, start, size):
    result = []
    for i, (pc, op, args, _) in enumerate(rows):
        if op.startswith("j") and op != "jmp":
            target = int(args.split()[0], 16)
            if start <= target < pc:
                end = rows[i + 1][0] if i + 1 < len(rows) else start + size
                result.append({"start_inclusive": hex(target), "end_exclusive": hex(end), "counts": counts([r for r in rows if target <= r[0] < end])})
    return result


def verify_codegen(blobs, plan):
    cg, facts, selected = s.document(blobs, "codegen.json"), {}, {}
    s.require(cg["schema"] == "vort.zstd-huf-phases-codegen.v1", "CG schema")
    for variant in ("baseline", "candidate"):
        info, roles, whole = cg[variant], {}, {}
        s.require(info["executable_sha256"] == CONFIG["executables"][variant], "recorded executable identity")
        for fn in info["functions"]:
            role = fn["role"]; frozen = CONFIG["functions"][variant][role]
            s.require(role not in roles and all(fn[k] == frozen[k] for k in frozen), "frozen complete function identity: " + role)
            asm, code = blobs[fn["asm"]], blobs[fn["code"]]
            start, size = int(fn["start"], 16), fn["size"]
            s.require(s.sha(asm) == fn["asm_sha256"] and s.sha(code) == fn["code_sha256"] and len(code) == size, "whole asm/code bytes and SHA256")
            rows = [r for r in s.instructions(asm) if start <= r[0] < start + size]
            s.require(rows and rows[0][0] == start and all(a[0] < b[0] for a, b in zip(rows, rows[1:])), "whole function PC range")
            calls = [{"pc": hex(pc), "operands": args} for pc, op, args, _ in rows if op == "call"]
            s.require(counts(rows) == fn["counts"] and calls == fn["calls"] and backedges(rows, start, size) == fn["backward_conditional_ranges"], "whole extractor counts/calls/backedge ranges")
            roles[role] = fn; whole[role] = rows
        s.require(set(roles) == set(CONFIG["functions"][variant]), "complete driver plus phase inventory")
        total = {k: sum(fn["counts"][k] for fn in roles.values()) for k in counts([])}
        total_bytes = sum(fn["size"] for fn in roles.values())
        s.require(total == info["complete_operation"] and total_bytes == info["complete_bytes"], "all prologues, handoff and publication included in sum")
        facts[variant] = {"recorded_executable_sha256": info["executable_sha256"], "functions": {r: {"size": f["size"], "counts": f["counts"], "code_sha256": f["code_sha256"], "asm_sha256": f["asm_sha256"]} for r, f in roles.items()}, "complete_operation": total, "complete_bytes": total_bytes}
        if variant == "candidate":
            for role in ("five", "eight"):
                ranges = roles[role]["backward_conditional_ranges"]
                s.require(len(ranges) == 1, "one complete backedge range per phase")
                lo, hi = int(ranges[0]["start_inclusive"], 16), int(ranges[0]["end_exclusive"], 16)
                selected[role] = [r for r in whole[role] if lo <= r[0] < hi]
            candidate_roles, candidate_rows = roles, whole
    base = s.document(blobs, "five-output-base-audit.json"); five = selected["five"]
    stores = [{"pc": hex(pc), "operands": args} for pc, op, args, _ in five if op == "mov" and args.startswith("BYTE PTR [")]
    stack = [{"pc": hex(pc), "opcode": op, "operands": args} for pc, op, args, _ in five if STACK.search(args)]
    s.require(base["destination_base_register"] == "r8" and base["fourth_stream_cursor_register"] == "r12" and base["positions_register"] == "ymm0"
              and base["byte_stores"] == stores and base["stack_operations"] == stack, "all actual output-base stores and stack witnesses")
    s.require(all(args.startswith(("BYTE PTR [r8", "BYTE PTR [r12")) for _, op, args, _ in five if op == "mov" and args.startswith("BYTE PTR [")), "only declared output bases store symbols")
    s.require(not any(re.fullmatch(r"r8(?:d|w|b)?", args.split(",")[0]) for _, _, args, _ in five)
              and all(op == "add" for _, op, args, _ in five if args.split(",")[0] == "r12") and any("ymm0" in args for _, _, args, _ in five), "R8 never overwritten, R12 only advanced, positions retained in YMM0")
    s.require(base["output_base_stack_loads"] == 0, "zero five-loop output base stack loads")
    ranges = {r: candidate_roles[r]["backward_conditional_ranges"][0] for r in ("five", "eight")}
    gate = plan["predeclared_codegen_gate"]; total = facts["candidate"]["complete_operation"]
    calls = candidate_roles["driver"]["calls"]
    targets = [int(x["operands"].split()[0], 16) for x in calls]
    checks = {"five_loop_stack_references": counts(five)["stack_references"] <= gate["five_loop_stack_references_max"],
              "eight_loop_stack_references": counts(selected["eight"])["stack_references"] <= gate["eight_loop_stack_references_max"],
              "five_output_base_stack_loads": 0 <= gate["five_loop_output_base_stack_loads_max"],
              "complete_operation_stack_references": total["stack_references"] <= gate["complete_operation_stack_references_max"],
              "complete_operation_conditional_branches": total["conditional_branches"] <= gate["complete_operation_conditional_branches_max"],
              "two_machine_phase_functions": set(candidate_roles) == {"driver", "five", "eight"},
              "only_two_driver_phase_calls": total["calls"] == len(calls) == 2 and targets == [int(candidate_roles[r]["start"], 16) for r in ("eight", "five")],
              "exact_table_loads_and_no_last_lookup": all(counts(selected[r])["table_entry_word_loads"] == candidate_roles[r]["counts"]["table_entry_word_loads"] == gate["table_loads_per_" + r + "_batch"] for r in ("five", "eight")),
              "no_calls_inside_loops": all(counts(selected[r])["calls"] == gate["calls_inside_batch_loop"] for r in ("five", "eight"))}
    screen = s.document(blobs, "cg-screen.json")
    s.require(screen["schema"] == "vort.zstd-huf-phases-cg-screen.v1" and screen["checks"] == checks
              and screen["failed_checks"] == [k for k, v in checks.items() if not v] and screen["ranges"] == ranges, "screen binds exact loops and unchanged gates")
    for variant in ("baseline", "candidate"):
        s.require(screen[variant + "_complete"] == facts[variant]["complete_operation"] and screen[variant + "_complete_bytes"] == facts[variant]["complete_bytes"]
                  and screen[variant + "_executable_sha256"] == CONFIG["executables"][variant], "screen whole-operation binding")
    s.require(screen["decision"] == "REJECT_NO_TIMING" and screen["advance_to_timing"] is False and screen["adopted"] is False
              and screen["full144_completed"] is False and screen["timing_executions"] == 0 and not all(checks.values()), "rejected static CG cannot advance to timing/full144/adoption")
    return {"variants": facts, "ranges": ranges, "checks": checks, "failed_checks": screen["failed_checks"], "output_base_stack_loads": 0}


def verify_receipts(blobs):
    reg = s.document(blobs, "registry.json")
    s.require(reg["stages"] == [{"stage": "probe-build", "exit": 1}, {"stage": "contracts", "exit": 1}] + [{"stage": x, "exit": 0} for x in STAGES], "preserved two initial failures followed by six final stages")
    tests = {"contracts": 14, "reservoir-control": 12, "real-control": 39, "source-control": 14, "inplace-control": 13}
    filters = {"contracts": "Zstd Huffman phases", "reservoir-control": "persistent Huffman reservoir", "real-control": "zstd native decoder accepts", "source-control": "Zstd source Huffman", "inplace-control": "in-place and disjoint"}
    final = {}
    for stage in STAGES:
        s.require(blobs.get(stage + ".exit", b"").strip() == b"0", "final validation exit: " + stage)
        argv = s.document(blobs, stage + ".command.json"); mode = "ReleaseFast" if stage == "probe-build" else "ReleaseSafe"
        target = "build-decode-compare" if stage == "probe-build" else "test-zstd"
        s.require(argv[:5] == ["taskset", "-c", "6", "zig", "build"] and argv[-1] == target and "-Doptimize=" + mode in argv
                  and "-Dtarget=x86_64-linux-gnu" in argv and "-Dcpu=skylake+pku+sgx" in argv and "-j1" in argv, "matched final build command")
        if stage in filters: s.require([x for x in argv if x.startswith("-Dzstd-test-filter=")] == ["-Dzstd-test-filter=" + filters[stage]], "exact final test filter")
        log = blobs[stage + ".log"].decode(); rows = re.findall(r"^Build Summary: (\d+)/(\d+) steps succeeded(?:; (\d+)/(\d+) tests passed)?\s*$", log, re.M)
        s.require(len(rows) == 1 and len(re.findall(r"^Build Summary:", log, re.M)) == 1, "one terminal final successful summary")
        steps, all_steps, passed, all_tests = rows[0]
        s.require(steps == all_steps and passed == all_tests and (steps, passed) == (("11", "") if stage == "probe-build" else ("5", str(tests[stage])))
                  and re.search(r"^" + re.escape(target) + r" success$", log, re.M), "final complete step/test counts")
        final[stage] = {"exit": 0, "steps": int(steps), "tests": int(passed) if passed else None}
    early_probe = part(blobs, "initial-probe-missing-test/"); early_contract = part(blobs, "initial-contract-comptime/")
    s.require(early_probe["probe-build.exit"].strip() == early_contract["contracts.exit"].strip() == b"1"
              and "FileNotFound" in early_probe["probe-build.log"].decode() and "comptime-only type 'comptime_int'" in early_contract["contracts.log"].decode(), "original missing-test and comptime failures")
    missing = part(early_probe, "source-after/"); old_test = part(early_contract, "source-after/")
    s.require(set(missing) == {SOURCE, MODULE} and all(s.sha(missing[n]) == CONFIG["after"][n] for n in missing), "missing-test epoch keeps production unchanged")
    reason = s.document(early_probe, "reason.json")
    s.require(reason["production_source_changed_for_repair"] is False and reason["test_assertions_relaxed"] is False, "initial repair provenance")
    original = blobs["source-before/" + SOURCE]
    s.require(s.apply_unified_patch(early_contract["source.patch"], {SOURCE: original, MODULE: b"", TESTS: b""}) == old_test, "early contract patch reconstruction")
    s.require(s.sha(early_contract["source-identity.json"]) == CONFIG["early_identity_sha256"]
              and s.sha(early_contract["source.patch"]) == CONFIG["early_patch_sha256"], "early contract source epoch hashes")
    s.require(old_test[SOURCE] == blobs["source-after/" + SOURCE] and old_test[MODULE] == blobs["source-after/" + MODULE]
              and old_test[TESTS].replace(b"const count = if (stream == 3) size - segment * 3 else segment;", b"const count: usize = if (stream == 3) size - segment * 3 else segment;", 1) == blobs["source-after/" + TESTS], "test repair only adds usize annotation")
    final_receipt = s.document(blobs, "final-verification.json")
    s.require(final_receipt["schema"] == "vort.zstd-huf-phases-validation.v1" and final_receipt["stages"] == final
              and final_receipt["source_identity_count"] == 3316 and final_receipt["source_identity_sha256"] == CONFIG["identity_sha256"]
              and final_receipt["source_patch_sha256"] == CONFIG["patch_sha256"], "final verification binds source and all six stage receipts")
    s.require(final_receipt["initial_probe_exit"] == final_receipt["initial_contract_compile_exit"] == 1
              and final_receipt["production_changed_for_repairs"] is False and final_receipt["generated_code_decision"] == "REJECT_NO_TIMING"
              and final_receipt["adopted"] is False and final_receipt["timing_executions"] == 0
              and final_receipt["full144_completed"] is False, "final receipt preserves failures and static rejection")
    return {"final": final, "initial_failures": {"missing_test_exit": 1, "comptime_annotation_exit": 1, "production_and_assertions_preserved": True}}


def verify_records(blobs, members):
    plan = s.document(blobs, "predeclared-plan.json"); reg = s.document(blobs, "registry.json")
    s.require(plan["schema"] == "vort.zstd-huf-phase-boundary-plan.v1" and s.sha(blobs["predeclared-plan.json"])
              == reg["predeclared_plan_sha256"] == s.document(blobs, "cg-screen.json")["predeclared_plan_sha256"] == CONFIG["plan_sha256"], "unchanged predeclared whole-operation plan")
    s.require(reg["timing_started"] is False and reg["production_source_epoch"] == plan["production_source_epoch"], "source epoch and no timing")
    binding = s.document(blobs, "main-binding.json")
    s.require(binding["schema"] == "vort.zstd-huf-phases-main-binding.v1" and binding["main_revision"] == reg["base_revision"]
              and binding["production_epoch"] == reg["production_source_epoch"] and binding["source_before_matches_git_blob"] is True
              and binding["source_before_sha256"] == CONFIG["before_sha256"] and binding["main_production_diff_exit"] == 0
              and binding["unchanged_controls"] == reg["source_identity_count"] - len(CONFIG["after"]) == 3313
              and binding["unchanged_controls_match_main"] is True, "main/production epoch and unchanged control binding")
    return {"schema": "vort.zstd-huf-phases-cg-replay.v1", "complete_replay": True, "raw_members_verified": members,
            "pure_helper_sha256": HELPER_SHA, "sources": verify_sources(blobs), "codegen": verify_codegen(blobs, plan), "validation": verify_receipts(blobs),
            "decision": "REJECT_NO_TIMING", "advance_to_timing": False, "adopted": False, "full144_completed": False,
            "dynamic_performance_claim": False, "stack_high_water_measured": False, "build_executions": 0, "decode_executions": 0, "timing_executions": 0}


def verify(blobs):
    members = s.check_inventory(blobs)
    s.require(members == 87 and len(blobs) == 88 and {n.split("/", 1)[0] for n in blobs if n != s.MANIFEST}
              == {"records", "authoring"}, "records and passive authoring archive inventory")
    return verify_records(part(blobs, "records/"), members)


def negative_tests(blobs, result):
    cases = []
    def j(label, path, mutate):
        path = "records/" + path
        changed = dict(blobs); s.change_json(changed, path, mutate); s.reseal(changed); cases.append((label, lambda: verify(changed)))
    def b(label, path, mutate, role=None):
        path = "records/" + path
        changed = dict(blobs); changed[path] = mutate(changed[path])
        if role:
            s.change_json(changed, "records/codegen.json", lambda v: next(f for f in v["candidate"]["functions"] if f["role"] == role).update(asm_sha256=s.sha(changed[path])))
        s.reseal(changed); cases.append((label, lambda: verify(changed)))
    b("five-loop-guard-change", "source-after/" + MODULE, lambda x: x.replace(b"output_positions[3] >= 5", b"output_positions[3] >= 4", 1))
    b("phase-reinitialization", "source-after/" + MODULE, lambda x: x.replace(b"var output_positions = state.positions;", b"var output_positions = state.positions;\n    _ = Reader.init;", 1))
    b("tail-body-change", "source-after/" + SOURCE, lambda x: x.replace(b"try cursor.expectEnd();", b"try cursor.expectEnd();\n    unreachable;", 1))
    j("whole-sum-omits-driver", "codegen.json", lambda v: v["candidate"]["complete_operation"].update(instructions=591))
    j("missing-driver-function", "codegen.json", lambda v: v["candidate"].update(functions=[f for f in v["candidate"]["functions"] if f["role"] != "driver"]))
    j("loop-range-boundary", "cg-screen.json", lambda v: v["ranges"]["five"].update(end_exclusive="0x124d4fa"))
    j("output-base-stack-load-count", "five-output-base-audit.json", lambda v: v.update(output_base_stack_loads=1))
    b("machine-code-byte", "candidate-five.code", lambda x: bytes([x[0] ^ 1]) + x[1:])
    b("per-batch-call-instruction", "candidate-five.asm", lambda x: x.replace(b"mov    BYTE PTR [r8+r14*1],dil", b"call   124d550 <zstd.literals.huffman_four_phases.phaseEight>", 1), "five")
    b("early-failure-forged-success", "initial-contract-comptime/contracts.exit", lambda x: b"0\n")
    b("missing-final-control-exit", "inplace-control.exit", lambda x: b"")
    b("failed-final-test-count", "contracts.log", lambda x: x.replace(b"14/14 tests passed", b"13/14 tests passed"))
    j("relaxed-stack-gate", "predeclared-plan.json", lambda v: v["predeclared_codegen_gate"].update(complete_operation_stack_references_max=79))
    j("claimed-timing", "cg-screen.json", lambda v: v.update(advance_to_timing=True))
    j("claimed-adoption", "cg-screen.json", lambda v: v.update(adopted=True))
    j("driver-call-target", "codegen.json", lambda v: next(f for f in v["candidate"]["functions"] if f["role"] == "driver")["calls"][0].update(operands="124d190 <zstd.literals.huffman_four_phases.phaseFive>"))
    published = copy.deepcopy(result); published["full144_completed"] = True
    cases.append(("published-full144-claim", lambda: s.check_result(result, published)))
    rejected = []
    for label, run in cases:
        try: run()
        except (ValueError, KeyError, TypeError, IndexError) as error: rejected.append({"case": label, "rejected": True, "reason": str(error)})
        else: raise ValueError("negative semantic mutation accepted: " + label)
    s.require(len(rejected) >= 10, "semantic negative count")
    return {"all_rejected": True, "semantic_mutations": len(rejected), "cases": rejected}


def main():
    parser = argparse.ArgumentParser(description=__doc__); parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--check", type=Path); parser.add_argument("--negative-tests", action="store_true"); args = parser.parse_args()
    os.sched_setaffinity(0, {0}); blobs = s.load(args.root); result = verify(blobs)
    output = {"result": result, "negative_tests": negative_tests(blobs, result)} if args.negative_tests else result
    if args.check: s.check_result(output, s.parse_json(args.check.read_bytes()))
    print(json.dumps(output, indent=2, sort_keys=True))


if __name__ == "__main__":
    try: main()
    except (ValueError, KeyError, TypeError, IndexError, OSError, s.tarfile.TarError) as error:
        print("replay rejected: " + str(error), file=sys.stderr); sys.exit(1)
