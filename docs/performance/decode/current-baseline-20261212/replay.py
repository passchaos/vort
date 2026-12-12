"""Recompute the frozen decoder matrix from its archived raw reports."""
import argparse
from collections import defaultdict
import hashlib
import json
import math
from pathlib import Path
import statistics
import tarfile

from evidence import bootstrap_log_mean, require, summarize, validate_manifest, validate_report
from matrix import arguments, child_total_ns, least_delayed_child, task_id


def replay(path):
    with tarfile.open(path, "r:xz") as archive:
        members = archive.getmembers()
        names = {member.name for member in members}
        require(len(names) == len(members) and all(member.isfile() for member in members), "Unexpected tar member")

        files = {member.name: archive.extractfile(member).read() for member in members}

    read = files.__getitem__
    manifest = validate_manifest(json.loads(read("matrix/manifest.json")))
    source = manifest["source"]
    require(source["revision"] == "ed619614e9a305a6d4a9f34d0dbf661f0a26100c", "Unexpected source revision")
    require(hashlib.sha256(json.dumps(source["sha256"], sort_keys=True).encode()).hexdigest() == source["digest"], "Wrong source registry digest")
    summary = json.loads(read("matrix/summary.json"))
    config = manifest["config"]
    require(config["children"] == 3 and config["rounds"] == 6 and config["warmup"] == 2, "Unexpected sampling schedule")
    rows = manifest["tasks"]
    require(summary["complete"] and len(rows) == summary["completed_rows"] == summary["expected_rows"] == 360, "Incomplete matrix")
    require(json.loads(read("matrix-exit.json"))["exit_code"] == 0, "Matrix failed")
    stages = [json.loads(line) for line in read("isolation.jsonl").splitlines()]
    require([stage["stage"] for stage in stages] == ["start", *(f"{n}/360" for n in range(1, 361)), "end"], "Incomplete isolation checks")
    isolation = json.loads(read("pause-groups.json"))
    require(all(stage["pids"] == sorted(map(int, isolation["paused"])) for stage in stages), "Paused process identity drift")
    require(set(json.loads(read("resume-groups.json"))["groups"]) == {stat["group"] for stat in isolation["paused"].values()}, "Paused groups were not resumed")

    reports, spreads = [], []
    expected = {
        "matrix/manifest.json", "matrix/summary.json", "matrix/matrix.csv", "matrix.log",
        "isolation.jsonl", "pause-groups.json", "resume-groups.json", "matrix-exit.json",
        "measurement-command.json", "run_isolated.py", "build.log",
    }
    for task in rows:
        prefix = "matrix/rows/" + task_id(task)
        expected.update(prefix + suffix for suffix in (".json", ".children.json", ".rss.txt", ".stderr.txt"))
        row = json.loads(read(prefix + ".json"))
        children = json.loads(read(prefix + ".children.json"))
        require(row["task"] == task and len(children) == row["children"]["count"] == 3, "Wrong row or child count")
        argv = ["taskset", "-c", str(config["cpu"]), *arguments(manifest["probe"], task, manifest["references"], config)]
        require(row["argv"] == argv, "Row command differs")
        for index, child in enumerate(children):
            base = prefix + f".child{index}"
            expected.update((base + ".rss.txt", base + ".stderr.txt"))
            require(child["index"] == index, "Wrong child index")
            validate_report(child["probe"], task, manifest, verify_files=False)
            require(child["rss_kib"] == int(read(base + ".rss.txt")) > 0 and not read(base + ".stderr.txt"), "Invalid child sidecars")
        raw = [child["probe"] for child in children]
        totals = list(map(child_total_ns, raw))
        chosen = least_delayed_child(raw)
        require(totals == row["children"]["total_ns"] and chosen == row["children"]["selected"], "Wrong child selection")
        require(row["probe"] == raw[chosen], "Wrong selected report")
        require(row["rss_kib"] == children[chosen]["rss_kib"] == int(read(prefix + ".rss.txt")) and not read(prefix + ".stderr.txt"), "Invalid selected sidecars")
        reports.append(row)
        spreads.append(max(totals) / min(totals))
    require(names == expected, "Missing or unexpected evidence")
    require(summarize(reports) == summary["groups"], "Size-group statistics do not reproduce")
    grouped = defaultdict(list)
    for row in reports:
        task = row["task"]
        grouped[task["fixture"]["codec"] + "/" + task["lifecycle"]].append(row)
    groups = {}
    for index, (key, group) in enumerate(sorted(grouped.items())):
        stats = bootstrap_log_mean([row["probe"] for row in group], 0x20261210 + index, 2000)
        rates = {}
        for side in ("vort", "reference"):
            samples = [
                math.log(row["task"]["fixture"]["input_bytes"] * row["task"]["iterations"] * 1e9 / (pair[side + "_ns"] * (1 << 20)))
                for row in group for pair in row["probe"]["pairs"]
            ]
            rates[side + "_mib_per_second_geomean"] = math.exp(statistics.mean(samples))
        def mean_log_ratio(row):
            return statistics.mean(math.log(pair["reference_ns"] / pair["vort_ns"]) for pair in row["probe"]["pairs"])
        weakest = min(group, key=mean_log_ratio)
        groups[key] = {
            "rows": len(group),
            "lifecycle_match": group[0]["probe"]["lifecycle_match"],
            **stats,
            **rates,
            "weakest_task": task_id(weakest["task"]),
            "weakest_throughput_ratio": math.exp(mean_log_ratio(weakest)),
        }
    return {
        "revision": source["revision"],
        "source_registry_sha256": source["digest"],
        "probe_sha256": manifest["probe_sha256"],
        "rows": len(reports),
        "children": len(reports) * config["children"],
        "median_child_spread": statistics.median(spreads),
        "max_child_spread": max(spreads),
        "groups": groups,
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--check", type=Path, help="Compare with a published aggregate instead of printing it")
    options = parser.parse_args()
    actual = replay(options.archive)
    if options.check:
        require(actual == json.loads(options.check.read_text()), "Aggregate differs")
        print(f"Verified {actual['rows']} rows and {actual['children']} raw children")
    else:
        print(json.dumps(actual, indent=2))
