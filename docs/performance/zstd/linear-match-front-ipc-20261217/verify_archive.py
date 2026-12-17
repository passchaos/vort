#!/usr/bin/env python3
"""Read-only verification of the frozen accepted-candidate archive."""

import argparse
import csv
import gzip
import hashlib
import json
import math
from pathlib import Path
import re
import runpy
import statistics
import subprocess


ROOT = Path(__file__).resolve().parent
REPO = ROOT.parents[3]


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def read_json(relative):
    return json.loads((ROOT / relative).read_text())


def git(*arguments):
    return subprocess.check_output(["git", *arguments], cwd=REPO)


def near(actual, expected, label):
    require(math.isclose(actual, expected, rel_tol=1e-12, abs_tol=1e-12), label)


def verify_checksums():
    rows = {}
    for line in (ROOT / "checksums.txt").read_text().splitlines():
        expected, name = line.split("  ", 1)
        require(name not in rows, "duplicate local checksum: " + name)
        path = ROOT / name
        require(path.is_file() and not path.is_symlink(), "missing local file: " + name)
        require(digest(path.read_bytes()) == expected, "local checksum mismatch: " + name)
        rows[name] = expected
    actual = {p.relative_to(ROOT).as_posix() for p in ROOT.rglob("*") if p.is_file()}
    require(set(rows) == actual - {"checksums.txt"}, "local checksum coverage")
    return len(rows)


def verify_origin():
    origin = read_json("origin.json")
    require(origin["frozen_file_count"] == 190, "frozen file count")
    require(origin["frozen_checksum_count"] == 189, "frozen checksum count")
    checksum_bytes = (ROOT / "raw/SHA256SUMS").read_bytes()
    require(digest(checksum_bytes) == origin["frozen_checksum_file_sha256"], "frozen checksum identity")
    original = dict((name, value) for value, name in
                    (line.split("  ", 1) for line in checksum_bytes.decode().splitlines()))
    require(len(original) == 189, "original checksum coverage")
    covered = set()
    for entry in origin["copied"]:
        name = entry["original_path"]
        require(name not in covered, "duplicate copied original: " + name)
        covered.add(name)
        data = (ROOT / entry["archive_path"]).read_bytes()
        require(len(data) == entry["archive_bytes"], "archive byte count: " + name)
        require(digest(data) == entry["archive_sha256"], "archive identity: " + name)
        if entry["encoding"] == "gzip-mtime-0":
            require(data[:3] == b"\x1f\x8b\x08" and data[4:8] == b"\0\0\0\0", "gzip header: " + name)
            require(data[3] == 0, "gzip filename or optional header: " + name)
            data = gzip.decompress(data)
        else:
            require(entry["encoding"] == "identity", "unknown encoding: " + name)
        require(len(data) == entry["original_bytes"], "original byte count: " + name)
        require(digest(data) == entry["original_sha256"], "original identity: " + name)
        if name != "SHA256SUMS":
            require(original[name] == entry["original_sha256"], "original manifest identity: " + name)
        require(not data.startswith(b"\x7fELF"), "unexpected executable: " + name)
    for entry in origin["omitted"]:
        name = entry["original_path"]
        require(name not in covered, "duplicate omitted original: " + name)
        covered.add(name)
        require(original[name] == entry["sha256"], "omitted identity: " + name)
    require(covered == set(original) | {"SHA256SUMS"}, "original inventory coverage")
    require(len(origin["copied"]) == 71 and len(origin["omitted"]) == 119, "copy inventory counts")
    supplemental = origin.get("supplemental_static_receipts", [])
    require(len(supplemental) == 3, "static owner receipt count")
    for entry in supplemental:
        data = (ROOT / entry["archive_path"]).read_bytes()
        require(entry["encoding"] == "identity", "static receipt encoding")
        require(len(data) == entry["bytes"] and digest(data) == entry["sha256"], "static owner receipt identity")
    return origin


def verify_source_identity():
    identity = read_json("archive-identity.json")
    raw = read_json("raw/identities.json")
    ready = read_json("raw/ready-inline-fixed-identities.json")
    patch = identity["authoritative_patch"]
    require(digest(gzip.decompress((ROOT / patch["archive_path"]).read_bytes()))
            == patch["sha256_uncompressed"] == raw["candidate_patch_sha256"]
            == ready["candidate_patch_sha256"], "accepted patch identity")
    require(raw["after_binary_sha256"] == ready["after_binary_sha256"]
            == identity["timed_after_binary_sha256"], "timed after binary identity")
    require(raw["baseline_revision"] == identity["timed_baseline_revision"], "raw baseline preserved")
    require(raw["production_revision"] == identity["timed_production_revision"], "raw production preserved")
    commit = identity["candidate_source_commit"]
    require(git("rev-parse", commit + "^").decode().strip() == identity["candidate_parent_revision"], "candidate parent")
    changed = git("diff-tree", "--no-commit-id", "--name-only", "-r", commit).decode().splitlines()
    require(set(changed) == {entry["path"] for entry in identity["source_snapshots"]}, "candidate source scope")
    manifest = json.loads(gzip.decompress((ROOT / "raw/after-source-inline-fixed-manifest.json.gz").read_bytes()))
    for entry in identity["source_snapshots"]:
        data = (ROOT / entry["snapshot"]).read_bytes()
        require(digest(data) == entry["sha256"], "snapshot identity: " + entry["path"])
        require(manifest[entry["path"].removeprefix("src/")] == entry["sha256"], "timed source manifest")
        require(git("show", commit + ":" + entry["path"]) == data, "committed source: " + entry["path"])
        require(git("rev-parse", commit + ":" + entry["path"]).decode().strip() == entry["git_blob"], "source blob")
    for before, after in [(identity["timed_production_revision"], identity["timed_baseline_revision"]),
                          (identity["timed_baseline_revision"], identity["archive_base_revision"])]:
        require(not git("diff", "--name-only", before, after, "--", "src"), "baseline source relationship")
    changes = git("diff", "--name-only", identity["timed_baseline_revision"], identity["archive_base_revision"]).decode().splitlines()
    require(all(name.startswith("docs/") for name in changes), "docs-only rebase relationship")
    return identity


def verify_statistics(sample_path, summary_path, control=False):
    rows = list(csv.DictReader((ROOT / sample_path).open()))
    require(len(rows) == (120 if control else 20), "sample count: " + sample_path)
    require(sorted(int(row["ordinal"]) for row in rows) == list(range(1, len(rows) + 1)), "sample ordinals")
    summary = read_json(summary_path)
    keys = [f"{pattern}.l{level}" for pattern in ("text", "binary", "repeat")
            for level in (1, 2, 8, 19)] if control else ["zstd", "lz4"]
    seen = set()
    counts = read_json("raw/controls/iteration-counts.json") if control else None
    for key in keys:
        selected = [row for row in rows if (f"{row['pattern']}.l{row['level']}" if control else row["codec"]) == key]
        require(len(selected) == 10, "row sample count: " + key)
        values = {}
        for row in selected:
            trial = int(row["trial"])
            mode = row["mode"]
            require(trial in range(1, 6) and mode in ("before", "after"), "sample mode or trial")
            sample_key = (key, trial, mode)
            require(sample_key not in seen, "duplicate sample")
            seen.add(sample_key)
            require(int(row["bytes"]) == summary[key]["bytes"], "sample wire bytes")
            require(int(row["iterations"]) == (counts[key] if control else 1024), "fixed iterations")
            values[trial, mode] = int(row["elapsed_ns"])
        before = [values[trial, "before"] for trial in range(1, 6)]
        after = [values[trial, "after"] for trial in range(1, 6)]
        require(before == summary[key]["before_ns"] and after == summary[key]["after_ns"], "summary times: " + key)
        ratios = [b / a for b, a in zip(before, after)]
        for actual, expected in zip(ratios, summary[key]["paired_ratios"]):
            near(actual, expected, "paired ratio: " + key)
        logs = [math.log(value) for value in ratios]
        mean = statistics.mean(logs)
        half = 2.7764451051977987 * statistics.stdev(logs) / math.sqrt(5)
        near(math.exp(mean), summary[key]["geomean_ratio"], "geomean: " + key)
        near(math.exp(mean - half), summary[key]["paired_log_t_95_ci"][0], "CI lower: " + key)
        near(math.exp(mean + half), summary[key]["paired_log_t_95_ci"][1], "CI upper: " + key)
        near(min(ratios), summary[key]["worst_pair"], "worst pair: " + key)
        near(statistics.median(before) / statistics.median(after), summary[key]["median_time_ratio"], "median ratio")
        if control:
            require(summary[key]["geomean_ratio"] >= 0.98, "control floor: " + key)
        else:
            require(summary[key]["wins"] == sum(value > 1 for value in ratios), "pair wins")
    require(len(seen) == len(rows), "unclassified sample")
    if control:
        require(summary["decision"] == "pass", "control decision")
    else:
        require(summary["decision"] == "PASS_PRIMARY_CONTROLS_REQUIRED", "primary decision")
        require(summary["zstd"]["geomean_ratio"] >= 1.03 and summary["zstd"]["paired_log_t_95_ci"][0] > 1
                and summary["lz4"]["geomean_ratio"] >= 0.98, "primary policy")
        before = summary["zstd"]["before_ns"]
        median = statistics.median(16384 * 1024 * 1000000000 // elapsed for elapsed in before)
        require(median == summary["baseline_median_rows_per_second"], "baseline throughput")
        near(median / 3503713, summary["baseline_correspondence_ratio"], "baseline correspondence")
        require(summary["baseline_correspondence_pass"] and abs(median / 3503713 - 1) <= 0.15, "baseline band")
    return len(rows)


def verify_receipts(identity):
    final = read_json("raw/final-terminal-receipts.json")
    require(final["generated_code"]["exit_code"] == 1 and final["generated_code"]["terminal_chunk"] == "15860a", "initial generation failure")
    failed = read_json("raw/generation-attempt1-terminal.json")
    require(failed["chunk_id"] == "15860a" and failed["exit_code"] == 1, "actual failure receipt")
    require(final["corrected_all_tests"]["exit_code"] == 0, "accepted test receipt")
    require(all(check["exit_code"] == 0 for check in final["corrected_all_tests"]["checks"]), "accepted test checks")
    require(final["corrected_build"]["exit_code"] == 0, "accepted build receipt")
    require(final["corrected_wire_and_generated_code"]["chunk_id"] == "790915"
            and final["corrected_wire_and_generated_code"]["exit_code"] == 0, "accepted generation receipt")
    generated = read_json("raw/generated-code-inline-fixed-checks.json")
    require(generated["after_binary_sha256"] == identity["timed_after_binary_sha256"], "generated binary identity")
    require(all(value is True for name, value in generated.items() if name != "after_binary_sha256"), "generated code checks")
    require(final["primary"]["receipt"]["exit_code"] == 0, "primary terminal receipt")
    require(final["controls"]["build"]["exit_code"] == final["controls"]["run"]["exit_code"] == 0, "control terminal receipts")
    gate = read_json("vort-final-gate-pending.json")
    require(gate["session_id"] == 33837 and gate["status"] == "completed", "completed gate identity")
    require(gate["exit_code"] == 0 and gate["terminal_receipt"]
            == "gate-terminal/vort-full-gate-terminal-receipt.json", "completed gate receipt path")
    require(gate["candidate_source_commit"] == identity["candidate_source_commit"], "completed candidate identity")
    require(gate["superseded_gate_session_id"] == 65441
            and gate["superseded_gate_is_candidate_evidence"] is False, "old gate scope")
    launch = read_json("gate-launch/vort-full-gate-start-receipt.json")
    session = read_json("gate-launch/vort-full-gate-session.json")
    saved = read_json("gate-launch/vort-save-rebase-receipts.json")
    require(gate["session_id"] == session["session_id"] == 33837, "actual launch session")
    require(gate["start_tool_chunk"] == session["start_tool_chunk"] == "f49636", "actual launch tool chunk")
    require(gate["pid"] == launch["pid"] == session["pid"] == 3045309, "actual launch PID")
    require(gate["candidate_source_commit"] == launch["current_HEAD"]
            == session["HEAD"] == saved["commit_after_rebase"], "actual launch source")
    require(gate["candidate_parent_revision"] == launch["origin_main"] == saved["origin_main"], "actual launch origin")
    for name in ("command", "command_display", "worktree"):
        require(gate[name] == launch[name], "actual launch field: " + name)
    require(gate["started_at"] == launch["start_time_utc"], "actual launch start time")
    require(gate["log_path"] == "/tmp/boltha-ipc-match-front-linear-20261217/" + session["log"], "actual log-path string")
    expected_sources = {entry["path"]: entry["sha256"] for entry in identity["source_snapshots"]}
    require(gate["source_sha256"] == launch["source_sha256"]
            == saved["source_sha256_after_rebase"] == expected_sources, "actual launch source hashes")
    require(saved["remote_production_changes"] == [], "save/rebase production relationship")
    require(all(command["exit_code"] == 0 for command in saved["commands"]), "save/rebase static command receipts")


def verify_completed_gate(identity):
    sidecar = read_json("gate-terminal-origin.json")
    require(len(sidecar["copied"]) == 5, "frozen terminal artifact count")
    require(sidecar["canonical_filename"] == "vort-final-gate-pending.json", "compatible canonical filename")
    require(digest((ROOT / sidecar["canonical_filename"]).read_bytes())
            == sidecar["canonical_after_sha256"], "completed canonical identity")
    require(len(sidecar["protected_existing_files_sha256"]) == 82, "protected pre-terminal artifact count")
    for name, expected in sidecar["protected_existing_files_sha256"].items():
        require(digest((ROOT / name).read_bytes()) == expected, "pre-terminal artifact unchanged: " + name)
    raw = {}
    for entry in sidecar["copied"]:
        data = (ROOT / entry["archive_path"]).read_bytes()
        require(len(data) == entry["stored_bytes"] and digest(data) == entry["stored_sha256"], "stored terminal identity")
        if entry["encoding"] == "gzip-mtime-0-empty-filename":
            require(data[:3] == b"\x1f\x8b\x08" and data[3] == 0
                    and data[4:8] == b"\0\0\0\0", "terminal gzip timestamp/empty filename")
            data = gzip.decompress(data)
        else:
            require(entry["encoding"] == "identity", "terminal encoding")
        require(len(data) == entry["original_bytes"] and digest(data) == entry["original_sha256"], "original terminal identity")
        name = Path(entry["original_path"]).name
        require(name not in raw, "duplicate terminal original")
        raw[name] = data
    require(set(raw) == {"vort-full-gate-terminal-receipt.json", "vort-full-gate-final-verification.json",
                         "vort-full-gate.log", "vort-full-gate-SHA256SUMS", "vort-evidence-freeze-check.log"}, "terminal copy scope")
    manifest_bytes = raw["vort-full-gate-SHA256SUMS"]
    require(digest(manifest_bytes) == sidecar["original_manifest_sha256"], "original terminal manifest identity")
    manifest = dict((name, value) for value, name in
                    (line.split("  ", 1) for line in manifest_bytes.decode().splitlines() if line))
    require(len(manifest) == sidecar["original_manifest_entries"] == 8, "terminal manifest count")
    for name, data in raw.items():
        if name != "vort-full-gate-SHA256SUMS":
            require(digest(data) == manifest[name], "terminal original manifest binding: " + name)
    for name in ("vort-save-rebase-receipts.json", "vort-full-gate-start-receipt.json", "vort-full-gate-session.json"):
        require(digest((ROOT / "gate-launch" / name).read_bytes()) == manifest[name], "unchanged launch manifest binding")
    require(sidecar["omitted_manifest_entries"] == [{"original_name": "vort-full-gate-result.md",
            "sha256": manifest["vort-full-gate-result.md"],
            "reason": "Not copied: contains links outside this bounded archive."}], "omitted result manifest identity")
    require(not (ROOT / "gate-terminal/vort-full-gate-result.md").exists(), "result Markdown intentionally omitted")
    terminal = json.loads(raw["vort-full-gate-terminal-receipt.json"])
    final = json.loads(raw["vort-full-gate-final-verification.json"])
    gate = read_json("vort-final-gate-pending.json")
    launch = read_json("gate-launch/vort-full-gate-start-receipt.json")
    require("session_id" not in terminal and "full_gate_session" not in terminal, "original terminal schema preserved")
    require(terminal["state"] == "completed" and terminal["exit_code"]
            == final["full_gate_exit_code"] == gate["exit_code"] == 0, "actual completed exit code")
    require(final["full_gate_session"] == gate["session_id"] == 33837, "actual final-verification session")
    require(final["full_gate_terminal_chunk"] == gate["terminal_tool_chunk"] == "52d85a", "actual terminal chunk")
    require(final["final_verification_terminal_chunk"] == gate["final_verification_tool_chunk"] == "4c28f2", "actual final-verification chunk")
    require(gate["ended_at"] == terminal["end_time_utc"] == final["end_time_utc"], "actual terminal end time")
    require(gate["final_verification"] == "gate-terminal/vort-full-gate-final-verification.json"
            and gate["archived_log"] == "gate-terminal/vort-full-gate.log.gz", "completed artifact paths")
    for name in ("command", "command_display", "worktree", "current_HEAD", "origin_main", "pid", "start_time_utc", "source_sha256"):
        require(terminal[name] == launch[name], "original terminal/launch identity: " + name)
    expected_sources = {entry["path"]: entry["sha256"] for entry in identity["source_snapshots"]}
    require(final["HEAD"] == terminal["current_HEAD"] == identity["candidate_source_commit"], "terminal committed source")
    require(final["origin_main"] == terminal["origin_main"] == identity["candidate_parent_revision"], "terminal source parent")
    require(final["source_sha256_matches_timed"] == terminal["source_sha256"] == expected_sources
            and set(final["scope"]) == set(expected_sources), "terminal timed source-three binding")
    require(final["worktree_clean"] is True
            and all(check["exit_code"] == 0 for check in final["checks"]), "actual final-verification checks")
    log = raw["vort-full-gate.log"]
    require(len(log) == gate["log_original_bytes"] == 266482
            and digest(log) == gate["log_original_sha256"]
            == "cfc04a06a1aeed586b5b845140599a34fa39bf3ae10a2ab3a1088e8531bacc44", "actual frozen gate log identity")
    require(final["full_gate_log"] == sidecar["full_gate_log"]
            == {"bytes": len(log), "sha256": digest(log)}, "actual final-verification log binding")
    summary = final["full_gate_summary"]
    require(summary == sidecar["full_gate_summary"]
            == "Build Summary: 573/573 steps succeeded; 6544/6546 tests passed (2 skipped)", "actual final summary counts")
    require(summary in log.decode(), "actual summary appears in frozen gate log")
    freeze = raw["vort-evidence-freeze-check.log"].decode()
    require(sum(line.endswith(": OK") for line in freeze.splitlines())
            == sidecar["freeze_log_ok_entries"] == 189 and freeze.endswith("exit_code=0\n"), "actual frozen evidence log")
    frozen = final["frozen_evidence"]
    require(frozen == sidecar["frozen_evidence"] and frozen["checksum_exit_code"] == 0
            and frozen["payload_files_checked"] == 189 and frozen["actual_files"] == 190
            and frozen["writes"] is False, "actual frozen evidence counts")
    require(sidecar["superseded_65441_is_candidate_evidence"] is False
            and gate["superseded_gate_is_candidate_evidence"] is False, "old gate never substitutes for new gate")
    return sidecar, final


def verify_syntax():
    for path in ROOT.rglob("*.py"):
        compile(path.read_bytes(), str(path), "exec")
    for path in ROOT.rglob("*.py.gz"):
        compile(gzip.decompress(path.read_bytes()), str(path), "exec")
    for path in ROOT.rglob("*.sh"):
        subprocess.run(["bash", "-n", str(path)], check=True, capture_output=True)


def verify_current453():
    sidecar = read_json("current453-origin.json")
    require(len(sidecar["copied"]) == 5, "current453 small-copy count")
    expected_names = {"summary.json", "identities.json", "reference-three-pairs.json",
                      "predeclared-policy.json", "summary-original-derived-label.json"}
    require({Path(entry["archive_path"]).name for entry in sidecar["copied"]}
            == expected_names, "current453 small-copy scope")
    for entry in sidecar["copied"]:
        data = (ROOT / entry["archive_path"]).read_bytes()
        require(entry["encoding"] == "identity", "current453 original-byte encoding")
        require(len(data) == entry["bytes"] and digest(data) == entry["sha256"], "current453 original identity")
    for name, expected in sidecar["existing_epoch_sha256"].items():
        if name == "vort-final-gate-pending.json":
            require(read_json("gate-terminal-origin.json")["canonical_before_sha256"]
                    == expected, "current453 historical pre-terminal canonical identity")
        else:
            require(digest((ROOT / name).read_bytes()) == expected, "existing epoch unchanged: " + name)
    current = read_json("current453/identities.json")
    policy = read_json("current453/predeclared-policy.json")
    identity = read_json("archive-identity.json")
    require(current["policy"] == policy, "current453 predeclared policy identity")
    require(policy["boltha"] == "453f25690f33ca4abd3d35bb0917703c22bff790", "current Boltha source")
    require(policy["vort_before"] == identity["archive_base_revision"]
            and policy["vort_after"] == identity["candidate_source_commit"], "current Vort source epochs")
    require(policy["vort_before_production"] == "48768f4"
            and current["vort_prod_before_vs_487_src_diff"] == "", "current before production relationship")
    require(sidecar["source_identity"] == {name: policy[name] for name in
            ("boltha", "vort_before", "vort_before_production", "vort_after")}, "current sidecar source identity")
    require(sidecar["executable_identity"] == {"before": current["before_binary"],
            "after": current["after_binary"]}, "current executable identities")
    require(current["before_binary"]["sha256"] == "c56a63c7ab0c5519c730a4f08a61b82ce00ce1ee19fea23de185c80b298cd2d5"
            and current["after_binary"]["sha256"] == "58f520a6a2deae995e37e38fe638f81546aef85af925f7d5916de06a539e71d6", "fresh executable hashes")
    require(current["before_text"] == 2570301 and current["after_text"] == 2572221
            and current["text_delta"] == 1920, "current text sizes")
    require(sidecar["text_identity"] == {"before": 2570301, "after": 2572221, "delta": 1920}, "current text sidecar")
    require(sidecar["sample_scope"]["primary_samples"] == policy["primary"]["pairs"] * 4 == 20
            and sidecar["sample_scope"]["reference_samples"] == policy["reference_observation"]["pairs"] * 2 == 6
            and sidecar["sample_scope"]["total_samples"] == 26
            and sidecar["sample_scope"]["old754_samples"] == 140, "separate sample epochs")
    summary = read_json("current453/summary.json")
    original = read_json("current453/summary-original-derived-label.json")
    require(summary["zstd"] == original["zstd"] and summary["lz4"] == original["lz4"], "label correction leaves codec evidence unchanged")
    require(summary["baseline_median_rows_per_second"] == original["baseline_median_rows_per_second"] == 3561676, "current baseline median")
    near(original["baseline_correspondence_ratio"], 3561676 / 3394391, "original inherited label preserved")
    require(policy["baseline_correspondence"]["prior_before_median"] == 3503713, "correct predeclared baseline label")
    near(summary["baseline_correspondence_ratio"], 3561676 / 3503713, "corrected baseline correspondence")
    require(summary["baseline_reference_correction"] == current["baseline_reference_correction"], "original correction explanation")
    near(summary["zstd"]["geomean_ratio"], 1.1653201618135371, "current Zstd summary")
    near(summary["lz4"]["geomean_ratio"], 0.991980261124313, "current LZ4 summary")
    near(summary["lz4"]["worst_pair"], 0.962062250821431, "current LZ4 low pair retained")
    near(summary["lz4"]["paired_log_t_95_ci"][0], 0.9698996346315618, "current LZ4 CI lower retained")
    require(summary["decision"] == current["current_primary_decision"] == "PASS_CURRENT_PRIMARY", "current primary decision")
    reference = read_json("current453/reference-three-pairs.json")
    require(reference["after_median_rows_per_second"] == 4134011
            and reference["reference_median_rows_per_second"] == 23644304, "reference observation medians")
    near(reference["median_ratio"], 4134011 / 23644304, "reference observation ratio")
    require(len(reference["paired_ratios"]) == 3
            and policy["reference_observation"]["gate"] is False, "reference observation is separate")
    return sidecar


def verify_current453_peer(sidecar, require_peer):
    peer = (ROOT / sidecar["peer_readme"]).resolve()
    if not require_peer:
        return peer, 0
    require(peer.is_file(), "current453 Boltha peer README not ready")
    for entry in sidecar["copied"]:
        local = ROOT / entry["archive_path"]
        other = peer.parent / entry["peer_path"]
        require(other.is_file() and local.read_bytes() == other.read_bytes(),
                "current453 peer copy identity: " + entry["archive_path"])
    return peer, len(sidecar["copied"])


def verify_boltha_integration(require_peer):
    bundle = ROOT / "boltha-integration-final-57482"
    origin = read_json("boltha-integration-final-57482/origin.json")
    require(len(origin["copied"]) == 11, "integration copy count")
    require(len(origin["protected_existing_files_sha256"]) == 92, "integration protected existing-file count")
    for name, expected in origin["protected_existing_files_sha256"].items():
        require(digest((ROOT / name).read_bytes()) == expected, "existing evidence unchanged during integration supplement: " + name)
    for entry in origin["copied"]:
        data = (bundle / entry["archive_path"]).read_bytes()
        require(len(data) == entry["stored_bytes"] and digest(data) == entry["stored_sha256"], "stored integration origin identity")
        if entry["encoding"] == "gzip-mtime-0-empty-filename":
            require(data[:3] == b"\x1f\x8b\x08" and data[3] == 0
                    and data[4:8] == b"\0\0\0\0", "integration gzip timestamp/empty filename")
            data = gzip.decompress(data)
        else:
            require(entry["encoding"] == "identity", "integration original encoding")
        require(len(data) == entry["original_bytes"] and digest(data) == entry["original_sha256"], "original integration origin identity")
    helper = runpy.run_path(str(bundle / "verify_integration.py"), run_name="integration_archive_helper")
    result = helper["verify_integration"](bundle, REPO, require_peer)
    require(result["status"] == "pass" and result["session_id"] == 57482
            and result["exit_code"] == 0, "completed integration helper result")
    require(origin["cancelled_policy"]["validation"] is False
            and result["cancelled_counts_as_validation"] is False, "cancelled attempt excluded")
    fixed = origin["fixed_source_identity"]
    require(fixed["delivery"] == result["git_source"]["fixed_delivery"]
            and fixed["gated"] == result["git_source"]["fixed_gated"], "fixed integration/gated epochs")
    return result


def verify_links(origin, require_peer):
    peer = (ROOT / origin["peer_readme"]).resolve()
    current_peer = (ROOT / read_json("current453-origin.json")["peer_readme"]).resolve()
    integration_peer = (ROOT / "boltha-integration-final-57482"
                        / read_json("boltha-integration-final-57482/origin.json")["peer_readme"]).resolve()
    checked = 0
    deferred = []
    for name in ("README.md", "archive-notes.md", "current453/README.md",
                 "boltha-integration-final-57482/README.md"):
        path = ROOT / name
        for target in re.findall(r"\[[^\]]+\]\(([^)]+)\)", path.read_text()):
            require(":" not in target, "unexpected external Markdown link")
            linked = (path.parent / target).resolve()
            if linked in (peer, current_peer, integration_peer) and not linked.is_file():
                require(not require_peer, "Boltha peer README not ready")
                deferred.append(target)
            else:
                require(linked.is_file(), "missing Markdown link: " + target)
                checked += 1
    require(not require_peer or peer.is_file(), "Boltha peer README not ready")
    if require_peer:
        peer_targets = re.findall(r"\[[^\]]+\]\(([^)]+)\)", peer.read_text())
        canonical = ROOT / "vort-final-gate-pending.json"
        require(any((peer.parent / target).resolve() == canonical.resolve()
                    for target in peer_targets if ":" not in target), "Boltha canonical gate link")
    return peer, checked, deferred


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--require-peer", action="store_true", help="require the linked Boltha README to exist")
    args = parser.parse_args()
    checksum_count = verify_checksums()
    origin = verify_origin()
    identity = verify_source_identity()
    samples = verify_statistics("raw/samples.csv", "raw/summary.json")
    samples += verify_statistics("raw/controls/samples.csv", "raw/controls/summary.json", control=True)
    verify_receipts(identity)
    terminal_sidecar, terminal_final = verify_completed_gate(identity)
    verify_syntax()
    current_sidecar = verify_current453()
    integration = verify_boltha_integration(args.require_peer)
    peer, links, deferred = verify_links(origin, args.require_peer)
    current_peer, current_peer_copies = verify_current453_peer(current_sidecar, args.require_peer)
    print(json.dumps({"status": "pass", "checksums": checksum_count,
                      "copied_originals": len(origin["copied"]), "omitted_originals": len(origin["omitted"]),
                      "supplemental_static_receipts": len(origin["supplemental_static_receipts"]),
                      "source_snapshots": 3, "samples": samples, "full_gate_session_id": 33837,
                      "full_gate_status": "completed", "full_gate_exit_code": 0,
                      "full_gate_terminal_chunk": terminal_final["full_gate_terminal_chunk"],
                      "full_gate_summary": terminal_final["full_gate_summary"],
                      "terminal_artifacts": len(terminal_sidecar["copied"]),
                      "terminal_log_original_bytes": terminal_final["full_gate_log"]["bytes"],
                      "frozen_evidence_payloads": terminal_final["frozen_evidence"]["payload_files_checked"],
                      "peer_readme": str(peer), "peer_readme_exists": peer.is_file(),
                      "local_markdown_links": links, "deferred_links": deferred,
                      "current453_original_copies": len(current_sidecar["copied"]),
                      "current453_peer_copies_verified": current_peer_copies,
                      "current453_peer_readme": str(current_peer),
                      "current453_primary_samples": 20, "current453_reference_samples": 6,
                      "current453_reference_role": "separate observation, not acceptance gate",
                      "boltha_integration": integration,
                      "verification_scope": "offline hashes, saved statistics, Git identities, script syntax; no build/timing/poll"}, indent=2))


if __name__ == "__main__":
    main()
