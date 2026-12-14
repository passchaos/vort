"""Rebuild the 144-row native terminal comparison from saved process pairs."""

import argparse
from collections import defaultdict
import hashlib
import json
import math
from pathlib import Path
import statistics
import tarfile

from evidence import bootstrap_log_mean, require, validate_report
from matrix import arguments, least_delayed_child, task_id


def digest(data):
    return hashlib.sha256(data).hexdigest()


def geom(values):
    return math.exp(statistics.mean(math.log(value) for value in values))


def replay(archive):
    source = tarfile.open(archive, "r:xz")
    with source:
        files = {}
        for member in source:
            if member.isdir():
                continue
            name = member.name.removeprefix("./")
            require(member.isfile() and name not in files, "Unexpected archive member")
            files[name] = source.extractfile(member).read()

    def read(relative):
        return json.loads(files[relative])

    base = read("frozen.json")
    candidate = read("candidate.json")
    zstd = base["references"]["zstd"]
    require(zstd["version"] == "1.6.0" and "file_sha256" in zstd, "Wrong reference identity")
    require(digest(files["source.patch"]) == candidate["patch_sha256"], "Wrong candidate patch")
    for gate in ("test", "build", "x86", "wasm"):
        require(int(files["validation/" + gate + ".exit"]) == 0, f"{gate} failed")
    tasks = {task_id(task): task for task in base["tasks"] if task["fixture"]["codec"] == "zstd"}
    require(len(tasks) == 144, "Wrong scope")
    probes = {"base": {"path": base["probe"], "sha256": base["probe_sha256"]},
              "candidate": {"path": candidate["executable"], "sha256": candidate["sha256"]}}
    ledger = read("progress.json")
    initial = {}
    retests = {}
    for label, batch in sorted(ledger["attempts"].items()):
        independent = label.startswith("independent-")
        pair_count = 8 if independent else 2
        destination = retests if independent else initial
        require(independent or label.startswith("matrix-"), "Unexpected sampling stage")
        require(batch["exit"] == int(files[label + ".exit"]) == 0, "Incomplete sampling batch")
        isolation = read(label + "-isolation.json")
        require(isolation["exit"] == 0, "Isolation guard failed")
        for key in batch["rows"]:
            task = tasks[key]
            prefix = f"{label}/{key}"
            row = read(f"{prefix}/summary.json")
            require(row["key"] == key and row["cpu"] != row["sibling"], "Wrong task or CPUs")
            config = base["config"] | {"cpu": row["cpu"]}
            pairs = []
            strata = []
            for pair in range(pair_count):
                selected = {}
                for role, identity in probes.items():
                    opts = base | {"config": config, "probe_sha256": identity["sha256"]}
                    expected = ["taskset", "-c", str(config["cpu"]),
                                *arguments(identity["path"], task, base["references"], config)]
                    reports = []
                    for child in range(3):
                        raw = read(f"{prefix}/{pair}-{role}-{child}.json")
                        require(raw["argv"] == expected, "Wrong child command")
                        reports.append(validate_report(raw["report"], task, opts, verify_files=False))
                    selected[role] = reports[least_delayed_child(reports)]
                a, b = selected["base"], selected["candidate"]
                first, second = a["summary"], b["summary"]
                pairs.append({"speedup": first["vort_median_ns"] / second["vort_median_ns"],
                              "co_timed_libzstd": first["reference_median_ns"] / second["reference_median_ns"],
                              "candidate_over_libzstd": second["reference_median_ns"] / second["vort_median_ns"]})
                for left, right in zip(a["pairs"], b["pairs"], strict=True):
                    require(left["first"] == right["first"], "Mismatched internal order")
                strata.append({"pairs":[{"first":left["first"],"vort_ns":right["vort_ns"],"reference_ns":left["vort_ns"]}
                                       for left, right in zip(a["pairs"], b["pairs"], strict=True)]})
            require(row["pairs"] == pairs, "Pair ratio differs")
            require(row["time_ratio"] == bootstrap_log_mean(strata, seed=0x20261214, resamples=2000),
                    "Conditional interval differs")
            for name in pairs[0]:
                require(row[name] == geom(item[name] for item in pairs), f"{name} differs")
            if row["sibling_busy"] <= 0.01:
                require(key not in destination, "Repeated accepted row")
                destination[key] = row | {"raw": label}
    require(initial == ledger["initial"], "Selected initial rows differ")
    recorded = read("summary.json")
    require(recorded["retests"] == retests, "Selected independent rows differ")
    low = {key for key, row in initial.items() if row["speedup"] < 0.98}
    require(retests.keys() <= low, "Unexpected retimed row")
    for key, row in retests.items():
        require(not {row["cpu"], row["sibling"]} & {initial[key]["cpu"], initial[key]["sibling"]},
                "Independent row uses the same physical core")

    # The producer's fixture order is part of the exact geometric aggregator.
    selected = {key: retests.get(key, initial[key]) for key in ledger["initial"]}
    groups_by_lifecycle = defaultdict(list)
    for key, row in selected.items():
        groups_by_lifecycle[tasks[key]["lifecycle"]].append(row)
    groups = {lifecycle: {"rows": len(rows),
                          "candidate_over_libzstd": geom(row["candidate_over_libzstd"] for row in rows),
                          "candidate_over_baseline": geom(row["speedup"] for row in rows)}
              for lifecycle, rows in groups_by_lifecycle.items()}
    complete = len(initial) == 144 and retests.keys() == low
    if complete:
        require(int(files["run.exit"]) == 0, "Complete matrix exited unsuccessfully")
    require(recorded["complete"] == complete and recorded["rows"] == len(initial)
            and recorded["selected"] == selected and recorded["groups"] == groups, "Matrix aggregate differs")
    require(recorded["pending"] == [key for key in tasks if key not in initial], "Pending keys differ")
    require(set(recorded["low_after_retime"]) == {key for key, row in retests.items() if row["speedup"] < 0.98},
            "Low controls differ")
    return {"complete":complete, "qualified":len(initial), "groups":groups,
            "low_after_retime":recorded["low_after_retime"], "candidate":candidate,
            "baseline":base["source"]["revision"],
            "retests":{key: {field:row[field] for field in ("speedup", "cpu", "co_timed_libzstd")}
                       for key,row in retests.items()}}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("raw", type=Path)
    parser.add_argument("--check", type=Path)
    args = parser.parse_args()
    result = replay(args.raw)
    if args.check:
        require(result == json.loads(args.check.read_bytes()), "Published aggregate differs")
        print(f"Verified {result['qualified']} rows")
    else:
        print(json.dumps(result, indent=2, sort_keys=True))
