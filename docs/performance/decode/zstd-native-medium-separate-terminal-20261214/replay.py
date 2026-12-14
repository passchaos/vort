"""Validate the frozen native pairs and rebuild the eligible comparison."""

import argparse
import json
import math
from pathlib import Path
import statistics
import tarfile

from evidence import require, validate_report
from matrix import arguments, least_delayed_child


def geom(values):
    return math.exp(statistics.mean(map(math.log, values)))


def replay(path):
    with tarfile.open(path, "r:xz") as archive:
        members = {member.name.removeprefix("./"): member for member in archive.getmembers() if member.isfile()}
        require(len(members) == sum(m.isfile() for m in archive.getmembers()), "Duplicate file")

        contents = {name: archive.extractfile(member).read() for name, member in members.items()
                    if member.name.endswith((".json", ".exit"))}

        def read(name):
            return json.loads(contents[name])

        original = read("original-low/rows.json")
        require(len(original) == 1 and len(original[0]["speedups"]) == 8, "Missing original control")
        low = original[0]["speedups"]
        base = read("separate/frozen.json")
        require(base["references"]["zstd"]["version"] == "1.6.0", "Wrong reference")
        candidate = read("separate/candidate.json")
        for gate in ("test", "build", "x86", "wasm"):
            require(int(contents[f"separate/{gate}.exit"]) == 0, f"{gate} failed")

        results = {}
        for workload, campaign in read("separate/qualification.json").items():
            chosen = {}
            for attempt in campaign["attempts"]:
                directory = f"separate/{attempt}"
                row = read(f"{directory}/summary.json")
                cfg = base["config"] | {"cpu": row["cpu"]}
                fixture = row["fixture"]
                lifecycle = read(f"{directory}/pair0-base-0.json")["probe"]["lifecycle"]
                task, = [task for task in base["tasks"] if task["fixture"]["key"] == fixture and task["lifecycle"] == lifecycle]
                require(row["probes"]["base"]["sha256"] == base["probe_sha256"], "Wrong baseline binary")
                if workload.startswith("separate-"):
                    require(row["probes"]["trial"]["sha256"] == candidate["sha256"], "Wrong trial binary")
                ratios, reference = [], []
                for index, pair in enumerate(row["paired"]):
                    require(pair["order"] == (["base", "trial"] if index % 2 == 0 else ["trial", "base"]), "Pair order")
                    selected = {}
                    for role in ("base", "trial"):
                        identity = row["probes"][role]
                        reports = []
                        for child in range(3):
                            record = read(f"{directory}/pair{index}-{role}-{child}.json")
                            argv = ["taskset", "-c", str(cfg["cpu"]), *arguments(identity["path"], task, base["references"], cfg)]
                            require(record["argv"] == argv, "Child command differs")
                            reports.append(validate_report(
                                record["probe"], task, base | {"config": cfg, "probe_sha256": identity["sha256"]},
                                verify_files=False,
                            ))
                        selection = least_delayed_child(reports)
                        require(selection == pair["child_times"][role]["selected"], "Wrong child selected")
                        selected[role] = reports[selection]["summary"]
                    ratios.append(selected["base"]["vort_median_ns"] / selected["trial"]["vort_median_ns"])
                    reference.append(selected["base"]["reference_median_ns"] / selected["trial"]["reference_median_ns"])
                require(len(ratios) == 8 and geom(ratios) == row["geomean_median_ratio"], "Wrong speedup")
                require(geom(reference) == row["reference_ratio"], "Wrong reference movement")
                if attempt == campaign["selected"]:
                    require(row["sibling_busy"] <= 0.01, "Excessive sibling activity")
                    chosen = {key: row[key] for key in ("cpu", "sibling_busy", "geomean_median_ratio", "reference_ratio", "bootstrap")}
            require(bool(chosen), "No qualifying workload")
            results[workload] = chosen

        return {"original_dickens": {"geomean": geom(low), "median": statistics.median(low),
                                     "geomean_without_slow_pair": geom(low[:5] + low[6:])},
                "runs": results, "sections": read("diagnostic/sections.json"),
                "dense_differences": read("dense-differences.json")}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--check", type=Path)
    args = parser.parse_args()
    result = replay(args.archive)
    if args.check:
        require(result == json.loads(args.check.read_bytes()), "Aggregate differs")
        print(f"Verified {len(result['runs'])} qualified workloads")
    else:
        print(json.dumps(result, indent=2, sort_keys=True))
