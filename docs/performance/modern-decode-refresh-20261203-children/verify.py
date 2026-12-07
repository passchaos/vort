"""Verify the archived multi-child epoch without running the measured executable.

Use PYTHONPATH=tools/decode from the measured revision.
"""
import argparse
from collections import defaultdict
import gzip
import hashlib
import json
import math
from pathlib import Path
import statistics
import tarfile

from evidence import bootstrap_log_mean, require, summarize, validate_manifest, validate_report
from matrix import task_id


SEED = 0x20261203
RESAMPLES = 2000


def child_total_ns(report):
    return sum(pair["vort_ns"] + pair["reference_ns"] for pair in report["pairs"])


def validate(folder):
    with gzip.open(folder / "manifest.json.gz", "rt") as handle:
        manifest = validate_manifest(json.load(handle))
    source = manifest["source"]
    require(hashlib.sha256(json.dumps(source["sha256"], sort_keys=True).encode()).hexdigest() == source["digest"], "Wrong source registry digest")
    count = manifest["config"]["children"]
    require(type(count) is int and count >= 3, "Multi-child epochs need at least three children per row")
    summary = json.loads((folder / "summary.json").read_text())
    require(summary["complete"] and summary["completed_rows"] == summary["expected_rows"] == len(manifest["tasks"]) == 360,
            "Incomplete campaign")
    with gzip.open(folder / "probe.gz", "rb") as handle:
        require(hashlib.sha256(handle.read()).hexdigest() == manifest["probe_sha256"], "Wrong probe")

    rows = []
    spreads = []
    with tarfile.open(folder / "raw-rows.tar.gz", "r:gz") as archive:
        names = {member.name for member in archive.getmembers() if member.isfile()}
        expected = set()
        read = lambda path: archive.extractfile(path).read()
        for task in manifest["tasks"]:
            key = "rows/" + task_id(task)
            paths = [key + suffix for suffix in (".json", ".rss.txt", ".stderr.txt", ".children.json")]
            expected.update(paths)
            report = json.loads(read(paths[0]))
            require(report["task"] == task, "Row bound to the wrong task")
            validate_report(report["probe"], task, manifest, verify_files=False)
            children = json.loads(read(paths[3]))
            require(len(children) == count == report["children"]["count"], "Wrong child count")
            totals = []
            for index, child in enumerate(children):
                require(child["index"] == index, "Child order differs from the index")
                child_paths = [key + f".child{index}" + suffix for suffix in (".rss.txt", ".stderr.txt")]
                expected.update(child_paths)
                validate_report(child["probe"], task, manifest, verify_files=False)
                require(child["rss_kib"] == int(read(child_paths[0])) > 0, "Missing or inconsistent child RSS sidecar")
                require(not read(child_paths[1]), f"Unexpected stderr in child {index} of {key}")
                totals.append(child_total_ns(child["probe"]))
            require(totals == report["children"]["total_ns"], "Recorded child totals do not reproduce")
            selected = min(range(count), key=lambda index: totals[index])
            require(selected == report["children"]["selected"], "The least delayed child was not selected")
            require(children[selected]["probe"] == report["probe"], "Row report differs from the selected child")
            require(report["rss_kib"] == children[selected]["rss_kib"], "Row RSS differs from the selected child")
            require(read(paths[1]) == read(key + f".child{selected}.rss.txt"), "Row RSS sidecar differs from the selected child")
            require(not read(paths[2]), f"Unexpected stderr in {key}")
            spreads.append(max(totals) / min(totals))
            rows.append(report)
        require(names == expected, "Raw row archive member set differs from the manifest")
    require(summarize(rows, resamples=RESAMPLES) == summary["groups"], "Recorded size-group statistics do not reproduce")

    groups = defaultdict(list)
    for row in rows:
        groups[row["task"]["fixture"]["codec"], row["task"]["lifecycle"]].append(row)
    aggregate = {}
    for i, ((codec, lifecycle), group) in enumerate(sorted(groups.items())):
        stats = bootstrap_log_mean([r["probe"] for r in group], SEED + i, RESAMPLES)
        rate = lambda row, side, pair: row["task"]["fixture"]["input_bytes"] * row["task"]["iterations"] * 1e9 / (pair[side + "_ns"] * (1 << 20))
        weakest = max(group, key=lambda r: statistics.mean(math.log(p["vort_ns"] / p["reference_ns"]) for p in r["probe"]["pairs"]))
        rs = [r["rss_kib"] for r in group]
        aggregate[f"{codec}/{lifecycle}"] = {
            "rows": len(group),
            **stats,
            "vort_mib_per_second_geomean": math.exp(statistics.mean(math.log(rate(r, "vort", p)) for r in group for p in r["probe"]["pairs"])),
            "reference_mib_per_second_geomean": math.exp(statistics.mean(math.log(rate(r, "reference", p)) for r in group for p in r["probe"]["pairs"])),
            "paired_child_rss_kib": {"min": min(rs), "median": statistics.median(rs), "max": max(rs)},
            "weakest_task": task_id(weakest["task"]),
            "weakest_throughput_ratio": math.exp(statistics.mean(math.log(p["reference_ns"] / p["vort_ns"]) for p in weakest["probe"]["pairs"])),
        }
    aggregate["children"] = {"count": count, "rows": len(spreads), "max_total_time_spread": max(spreads), "median_total_time_spread": statistics.median(spreads)}
    return aggregate


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("--emit-aggregate", action="store_true")
    args = parser.parse_args()
    result = validate(args.folder)
    if args.emit_aggregate:
        print(json.dumps(result, indent=2))
    else:
        require(json.loads((args.folder / "aggregate.json").read_text()) == result, "Aggregate result does not reproduce")
        print(f"Validated 360 rows, {360 * result['children']['count']} children, 2160 selected measured pairs, and all paired-child RSS sidecars")


if __name__ == "__main__":
    main()
