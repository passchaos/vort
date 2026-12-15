"""Verify staged X2 A/B rows and acceptance from archived raw reports."""
import hashlib
import json
from pathlib import Path
import sys
import tarfile

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT.parent / "zstd-pointer-reservoir-20261215"))
from replay import confidence, geomean, read_json, replay_window, require, task_id


def main():
    with tarfile.open(ROOT / "raw.tar.xz", "r:xz") as archive:
        for name in ("module-tests-fixed", "probe-build-borrowed-section", "public-api-borrowed-section", "screen/run"):
            with archive.extractfile(f"{name}.exit") as receipt:
                require(receipt.read().strip() == b"0", f"{name} terminal state")
        plan = read_json(archive, "screen/plan.json")
        with archive.extractfile("reproduction/native-frozen.json") as source:
            manifest_bytes = source.read()
        require(hashlib.sha256(manifest_bytes).hexdigest() == plan["manifest_sha256"], "fixture manifest hash")
        manifest = json.loads(manifest_bytes)
        with archive.extractfile("borrowed-section-probe.sha256") as source:
            probe_sha256 = source.read().decode().split()[0]
        digests = {"base": manifest["probe_sha256"], "trial": probe_sha256}
        gate = plan["sampling"]
        tasks = {task_id(task): task for task in manifest["tasks"]}
        result = read_json(archive, "screen/result.json")
        require(result == json.loads((ROOT / "result.json").read_text()), "summary copy differs")
        ratios, target_strata = {}, []
        for name in plan["targets"] + plan["controls"]:
            row = result["rows"][name]
            attempts = row["attempts"]
            require([item["cpu"] for item in attempts] == gate["cpu_choices"][:len(attempts)], "attempt order")
            for attempt in attempts:
                actual, strata = replay_window(archive, manifest, tasks[name], name, attempt["cpu"], gate, digests)
                require(actual == attempt, "replayed attempt differs")
                if actual["sibling_busy"] <= gate["sibling_busy_max"]:
                    require(actual == attempts[-1] == row["selected"], "first eligible CPU selection")
                    break
            else:
                raise ValueError(f"{name} lacks a qualified window")
            ratios[name] = actual["ratio"]
            if name in plan["targets"]:
                target_strata.extend(strata)
        low, high = confidence(target_strata, gate["resamples"])
        target = geomean(ratios[name] for name in plan["targets"])
        controls = geomean(ratios[name] for name in plan["controls"])
        advance = target >= gate["target_geomean_min"] and low > 1 and (
            ratios[plan["cliff"]] >= plan["minimum_cliff_ratio"] and min(ratios.values()) >= gate["every_row_min"]
        )
        require(result["complete"] and result["can_advance"] == advance and
                result["target_geomean"] == target and result["control_geomean"] == controls and
                result["target_ci95"] == [low, high], "replayed aggregate differs")
        print(json.dumps({"rows": len(ratios), "target_geomean": target, "control_geomean": controls,
                          "target_ci95": [low, high], "can_advance": advance}))


if __name__ == "__main__":
    main()
