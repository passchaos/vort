"""Replay every child and both matrix stages without historical libraries or corpus."""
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
PRODUCTION_PATCH = "65546e2f004963fb17e290be9047cbcfb3fa6da14cbc855d93b022055eec0b6d"
SUPPLEMENT_PATCH = "1ec9d001677ee7fcc4e57840eaaf5f5b8a97e0dc5380aa5cb6ba8ea55e2157f6"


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
            require(not name.startswith("/") and ".." not in PurePosixPath(name).parts,
                    "Unsafe archive path")
            files[name] = archive.extractfile(member).read()
    inventory = json.loads(files["inventory.json"])
    require(set(files) == set(inventory) | {"inventory.json"}, "Inventory scope differs")
    for name, receipt in inventory.items():
        require(receipt == {"bytes": len(files[name]), "sha256": digest(files[name])},
                "Archive checksum differs: " + name)
    return files


def load_exact_tools(files):
    # Definitions only: fixture libraries are loaded inside References.__init__,
    # which replay never calls. All validation uses verify_files=False.
    for name, expected in TOOL_SHA256.items():
        path = "tools/decode/" + name + ".py"
        require(digest(files[path]) == expected, "Exact validation tool differs: " + name)
        module = types.ModuleType(name)
        module.__file__ = "/archive/" + path
        sys.modules[name] = module
        exec(compile(files[path], module.__file__, "exec"), module.__dict__)
    return sys.modules["evidence"], sys.modules["matrix"]


def apply_supplement(patch, originals):
    lines = patch.decode().splitlines(keepends=True)
    result = {}
    index = 0
    while index < len(lines):
        require(lines[index].startswith("--- a/"), "Unexpected supplemental patch header")
        name = lines[index][6:].rstrip("\n")
        require(lines[index + 1] == "+++ b/" + name + "\n", "Supplement renames a file")
        require(name in originals and name not in result, "Supplement file scope differs")
        source = originals[name].decode().splitlines(keepends=True)
        output = []
        position = 0
        index += 2
        while index < len(lines) and not lines[index].startswith("--- a/"):
            match = re.fullmatch(r"@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@[^\n]*\n", lines[index])
            require(match is not None, "Unexpected supplemental hunk")
            old_start, old_count, new_start, new_count = (int(value) if value is not None else 1 for value in match.groups())
            target = old_start - 1 if old_count else old_start
            require(position <= target <= len(source), "Supplement hunk position differs")
            output.extend(source[position:target])
            position = target
            require(len(output) == (new_start - 1 if new_count else new_start), "Supplement new position differs")
            consumed = emitted = 0
            index += 1
            while index < len(lines) and not lines[index].startswith(("@@ ", "--- a/")):
                line = lines[index]
                require(line[:1] in (" ", "+", "-"), "Unexpected supplemental hunk line")
                if line[0] in " -":
                    require(position < len(source) and source[position] == line[1:], "Supplement context differs")
                    position += 1
                    consumed += 1
                if line[0] in " +":
                    output.append(line[1:])
                    emitted += 1
                index += 1
            require((consumed, emitted) == (old_count, new_count), "Supplement hunk counts differ")
        output.extend(source[position:])
        result[name] = "".join(output).encode()
    require(set(result) == set(originals), "Supplement drops a file")
    return result


def replay(path):
    files = read_archive(path)
    read = lambda name: json.loads(files[name])
    code = lambda name: int(files[name])
    evidence, matrix = load_exact_tools(files)
    base = evidence.validate_manifest(read("frozen.json"))
    candidate = read("candidate.json")
    production = read("producer/candidate.json")
    origin = read("archive-provenance.json")
    require(candidate["source"] == production["source"], "Production source receipt differs")
    require(candidate["executable"] == production["executable"] and candidate["sha256"] == production["executable_sha256"],
            "Production executable receipt differs")
    require(candidate["patch_sha256"] == production["source_patch_sha256"] == PRODUCTION_PATCH,
            "Production patch receipt differs")
    require(digest(files["producer/final-source.patch"]) == PRODUCTION_PATCH and
            files["producer/source.patch"] == files["producer/final-source.patch"], "Production patch differs")
    hashes = candidate["source"]["sha256"]
    require(digest(json.dumps(hashes, sort_keys=True).encode()) == candidate["source"]["digest"], "Source fingerprint differs")
    require(all(hashes["tools/decode/" + name + ".py"] == expected for name, expected in TOOL_SHA256.items()),
            "Archived validation tools differ from measured source")
    require(base["references"]["zstd"]["version"] == "1.6.0", "Wrong reference version")
    require(base["references"]["zstd"]["path"] in base["references"]["zstd"]["file_sha256"], "Missing reference digest")
    require(digest(files["sources/frozen/src/zstd.zig"]) == hashes["src/zstd.zig"], "Frozen facade differs")
    require(digest(files["supplement/source.patch"]) == SUPPLEMENT_PATCH, "Supplement patch differs")
    names = ("src/zstd.zig", "src/zstd/sequence/medium_noalias_tests.zig")
    transformed = apply_supplement(files["supplement/source.patch"], {name: files["sources/frozen/" + name] for name in names})
    require(all(transformed[name] == files["sources/supplement/" + name] for name in names), "Supplement source differs")
    before, after = (files["sources/" + stage + "/src/zstd.zig"] for stage in ("frozen", "supplement"))
    start, end = b"const MediumNoaliasTestSupport = struct {", b"noinline fn tryDecodeAllFseSplitHuffmanSequences("
    before_left, before_rest = before.split(start, 1)
    after_left, after_rest = after.split(start, 1)
    require(before_left == after_left and before_rest.split(end, 1)[1] == after_rest.split(end, 1)[1],
            "Supplement changes production code")
    stages = ("final-contracts", "final-build", "portable-i386", "portable-wasm-object",
              "portable-wasm-compile", "portable-wasm-run", "supplement", "portable-queue")
    require(all(code("producer/" + stage + ".exit") == 0 for stage in stages) and code("producer/portable.exit") == 0,
            "Focused validation failed")
    require(b"13/13 tests passed" in files["producer/final-contracts.log"] and
            b"11/11 steps succeeded" in files["producer/final-build.log"] and
            b"13/13 tests passed" in files["producer/portable-i386.log"] and
            b"15/15 tests passed" in files["producer/supplement.log"], "Validation terminal summary differs")
    require(code("producer/portable-queue-initial.exit") == 1 and
            b"FileNotFoundError" in files["producer/portable-queue-initial.log"], "Initial queue race was lost")
    require(files["producer/portable-source-sha256.txt"].decode().strip() == PRODUCTION_PATCH, "Portable source differs")
    wasm_log = files["producer/portable-wasm-run.log"].decode()
    require("All 13 tests passed." in wasm_log, "WASM tests did not finish")
    wasm, _ = json.JSONDecoder().raw_decode(wasm_log[wasm_log.index('{\n  "schema"'):])
    require(wasm["schema"] == "vort-wasi-tests-v1" and wasm["status"] == "ok" and wasm["pointer_bits"] == 32,
            "WASM execution receipt differs")
    require(len(wasm["results"]) == 1 and wasm["results"][0]["exit_code"] == 0 and
            wasm["results"][0]["test_filter"] == "Zstd medium noalias", "WASM filter or exit differs")
    admission = read("producer/matrix-admission.json")
    require(admission == {"complete": True, "rows": 144, "low_after_retime": [], "eligible_for_portability": True},
            "Portable queue admission differs")
    tasks = {matrix.task_id(task): task for task in base["tasks"] if task["fixture"]["codec"] == "zstd"}
    require(len(tasks) == 144 and len({task["fixture"]["key"] for task in tasks.values()}) == 72, "Wrong matrix scope")
    probes = {"base": {"path": base["probe"], "sha256": base["probe_sha256"]},
              "candidate": {"path": candidate["executable"], "sha256": candidate["sha256"]}}
    visited_children, visited_rows, visited_batches = set(), set(), set()
    rejected = []
    child_count = 0

    def batch(label, keys, cpu, pair_count):
        nonlocal child_count
        require(label not in visited_batches and code(label + ".exit") == 0, "Sampling batch failed or repeated")
        visited_batches.add(label)
        isolation = read(label + "-isolation.json")
        require(isolation["exit"] == 0 and set(isolation) == {"exit", "initial", "paused", "resumed"}, "Isolation receipt differs")
        require(isolation["initial"] and isolation["paused"] and isolation["resumed"], "Missing Source build isolation")
        for phase in ("initial", "paused", "resumed"):
            require(all(row[2:] == [3471667, 1000] for row in isolation[phase].values()), "Isolation process ownership differs")
        require(all(row[0] in "TtZ" for row in isolation["paused"].values()) and
                all(row[0] not in "Tt" for row in isolation["resumed"].values()), "Build was not paused and restored")
        actual_keys = {name.split('/')[1] for name in files if name.startswith(label + '/')}
        require(actual_keys == set(keys), "Batch task scope differs")
        qualified = {}
        for key in keys:
            task = tasks[key]
            prefix = label + '/' + key
            summary_name = prefix + '/summary.json'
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
                    expected_argv = ["taskset", "-c", str(cpu), *matrix.arguments(identity["path"], task, base["references"], config)]
                    reports = []
                    for child in range(3):
                        name = f"{prefix}/{pair}-{role}-{child}.json"
                        visited_children.add(name)
                        raw = read(name)
                        require(set(raw) == {"argv", "stderr", "report"} and raw["argv"] == expected_argv and raw["stderr"] == "",
                                "Child command or stderr differs")
                        reports.append(evidence.validate_report(raw["report"], task, opts, verify_files=False))
                        child_count += 1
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
            require(ledger["attempts"][label] == {"exit": 0, "rows": missing}, "Original lane scheduling differs")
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
    require(list(ledger["attempts"]) == expected_attempts and ledger["initial"] == initial and len(initial) == 143,
            "Original progress was changed or a batch was skipped")
    require(pending == ["zstd_xml_65536_19_cold"] and set(retests) == set(low), "Original coverage or low controls differ")
    selected = {key: retests.get(key, row) for key, row in initial.items()}

    def groups(rows):
        result = {}
        for lifecycle in ("cold", "prepared"):
            group = [row for key, row in rows.items() if tasks[key]["lifecycle"] == lifecycle]
            result[lifecycle] = {"rows": len(group), "candidate_over_libzstd": geom(row["candidate_over_libzstd"] for row in group),
                                 "candidate_over_baseline": geom(row["speedup"] for row in group)}
        return result

    original = {"complete": False, "rows": 143, "pending": pending, "groups": groups(selected),
                "selected": selected, "retests": retests, "low_after_retime": [key for key, row in retests.items() if row["speedup"] < 0.98]}
    require(read("summary.json") == original and code("run.exit") == 2, "Incomplete first-run receipt differs")
    completion_attempts = read("completion-attempts.json")
    completed_attempts = []
    accepted = None
    for cpu in (1, 7, 14, 9, 5):
        label = f"completion-xml-cpu{cpu}"
        command = read(label + ".command.json")
        require(command[1:] == [origin["matrix_root"] + "/isolate.py", label, str(cpu), "8", pending[0],
                               origin["matrix_root"] + "/" + label], "Completion command differs")
        rows = batch(label, pending, cpu, 8)
        row = read(label + '/' + pending[0] + '/summary.json')
        completed_attempts.append({"label": label, "cpu": cpu, "speedup": row["speedup"], "sibling_busy": row["sibling_busy"]})
        if rows:
            accepted = rows[pending[0]]
            break
    require(accepted is not None and completed_attempts == completion_attempts and accepted["cpu"] == 14,
            "Completion selection differs")
    selected = selected | {pending[0]: accepted}
    final_low = [key for key, row in selected.items() if row["speedup"] < 0.98]
    complete = original | {"complete": not final_low, "rows": 144, "pending": [], "groups": groups(selected),
                           "selected": selected, "low_after_retime": final_low, "completion_attempts": completion_attempts}
    require(read("summary-complete.json") == complete and complete["complete"] and code("completion.exit") == 0,
            "Completion aggregate or terminal exit differs")
    require(visited_children == {name for name in files if re.fullmatch(r"(?:matrix|independent|completion)-[^/]+/[^/]+/\d+-(?:base|candidate)-\d+\.json", name)},
            "Unvalidated raw child")
    require(visited_rows == {name for name in files if re.fullmatch(r"(?:matrix|independent|completion)-[^/]+/[^/]+/summary\.json", name)},
            "Unvalidated row summary")
    screen = read("screen/aggregate.json")
    require(screen["adopted"] is False and screen["target_geomean"] == 1.0635617275452127, "Historical screen differs")
    return {"schema": "vort.zstd-medium-noalias-full.v1", "complete": True, "adopted": False,
            "reason": "Observational full matrix; whole-matrix gains are far below 3%; repository gate is separate",
            "groups": complete["groups"], "overall_candidate_over_baseline": geom(row["speedup"] for row in selected.values()),
            "rows": 144, "wires": 72, "baseline_revision": base["source"]["revision"],
            "candidate": {"revision": candidate["source"]["revision"], "source_digest": candidate["source"]["digest"],
                          "executable_sha256": candidate["sha256"], "source_patch_sha256": PRODUCTION_PATCH},
            "reference": base["references"]["zstd"], "environment": base["environment"], "config": base["config"],
            "first_run": {"exit": 2, "rows": 143, "progress_initial_rows": 143, "pending": pending, "groups": original["groups"]},
            "completion": {"exit": 0, "rows": 144, "attempts": completion_attempts, "accepted": accepted},
            "independent_retests": {key: {field: row[field] for field in ("raw", "cpu", "sibling", "speedup", "co_timed_libzstd", "sibling_busy")}
                                    for key, row in retests.items()},
            "low_after_retime": final_low, "rejected_windows": rejected,
            "verification": {"batches": len(visited_batches), "row_windows": len(visited_rows), "raw_children": child_count,
                             "all_children_validated": True, "all_conditional_bootstraps_replayed": True,
                             "inventory_files": len(files) - 1, "focused_exits": {stage: 0 for stage in stages},
                             "production_tests": 13, "production_build_steps": 11, "i386_tests": 13, "wasm_tests": 13,
                             "supplement_tests": 15, "initial_portable_queue_exit": 1,
                             "wasm": wasm["results"][0], "repository_gate": "separate, not included in this package"},
            "supplement": {"patch_sha256": SUPPLEMENT_PATCH, "production_code_unchanged": True,
                           "source_sha256": {name: digest(transformed[name]) for name in names},
                           "scope": "Additional direct-helper state/error-order tests; excluded from measured production executable"},
            "historical_medium_screen": {"target_rows": 3, "candidate_over_baseline": screen["target_geomean"],
                                         "scope": "Separate local screen; its raw replay is in the parent evidence package"}}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("raw", type=Path)
    parser.add_argument("--check", type=Path)
    args = parser.parse_args()
    result = replay(args.raw)
    if args.check:
        require(result == json.loads(args.check.read_bytes()), "Published aggregate differs")
        print(f"Verified {result['rows']} rows, {result['verification']['raw_children']} children, both terminal stages")
    else:
        print(json.dumps(result, indent=2, sort_keys=True))
