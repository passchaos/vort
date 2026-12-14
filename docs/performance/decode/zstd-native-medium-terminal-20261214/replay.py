"""Rebuild the qualified native terminal-sequence comparison from raw pairs."""

import argparse
import hashlib
import json
import math
from pathlib import Path
import statistics
import tarfile

from evidence import require, validate_report
from matrix import arguments


def ratio(values):
    return math.exp(statistics.mean(map(math.log, values)))


def replay(path):
    with tarfile.open(path, "r:xz") as archive:
        members = archive.getmembers()
        require(len({m.name for m in members}) == len(members), "Duplicate evidence files")
        require(all(m.isfile() for m in members), "Unexpected tar member")
        docs = {m.name: archive.extractfile(m).read() for m in members}

    def read(name):
        return json.loads(docs[name])

    base = read("comparison-base.json")
    require(base["source"]["revision"].startswith("170c8b2"), "Wrong baseline source")
    require(base["references"]["zstd"]["version"] == "1.6.0", "Wrong reference")
    require(int(docs["test.exit"]) == int(docs["build.exit"]) == int(docs["screen.exit"]) == 0,
            "Incomplete verification")
    qualification = read("qualification.json")
    require(not qualification["remaining"] and int(docs["qualification.exit"]) == 0, "Unqualified rows")
    folders = ["terminal-screen", "repeat-screen"] + [a["tag"] + "-screen" for a in qualification["attempts"]]
    measurements = {}
    for folder in folders:
        manifest = read(f"{folder}/manifest.json")
        require(manifest["probes"]["base"]["sha256"] == base["probe_sha256"], "Wrong baseline probe")
        require(manifest["candidate_patch_sha256"] == hashlib.sha256(docs["source.patch"]).hexdigest(), "Patch digest differs")
        require(manifest["references"] == base["references"] and manifest["pairs"] == 8, "Wrong pairing configuration")
        cfg = base["config"] | {k: manifest[k] for k in ("cpu", "rounds", "warmup")}
        fixtures = {f["key"]: f for f in manifest["fixtures"]}
        rows = {}
        for row in read(f"{folder}/rows.json"):
            fixture = fixtures[row["fixture_key"]]
            task = {"fixture": fixture, "iterations": 100 if fixture["size"] == "65536" else 20,
                    "lifecycle": row["lifecycle"]}
            vort, ref, against_ref = [], [], []
            for pair in range(manifest["pairs"]):
                result = {}
                for side in ("base", "candidate"):
                    probe = manifest["probes"][side]
                    raw = read(f"{folder}/{row['key']}-p{pair}-{side}.json")
                    command = ["taskset", "-c", str(cfg["cpu"]), *arguments(probe["path"], task, base["references"], cfg)]
                    require(raw["argv"] == command, "Wrong child command")
                    validate_report(raw["report"], task, base | {"config": cfg, "probe_sha256": probe["sha256"]},
                                    verify_files=False)
                    result[side] = raw["report"]["summary"]
                first, second = result["base"], result["candidate"]
                vort.append(first["vort_median_ns"] / second["vort_median_ns"])
                ref.append(first["reference_median_ns"] / second["reference_median_ns"])
                against_ref.append(second["reference_median_ns"] / second["vort_median_ns"])
            require(vort == row["speedups"] and ref == row["reference_drift"], "Raw paired times differ")
            require(ratio(vort) == row["speedup_geomean"] and ratio(ref) == row["reference_drift_geomean"],
                    "Reported paired ratio differs")
            rows[row["key"]] = {"cpu": cfg["cpu"], "candidate_over_baseline": ratio(vort),
                               "co_timed_libzstd": ratio(ref), "candidate_over_libzstd": ratio(against_ref),
                               "sibling_busy": row["sibling_busy_fraction"]}
        measurements[folder] = rows

    initial = measurements["terminal-screen"]
    require(len(initial) == 12, "Wrong initial row count")
    selected = {}
    for key, row in initial.items():
        replacement = qualification["accepted"].get(key)
        chosen = measurements[replacement["attempt"] + "-screen"][key] if replacement else row
        require(chosen["sibling_busy"] <= .01, "SMT threshold exceeded")
        if replacement:
            require(chosen["cpu"] != row["cpu"] and chosen["cpu"] != row["cpu"] ^ 8,
                    "Repeat uses the same physical core")
            require(chosen["candidate_over_baseline"] == replacement["speedup_geomean"], "Repeat changed")
        selected[key] = chosen
    groups = {}
    for lifecycle in ("cold", "prepared"):
        entries = [r for k, r in selected.items() if k.endswith(lifecycle)]
        groups[lifecycle] = {"rows": len(entries),
                             "candidate_over_baseline": ratio(r["candidate_over_baseline"] for r in entries),
                             "weakest": min(r["candidate_over_baseline"] for r in entries)}
    return {"baseline_revision": base["source"]["revision"], "initial": initial, "qualified": selected,
            "groups": groups}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--check", type=Path)
    args = parser.parse_args()
    result = replay(args.archive)
    if args.check:
        require(result == json.loads(args.check.read_bytes()), "Aggregate differs")
        print(f"Verified {len(result['qualified'])} qualified rows")
    else:
        print(json.dumps(result, indent=2, sort_keys=True))
