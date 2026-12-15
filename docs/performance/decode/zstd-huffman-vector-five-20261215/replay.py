"""Recompute the vector Huffman screen with the NCI qualification retry."""
import argparse
import hashlib
import json
from pathlib import Path
import sys
import tarfile

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT.parent / "zstd-pointer-reservoir-20261215"))
from replay import confidence, geomean, read_json, replay_window, require, task_id


def contents(archive, name):
    with archive.extractfile(name) as source:
        return source.read()


def check_epoch(archive, manifest, task, name, gate, digests, expected):
    attempts = expected["attempts"]
    require([record["cpu"] for record in attempts] == gate["cpu_choices"][:len(attempts)], "CPU order")
    for record in attempts:
        actual, strata = replay_window(archive, manifest, task, name, record["cpu"], gate, digests)
        require(actual == record, "replayed window differs")
        if actual["sibling_busy"] <= gate["sibling_busy_max"]:
            require(actual == attempts[-1] == expected["selected"], "first eligible window")
            return actual, strata
    require(expected["selected"] is None and len(attempts) == len(gate["cpu_choices"]), "exhausted epoch")
    return None, []


def replay():
    with tarfile.open(ROOT / "raw.tar.xz", "r:xz") as archive:
        for stage in ("contracts", "probe-build", "public-api/check", "screen/retry/run"):
            require(contents(archive, f"{stage}.exit").strip() == b"0", f"{stage} terminal state")
        require(contents(archive, "screen/run.exit").strip() == b"2", "initial qualification state")
        plan = read_json(archive, "screen/plan.json")
        manifest_bytes = contents(archive, "reproduction/native-frozen.json")
        require(hashlib.sha256(manifest_bytes).hexdigest() == plan["manifest_sha256"], "manifest hash")
        manifest = json.loads(manifest_bytes)
        trial, trial_path = contents(archive, "candidate-probe.sha256").decode().split()
        require(plan["watch"][trial_path] == trial, "candidate fingerprint")
        digests = {"base": manifest["probe_sha256"], "trial": trial}
        observations = read_json(archive, "public-api/observations.json")
        require(observations == {"zstd_sao_full_3_cold": 128, "zstd_x-ray_65536_3_prepared": 128}, "gather visits")
        for name, count in observations.items():
            observed = read_json(archive, f"public-api/{name}.observed.json")
            require(observed["exit"] == 0 and observed["sha256"] == trial and
                    f"vector gather visits={count}" in observed["stdout"], "debugger receipt")
        initial_result_bytes = contents(archive, "screen/result.json")
        initial = json.loads(initial_result_bytes)
        retry = read_json(archive, "screen/retry/result.json")
        missing = [name for name, row in initial["rows"].items() if row["selected"] is None]
        require(not initial["complete"] and missing == [retry["row"]] == ["zstd_nci_65536_19_cold"] and
                hashlib.sha256(initial_result_bytes).hexdigest() == retry["initial_result_sha256"], "retry scope")
        tasks = {task_id(task): task for task in manifest["tasks"]}
        gate = plan["sampling"]
        rows, target_strata = {}, []
        windows = 0
        for name in plan["targets"] + plan["controls"]:
            row = initial["rows"][name]
            selected, strata = check_epoch(archive, manifest, tasks[name], name, gate, digests, row)
            windows += len(row["attempts"])
            if selected is None:
                selected, strata = check_epoch(archive, manifest, tasks[name], f"retry/{name}", gate, digests, retry)
                windows += len(retry["attempts"])
            require(selected is not None, f"{name} qualifier")
            rows[name] = selected
            if name in plan["targets"]:
                target_strata.extend(strata)
        ratios = {name: row["ratio"] for name, row in rows.items()}
        gm = geomean(ratios[name] for name in plan["targets"])
        low, high = confidence(target_strata, gate["resamples"])
        advance = (gm >= gate["target_geomean_min"] and low > 1 and
                   min(ratios[name] for name in plan["cliffs"]) >= plan["minimum_cliff_ratio"] and
                   min(ratios.values()) >= gate["every_row_min"])
        return {"rows": rows, "target_geomean": gm, "target_ci95": [low, high],
                "control_geomean": geomean(ratios[name] for name in plan["controls"]),
                "can_advance": advance, "windows": windows, "rejected_windows": windows - len(rows),
                "children": windows * gate["outer_rounds"] * gate["children_per_side"] * 2}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", type=Path)
    args = parser.parse_args()
    report = replay()
    if args.check:
        require(report == json.loads(args.check.read_text()), "published replay differs")
    print(json.dumps(report, indent=2))
