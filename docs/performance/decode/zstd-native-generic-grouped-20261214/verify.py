"""Verify the native all-FSE screen against saved complete-call pairs."""
import argparse
import hashlib
import json
import math
import statistics
from pathlib import Path
import tarfile

from evidence import require, validate_report
from matrix import arguments, least_delayed_child


def geom(values):
    return math.exp(statistics.mean(math.log(value) for value in values))


def replay(path):
    with tarfile.open(path, "r:xz") as archive:
        data = {}
        for member in archive:
            if member.isdir():
                continue
            name = member.name.removeprefix("./")
            require(member.isfile() and name not in data, "Unexpected archive member")
            data[name] = archive.extractfile(member).read()

    def read(name):
        return json.loads(data[name])

    measure = read("frozen.json")
    build = read("candidate-provenance.json")
    require(build["baseline"] == measure["source"]["revision"], "Wrong baseline")
    require(hashlib.sha256(data["source.patch"]).hexdigest() == build["candidate_patch_sha256"], "Wrong patch")
    require(measure["references"]["zstd"]["version"] == "1.6.0", "Wrong reference library")
    for kind in ("test", "baseline", "candidate", "x86", "wasm"):
        require(int(data[kind + ".exit"]) == 0, f"{kind} failed")

    eligible = {}
    controls = {}
    for name, campaign in read("screen.json").items():
        for label in campaign["attempts"]:
            require(int(data[label + ".exit"]) == 0, "Incomplete pair experiment")
            require(read(label + "-isolation.json")["exit"] == 0, "Isolation failed")
            row = read(label + "/summary.json")
            config = measure["config"] | {"cpu":row["cpu"]}
            life = "prepared" if name.endswith("-prepared") else "cold"
            task, = [t for t in measure["tasks"] if t["lifecycle"] == life and t["fixture"]["key"] == row["fixture"]]
            require(len(row["paired"]) == 8, "Wrong process pair count")
            require(row["probes"]["base"]["sha256"] == measure["probe_sha256"], "Wrong baseline probe")
            require(row["probes"]["trial"]["sha256"] == build["trial_sha256"], "Wrong candidate probe")
            ratios, co_timed, cross = [], [], []
            for index, pair in enumerate(row["paired"]):
                order = ["base", "trial"] if index % 2 == 0 else ["trial","base"]
                require(pair["order"] == order, "Unbalanced process order")
                chosen = {}
                for role in order:
                    who = row["probes"][role]
                    argv = ["taskset","-c",str(row["cpu"]), *arguments(who["path"],task,measure["references"],config)]
                    children = []
                    for child in range(3):
                        raw = read(f"{label}/pair{index}-{role}-{child}.json")
                        require(raw["argv"] == argv, "Wrong command")
                        children.append(validate_report(raw["probe"],task,measure | {"config":config,"probe_sha256":who["sha256"]},
                                                        verify_files=False))
                    winner = least_delayed_child(children)
                    require(winner == pair["child_times"][role]["selected"], "Selected child differs")
                    chosen[role] = children[winner]["summary"]
                a,b = chosen["base"],chosen["trial"]
                ratios.append(a["vort_median_ns"] / b["vort_median_ns"])
                co_timed.append(a["reference_median_ns"] / b["reference_median_ns"])
                cross.append(b["reference_median_ns"] / b["vort_median_ns"])
                require(ratios[-1] == pair["candidate_over_baseline"] and co_timed[-1] == pair["co_timed_libzstd"], "Pair ratio differs")
            require(geom(ratios) == row["geomean_median_ratio"] and geom(co_timed) == row["reference_ratio"], "Row ratio differs")
            if campaign.get("qualified") == label:
                require(row["sibling_busy"] <= 0.01, "SMT activity too high")
                eligible[name] = {"speedup":geom(ratios), "reference_ratio":geom(co_timed),
                                  "trial_over_libzstd":geom(cross), "cpu":row["cpu"],"sibling_busy":row["sibling_busy"]}
    require(len(eligible) == 6, "Incomplete eligible rows")
    for key, value in eligible.items():
        if not key.startswith("sao"):
            controls[key] = value["speedup"]
    return {"baseline":build["baseline"],"candidate_patch_sha256":build["candidate_patch_sha256"],
            "qualified":eligible,"sao_speedup":geom(row["speedup"] for name,row in eligible.items() if name.startswith("sao")),
            "lowest_control":min(controls.values())}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--check", type=Path)
    args = parser.parse_args()
    result = replay(args.archive)
    if args.check:
        require(result == json.loads(args.check.read_bytes()), "Published aggregate differs")
        print(f"Verified {len(result['qualified'])} qualified rows")
    else:
        print(json.dumps(result, indent=2, sort_keys=True))
