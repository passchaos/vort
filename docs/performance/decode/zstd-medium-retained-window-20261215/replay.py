"""Recompute both retained-window comparisons from the archived child reports."""
import hashlib
import json
from pathlib import Path
import sys
import tarfile

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT.parent / "zstd-pointer-reservoir-20261215"))
from replay import confidence, geomean, read_json, replay_window, require, task_id


def replay_scope(archive, scope, manifest, plan, digests, expected):
    result = read_json(archive, f"screen/{scope}/result.json")
    require(result == expected and result["complete"], f"{scope} summary or completion")
    tasks = {task_id(task): task for task in manifest["tasks"]}
    gate = plan["sampling"]
    targets = plan["targets"]
    controls = plan["controls"] if scope == "current" else []
    require(set(result["rows"]) == set(targets + controls), "unexpected workload set")
    ratios, target_strata = {}, []
    window_count = 0
    for name in targets + controls:
        row = result["rows"][name]
        attempts = row["attempts"]
        window_count += len(attempts)
        require([item["cpu"] for item in attempts] == gate["cpu_choices"][:len(attempts)], "attempt order")
        for attempt in attempts:
            actual, strata = replay_window(archive, manifest, tasks[name], f"{scope}/{name}",
                                           attempt["cpu"], gate, digests)
            require(actual == attempt, "replayed attempt differs")
            if actual["sibling_busy"] <= gate["sibling_busy_max"]:
                require(actual == attempts[-1] == row["selected"], "first eligible CPU selection")
                break
        else:
            raise ValueError(f"{name} lacks a qualified window")
        ratios[name] = actual["ratio"]
        if name in targets:
            target_strata.extend(strata)
    target = geomean(ratios[name] for name in targets)
    ci95 = confidence(target_strata, gate["resamples"])
    require(result["target_geomean"] == target and result["target_ci95"] == ci95, "replayed target aggregate")
    if controls:
        control = geomean(ratios[name] for name in controls)
        advance = (target >= gate["target_geomean_min"] and ci95[0] > 1 and
                   min(ratios[name] for name in targets) >= plan["per_nci_requirement"] and
                   min(ratios.values()) >= gate["every_row_min"])
        require(result["control_geomean"] == control and result["can_advance"] == advance, "advancement verdict")
    else:
        require(not result["can_advance"], "direct packed comparison cannot set the advancement verdict")
    return {"rows": len(ratios), "children": window_count * gate["outer_rounds"] * gate["children_per_side"] * 2,
            "target_geomean": target, "target_ci95": ci95, "can_advance": result["can_advance"]}


def main():
    with tarfile.open(ROOT / "raw.tar.xz", "r:xz") as archive:
        for name in ("contracts", "probe-build", "public-api-smoke/check", "screen/run"):
            with archive.extractfile(f"{name}.exit") as receipt:
                require(receipt.read().strip() == b"0", f"{name} terminal state")
        plan = read_json(archive, "screen/plan.json")
        with archive.extractfile("reproduction/native-frozen.json") as source:
            manifest_bytes = source.read()
        require(hashlib.sha256(manifest_bytes).hexdigest() == plan["manifest_sha256"], "fixture manifest hash")
        manifest = json.loads(manifest_bytes)
        with archive.extractfile("candidate-probe.sha256") as source:
            trial, trial_path = source.read().decode().split()
        require(plan["watch"][trial_path] == trial, "candidate probe identity")
        with archive.extractfile("screen/run.py") as source:
            packed = next(line.split("'")[1] for line in source.read().decode().splitlines()
                          if line.startswith("PACKED_SHA = "))
        require(packed in plan["watch"].values(), "packed probe identity")
        expected = json.loads((ROOT / "result.json").read_text())
        print(json.dumps({scope: replay_scope(archive, scope, manifest, plan, {"base": base, "trial": trial},
                                             expected[scope])
                          for scope, base in (("current", manifest["probe_sha256"]), ("packed", packed))}))


if __name__ == "__main__":
    main()
