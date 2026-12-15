"""Verify Wide match-lookahead A/B and its original-wire census."""
import csv
import hashlib
import json
from pathlib import Path
import sys
import tarfile

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT.parent / "zstd-pointer-reservoir-20261215"))
from replay import confidence, geomean, read_json, replay_window, require, task_id


def replay_census(manifest, manifest_sha256):
    expected = json.loads((ROOT / "history-census.json").read_text())
    fixtures = {f"{item['name']}-{item['size']}-{item['level']}": item for item in manifest["fixtures"]}
    actual = {}
    with tarfile.open(ROOT / "history-census.tar.xz", "r:xz") as archive:
        identity = read_json(archive, "./identity.json")
        recorded, = [digest for path, digest in identity.items() if Path(path).name == "native-frozen.json"]
        require(recorded == manifest_sha256, "census fixture identity")
        for member in archive.getmembers():
            if not member.name.endswith(".csv"):
                continue
            with archive.extractfile(member) as source:
                row, = list(csv.DictReader(source.read().decode().splitlines()))
            prefix = member.name.removesuffix(".csv")
            name = Path(prefix).name
            fixture = fixtures[name]
            with archive.extractfile(prefix + ".exit") as receipt:
                require(receipt.read().strip() == b"0", "census exit")
            argv = read_json(archive, prefix + ".command.json")
            require(row["input_sha256"] == fixture["input_sha256"] and
                    argv[argv.index("--encoded-input") + 1] == fixture["encoded_input_path"], "census workload identity")
            windows = int(row["far_batch8_windows"])
            far = int(row["far_batch8_all_far"])
            total = int(row["total_sequences"])
            distant = int(row["offset_histogram"].split(";")[-1])
            actual[name] = {
                "sequences": total, "rolling_windows": windows, "committed_history_windows": far,
                "committed_history_window_fraction": far / windows if windows else None,
                "offset_at_least_4096": distant,
                "offset_at_least_4096_fraction": distant / total if total else None,
                "split_classifications": dict(zip(row["split_path_order"].split(";"),
                                                  map(int, row["split_path_sequences"].split(";")), strict=True)),
            }
    require(len(actual) == 27 and actual == expected, "census ratios differ")
    return len(actual)


def main():
    with tarfile.open(ROOT / "raw.tar.xz", "r:xz") as archive:
        for name in ("final-contracts", "probe-build", "public-api/check", "screen/run"):
            with archive.extractfile(f"{name}.exit") as receipt:
                require(receipt.read().strip() == b"0", f"{name} terminal state")
        plan = read_json(archive, "screen/plan.json")
        with archive.extractfile("reproduction/native-frozen.json") as source:
            manifest_bytes = source.read()
        require(hashlib.sha256(manifest_bytes).hexdigest() == plan["manifest_sha256"], "fixture manifest hash")
        manifest = json.loads(manifest_bytes)
        history_rows = replay_census(manifest, plan["manifest_sha256"])
        with archive.extractfile("candidate-probe.sha256") as source:
            probe_sha256, probe_path = source.read().decode().split()
        require(plan["watch"][probe_path] == probe_sha256, "candidate probe identity")
        digests = {"base": manifest["probe_sha256"], "trial": probe_sha256}
        gate = plan["sampling"]
        tasks = {task_id(task): task for task in manifest["tasks"]}
        result = read_json(archive, "screen/result.json")
        require(result == json.loads((ROOT / "result.json").read_text()), "summary copy differs")
        ratios, target_strata = {}, []
        windows = 0
        for name in plan["targets"] + plan["controls"]:
            row = result["rows"][name]
            attempts = row["attempts"]
            windows += len(attempts)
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
            min(ratios[name] for name in plan["cliffs"]) >= plan["minimum_cliff_ratio"] and min(ratios.values()) >= gate["every_row_min"]
        )
        require(result["complete"] and result["can_advance"] == advance and
                result["target_geomean"] == target and result["control_geomean"] == controls and
                result["target_ci95"] == [low, high], "replayed aggregate differs")
        print(json.dumps({"rows": len(ratios), "target_geomean": target, "control_geomean": controls,
                          "target_ci95": [low, high], "can_advance": advance, "history_rows": history_rows,
                          "children": windows * gate["outer_rounds"] * gate["children_per_side"] * 2}))


if __name__ == "__main__":
    main()
