"""Rebuild both Zstd grouped Source trials from the retained child reports."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import statistics
import sys
import tempfile


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def replay(root, expected_load_offsets):
    driver = load("callback_driver", root / "run-callback-ab.py")
    from evidence import require
    from fixtures import sha256

    matrix = root / "matrix"
    epoch_path = matrix / "manifest.json"
    epoch = json.loads(epoch_path.read_text())
    frozen_path = matrix / "frozen-manifest.json"
    frozen = json.loads(frozen_path.read_text())
    require(sha256(frozen_path) == epoch["frozen_manifest_sha256"], "Frozen fixture manifest changed")
    require(sha256(root / "run-callback-ab.py") == epoch["driver_sha256"], "Callback driver changed")
    for name, digest in epoch["helper_sha256"].items():
        require(sha256(driver.decode_tools / name) == digest, "Use the recorded tools/decode helpers")
    fixtures, reference = driver.frozen_fixtures(frozen)
    require(reference == epoch["reference"], "Reference library identity changed")
    schedule = driver.schedule(fixtures)
    require(len(schedule) == len(list((matrix / "rows").glob("*/*/row.json"))) == 84, "Expected all 84 rows")

    epoch_sha = sha256(epoch_path)
    completed = []
    absolute = {"primary": [], "control": []}
    for row in schedule:
        directory = matrix / "rows" / str(row["max_io"]) / row["fixture"]["key"].replace("/", "_")
        reports, trials = driver.capture_or_read_row(directory, row, epoch, epoch_sha)
        for report in reports:
            baseline, candidate = report["baseline"], report["candidate"]
            require(baseline["callbacks"] == candidate["callbacks"], "Callback byte or call counts changed")
            require(baseline["retained"] == candidate["retained"], "Retained capacities changed")
        completed.append((row, reports, trials))
        row_metrics = {}
        for role in ("baseline", "candidate"):
            children = [report[role] for report in reports]
            mib = children[0]["input_bytes"] * children[0]["iterations"] / (1 << 20)
            samples = [sample for child in children for sample in child["pairs"]]
            rate = lambda field: mib * 1e9 / statistics.geometric_mean(sample[field] for sample in samples)
            row_metrics[role] = rate("vort_ns")
            if role == "candidate":
                row_metrics["reference"] = rate("reference_ns")
        absolute[row["group"]].append(row_metrics)

    with tempfile.TemporaryDirectory(prefix="vort-zstd-source-replay-") as temporary:
        output = Path(temporary)
        with contextlib.redirect_stdout(io.StringIO()):
            driver.publish(output, schedule, completed, epoch_sha)
        recorded = json.loads((matrix / "summary.json").read_text())
        rebuilt = json.loads((output / "summary.json").read_text())
        recorded.pop("driver_argv")
        rebuilt.pop("driver_argv")
        require(recorded == rebuilt, "Callback summary differs from raw rows")
        require((matrix / "matrix.csv").read_bytes() == (output / "matrix.csv").read_bytes(),
                "Callback CSV differs from raw rows")

    replay_controls = load("control_replay", root / "replay-controls.py")
    controls = replay_controls.replay_controls(root, frozen, expected_rows=8, outer_pairs=None)
    control_manifest = json.loads((root / "controls/manifest.json").read_text())
    elf = json.loads((root / "elf-comparison.json").read_text())
    for role in ("baseline", "candidate"):
        require(control_manifest["bindings"][role]["sha256"] == elf[f"{role}_sha256"], "Control executable identity changed")
    require(elf["program_headers_identical"] and elf["allocated_sections_identical"], "Control load layout changed")
    require(elf["first_different_load_offsets"] == expected_load_offsets, "Unexpected load segment differences")
    checks = [json.loads(line) for line in (root / "isolation.jsonl").read_text().splitlines()]
    expected = ["start", "source:start", *(f"source:{index}/84" for index in range(1, 85)), "source:end",
                "caller-buffer:start", *(f"caller-buffer:{key}" for key in controls), "caller-buffer:end", "end"]
    require([check["stage"] for check in checks] == expected, "Incomplete isolation checks")
    require(all(not check["competing"] for check in checks), "Competing builds or tests observed")
    start, end = checks[0]["ticks"]["cpu7"], checks[-1]["ticks"]["cpu7"]
    ticks = sum(end) - sum(start)
    busy = ticks - (end[3] - start[3]) - (end[4] - start[4])
    receipt = json.loads((root / "isolation-summary.json").read_text())
    require(busy / ticks <= 0.01 and receipt == {
        "cpu7_busy_fraction": busy / ticks,
        "checkpoints": len(checks),
        "competing_build_checks": 0,
    }, "Isolation summary differs from raw CPU ticks")

    totals = {}
    for group, rows in absolute.items():
        means = {key: statistics.geometric_mean(row[key] for row in rows) for key in rows[0]}
        totals[group] = {
            **means,
            "candidate_over_reference": means["candidate"] / means["reference"],
            "median_candidate_over_baseline": statistics.median(row["candidate"] / row["baseline"] for row in rows),
        }
    return {
        "source": rebuilt["groups"],
        "absolute_mib_s": totals,
        "min_caller_buffer_ratio": min(row["ab"]["throughput_ratio"] for row in controls.values()),
        "control_pairs": {name: row["ab"]["outer_pairs"] for name, row in controls.items()},
        "caller_buffer_pass": all(row["ab"]["throughput_ratio"] >= 0.98 for row in controls.values()),
        "isolation": receipt,
    }


if __name__ == "__main__":
    benchmark = Path(sys.argv[1]).resolve()
    print(json.dumps({
        "initial": replay(benchmark / "initial", [40, 41]),
        "recheck": replay(benchmark / "recheck", []),
    }, indent=2))
