#!/usr/bin/env python3
"""Read-only prepared-query archive checks; no producer or live gate operation."""

import argparse
import csv
import gzip
import hashlib
import io
import json
import math
from pathlib import Path
import re
import runpy
import statistics
import subprocess


ROOT = Path(__file__).resolve().parent
REPO = ROOT.parents[3]
ORIGIN = json.loads((ROOT / "archive-origin.json").read_bytes())
COPIED = {entry["original_path"]: entry for entry in ORIGIN["copied"]}
PUBLIC = "4f7bab70fac04edbe062a18a268a09b467f65b86"
CANDIDATE = "913052793beb696fbdbc539386a66a06793530fd"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def original(name):
    entry = COPIED[name]
    data = (ROOT / entry["archive_path"]).read_bytes()
    return gzip.decompress(data) if entry["encoding"].startswith("gzip") else data


def read_json(name):
    return json.loads(original(name))


def near(actual, expected, label):
    require(math.isclose(actual, expected, rel_tol=1e-12, abs_tol=1e-12), label)


def verify_inventory():
    local = {}
    for line in (ROOT / "checksums.txt").read_text().splitlines():
        value, name = line.split("  ", 1)
        require(name not in local and (ROOT / name).is_file(), "local checksum entry")
        require(digest((ROOT / name).read_bytes()) == value, "local checksum: " + name)
        local[name] = value
    files = {p.relative_to(ROOT).as_posix() for p in ROOT.rglob("*") if p.is_file()}
    require(set(local) == files - {"checksums.txt"}, "complete local checksum coverage")
    index = {entry["original_path"]: entry for entry in ORIGIN["original_payload_index"]}
    require(len(index) == 247 and len(ORIGIN["omitted_elf"]) == 9, "full static input inventory")
    omitted = {entry["original_path"] for entry in ORIGIN["omitted_payloads"]}
    require(set(COPIED).isdisjoint(omitted) and set(COPIED) | omitted == set(index), "copy/omission coverage")
    require(len(COPIED) == 129 and len(omitted) == 118, "small-package copy counts")
    require("vort-full-gate.log" not in index and not any(p.name == "vort-full-gate.log" for p in ROOT.rglob("*")), "live gate excluded")
    for name, entry in COPIED.items():
        stored = (ROOT / entry["archive_path"]).read_bytes()
        require(len(stored) == entry["stored_bytes"] and digest(stored) == entry["stored_sha256"], "stored original: " + name)
        if entry["encoding"].startswith("gzip"):
            require(stored[:3] == b"\x1f\x8b\x08" and stored[3] == 0
                    and stored[4:8] == b"\0\0\0\0", "gzip timestamp/empty filename")
        else:
            require(entry["encoding"] == "identity", "known storage encoding")
        data = original(name)
        require(len(data) == entry["original_bytes"] and digest(data) == entry["original_sha256"], "original bytes: " + name)
        require(entry["original_bytes"] == index[name]["original_bytes"]
                and entry["original_sha256"] == index[name]["original_sha256"], "complete inventory identity")
        require(not data.startswith(b"\x7fELF"), "ELF excluded")
    ready_manifest = dict((name, value) for value, name in
                          (line.split("  ", 1) for line in original("READY-SHA256SUMS").decode().splitlines() if line))
    require(len(ready_manifest) == 9, "original READY manifest count")
    for name, expected in ready_manifest.items():
        require(digest(original(name)) == expected, "original READY manifest binding: " + name)
    return len(local)


def verify_statistics(control=False):
    prefix = "controls/" if control else ""
    samples = list(csv.DictReader(io.StringIO(original(prefix + "samples.csv").decode())))
    paired = list(csv.DictReader(io.StringIO(original(prefix + "paired.csv").decode())))
    summary = read_json(prefix + "summary.json")
    require(len(samples) == (120 if control else 20) and len(paired) == (60 if control else 10), "sample/pair count")
    require(sorted(int(row["ordinal"]) for row in samples) == list(range(1, len(samples) + 1)), "complete sample ordinals")
    keys = [f"{pattern}.l{level}" for pattern in ("text", "binary", "repeat")
            for level in (1, 2, 8, 19)] if control else ["zstd", "lz4"]
    key_of = lambda row: f"{row['pattern']}.l{row['level']}" if control else row["codec"]
    counts = read_json("controls/iteration-counts.json") if control else None
    seen = set()
    for key in keys:
        selected = [row for row in samples if key_of(row) == key]
        require(len(selected) == 10, "ten samples per row: " + key)
        values = {}
        for row in selected:
            trial, mode = int(row["trial"]), row["mode"]
            require(trial in range(1, 6) and mode in ("before", "after"), "trial/mode")
            marker = key, trial, mode
            require(marker not in seen, "no duplicate sample")
            seen.add(marker)
            require(int(row["bytes"]) == summary[key]["bytes"], "sample wire bytes")
            require(int(row["iterations"]) == (counts[key] if control else 1024), "fixed iterations")
            values[trial, mode] = int(row["elapsed_ns"])
        before = [values[trial, "before"] for trial in range(1, 6)]
        after = [values[trial, "after"] for trial in range(1, 6)]
        ratios = [b / a for b, a in zip(before, after)]
        require(before == summary[key]["before_ns"] and after == summary[key]["after_ns"], "summary time arrays")
        for actual, expected in zip(ratios, summary[key]["paired_ratios"]):
            near(actual, expected, "pair ratio")
        logs = [math.log(value) for value in ratios]
        mean = statistics.mean(logs)
        half = 2.7764451051977987 * statistics.stdev(logs) / math.sqrt(5)
        near(math.exp(mean), summary[key]["geomean_ratio"], "geomean: " + key)
        near(math.exp(mean - half), summary[key]["paired_log_t_95_ci"][0], "CI lower: " + key)
        near(math.exp(mean + half), summary[key]["paired_log_t_95_ci"][1], "CI upper: " + key)
        near(min(ratios), summary[key]["worst_pair"], "worst pair")
        near(statistics.median(before) / statistics.median(after), summary[key]["median_time_ratio"], "median ratio")
        pairs = [row for row in paired if key_of(row) == key]
        require(len(pairs) == 5 and sorted(int(row["trial"]) for row in pairs) == list(range(1, 6)), "five paired rows")
        for row in pairs:
            trial = int(row["trial"])
            require(int(row["before_ns"]) == values[trial, "before"]
                    and int(row["after_ns"]) == values[trial, "after"], "paired CSV times")
            near(float(row["before_over_after"]), values[trial, "before"] / values[trial, "after"], "paired CSV ratio")
        if control:
            require(summary[key]["geomean_ratio"] >= 0.98, "control row floor")
        else:
            require(summary[key]["wins"] == sum(value > 1 for value in ratios), "paired wins")
            near(statistics.median(ratios), summary[key]["median_paired_ratio"], "median paired ratio")
    require(len(seen) == len(samples), "every sample classified")
    final = read_json("screen-final-verification.json")
    if control:
        require(summary["decision"] == "pass" and len(final["control_rows"]) == 12, "control decision")
        for key in keys:
            for field in ("geomean_ratio", "worst_pair"):
                near(summary[key][field], final["control_rows"][key][field], "screen control binding")
            require(summary[key]["paired_log_t_95_ci"] == final["control_rows"][key]["paired_log_t_95_ci"], "screen control CI binding")
        require(min(keys, key=lambda key: summary[key]["geomean_ratio"]) == final["minimum_control"] == "repeat.l2", "minimum control")
    else:
        require(summary["decision"] == "PASS_PRIMARY_CONTROLS_REQUIRED", "primary decision")
        require(summary["zstd"]["geomean_ratio"] >= 1.03 and summary["zstd"]["paired_log_t_95_ci"][0] > 1
                and summary["lz4"]["geomean_ratio"] >= 0.98, "declared primary gates")
        require(summary["zstd"] == final["primary_zstd"] and summary["lz4"] == final["primary_lz4"], "screen primary binding")
        baseline = statistics.median(16384 * 1024 * 1_000_000_000 // value for value in summary["zstd"]["before_ns"])
        require(baseline == summary["baseline_median_rows_per_second"], "baseline median")
        policy = read_json("predeclared-policy.json")
        anchor = policy["baseline_correspondence"]["reference_median_rows_per_second"]
        require(anchor == 4156116, "original baseline anchor")
        near(baseline / anchor, summary["baseline_correspondence_ratio"], "baseline correspondence")
        near(baseline / anchor, final["baseline_correspondence"], "screen correspondence")
        require(summary["baseline_correspondence_pass"] is True and abs(baseline / anchor - 1) <= 0.15, "baseline band")
    return len(samples)


def verify_source_and_gate():
    ready = read_json("ready-identities.json")
    grant = read_json("root-timing-grant.json")
    launch = read_json("full-gate-launch-identity.json")
    tool = read_json("full-gate-launch-tool-receipt.json")
    gate = json.loads((ROOT / "gate-state.json").read_bytes())
    hashes = read_json("final-source-hashes.json")
    manifest = read_json("final-source-manifest.json")
    require(ready["source_sha256"] == grant["source_sha256"] == launch["source_sha256"] == hashes == gate["source_sha256"], "timed-final source identity")
    require(digest(original("final-candidate.patch")) == ready["patch_sha256"], "timed-final patch identity")
    require(digest(original("predeclared-policy.json")) == ready["policy_sha256"]
            == grant["predeclared_policy_sha256"], "unchanged timed policy")
    require(ready["vort_core"] == gate["baseline_public_source_commit"] == PUBLIC
            and ready["boltha_core"] == "453f25690f33ca4abd3d35bb0917703c22bff790", "fixed public sources")
    for path, expected in hashes.items():
        require(digest(original("final-source/" + path)) == expected
                and manifest[path.removeprefix("src/")] == expected, "independent final snapshot")
    require(gate["decision"] == "ACCEPT_CANDIDATE" and gate["status"] == "FULL_GATE_COMPLETED"
            and gate["session_id"] == tool["session_id"] == 44553, "new completed gate")
    require(gate["exit_code"] == 0 and gate["terminal_receipt"]
            == "gate-terminal/full-gate-terminal-tool-receipt.json"
            and "exit_code" not in tool, "original completed terminal path and launch schema")
    require(gate["candidate_source_commit"] == launch["source_commit"] == CANDIDATE
            and gate["candidate_parent_revision"] == launch["parent_commit"], "actual launch commit fields")
    require(gate["start_tool_chunk"] == tool["chunk_id"] == "5f4cb9"
            and gate["owner"] == "root", "sole gate owner/launch")
    require(gate["launch_identity"] == COPIED["full-gate-launch-identity.json"]["archive_path"]
            and gate["launch_tool_receipt"] == COPIED["full-gate-launch-tool-receipt.json"]["archive_path"], "launch original links")
    require(gate["worktree"] == launch["worktree"] and gate["full_gate_command"] == launch["full_gate_command"]
            and gate["launch_checked_at"] == launch["checked_at"], "actual static launch details")
    require(gate["superseded_gate_is_candidate_evidence"] is False
            and gate["superseded_gate_sessions"] == [33837, 57482], "old gates do not prove new code")
    require(launch["source_matches_timed"] is True and launch["rebase_only_docs"] is True, "recorded source rebase identity")
    for mode in ("before", "after"):
        require(grant["binary_sha256"][mode] == ready[mode + "_binary"]["binary_sha256"], "timed executable identity")
    elf = {entry["original_path"]: entry for entry in ORIGIN["omitted_elf"]}
    for mode in ("before", "after"):
        require(elf[mode]["original_sha256"] == ready[mode + "_binary"]["binary_sha256"]
                and elf[mode]["original_bytes"] == ready[mode + "_binary"]["binary_bytes"], "ELF identity only")
    def git(*args):
        return subprocess.check_output(["git", *args], cwd=REPO)
    inputs = ("src", "build.zig", "build.zig.zon")
    require(not git("diff", "--name-only", ready["base_worktree_HEAD"], PUBLIC, "--", *inputs), "fixed baseline build inputs")
    require(not git("diff", "--name-only", ready["base_worktree_HEAD"], launch["parent_commit"], "--", *inputs), "fixed rebase build inputs")
    rebase_paths = git("diff", "--name-only", ready["base_worktree_HEAD"], launch["parent_commit"]).decode().splitlines()
    require(all(name == "README.md" or name.startswith("docs/") for name in rebase_paths), "fixed rebase changes only documentation")
    before = read_json("before-source-manifest.json")
    for path in hashes:
        require(digest(git("show", PUBLIC + ":" + path)) == before[path.removeprefix("src/")], "saved public baseline source")
    available = subprocess.run(["git", "cat-file", "-e", CANDIDATE + "^{commit}"], cwd=REPO, capture_output=True).returncode == 0
    if available:
        require(git("rev-parse", CANDIDATE + "^").decode().strip() == launch["parent_commit"], "private commit parent")
        require(set(git("diff-tree", "--no-commit-id", "--name-only", "-r", CANDIDATE).decode().splitlines()) == set(hashes), "private changed source scope")
        require(not git("diff", "--name-only", launch["parent_commit"], CANDIDATE, "--", "build.zig", "build.zig.zon"), "private build configuration")
        for path, expected in hashes.items():
            require(digest(git("show", CANDIDATE + ":" + path)) == expected, "private committed snapshot")
    return "pass" if available else "skipped: private object absent; independent saved snapshots/hashes verified"


def verify_receipts_and_wires():
    ready = read_json("ready-identities.json")
    grant = read_json("root-timing-grant.json")
    require(grant["cpu"] == 15 and grant["executing_owner"] == "root"
            and grant["previous_worker_turn_interrupted_before_any_sample"] is True, "unique timing lease")
    primary = read_json("primary-tool-receipt.json")
    require(primary["launch"]["session_id"] == 56858 and primary["terminal"]["exit_code"] == 0
            and "session_id" not in primary["terminal"], "actual primary terminal")
    for name in ("controls/build-tool-receipt.json", "controls/run-tool-receipt.json"):
        receipt = read_json(name)
        require(receipt["terminal"]["exit_code"] == 0 and "session_id" not in receipt["terminal"], "actual control terminal")
    activation = read_json("controls/root-controls-activation.json")
    require(activation["conditional_controls_activated_once"] is True
            and activation["source_unchanged_since_primary"] is True and activation["cpu"] == 15, "one conditional control run")
    elf = {entry["original_path"]: entry for entry in ORIGIN["omitted_elf"]}
    for mode in ("before", "after"):
        require(activation["binary_sha256"][mode] == elf["controls/" + mode]["original_sha256"], "control executable identity")
    tests = read_json("tests-structure-receipts.json")
    require(len(tests) == 6 and all(check["exit_code"] == 0 for check in tests), "six final test receipts")
    require(ready["tests_terminal"]["focused"] == 34
            and ready["tests_terminal"]["original_record_cases"] == 1920
            and ready["tests_terminal"]["expanded_record_profile_cases"] == 43026, "saved case counts")
    for check in tests:
        text = original(check["name"] + ".log").decode()
        require(re.search(r"All (34|42|44) tests passed\.", text) and "exit_code=0" in text, "saved final test log")
    for name in ("build-after-structure-receipt.json", "verification-structure-receipt.json"):
        require(read_json(name)["exit_code"] == 0, "final build/wire receipt")
    require(all(check["exit_code"] == 0 for check in read_json("verification-structure-commands.json")), "saved final wire/oracle commands")
    wire = read_json("wire-structure-identities.json")
    for codec in ("zstd", "lz4"):
        values = [original(f"{mode}.{codec}.stream.arrow") for mode in ("before", "after", "current453")]
        require(values[0] == values[1] == values[2], "full saved IPC wire equality")
        for mode, data in zip(("before", "after", "current453"), values):
            require(wire[mode + "." + codec] == {"bytes": len(data), "sha256": digest(data)}, "original wire identity")
    decoded = re.findall(r"exit_code=0 decoded_bytes=(\d+) decoded_sha256=([0-9a-f]{64})", original("controls/verification.log").decode())
    require(len(decoded) == 24, "saved independent decoder observations")
    ordinal = 0
    for pattern in ("text", "binary", "repeat"):
        for level in (1, 2, 8, 19):
            raw = original(f"controls/{pattern}.l{level}.raw")
            require(len(raw) == 4096, "control raw input")
            require(original(f"controls/before.{pattern}.l{level}.zst")
                    == original(f"controls/after.{pattern}.l{level}.zst"), "complete control wire equality")
            for _ in ("before", "after"):
                count, expected = decoded[ordinal]
                require(int(count) == len(raw) and expected == digest(raw), "saved independent decode/input identity")
                ordinal += 1
    alias = read_json("alias-before-profile-null-receipt.json")
    require(alias["exit_code"] == 1 and re.search(r"expected\s*7,?\s*found\s*8", original("alias-before-profile-null.log").decode()), "original alias regression retained")
    codegen = read_json("codegen-structure-checks.json")
    text = read_json("text-size-structure.json")
    require(codegen == ready["codegen"] and codegen["findBest_stack_reserve_before"] == 216
            and codegen["findBest_stack_reserve_final"] == 296 and codegen["whole_ELF_text_delta"] == 1904, "final static codegen identity")
    require(text["before"] == ready["before_binary"] and text["after"] == ready["after_binary"]
            and text["after"]["text_bytes"] - text["before"]["text_bytes"] == 1904, "final text/executable identity")
    final = read_json("screen-final-verification.json")
    require(final["samples_preserved"] == 140 and final["source_unchanged"] is True
            and final["binaries_unchanged"] is True and final["decision"] == "ACCEPT_CANDIDATE_FULL_GATE_REQUIRED", "completed screen only")
    return 24


def verify_syntax_and_links(require_peer):
    compile((ROOT / "verify_archive.py").read_bytes(), str(ROOT / "verify_archive.py"), "exec")
    for name in COPIED:
        if name.endswith(".py"):
            compile(original(name), name, "exec")
        elif name.endswith(".sh"):
            subprocess.run(["bash", "-n"], input=original(name), check=True, capture_output=True)
    peer = (ROOT / ORIGIN["peer_readme"]).resolve()
    links = 0
    deferred = []
    for name in ("README.md", "methods.md", "gate-terminal/README.md", "integration-terminal/README.md"):
        for target in re.findall(r"\[[^\]]+\]\(([^)]+)\)", (ROOT / name).read_text()):
            path = (ROOT / name).parent / target
            path = path.resolve()
            if path == peer and not path.exists() and not require_peer:
                deferred.append(target)
            else:
                require(path.is_file(), "package link: " + target)
                links += 1
    copies = 0
    if require_peer:
        require(peer.is_file(), "peer README ready")
        other = json.loads((peer.parent / ORIGIN["peer_origin_file"]).read_bytes())
        indexed = {entry["original_path"]: entry for entry in other["artifacts"]}
        require(len(indexed) == 247 and len(other["omitted_elf"]) == 9, "peer full inventory")
        identity_only = lambda entries: sorted((entry["original_path"], entry["original_bytes"],
                                               entry["original_sha256"]) for entry in entries)
        require(identity_only(other["omitted_elf"]) == identity_only(ORIGIN["omitted_elf"]), "peer complete ELF identity index")
        for entry in ORIGIN["original_payload_index"]:
            match = indexed[entry["original_path"]]
            require(entry["original_bytes"] == match["original_bytes"]
                    and entry["original_sha256"] == match["original_sha256"], "peer complete inventory identity")
        for name in COPIED:
            match = indexed[name]
            data = (peer.parent / match["archived_path"]).read_bytes()
            if match["encoding"].startswith("gzip"):
                data = gzip.decompress(data)
            require(data == original(name), "peer exact original bytes: " + name)
            copies += 1
        require((peer.parent / "gate-state.json").read_bytes() == (ROOT / "gate-state.json").read_bytes(), "exact canonical mirror")
    return links, deferred, copies


def verify_frozen_terminal(require_peer):
    bundle = ROOT / "gate-terminal"
    origin = json.loads((bundle / "origin.json").read_bytes())
    require(origin["original_sources"] == 4 and origin["stored_payloads"] == 3
            and len(origin["artifacts"]) == 4, "four terminal sources sharing three stored payloads")
    require(len(origin["protected_existing_files_sha256"]) == 130, "protected initial artifact count")
    for name, expected in origin["protected_existing_files_sha256"].items():
        require(digest((ROOT / name).read_bytes()) == expected, "unchanged initial artifact: " + name)
    require(digest((ROOT / "gate-state.json").read_bytes()) == origin["canonical_after_sha256"], "completed canonical hash")
    for entry in origin["artifacts"]:
        stored = (bundle / entry["stored_path"]).read_bytes()
        require(len(stored) == entry["stored_bytes"] and digest(stored) == entry["stored_sha256"], "stored terminal origin identity")
        data = gzip.decompress(stored) if entry["encoding"] == "root-original-gzip-decompress" else stored
        require(len(data) == entry["original_bytes"] and digest(data) == entry["original_sha256"], "original terminal source identity")
    source = {name: original("final-source/" + name) for name in read_json("final-source-hashes.json")}
    canonical = json.loads((ROOT / "gate-state.json").read_bytes())
    helper_path = bundle / "verify_gate_terminal.py"
    compile(helper_path.read_bytes(), str(helper_path), "exec")
    helper = runpy.run_path(str(helper_path), run_name="gate_terminal_archive_helper")
    result = helper["verify_gate_terminal"](bundle, canonical, source)
    if require_peer:
        peer = (ROOT / ORIGIN["peer_readme"]).resolve().parent
        for name in ("full-gate-terminal-tool-receipt.json", "full-gate-final-verification.json", "vort-full-gate.log.gz"):
            require((bundle / name).read_bytes() == (peer / "gate-terminal" / name).read_bytes(), "peer original terminal file: " + name)
    return result


def verify_boltha_integration(require_peer):
    bundle = ROOT / "integration-terminal"
    origin = json.loads((bundle / "origin.json").read_bytes())
    require(origin["original_sources"] == 6 and origin["stored_payloads"] == 5
            and len(origin["artifacts"]) == 6 and origin["missing_original_launch_tool"] is False,
            "complete integration originals including actual launch tool")
    require(len(origin["protected_existing_files_sha256"]) == 137, "protected pre-integration artifact count")
    for name, expected in origin["protected_existing_files_sha256"].items():
        require(digest((ROOT / name).read_bytes()) == expected, "pre-integration artifact unchanged: " + name)
    require(digest((ROOT / "gate-state.json").read_bytes()) == origin["vort_canonical_sha256"]
            == "b7368aada2ed315d68493919e2f6eaf337b34f7b1275e67c19cccd5514ae4fa3", "44553 canonical unchanged")
    require(digest((ROOT / "integration-state.json").read_bytes()) == origin["integration_state_sha256"], "independent integration state hash")
    for entry in origin["artifacts"]:
        stored = (bundle / entry["stored_path"]).read_bytes()
        require(len(stored) == entry["stored_bytes"] and digest(stored) == entry["stored_sha256"], "integration stored origin identity")
        data = gzip.decompress(stored) if entry["encoding"] == "root-original-gzip-decompress" else stored
        require(len(data) == entry["original_bytes"] and digest(data) == entry["original_sha256"], "integration original source identity")
    state = json.loads((ROOT / "integration-state.json").read_bytes())
    source = {name: original("final-source/" + name) for name in read_json("final-source-hashes.json")}
    helper_path = bundle / "verify_integration_terminal.py"
    compile(helper_path.read_bytes(), str(helper_path), "exec")
    helper = runpy.run_path(str(helper_path), run_name="integration_terminal_archive_helper")
    result = helper["verify_integration_terminal"](bundle, state, source, REPO, REPO.parent / "boltha")
    if require_peer:
        peer = (ROOT / ORIGIN["peer_readme"]).resolve().parent
        require((peer / "integration-state.json").read_bytes() == (ROOT / "integration-state.json").read_bytes(), "exact independent integration-state mirror")
        for name in ("boltha-full-launch-identity.json", "boltha-full-launch-tool-receipt.json",
                     "boltha-full-terminal-tool-receipt.json", "boltha-full-final-verification.json", "boltha-full-integrated.log.gz"):
            require((peer / "integration-terminal" / name).read_bytes() == (bundle / name).read_bytes(), "peer original integration payload: " + name)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--require-peer", action="store_true")
    args = parser.parse_args()
    checksums = verify_inventory()
    samples = verify_statistics() + verify_statistics(control=True)
    source = verify_source_and_gate()
    decodes = verify_receipts_and_wires()
    terminal = verify_frozen_terminal(args.require_peer)
    integration = verify_boltha_integration(args.require_peer)
    links, deferred, peer_copies = verify_syntax_and_links(args.require_peer)
    print(json.dumps({"status": "pass", "checksums": checksums, "copied_payloads": len(COPIED),
                      "omitted_payloads": len(ORIGIN["omitted_payloads"]), "omitted_elf_identities": 9,
                      "samples": samples, "saved_control_decodes": decodes, "private_git_identity": source,
                      "links": links, "deferred_links": deferred, "peer_copies": peer_copies,
                      "gate_session": 44553, "gate_status": "FULL_GATE_COMPLETED", "gate_exit_code": 0,
                      "frozen_terminal": terminal,
                      "boltha_integration": integration,
                      "scope": "offline original bytes/statistics/receipts/source/syntax/links; no producer or live gate"}, indent=2))


if __name__ == "__main__":
    main()
