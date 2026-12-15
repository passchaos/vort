"""Recompute the selected rows and bootstrap from the archived raw reports."""
import hashlib
import json
import math
from pathlib import Path
import statistics
import sys
import tarfile

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT.parents[3] / "tools" / "decode"))
from evidence import bootstrap_log_mean, require, validate_report
from matrix import least_delayed_child, task_id


def geomean(values):
    return math.exp(statistics.mean(map(math.log, values)))


def read_json(archive, name):
    with archive.extractfile(name) as source:
        return json.load(source)


def confidence(strata, resamples):
    low, high = bootstrap_log_mean(strata, seed=0x20261214, resamples=resamples)["ci95"]
    return [1 / high, 1 / low]


def replay_window(archive, manifest, task, name, cpu, gate, digests):
    prefix = f"screen/{name}-{cpu}"
    recorded = read_json(archive, f"{prefix}/summary.json")
    config = manifest["config"] | {"cpu": cpu}
    ratios, references, strata = [], [], []
    for draw in range(gate["outer_rounds"]):
        selected = {}
        for role, sha256 in digests.items():
            children = []
            for child in range(gate["children_per_side"]):
                record = read_json(archive, f"{prefix}/pair{draw}-{role}-{child}.json")
                require(record["exit_code"] == 0 and record["argv"][:3] == ["taskset", "-c", str(cpu)],
                        "child exit or affinity")
                stdout = record["stdout"]
                require(hashlib.sha256(stdout.encode()).hexdigest() == record["stdout_sha256"], "child stdout hash")
                report = json.loads(stdout)
                require(report == record["probe"], "decoded child report differs from stdout")
                validate_report(report, task, manifest | {"config": config, "probe_sha256": sha256},
                                verify_files=False)
                children.append(report)
            least = least_delayed_child(children)
            require(least == recorded["pairs"][draw]["children"][role]["selected"], "child selection")
            selected[role] = children[least]
        base, trial = selected["base"], selected["trial"]
        ratios.append(base["summary"]["vort_median_ns"] / trial["summary"]["vort_median_ns"])
        references.append(base["summary"]["reference_median_ns"] / trial["summary"]["reference_median_ns"])
        strata.append({"pairs": [
            {"first": left["first"], "vort_ns": right["vort_ns"], "reference_ns": left["vort_ns"]}
            for left, right in zip(base["pairs"], trial["pairs"], strict=True)
        ]})
    delta = [right - left for left, right in zip(recorded["before"], recorded["after"], strict=True)]
    require(len(delta) == 8 and min(delta) >= 0 and sum(delta) > 0, "SMT tick interval")
    row = {"cpu": cpu, "ratio": geomean(ratios), "ci95": confidence(strata, gate["resamples"]),
           "sibling_busy": sum(delta[:3] + delta[5:]) / sum(delta),
           "co_timed_reference_ratio": geomean(references)}
    require(row["ratio"] == recorded["ratio"] and row["sibling_busy"] == recorded["sibling_busy"],
            "window result differs from raw samples")
    return row, strata


def main():
    with tarfile.open(ROOT / "raw.tar.xz", "r:xz") as archive:
        for name in ("primitive-module-root-contracts", "phase-contracts", "probe-build", "screen/run"):
            with archive.extractfile(f"{name}.exit") as receipt:
                require(receipt.read().strip() == b"0", f"{name} terminal exit")
        plan = read_json(archive, "screen/plan.json")
        with archive.extractfile("reproduction/native-frozen.json") as source:
            manifest_bytes = source.read()
        require(hashlib.sha256(manifest_bytes).hexdigest() == plan["frozen_manifest_sha256"], "fixture manifest hash")
        manifest = json.loads(manifest_bytes)
        codegen = read_json(archive, "codegen.json")
        require(codegen == json.loads((ROOT / "codegen.json").read_text()), "codegen receipt differs")
        digests = {"base": manifest["probe_sha256"], "trial": codegen["candidate_sha256"]}
        gate = plan["gate"]
        tasks = {task_id(task): task for task in manifest["tasks"]}
        result = read_json(archive, "screen/result.json")
        require(result == json.loads((ROOT / "result.json").read_text()), "result differs from archived producer")
        targets, controls, target_strata = [], [], []
        for name in gate["pilot_targets"] + gate["pilot_controls"]:
            row = result["rows"][name]
            attempts = row["attempts"]
            require([item["cpu"] for item in attempts] == gate["cpu_choices"][:len(attempts)], "attempt order")
            for attempt in attempts:
                actual, strata = replay_window(archive, manifest, tasks[plan["workloads"][name]], name,
                                               attempt["cpu"], gate, digests)
                require(actual == attempt, "replayed attempt differs")
                if actual["sibling_busy"] <= gate["sibling_busy_max"]:
                    require(actual == attempts[-1] == row["selected"], "first eligible CPU selection")
                    break
            else:
                raise ValueError(f"{name} lacks a qualified window")
            if name in gate["pilot_targets"]:
                targets.append(actual["ratio"])
                target_strata.extend(strata)
            else:
                controls.append(actual["ratio"])
        low, high = confidence(target_strata, gate["resamples"])
        can_advance = geomean(targets) >= 1.03 and low > 1 and min(targets[:2]) >= 1.20 and min(targets + controls) >= .98
        require(result["complete"] and result["can_advance"] == can_advance and
                result["target_geomean"] == geomean(targets) and result["control_geomean"] == geomean(controls) and
                result["target_ci95"] == [low, high], "aggregate differs")
        children = sum(len(row["attempts"]) for row in result["rows"].values()) * gate["outer_rounds"] * gate["children_per_side"] * 2
        print(json.dumps({"rows": len(result["rows"]), "children": children, "can_advance": can_advance}))


if __name__ == "__main__":
    main()
