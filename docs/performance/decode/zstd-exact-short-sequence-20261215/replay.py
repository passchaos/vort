#!/usr/bin/env python3
"""Replay frozen exact-short-sequence evidence with shared pure sampling helpers.

Only archived bytes and the adjacent A/B replay module are read. No build,
probe, decode, perf, or timing measurement is executed. --check compares the
actual deterministic stdout structure, including the negative-test wrapper.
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
SHARED = ROOT.parent / "zstd-exact-small-copy-20261215" / "replay.py"
SHARED_SHA = "cdef85944af8aabef3753c3298190a58423c8b14e53803d5094c521a6d50f2ce"
RAW_SHA = "c8c5dd9b40a1a39eb73fa57d0a8a779a1ecb29d4a8a60232c0b512ad77fa2b5d"
HELPER = "src/zstd/sequence/exact_sequence_copy.zig"
TESTS = "src/zstd/sequence/exact_sequence_copy_tests.zig"
ROOT_SOURCE = "src/zstd.zig"
COPY = "src/zstd/sequence/match_copy.zig"
FAILED = "initial-branch-hint-compiler-failure"
CONFIG = json.loads(r'''{
  "after": {
    "src/zstd.zig": "cfc520d9a6a3386cf6faba242e78fd352807832ff28884fd36dbdf32eb735c0e",
    "src/zstd/sequence/exact_sequence_copy.zig": "0d3aff9712df492bf039a592553fac11b8711b65a4140467833d755e06a6f3bd",
    "src/zstd/sequence/exact_sequence_copy_tests.zig": "9124726d2a15da21eb9b73b96f979c2e7246db2757e2cfb2ac818bc0ed56644a",
    "src/zstd/sequence/exact_small_fixtures/wide-unknown.frame.hex": "7ce4b02b5647be057c8ba4115910cecd6a8ad8168a2cf8515e69881ec84ff801",
    "src/zstd/sequence/exact_small_fixtures/wide.frame.hex": "00bd38cd4b1b40de94cdd18f8a8140b24c57b708581ffd5cb76ad79cbc369834",
    "src/zstd/sequence/exact_small_fixtures/wide.manifest.json": "f3fcadb81eca783089648b7366ea0bf9204498ae129a1136c2a7f3d519c8bf92",
    "src/zstd/sequence/exact_small_route_tests.zig": "f6e65f55d1f81141348e51b702da10e9c196e5f23c9a72e6156826e6d318cbc2",
    "src/zstd/sequence/exact_small_wide_tests.zig": "25429c85462b9151c5e2d1de32338b8b99a8e762669fb35229a65a2615778264",
    "src/zstd/sequence/match_copy.zig": "67e9faa52faa65eaada6538908e5a57db036b9faa5ef6c4b84d12db48423b9b1",
    "src/zstd/source/compressed_block/execute.zig": "9041d1b26be05dbd3f415c1119c74692a37d9856cef8b80822670f039681475b",
    "src/zstd/source/compressed_block/fused_wrap.zig": "976d9a4fcd90806abed77217d7afa806725b6241f8d1214b75942103167d8dc6",
    "src/zstd/source/compressed_block/staged_match.zig": "c92adc783291a2620c571b8ff6f1a6cd3f03748b478650a9fe3faf91f4d5a421",
    "src/zstd/source/output_history.zig": "281a4d3fdbfa2cc0e1ece7671e057bf6b8d5a19cd7fc5566b0e6e801e710ef87"
  },
  "before": {
    "src/zstd.zig": "24faaefd3924aeca44e4a470db404ba385fc4a72fcefb2ccfcedc10b11b7e311",
    "src/zstd/sequence/match_copy.zig": "3cb60b5e816da1258e6cf0bde49d2c2c15ddf11de9cb0abf1c2d0250bc240209",
    "src/zstd/source/compressed_block/execute.zig": "ba3677c713fc2a4cd3f7e1608eeb80170d88e32c419f22085969dff5ac677814",
    "src/zstd/source/compressed_block/fused_wrap.zig": "2d394a6733d4998c874349c06aed113e97423a8c1d5bd7144af0b59398beb2f4",
    "src/zstd/source/compressed_block/staged_match.zig": "0ff9ec2b0ec68151e69ff90a0e13949f51c06f89c5754aec04158700d6028eac",
    "src/zstd/source/output_history.zig": "e1dbdb60d4b164173102387dcc13f9bc164e572c5cb5ec6f50e4523268121d7f"
  },
  "candidate": [
    "/dev/shm/vort-zstd-exact-short-sequence-cache-57n_pazg/install/bin/vort-decode-compare",
    "daee2927f2f2e04513c2e273a91debe6bbb8e4334749a74759a92c2aac82dc39"
  ],
  "early": {
    "after": {
      "src/zstd.zig": "9aa03ed1c7fb43b9066e2a2a77b8ce973af9198ada1a4e56ee8ab56081d34934",
      "src/zstd/sequence/exact_sequence_copy.zig": "0d3aff9712df492bf039a592553fac11b8711b65a4140467833d755e06a6f3bd",
      "src/zstd/sequence/exact_sequence_copy_tests.zig": "9124726d2a15da21eb9b73b96f979c2e7246db2757e2cfb2ac818bc0ed56644a",
      "src/zstd/sequence/exact_small_fixtures/wide-unknown.frame.hex": "7ce4b02b5647be057c8ba4115910cecd6a8ad8168a2cf8515e69881ec84ff801",
      "src/zstd/sequence/exact_small_fixtures/wide.frame.hex": "00bd38cd4b1b40de94cdd18f8a8140b24c57b708581ffd5cb76ad79cbc369834",
      "src/zstd/sequence/exact_small_fixtures/wide.manifest.json": "f3fcadb81eca783089648b7366ea0bf9204498ae129a1136c2a7f3d519c8bf92",
      "src/zstd/sequence/exact_small_route_tests.zig": "f6e65f55d1f81141348e51b702da10e9c196e5f23c9a72e6156826e6d318cbc2",
      "src/zstd/sequence/exact_small_wide_tests.zig": "25429c85462b9151c5e2d1de32338b8b99a8e762669fb35229a65a2615778264",
      "src/zstd/sequence/match_copy.zig": "67e9faa52faa65eaada6538908e5a57db036b9faa5ef6c4b84d12db48423b9b1",
      "src/zstd/source/compressed_block/execute.zig": "9041d1b26be05dbd3f415c1119c74692a37d9856cef8b80822670f039681475b",
      "src/zstd/source/compressed_block/fused_wrap.zig": "976d9a4fcd90806abed77217d7afa806725b6241f8d1214b75942103167d8dc6",
      "src/zstd/source/compressed_block/staged_match.zig": "c92adc783291a2620c571b8ff6f1a6cd3f03748b478650a9fe3faf91f4d5a421",
      "src/zstd/source/output_history.zig": "281a4d3fdbfa2cc0e1ece7671e057bf6b8d5a19cd7fc5566b0e6e801e710ef87"
    },
    "identity_sha256": "df6956955b865e0514d2c99b2cd22f1f892f5e89ed07fc60e5b8713d997b029f",
    "patch_sha256": "604343b4c6fbd070c0bffa41ce8a4c43c17f7b391df9a07a8295ea9272a86d92"
  },
  "identity_sha256": "8b280cf65ef3ef2bbffebf35f8667c06354c5d12eb58bc9a7bc7e4a0ff0c9d04",
  "linked_controls_sha256": "bf1c39e9628a1ba122602598be5f61ea70ce75b3b4e712b03ccf4203bf8a774d",
  "patch_sha256": "a8a2b72f6ef974c60a0ad4f284e12b76723e35758bbc422bab338666d70be56b"
}''')

sys.dont_write_bytecode = True
if hashlib.sha256(SHARED.read_bytes()).hexdigest() != SHARED_SHA:
    raise ValueError("shared replay helper identity differs")
spec = importlib.util.spec_from_file_location("exact_small_shared_replay", SHARED)
s = importlib.util.module_from_spec(spec)
spec.loader.exec_module(s)
s.CANDIDATES["sequence"] = tuple(CONFIG["candidate"])
s.CONFIG["sequence"] = {key: CONFIG[key] for key in ("patch_sha256", "identity_sha256")}


def verify_epoch(files, expected, before):
    after = s.subset(files, "source-after/")
    s.require(set(after) == set(expected["after"]) and len(after) == 13, "thirteen changed source snapshots")
    s.require(s.apply_unified_patch(files["source.patch"], {n: before.get(n, b"") for n in after}) == after, "source patch reconstruction")
    identities, registry = s.document(files, "source-identity.json"), s.document(files, "registry.json")
    s.require(isinstance(identities, dict) and len(identities) == registry["source_identity_count"] == 3321, "whole source identity count")
    for n, digest in identities.items():
        s.safe_name(n)
        s.require(isinstance(digest, str) and s.HASH.fullmatch(digest), "source identity digest")
    s.require(s.sha(files["source-identity.json"]) == registry["source_identity_sha256"] == expected["identity_sha256"]
              and s.sha(files["source.patch"]) == expected["patch_sha256"], "frozen complete source and patch SHA256")
    s.require(registry["sources"] == expected["after"] and registry["base_revision"] == s.BASE_REVISION
              and registry["gate"] == s.CONFIG["gate"] and registry["final_source_frozen"] is True, "frozen revision and unchanged global gate")
    for n, blob in after.items():
        s.require(s.sha(blob) == expected["after"][n] == identities.get(n), "changed source identity: " + n)
    return after, identities


def source_boundaries(before, after, audit):
    old, new = before[ROOT_SOURCE].decode(), after[ROOT_SOURCE].decode()
    for name in ("copyMatchFromHistory", "appendRepeatedMatch", "executeSplitHuffmanSequenceCold"):
        s.require(s.block(old, "fn " + name + "(") == s.block(new, "fn " + name + "("), "restored original generic history/cold body: " + name)
    s.require(s.block(new, "fn appendRepeatedMatch(")[1].strip()
              == "sequence_match_copy.append(output, written, repeat_start, match_len);", "generic append remains the original oracle")
    # All inherited B modules and fixtures retain the same frozen identity.
    for n, digest in s.CONFIG["overlap"]["after"].items():
        if n != ROOT_SOURCE:
            s.require(s.sha(after[n]) == digest, "Source/overlap/fixture/test control unchanged: " + n)
    helper = after[HELPER].decode()
    s.require(len(helper.splitlines()) == 47 and len(re.findall(r"\bfn ", helper)) == 1, "one 47-line inline helper")
    _, body = s.block(helper, "fn tryAppend(")
    split = body.index("    if (literal_len <= 16 and output.len - written.* >= 16) {")
    prefix, writes = body[:split], body[split:]
    required = ("match_len -% 3 > 4 or literal_len > 131071", "regenerated_size > literals.len or literal_offset.* > regenerated_size",
                "literal_len > regenerated_size - literal_offset.*", "frame_output_start > destination_start or destination_start > output.len",
                "literal_len > capacity or match_len > capacity - literal_len",
                "literal_len <= 16 and capacity >= 16 and literals.len - literal_offset.* < 16",
                "match_offset == 0 or match_offset > current_available")
    s.require(all(x in prefix for x in required) and prefix.count("return false;") == 7
              and not any(x in prefix for x in ("output[", "written.* +=", "literal_offset.* +=", "@memcpy", "literal_copy.", "match_copy.")),
              "all seven decline checks precede output/progress mutation")
    cold = s.block(old, "fn executeSplitHuffmanSequenceCold(")[1]
    fragment = cold[cold.index("    if (literal_len <= 16"):cold.index("    try copyMatchFromHistory")]
    new_fragment = writes[:writes.index("    match_copy.appendExactSmallOrGeneric")]
    s.require(fragment == new_fragment and fragment.encode() == audit["old-cold-literal-fragment.zig"]
              == audit["new-literal-fragment.zig"], "literal fragment exactly preserves cold LL0 and backing writes")
    s.require(s.sha(fragment.encode()) == "9feb5368596372085c57a28a818f20b6effdaac341aec9cff93f8c8ef9164084"
              and "match_copy.appendExactSmallOrGeneric(output, written, written.* - match_offset, match_len);" in writes,
              "old literal fragment SHA256 and exact overlap adapter")
    old_loop = s.block(old, "fn decodeAllFseSplitHuffmanSequences(")[1]
    new_loop = s.block(new, "fn decodeAllFseSplitHuffmanSequences(")[1]
    anchor = "if (use_sequence_wildcopy and allow_wildcopy)"
    s.require(old_loop[:old_loop.index(anchor)] == new_loop[:new_loop.index(anchor)], "both earlier 16-byte wildcopy branches stay original")
    old_branch = s.block(old_loop, anchor)[1]
    new_branch = s.block(new_loop, anchor)[1]
    old_call = re.search(r"try executeSplitHuffmanSequenceCold\(([\s\S]*?)\);", old_branch)
    fallback_call = re.search(r"try executeSplitHuffmanSequenceCold\(([\s\S]*?)\);", new_branch)
    helper_call = re.search(r"if \(!exact_sequence_copy.tryAppend\(([\s\S]*?)\)\) \{", new_branch)
    compact = lambda text: re.sub(r"\s+", "", text)
    s.require(old_call and fallback_call and helper_call and compact(old_call[1]) == compact(fallback_call[1]) == compact(helper_call[1]),
              "new helper and cold fallback receive the original exact arguments")
    fallback = s.block(new_branch, "if (!exact_sequence_copy.tryAppend(")[1]
    s.require(fallback.lstrip().startswith("@branchHint(.unlikely);") and new_branch.rstrip().endswith("continue;"), "cold hint belongs to the inner untouched fallback")
    tests = after[TESTS].decode()
    for token in ("var expected: [256]u8", "const accepted = exact.tryAppend", "if (!accepted)", "const reference_result = S.cold",
                  "std.testing.expectEqualSlices(u8, &expected, &actual)", "std.testing.expectEqual(expected_written, actual_written)",
                  "std.testing.expectEqual(expected_literal_offset, actual_literal_offset)", ".wild_tail_from = match_len", "try guards(&actual"):
        s.require(token in tests, "frozen tests retain full-backing/cold/decline/LL0 checks")
    return {"generic_history_and_cold_unchanged": True, "source_current_output_calls_retained": 6,
            "overlap_adapter_unchanged": True, "helper_lines": 47, "decline_checks_before_writes": 7,
            "literal_fragment_sha256": s.sha(fragment.encode()), "LL0_temporary_16_bytes_preserved": True,
            "prior_wildcopy_branches_unchanged": True, "cold_callback_arguments_unchanged": True}


def verify_linked(files, identities):
    s.require(s.sha(files["linked-controls.json"]) == CONFIG["linked_controls_sha256"], "linked immutable controls receipt SHA256")
    linked = s.document(files, "linked-controls.json")
    s.require(linked["scope"] == "Only unfrozen third worktree immutable unmodified controls; all dirty and untracked files excluded. Do not edit these linked controls.", "linked controls scope")
    seen = set()
    for row in linked["files"]:
        name = s.safe_name(row["path"])
        s.require(name not in seen and name not in CONFIG["after"] and identities.get(name) == row["sha256"], "linked controls match complete frozen source")
        seen.add(name)
    return {"files_verified": len(seen), "receipt_sha256": CONFIG["linked_controls_sha256"], "source_identity_matches": True}


def verify_builds(files):
    registry = s.document(files, "registry.json")
    s.require(registry["stages"] == [{"stage": "contracts", "exit": 1}] + [{"stage": x, "exit": 0} for x in s.STAGES], "original compiler failure followed by six successful stages")
    final = s.document(files, "final-verification.json")
    s.require(final["schema"] == "vort.zstd-exact-short-sequence-validation.v1" and final["timing_complete"] is True
              and final["adopted"] is False and set(final["stages"]) == set(s.STAGES), "final sequence validation scope")
    tests = {"contracts": 16, "ring-control": 12, "source-control": 97, "real-control": 39, "inplace-control": 13}
    filters = {"contracts": "Zstd exact", "ring-control": "Zstd source ring matches", "source-control": "Zstd source",
               "real-control": "zstd native decoder accepts", "inplace-control": "in-place and disjoint"}
    facts = {}
    for stage in s.STAGES:
        s.require(files.get(stage + ".exit", b"").strip() == b"0", "final build exit receipt: " + stage)
        argv = s.document(files, stage + ".command.json")
        target, mode = ("build-decode-compare", "ReleaseFast") if stage == "probe-build" else ("test-zstd", "ReleaseSafe")
        s.require(argv[:5] == ["taskset", "-c", "6", "zig", "build"] and argv[-1] == target and "-Doptimize=" + mode in argv
                  and "-Dtarget=x86_64-linux-gnu" in argv and "-Dcpu=skylake+pku+sgx" in argv and "-j1" in argv, "matched final build target/mode")
        if stage != "probe-build":
            s.require([x for x in argv if x.startswith("-Dzstd-test-filter=")] == ["-Dzstd-test-filter=" + filters[stage]], "exact final validation filter")
        log = files[stage + ".log"].decode()
        summaries = re.findall(r"^Build Summary: (\d+)/(\d+) steps succeeded(?:; (\d+)/(\d+) tests passed)?\s*$", log, re.M)
        s.require(len(summaries) == 1 and len(re.findall(r"^Build Summary:", log, re.M)) == 1, "one successful terminal summary")
        steps, total, passed, all_tests = summaries[0]
        s.require(steps == total and passed == all_tests and (steps, passed)
                  == (("11", "") if stage == "probe-build" else ("5", str(tests[stage]))), "final test and build counts")
        s.require(re.search(r"^" + re.escape(target) + r" success$", log, re.M), "final root success")
        facts[stage] = {"exit": 0, "steps": int(steps), "tests": int(passed) if passed else None}
    s.require(final["stages"] == facts, "final verification binds actual receipts")
    return facts


def verify_compiler_failure(files, before, final_after):
    early = s.subset(files, FAILED + "/")
    after, _ = verify_epoch(early, CONFIG["early"], before)
    s.require(early["contracts.exit"].strip() == b"1" and s.document(early, "state.json")
              == {"stage": "contracts", "terminal": True, "exit": 1}
              and s.document(early, "registry.json")["stages"] == [{"stage": "contracts", "exit": 1}], "original compiler failed receipts")
    log = early["contracts.log"].decode()
    s.require("Build Summary: 2/5 steps succeeded (1 failed)" in log and "1 compilation errors" in log
              and "must appear as the first statement in a function or conditional branch" in log, "original branchHint compiler error")
    s.require(all(after[n] == final_after[n] for n in after if n != ROOT_SOURCE), "compiler repair leaves all other sources and assertions unchanged")
    anchor = "if (use_sequence_wildcopy and allow_wildcopy)"
    old_root, new_root = after[ROOT_SOURCE].decode(), final_after[ROOT_SOURCE].decode()
    old_body, new_body = s.block(old_root, anchor)[1], s.block(new_root, anchor)[1]
    s.require(old_root.replace(old_body, new_body, 1) == new_root, "compiler correction only restructures inner cold fallback")
    return {"exit": 1, "source_identity_sha256": CONFIG["early"]["identity_sha256"], "patch_sha256": CONFIG["early"]["patch_sha256"],
            "compiler_error": "branchHint must be first statement", "assertions_and_other_sources_unchanged": True}


def verify(blobs):
    members = s.check_inventory(blobs)
    s.require(members == 718 and len(blobs) == 719 and {n.split("/", 1)[0] for n in blobs if n != s.MANIFEST}
              == {"sequence", "source-audit"}, "sequence plus passive audit archive inventory")
    files, audit = s.subset(blobs, "sequence/"), s.subset(blobs, "source-audit/")
    before = s.subset(files, "source-before/")
    s.require(set(before) == set(CONFIG["before"]), "source preimage inventory")
    for n, digest in CONFIG["before"].items():
        s.require(s.sha(before[n]) == digest, "immutable preimage identity")
    boundaries = source_boundaries(before, s.subset(files, "source-after/"), audit)
    after, identities = verify_epoch(files, CONFIG, before)
    decision = s.document(files, "decision.json")
    s.require(decision["schema"] == "vort.zstd-exact-short-sequence-decision.v1" and decision["adopted"] is False
              and decision["screen_can_advance"] is False and decision["full144_run"] is False, "C decision rejects advance/full144/adoption")
    # The C decision schema is checked locally; shared helper sees the unchanged
    # report bytes and only omits this already-validated JSON in memory.
    sampling_files = dict(files)
    del sampling_files["decision.json"]
    pilot = s.verify_pilot(sampling_files, "sequence", expected_windows=12)
    aggregate = pilot["aggregate"]
    s.require(decision["target_geomean"] == aggregate["target_geomean"] and decision["controls_geomean"] == aggregate["control_geomean"]
              and decision["target_ci95"] == aggregate["target_throughput_ci95"], "C decision binds recomputed statistics")
    return {"schema": "vort.zstd-exact-short-sequence-replay.v1", "complete_replay": True, "raw_members_verified": members,
            "shared_helper_sha256": SHARED_SHA, "sources": {"changed_files": sorted(after), "source_identity_count": 3321,
            "source_identity_sha256": CONFIG["identity_sha256"], "patch_sha256": CONFIG["patch_sha256"], "patch_reconstructed": True,
            "boundaries": boundaries}, "linked_controls": verify_linked(files, identities), "validation": verify_builds(files),
            "initial_compiler_failure": verify_compiler_failure(files, before, after), "sequence": pilot,
            "adopted": False, "advance_to_full144": False, "full144_completed": False,
            "build_executions": 0, "decode_executions": 0, "perf_executions": 0, "timing_executions": 0}


def negative_tests(blobs, result):
    cases = []
    def json_case(label, path, mutate):
        altered = dict(blobs); s.change_json(altered, path, mutate); s.reseal(altered)
        cases.append((label, lambda: verify(altered)))
    def byte_case(label, path, mutate):
        altered = dict(blobs); altered[path] = mutate(altered[path]); s.reseal(altered)
        cases.append((label, lambda: verify(altered)))
    helper = "sequence/source-after/" + HELPER
    byte_case("LL0-temporary-copy-removed", helper, lambda b: b.replace(b"if (literal_len <= 16 and output.len", b"if (literal_len != 0 and literal_len <= 16 and output.len", 1))
    byte_case("decline-check-weakened", helper, lambda b: b.replace(b"match_offset == 0 or match_offset > current_available", b"match_offset > current_available", 1))
    byte_case("literal-padding-check-weakened", helper, lambda b: b.replace(b"literals.len - literal_offset.* < 16", b"literals.len - literal_offset.* < 8", 1))
    byte_case("generic-append-restoration-lost", "sequence/source-after/" + ROOT_SOURCE, lambda b: b.replace(b"sequence_match_copy.append(output, written, repeat_start, match_len);", b"sequence_match_copy.appendExactSmallOrGeneric(output, written, repeat_start, match_len);", 1))
    byte_case("full-backing-assertion-removed", "sequence/source-after/" + TESTS, lambda b: b.replace(b"std.testing.expectEqualSlices(u8, &expected, &actual)", b"std.testing.expectEqual(expected_written, actual_written)", 1))
    byte_case("compiler-failure-forged-success", "sequence/" + FAILED + "/contracts.exit", lambda b: b"0\n")
    byte_case("missing-final-exit", "sequence/contracts.exit", lambda b: b"")
    byte_case("wrong-final-test-count", "sequence/contracts.log", lambda b: b.replace(b"16/16 tests passed", b"15/16 tests passed"))
    json_case("dropped-compiler-history", "sequence/registry.json", lambda v: v.update(stages=v["stages"][1:]))
    window = "sequence/sao-full-cold-2-throughput/summary.json"
    json_case("wrong-least-delayed-child", window, lambda v: v["paired"][0]["child_times"]["base"].update(selected=(v["paired"][0]["child_times"]["base"]["selected"] + 1) % 3))
    json_case("host-policy-mismatch", window, lambda v: v["host_after"].update(governor="performance"))
    json_case("raw-SMT-tick-mutation", window, lambda v: v["sibling_activity_samples"][1]["ticks"].__setitem__(0, v["sibling_activity_samples"][1]["ticks"][0] + 1))
    json_case("rejected-XML-window-selected", "sequence/selection.json", lambda v: v["xml-64k-cold"].update(selected="xml-64k-cold-11-throughput"))
    json_case("child-warmup-omitted", "sequence/sao-full-cold-2-throughput/pair0-base-0.json", lambda v: v["probe"].update(warmup_pairs=v["probe"]["warmup_pairs"][1:]))
    json_case("relaxed-global-gate", "sequence/registry.json", lambda v: v["gate"].update(target_geomean_min=1.001))
    json_case("full144-claim", "sequence/decision.json", lambda v: v.update(full144_run=True))
    json_case("claimed-target-gain", "sequence/decision.json", lambda v: v.update(target_geomean=1.2))
    published = copy.deepcopy(result); published["adopted"] = True
    cases.append(("published-adoption-claim", lambda: s.check_result(result, published)))
    rejected = []
    for label, run in cases:
        try:
            run()
        except (ValueError, KeyError, TypeError, IndexError) as error:
            rejected.append({"case": label, "rejected": True, "reason": str(error)})
        else:
            raise ValueError("negative semantic mutation accepted: " + label)
    s.require(len(rejected) >= 10, "semantic negative count")
    return {"all_rejected": True, "semantic_mutations": len(rejected), "cases": rejected}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--check", type=Path)
    parser.add_argument("--negative-tests", action="store_true")
    args = parser.parse_args()
    os.sched_setaffinity(0, {0})
    s.require(s.sha((args.root / "raw.tar.xz").read_bytes()) == RAW_SHA, "frozen C raw SHA256")
    blobs = s.load(args.root)
    result = verify(blobs)
    output = {"result": result, "negative_tests": negative_tests(blobs, result)} if args.negative_tests else result
    if args.check:
        s.check_result(output, s.parse_json(args.check.read_bytes()))
    print(json.dumps(output, indent=2, sort_keys=True))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, TypeError, IndexError, OSError) as error:
        print("replay rejected: " + str(error), file=sys.stderr)
        sys.exit(1)
