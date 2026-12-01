#!/usr/bin/env python3
"""Recompute the screen from raw reports without trusting its reported speedups."""
import argparse
import json
import math
from pathlib import Path
import random
import statistics
import sys

ROOT = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(ROOT / "tools/decode"))
from evidence import validate_report
from fixtures import sha256
from matrix import source_state


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture", type=Path)
    parser.add_argument("--screen-directory", default="screen")
    parser.add_argument("--live-source", action="store_true")
    args = parser.parse_args()
    screen = args.capture / args.screen_directory
    receipt = json.loads((screen / "receipt.json").read_text())
    assert receipt["status"] == "complete" and len(receipt["rows"]) == 18
    if args.live_source:
        current = source_state()["sha256"]
        expected = receipt["source"]["sha256"]
        binding = json.loads((args.capture / "candidate-source-state.json").read_text())
        additional = binding["additional_sha256"]
        assert all(current.get(path) == digest for path, digest in expected.items()), "Source changed"
        assert set(current) - set(expected) <= set(additional), "Unexpected source files"
        assert all(sha256(ROOT / path) == digest for path, digest in additional.items()), "Additional source changed"
    target_rows = []
    raw_count = 0
    for row in receipt["rows"]:
        logs = []
        for pair_id, pair in enumerate(row["pairs"]):
            order = ["baseline", "candidate"] if pair_id % 2 == 0 else ["candidate", "baseline"]
            assert pair["pair_id"] == pair_id and pair["order"] == order
            durations = {}
            for variant in order:
                observation = pair["observations"][variant]
                command = observation["command"]
                report_path = screen / Path(command[command.index("--output") + 1]).name
                assert sha256(report_path) == observation["report_sha256"]
                report = json.loads(report_path.read_text())
                validate_report(report, {"fixture": row["fixture"], "lifecycle": row["lifecycle"],
                                "iterations": row["iterations"]},
                                {**receipt, "probe_sha256": receipt["probe_sha256"][variant]}, verify_files=False)
                durations[variant] = statistics.mean(math.log(p["vort_ns"]) for p in report["pairs"])
                raw_count += 1
            difference = durations["baseline"] - durations["candidate"]
            assert abs(difference - pair["log_speedup"]) < 1e-12
            logs.append(difference)
        assert abs(math.exp(statistics.mean(logs)) - row["geometric_speedup"]) < 1e-12
        assert abs(math.exp(statistics.median(logs)) - row["median_speedup"]) < 1e-12
        if row["fixture"]["key"] == "zstd/mozilla/1048576/3":
            target_rows.append(row)
    assert raw_count == 216 and len(target_rows) == 2
    # Resample external AB/BA strata independently within each fixed target row.
    rng = random.Random(0x20261202)
    strata = [[[p["log_speedup"] for p in row["pairs"] if p["order"][0] == variant]
               for variant in ("baseline", "candidate")] for row in target_rows]
    draws = []
    for _ in range(20000):
        row_means = [statistics.mean([value for group in groups
                                     for value in rng.choices(group, k=len(group))]) for groups in strata]
        draws.append(math.exp(statistics.mean(row_means)))
    draws.sort()
    controls = [row for row in receipt["rows"] if row not in target_rows]
    result = {
        "schema": "vort.zstd.dense-boundary-screen-validation.v1", "rows": 18,
        "raw_reports": raw_count, "external_pairs": 108,
        "source_verified_live": args.live_source,
        "target_geomean": math.exp(statistics.mean(math.log(row["geometric_speedup"]) for row in target_rows)),
        "target_95_interval": [draws[499], draws[19499]],
        "target_weakest": min(row["geometric_speedup"] for row in target_rows),
        "matrix_geomean": math.exp(statistics.mean(math.log(row["geometric_speedup"]) for row in receipt["rows"])),
        "control_min": min(row["geometric_speedup"] for row in controls),
        "controls_below_floor": [row["fixture"]["key"] + "/" + row["lifecycle"]
                                  for row in controls if row["geometric_speedup"] < 0.98],
        "performance_acceptance": False,
        "reason": "declared known-weak-row 1.20x repair gate unmet; dedicated-host acceptance missing",
    }
    assert abs(result["target_geomean"] - receipt["target_geomean"]) < 1e-12
    assert result["controls_below_floor"] == receipt["controls_below_floor"]
    result["rejection_reasons"] = []
    if result["target_geomean"] < receipt["gate"]["target_geomean_min"]:
        result["rejection_reasons"].append("target gain below the declared 1.03 minimum")
    if result["target_95_interval"][0] <= receipt["gate"]["target_ci_lower_min"]:
        result["rejection_reasons"].append("target confidence interval includes parity")
    if result["target_weakest"] < receipt["gate"]["known_weak_row_min"]:
        result["rejection_reasons"].append("known weak-row 1.20 repair gate unmet")
    if result["controls_below_floor"]:
        result["rejection_reasons"].append("control point estimates below 0.98")
    result["rejection_reasons"].append("dedicated-host acceptance missing")
    (args.capture / (args.screen_directory + "-validation.json")).write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
