"""Pure archived source, guard, contract and static-code provenance proofs."""
import json
import re
from checks import BASELINE_PROBE, require, sha

ROOT = "src/zstd.zig"
TESTS = "src/zstd/sequence/generic_retention_tests.zig"
REVISION = "b5e75bde4ed06a6c41cdf703db3983dbe4622525"
DIGEST = "75ede792ecb9542548778b4aa2731ca389580c99666c10a68209fc0c766a0610"
PATCH_SHA = "fa2dd0c54fa31b2e51683f9512019a5d17582525b5effd67eb2cdfddee2d9ebd"
ROOT_SHA = "673239863cf6173f52940e031ff03046488af58f1c5f7174dc46560ac4aaf603"
TEST_SHA = "de70bf7e5f3a1aae3a1da4d3f88066355b7b89b7875c234f51a62960c8dcbb2a"
CANDIDATE_SHA = "1a7c5de5b5c724ece123413736b59833105c4965f0c3ac6bba8d6b1a007faa5d"
GUARD = b"if (frame_state.retain_sequence_tables) "
GUARDED = GUARD + b"frame_state.previous_tables = state.spec.tables();"
ASSIGNMENT = b"frame_state.previous_tables = state.spec.tables();"
CE = "validation/contract-evidence/"


def apply_patch(preimage, hunks):
    """Apply unified text hunks in memory, preserving the final newline exactly."""
    source, result, cursor = preimage.splitlines(keepends=True), [], 0
    for header, lines in hunks:
        match = re.fullmatch(r'@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@.*\n?', header)
        require(match is not None, 'Malformed patch hunk')
        old_start, old_count = int(match[1]), int(match[2] or 1)
        new_start, new_count = int(match[3]), int(match[4] or 1)
        start = old_start - 1 if old_count else old_start
        require(cursor <= start <= len(source), 'Patch hunk order/range changed')
        result.extend(source[cursor:start]); cursor = start
        require(len(result) == (new_start - 1 if new_count else new_start), 'Patch destination range changed')
        consumed = emitted = 0
        for line in lines:
            require(line[:1] in (' ', '-', '+'), 'Malformed patch line')
            text = line[1:].encode()
            if line[0] in ' -':
                require(cursor < len(source) and source[cursor] == text, 'Patch preimage mismatch')
                cursor += 1; consumed += 1
            if line[0] in ' +':
                result.append(text); emitted += 1
        require((consumed, emitted) == (old_count, new_count), 'Patch hunk extent changed')
    return b''.join(result + source[cursor:])


def patch_hunks(data):
    """Parse the two exact unified-text file patches without executing git."""
    result, path, current = {}, None, None
    for line in data.decode().splitlines(keepends=True):
        if line.startswith("diff --git "):
            match = re.fullmatch(r"diff --git a/(.+) b/(.+)\n?", line)
            require(match is not None and match[1] == match[2], "Patch file header differs")
            path = match[1]
            require(path in (ROOT, TESTS) and path not in result, "Patch scope differs")
            result[path], current = [], None
        elif line.startswith("@@ "):
            require(path is not None, "Hunk without file header")
            current = [line, []]; result[path].append(current)
        elif current is not None:
            require(line[:1] in (" ", "-", "+"), "Unsupported patch hunk line")
            current[1].append(line)
        else:
            require(path is not None and line.startswith(("index ", "new file mode ", "--- ", "+++ ")),
                    "Unsupported patch metadata")
    require(set(result) == {ROOT, TESTS} and all(result.values()), "Patch files missing")
    return result


def remove_guard(data):
    require(data.count(GUARDED) == 1, "Expected exactly one generic table guard")
    return data.replace(GUARDED, ASSIGNMENT, 1)


def digest_value(value):
    return value.get("sha256") if isinstance(value, dict) else value


def verify_source(raw, candidate, frozen, identity):
    """Verify supplied archived inputs only; no source/probe/tool execution.

    Required raw prefixes: validation/, source/snapshots/, source/preimages/,
    baseline/generic.asm and baseline/generic-cg.json. identity.expected_sha256 maps the
    watched absolute source/probe/library/fixture paths to hashes or hash dicts.
    The parent independently validates before/after watcher receipts.
    """
    source = raw.json("validation/source.json")
    require(source == candidate["source"] == raw.json("validation/candidate.json")["source"], "Source registry differs")
    require(source["revision"] == REVISION and len(source["sha256"]) == 3315, "Source revision/scope differs")
    require(sha(json.dumps(source["sha256"], sort_keys=True).encode()) == source["digest"] == DIGEST,
            "Source registry digest differs")
    require(candidate["executable_sha256"] == CANDIDATE_SHA and frozen["probe_sha256"] == BASELINE_PROBE,
            "Frozen/candidate executable identity differs")
    patch = raw.read("validation/source.patch")
    require(len(patch) == 16236 and sha(patch) == candidate["source_patch_sha256"] == PATCH_SHA,
            "Full source patch differs")
    hunks = patch_hunks(patch)
    snapshots = {}
    for path, expected in ((ROOT, ROOT_SHA), (TESTS, TEST_SHA)):
        before = raw.read("source/preimages/" + path)
        snapshots[path] = raw.read("source/snapshots/" + path)
        require(sha(snapshots[path]) == source["sha256"][path] == expected, "Source snapshot differs: " + path)
        require(apply_patch(before, hunks[path]) == snapshots[path], "Full patch reconstruction differs: " + path)
    require(raw.read("source/preimages/" + TESTS) == b"", "New test preimage is not empty")
    audit = raw.json(CE + "static-audit.json")
    require(audit["baseline_revision"] == REVISION and audit["new_root_tests"] == 5, "Static audit revision/tests differs")
    for key, value in audit.items():
        if key.endswith("_sha256"):
            require(sha(raw.read(CE + key[:-7])) == value, "Static audit hash differs: " + key)
    for key in ("red_production_identical_to_baseline", "green_differs_from_red_only_one_retention_guard",
                "repeat_offset_publication_outside_table_guard", "copy_operations_unchanged", "reader_module_unchanged",
                "no_copy_history_cap_frame_tree_public_api_changes", "test_source_identical_red_green"):
        require(audit[key] is True, "Static audit failed: " + key)
    before = raw.read(CE + "before-production.zstd.zig")
    after = raw.read(CE + "after-production.zstd.zig")
    require(before == raw.read("source/preimages/" + ROOT) and remove_guard(after) == before,
            "Production-only change is not one guard")
    body_before, body_after = raw.read(CE + "before-generic.zig"), raw.read(CE + "after-generic.zig")
    require(body_before in before and body_after in after and remove_guard(body_after) == body_before,
            "Generic function bodies differ beyond one guard")
    publication = (b"if (continuation.retainsState()) {\n        " + GUARDED +
                   b"\n        frame_state.repeated_offsets = state.repeated_offsets;\n    }")
    require(publication in body_after, "Repeated offsets moved inside table guard or outside continuation")
    root = snapshots[ROOT]
    require(root == raw.read(CE + "green/zstd.zig") and remove_guard(root) == raw.read(CE + "red/zstd.zig"),
            "Green/red root differ beyond one guard")
    tests = snapshots[TESTS]
    require(tests == raw.read(CE + "red/generic_retention_tests.zig") == raw.read(CE + "green/generic_retention_tests.zig"),
            "Red/green tests are not byte-identical")
    names = re.findall(rb'^test "(Zstd generic split retention[^"\n]+)"', root, re.M)
    require(len(names) == 5 and len(set(names)) == 5, "Five root tests are not registered")
    phases = {}
    for phase in ("preflight-compile-errors", "red-first-runtime", "red", "green"):
        prefix = CE + phase + "/"
        receipt, manifest = raw.json(prefix + "receipt.json"), raw.json(prefix + "manifest.json")
        require(receipt["argv"] == raw.json(prefix + "argv.json"), "Contract command receipt differs: " + phase)
        require(receipt["exit_code"] == (0 if phase == "green" else 1) and receipt.get("finished_utc"),
                "Contract terminal receipt differs: " + phase)
        for name, key in (("zstd.zig", ROOT), ("generic_retention_tests.zig", TESTS)):
            require(sha(raw.read(prefix + name)) == manifest[key], "Contract source manifest differs: " + phase)
        if "source.patch" in manifest:
            require(sha(raw.read(prefix + "source.patch")) == manifest["source.patch"], "Contract patch manifest differs")
        log = raw.read(prefix + "build.log").decode()
        if phase == "preflight-compile-errors":
            require("3 compilation errors" in log, "Preflight compiler errors missing")
        else:
            expected = "17/17 tests passed" if phase == "green" else "15/17 tests passed (2 failed)"
            require(expected in log, "Contract test totals differ: " + phase)
        phases[phase] = {"receipt": receipt, "manifest": manifest, "log_sha256": sha(log.encode()),
                         "contract_success": phase == "green", "earlier_failure_preserved": phase not in ("red", "green")}
    require(phases["red"]["manifest"][TESTS] == phases["green"]["manifest"][TESTS] == TEST_SHA,
            "Final red/green test hashes differ")
    current = {}
    for name, total in (("contracts", "17/17 tests passed"), ("probe-build", "Build Summary: 11/11 steps succeeded")):
        require(raw.read("validation/" + name + ".exit").strip() == b"0", "Current validation did not exit zero")
        log = raw.read("validation/" + name + ".log")
        require(total.encode() in log, "Current terminal build summary differs: " + name)
        command = raw.json("validation/" + name + ".command.json")
        require(command[:5] == ["taskset", "-c", "6", "zig", "build"], "Aligned validation command differs")
        current[name] = {"exit_code": 0, "log_sha256": sha(log), "argv": command}
    require(identity["source"] == source and identity["baseline"] == frozen["source"], "Watch source entities differ")
    expected = identity["expected_sha256"]
    require(identity["all_before_after_equal"] is True
            and expected == identity["before_sha256"] == identity["after_sha256"], "Watch before/after identities drift")
    require(identity["candidate_probe_sha256"] == CANDIDATE_SHA
            and identity["baseline_probe_sha256"] == BASELINE_PROBE, "Watch probe identities differ")
    require(isinstance(expected, dict), "Watch expected registry missing")
    for path, value in source["sha256"].items():
        matches = [digest_value(v) for name, v in expected.items() if name == path or name.endswith("/" + path)]
        require(matches == [value], "Watch lacks exact full source identity: " + path)
    watched = {frozen["probe"]: BASELINE_PROBE, candidate["executable"]: CANDIDATE_SHA}
    watched.update(frozen["references"]["zstd"]["file_sha256"])
    for fixture in frozen.get("fixtures", []):
        if fixture.get("codec") != "zstd":
            continue
        for path_key, hash_key in (("input_path", "input_sha256"), ("encoded_input_path", "encoded_sha256")):
            if path_key in fixture: watched[fixture[path_key]] = fixture[hash_key]
    require(all(digest_value(expected.get(path)) == value for path, value in watched.items()), "Watch probe/library/fixture identity differs")
    equivalence_command = raw.json("source/baseline-equivalence.command.json")
    require(raw.read("source/baseline-equivalence.exit").strip() == b"0"
            and raw.read("source/baseline-equivalence.diff") == b"", "Frozen/b5 source equivalence failed")
    require("git" in equivalence_command and "diff" in equivalence_command, "Source equivalence command differs")
    baseline_asm, baseline_meta = raw.read("baseline/generic.asm"), raw.json("baseline/generic-cg.json")
    candidate_asm, cg = raw.read("validation/generic-candidate.asm"), raw.json("validation/generic-candidate-cg.json")
    for asm, meta, probe in ((baseline_asm, baseline_meta, BASELINE_PROBE), (candidate_asm, cg, CANDIDATE_SHA)):
        require(meta["probe_sha256"] == probe and meta["asm_sha256"] == sha(asm), "Generic assembly provenance differs")
        require(b"<zstd.tryDecodeGenericSplitHuffmanSequences>:" in asm, "Generic assembly symbol missing")
    require(cg["symbol"] == "zstd.tryDecodeGenericSplitHuffmanSequences", "Candidate codegen symbol differs")
    return {"schema": "vort.zstd.generic-retention-source-proof.v1", "source_registry_verified": True,
            "source_revision": REVISION, "source_digest": DIGEST, "source_files": 3315,
            "source_patch_sha256": PATCH_SHA, "snapshot_sha256": {ROOT: ROOT_SHA, TESTS: TEST_SHA},
            "full_patch_reconstructs_both_snapshots": True, "literal_single_guard_red_green": True,
            "production_only_single_guard": True, "generic_body_only_single_guard": True,
            "repeated_offsets_outside_table_guard": True, "new_root_tests": [name.decode() for name in names],
            "static_audit": audit, "contract_phases": phases, "current_validation": current,
            "watch_expected_full_source_and_inputs_verified": True,
            "frozen_b5_source_equivalence": {"argv": equivalence_command, "exit_code": 0, "diff_bytes": 0},
            "generic_codegen": {"baseline": baseline_meta, "candidate": cg},
            "dynamic_counts_or_causal_costs": False, "full_gate_claim": False, "source_or_probe_executions": 0}
