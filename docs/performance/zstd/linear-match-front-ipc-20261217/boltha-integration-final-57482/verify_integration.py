#!/usr/bin/env python3
"""Verify original completed integration records without executing their tools."""

import argparse
import gzip
import hashlib
import json
import math
from pathlib import Path
import subprocess


EXPECTED = {
    "original-rollout-line-7364.json": (1062, "c1d712c8e1f2e2a7171987abe905cc425b8280e148782213690610c811c0c743"),
    "original-rollout-line-7365.json": (3968, "1772b1947a5f256c771f1e009d8b3d098ff9fc14d55c68f397ad606b69e104f0"),
    "original-rollout-line-7369.json": (1064, "e1598fcae63a74a1c5baa02bce33545a8ffb782355a83a681b133b9afbb99e04"),
    "original-rollout-line-7373.json": (789, "81206525d134a934112772d303c6111a57b80aea1eff48158a61639ea7a090d9"),
    "original-rollout-line-7376.json": (2576, "9e29222b07d9623f3d1c60dd7b2dbfc59eb323579250db1f2133963476c1d3e6"),
    "direct-launch-result.json": (131, "535d00dd945d63d0828a33b4e65ca97eca11ce8a2717a2c72f141f951191e634"),
    "direct-terminal-result.json": (123, "41f5640785098d8ee91dc3698c3ea459cbc2b8a925325548813619aafd24930f"),
    "integrated-verification.json": (1606, "7049fd5ccb39c6c00beeb501f6923edd96b82bb271fa2cdaace84a0012fe4582"),
    "boltha-full-integrated.log": (37435, "e98efe716c9b8f1fa51af2ebb1e9aa37faf4adb6958f0905950edad98fdfabbf"),
    "cancelled-verification-note.json": (350, "f21054887773cd1a77d2b8350503177584e47047fdb316b0ef59a2b509189f82"),
    "boltha-full-before-integration-cancelled.log": (0, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
}
DELIVERY = "4f7bab70fac04edbe062a18a268a09b467f65b86"
DELIVERY_PARENT = "ab55f7f1f52ca8ee9d1753b0d036fca83ccd048a"
GATED = "89a642174865f34d6d310881ee299293fda0c68f"
GATED_PARENT = "f835b31293cdeb8b72f772e9792d9fac6e775a9e"
BOLTHA = "453f25690f33ca4abd3d35bb0917703c22bff790"
SOURCE = {
    "src/zstd/match/controlled_search.zig": "009cd7634630b695dc6ef0591f139056a868392db96b7ec7744c3528b23260ef",
    "src/zstd/match/match_length.zig": "9c30a4bf473625424ca65c24f1973684d7a1f477242c70bd22546f9dbbe2470e",
    "src/zstd/match/match_length_tests.zig": "f83ffe10efca4dbb17b9786dc4cb5ea75c35687995c57023ce0052289acc905e",
}
COMMAND = "taskset -c 0,8 zig build test -j2 --summary all"
REDIRECTED = COMMAND + " > /tmp/boltha-ipc-match-front-current-20261217/boltha-full-integrated.log 2>&1"
SUMMARY = "215/215 steps succeeded; 17964/17964 tests passed"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def read_original(bundle, name):
    candidates = [path for suffix in (name, name + ".gz")
                  for path in bundle.rglob(suffix) if path.is_file()]
    require(bool(candidates), "missing integration original: " + name)
    values = []
    for path in candidates:
        stored = path.read_bytes()
        if path.name.endswith(".gz"):
            require(stored[:3] == b"\x1f\x8b\x08" and stored[3] == 0
                    and stored[4:8] == b"\0\0\0\0", "deterministic gzip: " + name)
            data = gzip.decompress(stored)
        else:
            data = stored
        count, expected = EXPECTED[name]
        require(len(data) == count and digest(data) == expected, "original integration identity: " + name)
        values.append((data, len(stored)))
    require(all(value[0] == values[0][0] for value in values), "conflicting integration copies")
    return values[0]


def record_json(raw, line):
    value = json.loads(raw[f"original-rollout-line-{line}.json"])
    require(value["ordinal"] == line - 1, "original line/ordinal binding")
    return value


def output_json(record, index):
    require(record["type"] == "response_item"
            and record["payload"]["type"] == "custom_tool_call_output", "original response schema")
    item = record["payload"]["output"][index]
    require(item["type"] == "input_text", "original response output schema")
    return json.loads(item["text"])


def fulfilled_value(record, index, ordinal):
    value = output_json(record, index)
    require(value["i"] == ordinal and value["result"]["status"] == "fulfilled", "original fulfilled terminal result")
    return value["result"]["value"]


def git(vort_repo, *args):
    return subprocess.check_output(["git", *args], cwd=vort_repo)


def verify_git_source(vort_repo):
    require(git(vort_repo, "rev-parse", DELIVERY + "^").decode().strip() == DELIVERY_PARENT, "fixed delivery parent")
    require(git(vort_repo, "rev-parse", GATED + "^").decode().strip() == GATED_PARENT, "fixed gated parent")
    build_inputs = ("src", "build.zig", "build.zig.zon")
    for before, after in ((DELIVERY_PARENT, GATED_PARENT), (GATED, DELIVERY)):
        require(not git(vort_repo, "diff", "--name-only", before, after, "--", *build_inputs), "fixed build inputs unchanged")
    fixed_changes = git(vort_repo, "diff", "--name-only", GATED, DELIVERY).decode().splitlines()
    require(all(name.startswith("docs/") for name in fixed_changes), "fixed rebase changes only docs")
    for path, expected in SOURCE.items():
        require(digest(git(vort_repo, "show", DELIVERY + ":" + path)) == expected
                and digest(git(vort_repo, "show", GATED + ":" + path)) == expected, "delivery/gated timed source: " + path)
    current = git(vort_repo, "rev-parse", "HEAD").decode().strip()
    ancestor = subprocess.run(["git", "merge-base", "--is-ancestor", DELIVERY, current],
                              cwd=vort_repo, capture_output=True)
    require(ancestor.returncode == 0, "current HEAD descends from fixed delivery")
    require(not git(vort_repo, "diff", "--name-only", DELIVERY, current, "--", *build_inputs), "current build inputs unchanged")
    changes = git(vort_repo, "diff", "--name-only", DELIVERY, current).decode().splitlines()
    require(all(name == "README.md" or name.startswith("docs/") for name in changes),
            "current successor changes only README/docs")
    return {"fixed_delivery": DELIVERY, "fixed_gated": GATED, "delivery_parent": DELIVERY_PARENT,
            "gated_parent": GATED_PARENT, "fixed_docs_paths": len(fixed_changes),
            "observed_current_HEAD": current, "current_docs_paths": len(changes), "timed_source_files": 3}


def verify_integration(bundle: Path, vort_repo: Path, require_peer=False) -> dict:
    """Check one local bundle; either Vort or Boltha can call this function."""
    bundle = Path(bundle).resolve()
    vort_repo = Path(vort_repo).resolve()
    raw = {}
    stored_bytes = 0
    for name in EXPECTED:
        raw[name], stored = read_original(bundle, name)
        stored_bytes += stored
    start_record = record_json(raw, 7364)
    launch_record = record_json(raw, 7365)
    done_record = record_json(raw, 7369)
    interaction_record = record_json(raw, 7373)
    terminal_record = record_json(raw, 7376)
    for record in (start_record, done_record, interaction_record):
        require(record["type"] == "event_msg" and record["payload"]["type"] == "item_completed", "original event schema")
    start = start_record["payload"]["item"]
    done = done_record["payload"]["item"]
    interaction = interaction_record["payload"]["item"]
    require(start["type"] == done["type"] == "CommandExecution"
            and start["status"] == "backgrounded" and done["status"] == "completed", "original execution lifecycle")
    require(start["id"] == done["id"] == interaction["call_id"], "execution/interaction ID binding")
    require(start["process_id"] == done["process_id"] == interaction["process_id"] == "57482", "original process binding")
    require(start["command"] == done["command"] == ["/usr/bin/zsh", "-lc", REDIRECTED]
            and interaction["command"] == REDIRECTED, "original executed command")
    require(start["cwd"] == done["cwd"] == "/home/passchaos/project-z/boltha", "original executed worktree")
    require(done["exit_code"] == 0, "original executed completion")
    require(interaction["type"] == "TerminalInteraction" and interaction["stdin"] == ""
            and interaction["id"] == "terminal:" + interaction["tool_call_id"], "original terminal interaction")
    require(":" + launch_record["payload"]["call_id"] + ":" in start["id"], "launch response/execution call binding")
    require(":" + terminal_record["payload"]["call_id"] + ":" in interaction["tool_call_id"], "terminal response/interaction call binding")
    direct_launch = json.loads(raw["direct-launch-result.json"])
    direct_terminal = json.loads(raw["direct-terminal-result.json"])
    require(output_json(launch_record, 7) == direct_launch, "launch direct result equals original output[7]")
    require(direct_launch["chunk_id"] == "efbf3f" and direct_launch["session_id"] == 57482
            and "exit_code" not in direct_launch, "actual background launch result")
    require(fulfilled_value(terminal_record, 1, 0) == direct_terminal, "terminal direct result equals original output[1]")
    require(direct_terminal["chunk_id"] == "a8d649" and direct_terminal["exit_code"] == 0
            and "session_id" not in direct_terminal, "actual terminal direct schema")
    launch_prior = [output_json(launch_record, index) for index in range(1, 7)]
    require(all(value["exit_code"] == 0 for value in launch_prior), "original pre-launch command receipts")
    require("Successfully rebased" in launch_prior[1]["output"]
            and DELIVERY in launch_prior[2]["output"], "original rebase/source receipts")
    require("Updating ab55f7f..4f7bab7" in launch_prior[4]["output"]
            and "Fast-forward" in launch_prior[4]["output"], "original fast-forward receipt")
    observed_boltha = fulfilled_value(terminal_record, 2, 1)
    observed_vort = fulfilled_value(terminal_record, 3, 2)
    require(observed_boltha["exit_code"] == observed_vort["exit_code"] == 0, "original final observation receipts")
    require(BOLTHA in observed_boltha["output"] and "Build Summary: " + SUMMARY in observed_boltha["output"], "original Boltha HEAD/summary observation")
    require(DELIVERY in observed_vort["output"], "original Vort delivery HEAD observation")
    index = json.loads(raw["integrated-verification.json"])
    require(index["status"] == "completed" and index["session_id"] == 57482
            and index["launch_chunk_id"] == direct_launch["chunk_id"]
            and index["terminal_chunk_id"] == direct_terminal["chunk_id"]
            and index["exit_code"] == direct_terminal["exit_code"] == done["exit_code"] == 0, "derived index agrees with original lifecycle")
    require(index["command"] == COMMAND and index["worktree"] == start["cwd"], "derived executed-command index")
    require(index["boltha_HEAD"] == BOLTHA and index["vort_integrated_HEAD"] == DELIVERY
            and index["vort_gated_HEAD"] == GATED and index["vort_rebase_parent"] == DELIVERY_PARENT
            and index["vort_source_sha256"] == SOURCE, "derived fixed source index")
    require(index["original_launch_rollout_line"] == 7365
            and index["original_completed_event_rollout_line"] == 7369
            and index["original_terminal_rollout_line"] == 7376, "derived original-line pointers")
    duration = done["duration"]["secs"] + done["duration"]["nanos"] / 1_000_000_000
    require(math.isclose(duration, index["duration_seconds"], rel_tol=1e-12), "derived execution duration")
    require(index["build_summary"] == SUMMARY and "Build Summary: " + SUMMARY
            in raw["boltha-full-integrated.log"].decode(), "original completed log summary")
    require(index["log"] == {"filename": "boltha-full-integrated.log", "bytes": 37435,
            "sha256": EXPECTED["boltha-full-integrated.log"][1]}, "derived original log identity")
    require(index["vort_rebase_parent_src_matches_gated_parent"] is True, "derived source relationship claim")
    cancelled = json.loads(raw["cancelled-verification-note.json"])
    require(cancelled["session_id"] == 43280 and cancelled["exit_code"] == 130
            and cancelled["terminal_chunk"] == "548ed6" and "fast-forward failed" in cancelled["reason"]
            and "pre-V2 source" in cancelled["reason"], "original cancelled-attempt reason")
    require(raw["boltha-full-before-integration-cancelled.log"] == b"", "empty cancelled original log")
    source = verify_git_source(vort_repo)
    peer_count = 0
    if require_peer:
        origin = json.loads((bundle / "origin.json").read_bytes())
        peer = (bundle / origin["peer_readme"]).resolve()
        require(peer.is_file(), "Boltha integration peer README not ready")
        for name, data in raw.items():
            other, _ = read_original(peer.parent, name)
            require(other == data, "peer integration original equality: " + name)
        peer_count = len(raw)
    return {"status": "pass", "session_id": 57482, "launch_chunk": "efbf3f",
            "terminal_chunk": "a8d649", "exit_code": 0, "originals_checked": len(raw),
            "original_bytes": sum(len(value) for value in raw.values()), "stored_bytes": stored_bytes,
            "original_rollout_records": 5, "direct_results_equal_original_records": True,
            "build_summary": SUMMARY, "log_bytes": 37435, "log_sha256": EXPECTED["boltha-full-integrated.log"][1],
            "cancelled_session": 43280, "cancelled_counts_as_validation": False,
            "peer_originals_verified": peer_count, "git_source": source,
            "verification_scope": "original records, static log, direct/index binding, read-only Git; no replay"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--require-peer", action="store_true")
    parser.add_argument("--vort-repo", type=Path)
    args = parser.parse_args()
    bundle = Path(__file__).resolve().parent
    vort_repo = args.vort_repo
    if vort_repo is None:
        candidates = [ancestor for ancestor in bundle.parents if ancestor.name == "vort"]
        candidates += [ancestor / "vort" for ancestor in bundle.parents if (ancestor / "vort/.git").exists()]
        require(bool(candidates), "supply --vort-repo for read-only Git verification")
        vort_repo = candidates[0]
    print(json.dumps(verify_integration(bundle, vort_repo, args.require_peer), indent=2))


if __name__ == "__main__":
    main()
