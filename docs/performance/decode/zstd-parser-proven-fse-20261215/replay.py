#!/usr/bin/env python3
"""Pure source, CG, receipt, and matched seven-row evidence replay.

The package-local helpers execute no codec, build, probe, perf capture, or new
measurement. --check compares the actual positive or negative stdout object.
Reference profiling uses the package-local pinned verifier and a cached parent.
"""
import argparse
import copy
from functools import lru_cache
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parent
SOURCE = "src/zstd.zig"
KERNEL = "src/zstd/sequence/parser_proven_fse.zig"
TESTS = "src/zstd/sequence/parser_proven_fse_tests.zig"
CANDIDATE_SHA = "1215739a79f455ea8b0557c16a5dfaaa7b1fcdc526bf2baff6e321784ca432b5"
BASELINE_SHA = "f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c"
REFERENCE_SHA = "5f7110a13bbaf888ccb6ef422c5c01aadfcc7fa907e73de976ae5a1d02b49b99"
HELPER_SHA = "c8ba693416439fc590a3be45c9fbf2303daf6690533982027d0bdff05f47f0e3"
PILOT_SHA = "524b36df666c04e7f0d9155fdd4828667b8509062ba70c7c1cecc15ec23471b1"
CONFIG = json.loads(r'''{
  "after": {
    "src/zstd.zig": "bc3ba5ee8420e91e99137b8f3ef6c172717987b07ee61b5069e1fd45ed2ddf4d",
    "src/zstd/sequence/parser_proven_fse.zig": "97b9ba8e8dc7d3658edebda59a57e7ea3fa3da8dd898f7b198abd6ff1961d5e7",
    "src/zstd/sequence/parser_proven_fse_tests.zig": "217f32c5d775b9ff904bc70d81e1531fb31ec98de9e0bb791a4ec205908f6ea0",
    "src/zstd/sequence/testdata/libzstd-parser-proven-generic.frame.hex": "0729c812ce9a863304a4cece158b4cd6393554042e26f4ca43cb5face3e8dc45",
    "src/zstd/sequence/testdata/libzstd-parser-proven-generic.provenance.json": "ccae3272051f5a101a15f73290c4330bbe203802faca92d75cef2b267bb25c7a"
  },
  "alias": {
    "src/zstd.zig": "f5728091ff3580e2ab07089d9ae4fdb1b21f8eca513ec263491ec395588ff27c",
    "src/zstd/sequence/parser_proven_fse.zig": "97b9ba8e8dc7d3658edebda59a57e7ea3fa3da8dd898f7b198abd6ff1961d5e7"
  },
  "base": "8e9d9e6b172c2e41c5713ef2eaa06b310f40fe00",
  "before_sha256": "24faaefd3924aeca44e4a470db404ba385fc4a72fcefb2ccfcedc10b11b7e311",
  "branch_audit_sha256": "d913e1827905696381c960e0c3ec28a1cb9c5e249d5076683dd34c83956ac941",
  "epochs": {
    "entry-counter-contracts-success": {
      "after": {
        "src/zstd.zig": "e8e9c6e30bcfbdab6ebdca2df1dc48192d0002fadc9f6437d6abf756bdb30db0",
        "src/zstd/sequence/parser_proven_fse.zig": "97b9ba8e8dc7d3658edebda59a57e7ea3fa3da8dd898f7b198abd6ff1961d5e7",
        "src/zstd/sequence/parser_proven_fse_tests.zig": "217f32c5d775b9ff904bc70d81e1531fb31ec98de9e0bb791a4ec205908f6ea0",
        "src/zstd/sequence/testdata/libzstd-parser-proven-generic.frame.hex": "0729c812ce9a863304a4cece158b4cd6393554042e26f4ca43cb5face3e8dc45",
        "src/zstd/sequence/testdata/libzstd-parser-proven-generic.provenance.json": "ccae3272051f5a101a15f73290c4330bbe203802faca92d75cef2b267bb25c7a"
      },
      "identity_sha256": "dffab4f95459cc8c59dc07a2af05c399d9e4a5faae76ec96545ce4052635619a",
      "patch_sha256": "05103b9f04c9bb5961262bbfa646df3b238b5a7a650f91dd7a49d9726ee4b176"
    },
    "initial-contract-runtime": {
      "after": {
        "src/zstd.zig": "e8e9c6e30bcfbdab6ebdca2df1dc48192d0002fadc9f6437d6abf756bdb30db0",
        "src/zstd/sequence/parser_proven_fse.zig": "97b9ba8e8dc7d3658edebda59a57e7ea3fa3da8dd898f7b198abd6ff1961d5e7",
        "src/zstd/sequence/parser_proven_fse_tests.zig": "36d0ed027f0d0fd6f776e6a0f92d387b94d8051b5ea394cc9a243ee79cc74b79",
        "src/zstd/sequence/testdata/libzstd-parser-proven-generic.frame.hex": "0729c812ce9a863304a4cece158b4cd6393554042e26f4ca43cb5face3e8dc45",
        "src/zstd/sequence/testdata/libzstd-parser-proven-generic.provenance.json": "ccae3272051f5a101a15f73290c4330bbe203802faca92d75cef2b267bb25c7a"
      },
      "identity_sha256": "52761a4469a55db4751f0ad65f86d4ddbf9dd3ac754dc1b2218be95bec5eebf8",
      "patch_sha256": "4c6f16bd9abe400eeb9eead1da376acb9c58ac811d6d1318d2ef0cebaa062071"
    }
  },
  "expected_windows": 12,
  "functions": {
    "baseline": {
      "generic": {
        "asm": "baseline-generic.asm",
        "asm_sha256": "622e95700fd379732f5cb2a1a419692e973bff4ce86fc11fa74a518c320690c2",
        "code": "baseline-generic.code",
        "code_sha256": "e8fa2cc5938cfd83701f25993ea07d11cdf744dcc9d133adc2d08b635bdf5267",
        "size": 1210,
        "start": "0x12b6870",
        "symbol": "zstd.tryDecodeGenericSplitHuffmanSequences"
      },
      "reader": {
        "asm": "baseline-reader.asm",
        "asm_sha256": "6e52316f1c753d27089052b913da515106ff7c3ed094286b640a2af57c37ab8b",
        "code": "baseline-reader.code",
        "code_sha256": "6acdd2a8f07446e9afe8790228a15ede5460a49a1d7bdc94dc9222e6b63aded6",
        "size": 2293,
        "start": "0x124d710",
        "symbol": "zstd.readModeSequence"
      }
    },
    "candidate": {
      "fresh": {
        "asm": "candidate-fresh.asm",
        "asm_sha256": "417f76140d6d6b1474f1beffca4cf02c9870ff57699b74d460e58d54170c4e03",
        "code": "candidate-fresh.code",
        "code_sha256": "0b6b118c7206a3bb2db6f235f3f0ab9a6a565b5e73e548ac26342f4d37561dd0",
        "size": 3017,
        "start": "0x12b6e30",
        "symbol": "zstd.tryDecodeParserProvenFseSplitHuffmanSequences"
      },
      "generic": {
        "asm": "candidate-generic.asm",
        "asm_sha256": "7180e17c57e60b7373aa75307e4b6999c57fa019331d3402b1c655c9ea7dc2f3",
        "code": "candidate-generic.code",
        "code_sha256": "39ba5a8da06cda2db88593ccb6768ee7ac0c2ea0c14c1c1854fc5e57de5f6627",
        "size": 1210,
        "start": "0x12b6970",
        "symbol": "zstd.tryDecodeGenericSplitHuffmanSequences"
      },
      "reader": {
        "asm": "candidate-reader.asm",
        "asm_sha256": "119c4aa3232487bccc80e37baa9b0d85774e4f458d9f154c4577a73c44c53938",
        "code": "candidate-reader.code",
        "code_sha256": "2dfa64eb43d8b5d10ab54a52e9d8ca0739eb4df3824dfc3aa733dcc9ec494ad7",
        "size": 2293,
        "start": "0x124d780",
        "symbol": "zstd.readModeSequence"
      }
    }
  },
  "identity_sha256": "93dfb260882c3fc6a687e0c0566e4a73fc5c07e4540627cb4de5dd03a746432f",
  "patch_sha256": "99043346b9ac366d557cd6b59af2ff579f62e2917017c11a4190be2a9c27aae4",
  "plan_sha256": "673e12e10a2745893a658e0b91d79486dbb23a96f8f64e6372f82459eae2d147",
  "test_fix_sha256": "6f2cb61c98999d1e4caafb73eee217b89c2e11d22a1b8e6309ae9a4aa9bc6745",
  "tools": {
    "measure.py": "36f0a1743a21566fdb94364ed6b03ff604d04a9b7558d7dd5b3b7ed37eb27b6a",
    "native-frozen.json": "637badafeff53f983b3acdf6337ac43321f28127a1ff2f4db3b511f4e57a2263",
    "pilot.py": "889b3195159c15ebc06a563572d02487d13ba4d11013fc1053636c4d6cd518e8",
    "tool-source/evidence.py": "99964c4902808177fc9bd8346aa98fc94767d3efb2fdc6aa9b5f8663b15e5458",
    "tool-source/fixtures.py": "a05d1bdec9ef3c17bfe81c4dcad0c2b1a127b392ccbbf5fc50f39104a0d6e0b4",
    "tool-source/matrix.py": "6fe4d34d115f5dc38e98e8b72fd528d76e9da38c98552de89cdc0a99fab21ae9",
    "tool-source/pmu_evidence.py": "94b4eb5dcaf25cf446e8c56faf823246aec5aaa841f34d6dc3aef2f8f140a9e0"
  }
}''')
sys.dont_write_bytecode = True

def local_module(name, file, digest):
    if hashlib.sha256(file.read_bytes()).hexdigest() != digest: raise ValueError("local helper identity: " + name)
    spec = importlib.util.spec_from_file_location(name, file); module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
    return module

s = local_module("archive_helpers", ROOT / "replay_support.py", HELPER_SHA)
p = local_module("pilot_helpers", ROOT / "pilot_support.py", PILOT_SHA)
p.CONFIG = {"tools": CONFIG["tools"], "gate": None, "decision_schema": "vort.zstd-parser-proven-fse-decision.v1", "parser": CONFIG}
p.CANDIDATES["parser"] = ("/dev/shm/vort-zstd-parser-proven-fse-cache-xzm1x5rs/install/bin/vort-decode-compare", CANDIDATE_SHA)
p.BASE_REVISION = CONFIG["base"]
p.document = s.document
reference = local_module("reference_helpers", ROOT / "reference_verify.py", REFERENCE_SHA)


@lru_cache(maxsize=2)
def verified_reference(items):
    blobs = dict(items)
    parent = reference.unpack(blobs["parent-profile/raw.tar.xz"])
    index = s.document(blobs, "parent-profile/archive-index.json")
    result = reference.verify(blobs, parent, index)
    return blobs, parent, index, result


def reference_bundle(blobs):
    return verified_reference(tuple(sorted(part(blobs, "reference/").items())))


def part(blobs, prefix):
    return {n[len(prefix):]: value for n, value in blobs.items() if n.startswith(prefix)}


def epoch(files, expected, before):
    after = part(files, "source-after/"); identities = s.document(files, "source-identity.json")
    s.require(set(after) == set(expected["after"]) and len(after) == 5, "five frozen changed sources")
    s.require(s.apply_unified_patch(files["source.patch"], {n: before.get(n, b"") for n in after}) == after, "source patch reconstruction")
    s.require(len(identities) == 3318 and s.sha(files["source-identity.json"]) == expected["identity_sha256"]
              and s.sha(files["source.patch"]) == expected["patch_sha256"], "whole source and patch SHA256")
    for n, digest in identities.items():
        s.safe_name(n); s.require(isinstance(digest, str) and s.HASH.fullmatch(digest), "source digest syntax")
    for n, blob in after.items(): s.require(s.sha(blob) == expected["after"][n] == identities.get(n), "changed source identity: " + n)
    return after


def source_proofs(before, after):
    old, new, kernel = before[SOURCE].decode(), after[SOURCE].decode(), after[KERNEL].decode()
    for anchor in ("fn tryDecodeGenericSplitHuffmanSequences(", "fn readModeSequence(", "const SequenceModeSpec = struct", "const SequenceDecodeState = struct", "const SequenceFseTable = struct", "fn buildSequenceFseTableFromNormalized("):
        s.require(s.block(old, anchor) == s.block(new, anchor), "legacy reader/Generic/ABI/builder unchanged: " + anchor)
    original = s.block(old, "fn tryDecodeGenericSplitHuffmanSequences(")[1]
    expected = original
    for a, b in (("split_wide_huffman_literal_capacity", "S.literal_capacity"), ("decodeLargeFourStreamHuffman", "S.decodeHuffman"),
                 ("readModeSequence(state)", "readSequence(S, state)"), ("copyMatchFromHistory", "S.copyMatch"), ("state.spec.tables()", "S.tables(state.spec)")):
        expected = expected.replace(a, b)
    s.require(expected == s.block(kernel, "fn execute(")[1], "entire Generic body differs only in support aliases and proven reader")
    old_reader = s.block(old, "fn readModeSequence(")[1]
    new_reader = s.block(kernel, "fn readSequence(")[1]
    start = "    // Zstandard stores the offset extra bits"
    tail = old_reader[old_reader.index(start):].replace("resolveSequenceOffset", "S.resolveOffset")
    for source, target in (("try updateLiteralState(state, ll_symbol);", "state.ll_state = try S.nextState(&state.reader, ll_symbol);"),
                           ("try updateMatchState(state, ml_symbol);", "state.ml_state = try S.nextState(&state.reader, ml_symbol);"),
                           ("try updateOffsetState(state, of_symbol);", "state.of_state = try S.nextState(&state.reader, of_symbol);")):
        tail = tail.replace(source, target)
    s.require(tail == new_reader[new_reader.index(start):], "OF/ML/LL order, repeat offsets, remaining, transitions and terminal publication unchanged")
    s.require(new_reader.count("S.symbolUnchecked(") == 3 and "symbol(" not in new_reader and "Group" not in kernel, "three proven lookups without new grouped/word reader")
    for name, state, mode in (("updateLiteralState", "ll", "ll"), ("updateMatchState", "ml", "ml"), ("updateOffsetState", "of", "of")):
        legacy = s.block(old, "fn " + name + "(")[1]
        s.require("state.spec." + mode + "_mode == .compressed" in legacy and "state." + state + "_state = try nextSequenceState(&state.reader, symbol);" in legacy, "proven compressed transitions use the original primitive")
    proof = "spec.ll_mode == .compressed and\n        spec.of_mode == .compressed and spec.ml_mode == .compressed;"
    direct = s.block(new, "fn decodeRleSequencesCompressedBlockIntoBuffer(")[1]
    s.require(proof in direct and direct.index("parseSequenceModeSpecInto") < direct.index("const parser_fresh_full_fse") < direct.index("resolveSequenceModeSpec"), "fresh proof records original modes before Repeat resolution")
    cached = s.block(new, "fn decodeRleSequencesCompressedBlockIntoBufferWithSequenceWorkspace(")[1]
    compressed = re.sub(r"\s+", "", cached)
    s.require(compressed.count(re.sub(r"\s+", "", proof)) == 2 and cached.index("copyCachedSequenceModeSpec") < cached.index("parser_fresh_full_fse =")
              and cached.rindex("parser_fresh_full_fse =") < cached.index("const has_repeat") and "if (!has_repeat)" in cached, "cache proof comes only from original non-Repeat specs")
    select = s.block(new, "fn tryDecodeParserOwnedGenericSplitHuffmanSequences(")[1]
    s.require("builtin.cpu.arch == .x86_64 and parser_fresh_full_fse" in select and "tryDecodeGenericSplitHuffmanSequences" in select, "only x64 plus parser proof selects fresh; legacy fallback remains")
    wrapper = s.block(new, "fn tryDecodeParserProvenFseSplitHuffmanSequences(")[1]
    counter = "    if (builtin.is_test) {\n        const accepted = try parser_proven_fse.execute(ParserProvenFseSupport, section, output, written, frame_output_start, frame_state, continuation, state);\n        if (accepted) test_atomic_counter.add(&test_parser_proven_fse_entries, 1);\n        return accepted;\n    }\n"
    s.require(wrapper == "\n" + counter + "    return parser_proven_fse.execute(ParserProvenFseSupport, section, output, written, frame_output_start, frame_state, continuation, state);\n", "test-only counter counts completed successful kernels and never attempts/errors")
    tests = after[TESTS].decode(); public = s.block(tests, "fn publicRoutes(")[1]
    for token in ("S.disableProven.* = true", "S.provenHits.* = 0", "S.decodePublic", "reusable.decodeIntoSlice", "reusable.reusableSequenceTableHitCount() > 0", "testing.expectEqual(native, S.provenHits.* != 0)", "testing.expectEqualSlices(u8, expected, actual)"):
        s.require(token in public, "public/cached success counter and complete backing proof")
    s.require(len(kernel.splitlines()) == 96 and len(tests.splitlines()) == 533 and "const ParserProvenFseError = Error;" in new, "bounded modules and explicit private Error alias")
    return {"legacy_reader_and_Generic_unchanged": True, "Spec_State_FseTable_ABI_unchanged": True, "parser_before_Repeat": True,
            "cache_original_nonRepeat_only": True, "reader_order_and_publication_unchanged": True, "kernel_lines": 96, "test_lines": 533,
            "counter_scope": "successful completed proven kernel in tests only", "public_and_cached_success_counter_source": True}


def metrics(rows):
    return {"instructions": len(rows), "conditional_branches": sum(op.startswith("j") and op != "jmp" for _, op, _, _ in rows),
            "stack_references": sum(bool(re.search(r"\[(?:r|e)(?:sp|bp)[^]]*\]", args)) for _, _, args, _ in rows), "calls": sum(op == "call" for _, op, _, _ in rows)}


def verify_codegen(files):
    cg, result, all_rows = s.document(files, "codegen.json"), {}, {}
    for variant in ("baseline", "candidate"):
        info, functions = cg[variant], {}
        s.require(info["executable_sha256"] == (BASELINE_SHA if variant == "baseline" else CANDIDATE_SHA), "recorded CG executable identity")
        for fn in info["functions"]:
            role, frozen = fn["role"], CONFIG["functions"][variant][fn["role"]]
            s.require(role not in functions and all(fn[k] == v for k, v in frozen.items()), "frozen whole CG function: " + role)
            asm, code = files[fn["asm"]], files[fn["code"]]; start, size = int(fn["start"], 16), fn["size"]
            s.require(s.sha(asm) == fn["asm_sha256"] and s.sha(code) == fn["code_sha256"] and len(code) == size, "whole function asm/code SHA and extent")
            rows = [r for r in s.instructions(asm) if start <= r[0] < start + size]
            s.require(rows and rows[0][0] == start and all(a[0] < b[0] for a, b in zip(rows, rows[1:])), "whole function PC range")
            calls = [{"ip": hex(pc), "operands": args} for pc, op, args, _ in rows if op == "call"]
            ranges = []
            for i, (pc, op, args, _) in enumerate(rows):
                if op.startswith("j") and op != "jmp" and start <= int(args.split()[0], 16) < pc:
                    ranges.append({"start": hex(int(args.split()[0], 16)), "end_exclusive": hex(rows[i + 1][0] if i + 1 < len(rows) else start + size), "backedge": hex(pc), "opcode": op})
            s.require(metrics(rows) == fn["counts"] and calls == fn["calls"] and ranges == fn["backward_conditional_ranges"], "complete static counts/calls/ranges")
            functions[role] = {"size": size, "counts": fn["counts"], "asm_sha256": fn["asm_sha256"], "code_sha256": fn["code_sha256"]}
            all_rows[variant + "/" + role] = rows
        s.require(set(functions) == set(CONFIG["functions"][variant]), "CG role inventory")
        result[variant] = functions
    for role in ("reader", "generic"):
        s.require(result["baseline"][role]["counts"] == result["candidate"][role]["counts"], "legacy source has unchanged static counts")
    fresh_fn = next(f for f in cg["candidate"]["functions"] if f["role"] == "fresh")
    screen = s.document(files, "cg-screen.json"); fresh = all_rows["candidate/fresh"]
    s.require(screen["candidate_fresh_function"] == fresh_fn and screen["fresh_readMode_calls"] == 0
              and not any("readModeSequence" in args or "parser_proven_fse.readSequence" in args for _, op, args, _ in fresh if op == "call"), "fresh reader is actually inlined; no old reader call")
    for key in ("fresh_reader_inlined", "checked_symbol_access_source_removed", "parser_original_mode_proof_present", "legacy_generic_and_readMode_source_unchanged", "ABI_and_copy_algorithms_unchanged", "advance_to_timing", "performance_not_predicted"):
        s.require(screen[key] is True, "predeclared source/CG gate receipt")
    audit = s.document(files, "fresh-branch-source-audit.json")
    branches = [{"ip": hex(pc), "opcode": op, "operands": args} for pc, op, args, _ in fresh if op.startswith("j") and op != "jmp"]
    s.require(audit["schema"] == "vort.zstd-parser-proven-fse-branch-source.v1" and audit["conditional_branches"] == len(branches) == 73
              and [{k: row[k] for k in branches[0]} for row in audit["all_branches"]] == branches, "all 73 fresh branch addresses have source mapping")
    s.require(audit["symbol_lookup_conditional_branches"] == 0 and all(row["inline_source_frames"] for row in audit["all_branches"])
              and not any("symbolUnchecked" in frame["function"] for row in audit["all_branches"] for frame in row["inline_source_frames"]), "no checked symbol-index branch remains")
    for _, op, args, _ in fresh:
        if op == "call": s.require(any(name in args for name in ("decodeLargeFourStreamHuffmanNative", "memcpy", "mem.swap")), "only existing decode/copy/offset callbacks")
    return {"functions": result, "fresh_reader_inlined": True, "fresh_readMode_calls": 0, "mapped_conditional_branches": 73,
            "symbol_lookup_conditional_branches": 0, "static_callback_count": 16, "independent_callback_cost_claim": False,
            "dynamic_function_sum_claim": False}


def verify_repairs(files, before, after):
    alias = part(files, "initial-root-error-alias/")
    s.require(alias["ast-check.exit"].strip() == b"1" and "ambiguous reference" in alias["ast-check.log"].decode(), "original Error-alias AST failure")
    s.require(set(part(alias, "source-after/")) == set(CONFIG["alias"]), "initial alias source inventory")
    for n, digest in CONFIG["alias"].items(): s.require(s.sha(alias["source-after/" + n]) == digest, "initial alias source identity")
    states = {}
    for name in ("initial-contract-runtime", "entry-counter-contracts-success"):
        early = part(files, name + "/"); images = epoch(early, CONFIG["epochs"][name], before); states[name] = images
        code = 1 if name == "initial-contract-runtime" else 0
        s.require(early["contracts.exit"].strip() == str(code).encode(), "original contract stage receipt")
        if code:
            s.require("13/14 tests passed (1 failed)" in early["contracts.log"].decode() and early["direct-runner.exit"].strip() == b"1"
                      and "FAIL (TruncatedFrame)" in early["direct-runner.log"].decode(), "first helper error preserved, not a production pass")
        else: s.require("5/5 steps succeeded; 14/14 tests passed" in early["contracts.log"].decode(), "earlier entry-counter contract success preserved")
    fix = part(files, "contract-test-tool-fix/"); old_test, new_test = fix["parser_proven_fse_tests.before.zig"], fix["parser_proven_fse_tests.after.zig"]
    patch = b"diff --git a/" + TESTS.encode() + b" b/" + TESTS.encode() + b"\n" + fix["increment.patch"]
    s.require(s.apply_unified_patch(patch, {TESTS: old_test}) == {TESTS: new_test} and new_test == after[TESTS]
              and old_test == states["initial-contract-runtime"][TESTS] and s.sha(fix["increment.patch"]) == CONFIG["test_fix_sha256"], "test-tool repair exact unified patch proof")
    receipt = s.document(fix, "static-receipt.json")
    s.require(receipt["before_sha256"] == s.sha(old_test) and receipt["after_sha256"] == s.sha(new_test)
              and receipt["full_buffer_state_comparisons_retained"] is True and receipt["build_performed"] is False
              and "return @as(?anyerror, err);" in new_test.decode() and "0x7fff_fffd" in new_test.decode()
              and ".{ 0x7fff_ffff, 0xffff, 0xffff }" in new_test.decode(), "optional-error cast and correct OF31/max case preserve comparisons")
    entry = states["entry-counter-contracts-success"]; earlier_root = entry[SOURCE].decode()
    old_counter = "    if (builtin.is_test) test_atomic_counter.add(&test_parser_proven_fse_entries, 1);\n"
    new_counter = "    if (builtin.is_test) {\n        const accepted = try parser_proven_fse.execute(ParserProvenFseSupport, section, output, written, frame_output_start, frame_state, continuation, state);\n        if (accepted) test_atomic_counter.add(&test_parser_proven_fse_entries, 1);\n        return accepted;\n    }\n"
    s.require(earlier_root.replace(old_counter, new_counter, 1) == after[SOURCE].decode() and all(entry[n] == after[n] for n in after if n != SOURCE), "final change only makes the test counter successful-completion-only")
    audit = s.document(files, "root-source-audit.json")
    s.require(audit["root_sha256"] == s.sha(after[SOURCE]) and audit["new_kernel_sha256"] == s.sha(after[KERNEL])
              and len(audit["facts"]) == 13 and all(x is True for x in audit["facts"].values()), "historical root audit bound to its actual entry-counter epoch")
    return {"initial_alias_ast_exit": 1, "initial_contract_exit": 1, "intermediate_contract_exit": 0,
            "test_fix_exact_patch": True, "OF31_base": 0x7ffffffd, "OF31_max_offset": 0xfffffffc,
            "counter_fix_test_only": True, "source_audit_epoch": "final-successful-counter"}


def verify_builds(files):
    reg, final = s.document(files, "registry.json"), s.document(files, "final-verification.json")
    stages = ("contracts", "probe-build", "reservoir-control", "real-control", "source-control", "inplace-control")
    s.require(reg["stages"] == [{"stage": "contracts", "exit": 1}, {"stage": "contracts", "exit": 0}] + [{"stage": n, "exit": 0} for n in stages], "full historical and final ordered stages")
    tests = {"contracts": 14, "reservoir-control": 12, "real-control": 39, "source-control": 14, "inplace-control": 13}
    filters = {"contracts": "Zstd parser proven FSE", "reservoir-control": "persistent Huffman reservoir", "real-control": "zstd native decoder accepts", "source-control": "Zstd source Huffman", "inplace-control": "in-place and disjoint"}
    facts = {}
    for stage in stages:
        s.require(files.get(stage + ".exit", b"").strip() == b"0", "final build exit: " + stage)
        argv = s.document(files, stage + ".command.json"); target, mode = ("build-decode-compare", "ReleaseFast") if stage == "probe-build" else ("test-zstd", "ReleaseSafe")
        s.require(argv[:5] == ["taskset", "-c", "6", "zig", "build"] and argv[-1] == target and "-Doptimize=" + mode in argv
                  and "-Dtarget=x86_64-linux-gnu" in argv and "-Dcpu=skylake+pku+sgx" in argv, "matched final build target and CPU")
        if stage in filters: s.require([x for x in argv if x.startswith("-Dzstd-test-filter=")] == ["-Dzstd-test-filter=" + filters[stage]], "final exact filter")
        rows = re.findall(r"^Build Summary: (\d+)/(\d+) steps succeeded(?:; (\d+)/(\d+) tests passed)?\s*$", files[stage + ".log"].decode(), re.M)
        s.require(len(rows) == 1, "one successful final summary"); steps, all_steps, passed, all_tests = rows[0]
        s.require(steps == all_steps and passed == all_tests and (steps, passed) == (("11", "") if stage == "probe-build" else ("5", str(tests[stage]))), "complete final test/step counts")
        facts[stage] = {"exit": 0, "steps": int(steps), "tests": int(passed) if passed else None}
    s.require(final["schema"] == "vort.zstd-parser-proven-fse-validation.v1" and final["stages"] == facts
              and final["source_identity_sha256"] == CONFIG["identity_sha256"] and final["source_patch_sha256"] == CONFIG["patch_sha256"]
              and final["adopted"] is False, "final source and stage receipt binding")
    return facts


def verify_sampling(files, plan):
    binding = s.document(files, "sampling-tool-binding.json")
    s.require(binding["schema"] == "vort.zstd-parser-proven-fse-sampling-tools.v1" and binding["measure_byte_identical_to_original"] is True
              and files["measure.py"] == files["measure-original.py"], "measurement script remains byte-identical")
    original = files["pilot-original.py"].decode()
    expected = original.replace("('contracts', 'ring-control', 'real-control', 'inplace-control', 'probe-build')", "('contracts', 'reservoir-control', 'source-control', 'real-control', 'inplace-control', 'probe-build')", 1)
    s.require(files["pilot.py"].decode() == expected, "pilot delta changes only required preflight stage list")
    for name, digest in binding["imported_tools_sha256"].items(): s.require(s.sha(files["tool-source/" + name]) == digest == CONFIG["tools"]["tool-source/" + name], "imported sampler tool SHA256")
    p.CONFIG["gate"] = plan["gate"]
    result = p.verify_pilot(files, "parser", expected_windows=CONFIG["expected_windows"])
    decision = s.document(files, "decision.json"); aggregate = result["aggregate"]
    failures = []
    if aggregate["target_geomean"] < plan["gate"]["target_geomean_min"]: failures.append("target_geomean_min")
    if any(aggregate["rows"][name]["candidate_over_baseline"] < plan["gate"]["sao_cold_and_prepared_min"] for name in ("sao-full-cold", "sao-full-prepared")): failures.append("sao_cold_and_prepared_min")
    s.require(decision["failed_gates"] == failures and decision["original_gate_unchanged"] is True, "actual failed performance gates preserve thresholds")
    pre, post = s.document(files, "pre-pilot-registry.json"), s.document(files, "registry.json")
    s.require(pre["timing_started"] is False and post["timing_started"] is True and post["timing_complete"] is True
              and {k:v for k,v in pre.items() if k not in ("timing_started", "timing_complete")} == {k:v for k,v in post.items() if k not in ("timing_started", "timing_complete")}, "pre-pilot and completed sampling epochs preserve source/gates")
    final = s.document(files, "final-verification.json")
    s.require(final["timing_completed"] is True and final["pilot_exit"] == 0 and final["full144_completed"] is False, "complete timing does not imply full144/adoption")
    return result


def verify(blobs):
    members = s.check_inventory(blobs)
    s.require({n.split("/",1)[0] for n in blobs if n != s.MANIFEST} == {"candidate", "reference"}, "candidate plus separate passive reference prefixes")
    files = part(blobs, "candidate/"); before = part(files, "source-before/"); after = part(files, "source-after/")
    s.require(set(before) == {SOURCE} and s.sha(before[SOURCE]) == CONFIG["before_sha256"], "original source preimage identity")
    proofs = source_proofs(before, after); after = epoch(files, CONFIG, before)
    registry, plan = s.document(files, "registry.json"), s.document(files, "predeclared-plan.json")
    s.require(s.sha(files["predeclared-plan.json"]) == registry["predeclared_plan_sha256"] == CONFIG["plan_sha256"] and registry["gate"] == plan["gate"], "unchanged predeclared source/CG/performance plan")
    s.require(registry["sources"] == CONFIG["after"] and registry["source_identity_sha256"] == CONFIG["identity_sha256"] and registry["source_identity_count"] == 3318, "authoritative final registry identities")
    return {"schema":"vort.zstd-parser-proven-fse-replay.v1", "complete_replay":True, "raw_members_verified":members,
            "sources":{"changed_files":sorted(after),"source_identity_count":3318,"source_identity_sha256":CONFIG["identity_sha256"],"patch_sha256":CONFIG["patch_sha256"],"proofs":proofs},
            "codegen":verify_codegen(files),"repairs":verify_repairs(files,before,after),"validation":verify_builds(files),"pilot":verify_sampling(files,plan),
            "reference": reference_bundle(blobs)[3], "reference_helper_sha256": REFERENCE_SHA,
            "reference_profile_scope":"separately verified DSO evidence; no cross-DSO ratio or causal cost inference", "adopted":False,"full144_completed":False,
            "build_executions":0,"decode_executions":0,"perf_capture_executions":0,"timing_executions":0}


def negative_tests(blobs, result):
    cases=[]
    def j(label,path,mutate):
        changed=dict(blobs);s.change_json(changed,"candidate/"+path,mutate);s.reseal(changed);cases.append((label,lambda:verify(changed)))
    def b(label,path,mutate):
        changed=dict(blobs);path="candidate/"+path;changed[path]=mutate(changed[path]);s.reseal(changed);cases.append((label,lambda:verify(changed)))
    b("checked-reader-modified","source-after/"+SOURCE,lambda x:x.replace(b"const ll_symbol = try currentLiteralSymbol(state);",b"const ll_symbol = currentLiteralSymbol(state) catch unreachable;",1))
    b("fresh-proof-accepts-predefined","source-after/"+SOURCE,lambda x:x.replace(b"const parser_fresh_full_fse = spec.ll_mode == .compressed",b"const parser_fresh_full_fse = spec.ll_mode == .predefined",1))
    b("kernel-field-order","source-after/"+KERNEL,lambda x:x.replace(b"const offset_extra = try state.reader.read(of_symbol.additional_bits);",b"const offset_extra = try state.reader.read(ll_symbol.additional_bits);",1))
    b("counter-counts-attempts","source-after/"+SOURCE,lambda x:x.replace(b"if (accepted) test_atomic_counter.add",b"if (true) test_atomic_counter.add",1))
    b("initial-AST-failure-forged","initial-root-error-alias/ast-check.exit",lambda x:b"0\n")
    b("initial-contract-error-forged","initial-contract-runtime/direct-runner.log",lambda x:x.replace(b"FAIL (TruncatedFrame)",b"OK"))
    b("test-tool-fix-OF31-base","contract-test-tool-fix/parser_proven_fse_tests.after.zig",lambda x:x.replace(b"0x7fff_fffd",b"0xffff_fffd",1))
    b("missing-final-exit","contracts.exit",lambda x:b"")
    b("wrong-final-test-count","contracts.log",lambda x:x.replace(b"14/14 tests passed",b"13/14 tests passed"))
    j("fresh-static-call-count","codegen.json",lambda v:next(f for f in v["candidate"]["functions"] if f["role"]=="fresh")["counts"].update(calls=11))
    j("fresh-branch-map-dropped","fresh-branch-source-audit.json",lambda v:v.update(all_branches=v["all_branches"][:-1]))
    j("checked-lookup-branch-claim","fresh-branch-source-audit.json",lambda v:v.update(symbol_lookup_conditional_branches=1))
    j("wrong-selected-child","sao-full-cold-13-throughput/summary.json",lambda v:v["paired"][0]["child_times"]["base"].update(selected=(v["paired"][0]["child_times"]["base"]["selected"]+1)%3))
    j("raw-SMT-tick-change","sao-full-cold-13-throughput/summary.json",lambda v:v["sibling_activity_samples"][1]["ticks"].__setitem__(0,v["sibling_activity_samples"][1]["ticks"][0]+1))
    j("SMT-reject-selected","selection.json",lambda v:v["sao-full-cold"].update(selected="sao-full-cold-11-throughput"))
    j("warmup-pair-omitted","sao-full-cold-13-throughput/pair0-base-0.json",lambda v:v["probe"].update(warmup_pairs=v["probe"]["warmup_pairs"][1:]))
    j("threshold-relaxed","registry.json",lambda v:v["gate"].update(target_geomean_min=1.016))
    j("full144-claim","decision.json",lambda v:v.update(full144_run=True))
    published=copy.deepcopy(result);published["codegen"]["independent_callback_cost_claim"]=True
    cases.append(("invented-callback-cost",lambda:s.check_result(result,published)))
    rejected=[]
    for label,run in cases:
        try:run()
        except (ValueError,KeyError,TypeError,IndexError) as error:rejected.append({"case":label,"rejected":True,"reason":str(error)})
        else:raise ValueError("negative semantic mutation accepted: "+label)
    s.require(len(rejected)>=12,"semantic negative count")
    ref_blobs, parent, index, _ = reference_bundle(blobs)
    ref_negative = reference.negative_tests(ref_blobs, parent, index)
    return {"all_rejected":True,"semantic_mutations":len(rejected) + ref_negative["mutations"],
            "candidate":{"all_rejected":True,"semantic_mutations":len(rejected),"cases":rejected},
            "reference":ref_negative}


def main():
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument("--root",type=Path,default=ROOT);parser.add_argument("--check",type=Path);parser.add_argument("--negative-tests",action="store_true");args=parser.parse_args()
    os.sched_setaffinity(0,{0});blobs=s.load(args.root);result=verify(blobs);output={"result":result,"negative_tests":negative_tests(blobs,result)} if args.negative_tests else result
    if args.check:s.check_result(output,s.parse_json(args.check.read_bytes()))
    print(json.dumps(output,indent=2,sort_keys=True))


if __name__=="__main__":
    try:main()
    except (ValueError,KeyError,TypeError,IndexError,OSError,s.tarfile.TarError) as error:
        print("replay rejected: "+str(error),file=sys.stderr);sys.exit(1)
