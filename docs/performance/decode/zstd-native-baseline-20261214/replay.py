"""Recompute the frozen decoder matrix from its archived raw reports."""
import argparse
from collections import defaultdict
import csv
import io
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
    frozen = json.loads(read("frozen-manifest.json"))
    require(hashlib.sha256(read("frozen-manifest.json")).hexdigest() == manifest["frozen_manifest"]["sha256"], "Frozen manifest digest differs")
    for key in ("fixtures", "tasks", "config", "references"):
        require(manifest[key] == frozen[key], f"Frozen {key} differs")
    require(manifest["references"]["zstd"]["version"] == "1.6.0", "Wrong libzstd version")
    source = manifest["source"]
    require(source["revision"] == "170c8b253781108e007f2b88034a3c97ad40e014", "Unexpected source revision")
    require(hashlib.sha256(json.dumps(source["sha256"], sort_keys=True).encode()).hexdigest() == source["digest"], "Wrong source registry digest")
    summary = json.loads(read("matrix/summary.json"))
    config = manifest["config"]
    require(config["children"] == 3 and config["rounds"] == 6 and config["warmup"] == 2, "Unexpected sampling schedule")
    rows = [task for task in manifest["tasks"] if task["fixture"]["codec"] == "zstd"]
    require(summary["complete"] and len(rows) == summary["completed_rows"] == summary["expected_rows"] == 144, "Incomplete matrix")
    require(int(read("matrix.exit")) == 0 and int(read("build.exit")) == 0, "Build or matrix failed")
    isolation = json.loads(read("native-isolation.json"))
    require(isolation["exit"] == 0, "Isolation worker failed")
    stopped = {group: members for group, members in isolation["paused"].items() if members and all(m["state"][0] in "TtZ" for m in members.values())}
    require(bool(stopped), "No stopped build groups")
    for group, members in stopped.items():
        require(members.keys() == isolation["before"][group].keys(), "Paused group membership drift")
        require(any(m["state"][0] not in "Tt" for m in isolation["resumed"][group].values()), "Owned group was not resumed")

    reports, spreads = [], []
    expected = {
        "frozen-manifest.json", "matrix/manifest.json", "matrix/summary.json", "matrix/matrix.csv",
        "matrix.log", "matrix.exit", "native-isolation.json", "queue.py", "run-matrix.py",
        "isolate-bench.py", "revision.txt", "build.log", "build.exit", "initial-build.log",
        "initial-build.exit",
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
    row_csv = list(csv.DictReader(io.StringIO(read("matrix/matrix.csv").decode())))
    require(len(row_csv) == len(reports), "CSV coverage differs")
    for table, row in zip(row_csv, reports, strict=True):
        fixture = row["task"]["fixture"]
        probe = row["probe"]["summary"]
        require((table["codec"], table["name"], table["size"], int(table["level"]), table["lifecycle"]) == ("zstd", fixture["name"], fixture["size"], fixture["level"], row["task"]["lifecycle"]), "CSV row identity differs")
        require(float(table["vort_median_ns"]) == probe["vort_median_ns"] and float(table["reference_median_ns"]) == probe["reference_median_ns"], "CSV time differs")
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
