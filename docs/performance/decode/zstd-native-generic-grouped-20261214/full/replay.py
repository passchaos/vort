"""Replay every saved grouped-matrix child without historical libraries or corpus."""
import argparse
import hashlib
import json
import math
from pathlib import Path, PurePosixPath
import re
import statistics
import sys
import tarfile
import types

TOOL_SHA256 = {
    "pmu_evidence": "94b4eb5dcaf25cf446e8c56faf823246aec5aaa841f34d6dc3aef2f8f140a9e0",
    "fixtures": "a05d1bdec9ef3c17bfe81c4dcad0c2b1a127b392ccbbf5fc50f39104a0d6e0b4",
    "evidence": "99964c4902808177fc9bd8346aa98fc94767d3efb2fdc6aa9b5f8663b15e5458",
    "matrix": "6fe4d34d115f5dc38e98e8b72fd528d76e9da38c98552de89cdc0a99fab21ae9",
}
BASE_REVISION = "8e9f46beab8d882ebae7aa49990653bcabe65f70"
CANDIDATE_REVISION = "b84477ef9cd9c0f7fa45c925150cee56acc15366"
CANDIDATE_PATCH = "b72c3bc04e7cbf12f466dfe4e6ba7cb4027b33f02875123d72c47b24fe7ce01b"
BASE_PROBE = "f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c"
CANDIDATE_PROBE = "aa70a205481bed055083e59350ebf6455d5ef6be1f9daeabab7f24be55d542c9"
SOURCE_SHA256 = {
    "src/zstd.zig": "587d02f7cb63d9fad4ad1c14b4829445b0423f7331ff65a29e98063bda8ba97f",
    "src/zstd/sequence/generic_split.zig": "e35fe6848c19c27539f8dd54cf96b75c4910e3cc4be1f58fff4da669e4bd687f",
    "src/zstd/sequence/generic_split_tests.zig": "9d95115d714fef374677ae87be2c8c848db286ce9aa9baea5bc23caa685f74ed",
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def geom(values):
    return math.exp(statistics.mean(math.log(value) for value in values))


def read_archive(path):
    files = {}
    with tarfile.open(path, "r:xz") as archive:
        for member in archive:
            name = member.name
            require(member.isfile() and name not in files, "Unexpected or duplicate archive member")
            require(not name.startswith("/") and ".." not in PurePosixPath(name).parts, "Unsafe archive path")
            require(PurePosixPath(name).suffix in {".json", ".log", ".exit", ".py", ".txt", ".patch", ".zig"},
                    "Unexpected non-text artifact")
            files[name] = archive.extractfile(member).read()
    inventory = json.loads(files["inventory.json"])
    require(set(files) == set(inventory) | {"inventory.json"}, "Inventory scope differs")
    for name, receipt in inventory.items():
        require(receipt == {"bytes": len(files[name]), "sha256": digest(files[name])}, "Checksum differs: " + name)
    return files


def load_exact_tools(files):
    # Imports define validators only. Replay never instantiates References,
    # opens a corpus file, loads a library or executes a historical probe.
    for name, expected in TOOL_SHA256.items():
        path = "tools/decode/" + name + ".py"
        require(digest(files[path]) == expected, "Exact validation tool differs: " + name)
        module = types.ModuleType(name)
        module.__file__ = "/archive/" + path
        sys.modules[name] = module
        exec(compile(files[path], module.__file__, "exec"), module.__dict__)
    return sys.modules["evidence"], sys.modules["matrix"]


def replay(path):
    files = read_archive(path)
    read = lambda name: json.loads(files[name])
    code = lambda name: int(files[name])
    evidence, matrix = load_exact_tools(files)
    base = evidence.validate_manifest(read("frozen.json"))
    candidate = read("candidate.json")
    origin = read("archive-provenance.json")
    production = read("producer/candidate-provenance.json")
    require(base["source"] == {"revision": BASE_REVISION} and base["probe_sha256"] == BASE_PROBE,
            "Baseline identity differs")
    require(candidate["revision"] == CANDIDATE_REVISION and candidate["sha256"] == CANDIDATE_PROBE and
            candidate["patch_sha256"] == CANDIDATE_PATCH, "Candidate identity differs")
    require(production == {"baseline": BASE_REVISION, "candidate_patch_sha256": CANDIDATE_PATCH,
                           "trial_sha256": CANDIDATE_PROBE}, "Producer executable receipt differs")
    require(digest(files["producer/source.patch"]) == CANDIDATE_PATCH and
            files["producer/experiment-revision.txt"].decode().strip() == CANDIDATE_REVISION,
            "Candidate patch or experiment revision differs")
    require(files["producer/frozen.json"] == files["frozen.json"] and
            origin["frozen_manifest_sha256"] == digest(files["frozen.json"]), "Frozen manifest differs")
    require(origin["candidate_revision"] == CANDIDATE_REVISION and
            origin["candidate_parent_revision"] == BASE_REVISION and origin["patch_sha256"] == CANDIDATE_PATCH,
            "Source provenance differs")
    require(origin["candidate_source_sha256"] == SOURCE_SHA256, "Source snapshot identity differs")
    for name, expected in origin["candidate_source_sha256"].items():
        require(digest(files["sources/" + name]) == expected, "Source snapshot differs: " + name)
    require(candidate["checkout"] == origin["candidate_checkout"] and
            files["producer/worktree.txt"].decode().strip() == candidate["checkout"] and
            files["candidate-dir.txt"].decode().strip() == origin["producer_root"], "Historical source paths differ")
    reference = base["references"]["zstd"]
    require(reference["version"] == "1.6.0" and reference["path"] in reference["file_sha256"],
            "Reference identity differs")
    stages = ("test", "baseline", "candidate", "x86", "wasm")
    require(all(code("validation/" + stage + ".exit") == 0 for stage in stages), "Focused validation failed")
    require(all(b"13/13 tests passed" in files["validation/" + stage + ".log"] for stage in ("test", "x86")) and
            all(b"11/11 steps succeeded" in files["validation/" + stage + ".log"] for stage in ("baseline", "candidate")),
            "Terminal focused build or test summary differs")
    wasm_log = files["validation/wasm.log"].decode()
    require("All 13 tests passed." in wasm_log, "WASM tests did not finish")
    wasm, _ = json.JSONDecoder().raw_decode(wasm_log[wasm_log.index('{"schema":'):])
    require(wasm["schema"] == "vort.zstd.source-primitives.wasm.v1" and wasm["pointer_bits"] == 32 and
            wasm["status"] == "ok" and len(wasm["executions"]) == 1 and wasm["executions"][0]["exit_code"] == 0,
            "WASM execution receipt differs")
    parent_hold = read("parent-supervision/performance-hold.json")
    require(set(parent_hold["initial"]) == set(parent_hold["paused"]) and "4016118" in parent_hold["initial"],
            "Parent performance hold scope differs")
    for phase in ("initial", "paused"):
        members = parent_hold[phase]
        require(all(row["session"] == 4016118 and row["uid"] == 1000 and
                    (pid == "4016118" or str(row["parent"]) in members) for pid, row in members.items()),
                "Parent performance hold ownership differs")
    require(all(row["state"][0] in "TtZ" for row in parent_hold["paused"].values()),
            "Parent performance hold did not pause the group")
    tasks = {matrix.task_id(task): task for task in base["tasks"] if task["fixture"]["codec"] == "zstd"}
    require(len(tasks) == 144 and len({task["fixture"]["key"] for task in tasks.values()}) == 72, "Wrong matrix scope")
    probes = {"base": {"path": base["probe"], "sha256": base["probe_sha256"]},
              "candidate": {"path": candidate["executable"], "sha256": candidate["sha256"]}}
    visited_children, visited_rows, visited_batches = set(), set(), set()
    rejected = []
    isolation_groups = {"834018", "1018262", "1337064", "1499401", "1554028", "2705691", "2780545", "3187074"}

    def batch(label, keys, cpu, pair_count):
        require(label not in visited_batches and code(label + ".exit") == 0, "Sampling batch failed or repeated")
        visited_batches.add(label)
        isolation = read(label + "-isolation.json")
        require(set(isolation) == {"exit", "before", "paused", "resumed"} and isolation["exit"] == 0,
                "Isolation receipt differs")
        for phase in ("before", "paused", "resumed"):
            require(set(isolation[phase]) == isolation_groups and all(not members for members in isolation[phase].values()),
                    "Recorded old process groups were not empty")
        actual_keys = {name.split('/')[1] for name in files if name.startswith(label + '/')}
        require(actual_keys == set(keys), "Batch task scope differs")
        qualified = {}
        for key in keys:
            task = tasks[key]
            prefix = label + '/' + key
            summary_name = prefix + '/summary.json'
            require(summary_name not in visited_rows, "Row was replayed twice")
            visited_rows.add(summary_name)
            row = read(summary_name)
            require(row["key"] == key and row["cpu"] == cpu and row["sibling"] == cpu ^ 8,
                    "Wrong row identity or SMT sibling")
            require(math.isfinite(row["sibling_busy"]) and 0 <= row["sibling_busy"] <= 1, "Invalid SMT activity")
            config = base["config"] | {"cpu": cpu}
            pairs, strata = [], []
            for pair in range(pair_count):
                selected = {}
                for role, identity in probes.items():
                    opts = base | {"config": config, "probe_sha256": identity["sha256"]}
                    expected = ["taskset", "-c", str(cpu), *matrix.arguments(identity["path"], task, base["references"], config)]
                    reports = []
                    for child in range(3):
                        name = f"{prefix}/{pair}-{role}-{child}.json"
                        require(name not in visited_children, "Child was replayed twice")
                        visited_children.add(name)
                        raw = read(name)
                        require(set(raw) == {"argv", "stderr", "report"} and raw["argv"] == expected and raw["stderr"] == "",
                                "Child command or stderr differs")
                        reports.append(evidence.validate_report(raw["report"], task, opts, verify_files=False))
                    selected[role] = reports[matrix.least_delayed_child(reports)]
                a, b = selected["base"], selected["candidate"]
                first, second = a["summary"], b["summary"]
                pairs.append({"speedup": first["vort_median_ns"] / second["vort_median_ns"],
                              "co_timed_libzstd": first["reference_median_ns"] / second["reference_median_ns"],
                              "candidate_over_libzstd": second["reference_median_ns"] / second["vort_median_ns"]})
                require(all(left["first"] == right["first"] for left, right in zip(a["pairs"], b["pairs"], strict=True)),
                        "Internal pair order differs")
                strata.append({"pairs": [{"first": left["first"], "vort_ns": right["vort_ns"], "reference_ns": left["vort_ns"]}
                                         for left, right in zip(a["pairs"], b["pairs"], strict=True)]})
            require(row["pairs"] == pairs and row["time_ratio"] == evidence.bootstrap_log_mean(strata, seed=0x20261214, resamples=2000),
                    "Raw pairs or conditional bootstrap differs")
            require(all(row[name] == geom(item[name] for item in pairs) for name in pairs[0]), "Row geometric estimate differs")
            if row["sibling_busy"] <= 0.01:
                qualified[key] = row | {"raw": label}
            else:
                rejected.append({"key": key, "label": label, "cpu": cpu, "sibling": row["sibling"],
                                 "sibling_busy": row["sibling_busy"], "speedup": row["speedup"]})
        return qualified

    ledger = read("progress.json")
    initial, retests, expected_attempts = {}, {}, []

    def lane(stage, number, keys, pair_count, cpus, destination):
        missing = list(keys)
        for offset, cpu in enumerate(cpus):
            if not missing:
                break
            label = f"{stage}-{number:03}-cpu{cpu}-{offset}"
            require(ledger["attempts"][label] == {"exit": 0, "rows": missing}, "Lane scheduling differs")
            expected_attempts.append(label)
            accepted = batch(label, missing, cpu, pair_count)
            require(not set(accepted) & set(destination), "Accepted row was overwritten")
            destination.update(accepted)
            missing = [key for key in missing if key not in accepted]
        return missing

    keys = list(tasks)
    pending = []
    for first in range(0, len(keys), 4):
        pending.extend(lane("matrix", first, keys[first:first + 4], 2, (11, 2, 13, 4, 15, 6, 12), initial))
    low = [key for key, row in initial.items() if row["speedup"] < 0.98]
    for index, key in enumerate(low):
        previous = initial[key]
        cpus = [cpu for cpu in (13, 2, 11, 4, 15, 6) if cpu not in (previous["cpu"], previous["sibling"])]
        require(not lane("independent", index, [key], 8, cpus, retests), "Independent control remains pending")
    require(list(ledger["attempts"]) == expected_attempts and ledger["initial"] == initial, "Progress changed or batch skipped")
    require(not pending and len(initial) == 144 and set(retests) == set(low), "Coverage or independent controls differ")
    selected = {key: retests.get(key, row) for key, row in initial.items()}
    groups = {}
    for lifecycle in ("cold", "prepared"):
        group = [row for key, row in selected.items() if tasks[key]["lifecycle"] == lifecycle]
        groups[lifecycle] = {"rows": len(group), "candidate_over_libzstd": geom(row["candidate_over_libzstd"] for row in group),
                             "candidate_over_baseline": geom(row["speedup"] for row in group)}
    final_low = [key for key, row in retests.items() if row["speedup"] < 0.98]
    complete = {"complete": True, "rows": 144, "pending": [], "groups": groups, "selected": selected,
                "retests": retests, "low_after_retime": final_low}
    require(read("summary.json") == complete and code("run.exit") == 0, "Terminal matrix aggregate or exit differs")
    require(visited_children == {name for name in files if re.fullmatch(r"(?:matrix|independent)-[^/]+/[^/]+/\d+-(?:base|candidate)-\d+\.json", name)},
            "Unvalidated raw child")
    require(visited_rows == {name for name in files if re.fullmatch(r"(?:matrix|independent)-[^/]+/[^/]+/summary\.json", name)},
            "Unvalidated row summary")
    require(visited_batches == {name[:-5] for name in files if re.fullmatch(r"(?:matrix|independent)-[^/]+\.exit", name)},
            "Unvalidated batch")
    local_keys = ("zstd_sao_full_3_cold", "zstd_sao_full_3_prepared",
                  "zstd_sao_1048576_3_cold", "zstd_sao_1048576_3_prepared")
    fields = ("raw", "cpu", "sibling", "sibling_busy", "speedup", "candidate_over_libzstd", "co_timed_libzstd")
    weakest = min(selected, key=lambda key: selected[key]["speedup"])
    return {
        "schema": "vort.zstd-native-generic-grouped-full.v1", "complete": True, "adopted": False,
        "reason": "Observational full matrix; global improvement is below the default 3% bar; no leadership claim",
        "rows": len(initial), "wires": len({task["fixture"]["key"] for task in tasks.values()}), "groups": groups,
        "overall_candidate_over_baseline": geom(row["speedup"] for row in selected.values()),
        "baseline": {"revision": BASE_REVISION, "executable_sha256": BASE_PROBE},
        "candidate": {"revision": CANDIDATE_REVISION, "executable_sha256": CANDIDATE_PROBE,
                      "source_patch_sha256": CANDIDATE_PATCH, "source_sha256": origin["candidate_source_sha256"]},
        "reference": reference, "environment": base["environment"], "config": base["config"],
        "frozen_manifest_sha256": digest(files["frozen.json"]), "original_native_freeze": base["original_native_freeze"],
        "local_sao_l3_rows": {key: {field: selected[key][field] for field in fields} for key in local_keys},
        "initial_low_controls": low, "independent_retests": {key: {field: row[field] for field in fields} for key, row in retests.items()},
        "low_after_retime": final_low, "weakest_control": {"key": weakest, "speedup": selected[weakest]["speedup"]},
        "rejected_windows": rejected,
        "parent_performance_hold": {"origin": origin["parent_hold_origin"], "receipt": parent_hold,
                                    "scope": "Separate parent action during the campaign; does not establish full-campaign isolation"},
        "verification": {"batches": len(visited_batches), "row_windows": len(visited_rows), "raw_children": len(visited_children),
                         "rejected_smt_windows": len(rejected), "all_children_validated": True,
                         "all_conditional_bootstraps_replayed": True, "inventory_files": len(files) - 1,
                         "focused_exits": {stage: 0 for stage in stages}, "native_tests": 13, "i386_tests": 13, "wasm_tests": 13,
                         "probe_build_steps": {"baseline": 11, "candidate": 11}, "wasm": wasm,
                         "isolation": "All eight historical groups empty in every child before/paused/resumed receipt; the child guard paused no live build",
                         "repository_gate": "Separate; not included in this package"},
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("raw", type=Path)
    parser.add_argument("--check", type=Path)
    args = parser.parse_args()
    result = replay(args.raw)
    if args.check:
        require(result == json.loads(args.check.read_bytes()), "Published aggregate differs")
        print(f"Verified {result['rows']} rows, {result['verification']['raw_children']} children, terminal exit 0")
    else:
        print(json.dumps(result, indent=2, sort_keys=True))
