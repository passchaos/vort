"""Rebuild the Zstd Source sequence comparison from the retained child reports."""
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


def replay(root, expect_isolated):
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
    reference_rows = {"primary": [], "control": []}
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
        reference_rows[row["group"]].append({
            "key": row["key"],
            "candidate_mib_s": row_metrics["candidate"],
            "reference_mib_s": row_metrics["reference"],
            "candidate_over_reference": row_metrics["candidate"] / row_metrics["reference"],
        })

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
    require(elf["first_different_load_offsets"] == [], "Control load segments changed")
    checks = [json.loads(line) for line in (root / "isolation.jsonl").read_text().splitlines()]
    expected = ["start", "source:start", *(f"source:{index}/84" for index in range(1, 85)), "source:end",
                "caller-buffer:start", *(f"caller-buffer:{key}" for key in controls), "caller-buffer:end", "end"]
    require([check["stage"] for check in checks] == expected, "Incomplete isolation checks")
    require(all(not check["competing"] for check in checks), "Competing builds or tests observed")
    receipt = json.loads((root / "isolation-summary.json").read_text())
    selected = f"cpu{epoch['config']['cpu']}"
    sibling = f"cpu{receipt['sibling_cpu']}" if "sibling_cpu" in receipt else "cpu7"
    require(selected != sibling and all(set(check["ticks"]) == {selected, sibling} for check in checks),
            "Unexpected CPU isolation observations")
    start, end = checks[0]["ticks"][sibling], checks[-1]["ticks"][sibling]
    ticks = sum(end) - sum(start)
    busy = ticks - (end[3] - start[3]) - (end[4] - start[4])
    fraction = busy / ticks
    expected_receipt = {"checkpoints": len(checks), "competing_build_checks": 0}
    if "sibling_cpu" in receipt:
        expected_receipt.update(sibling_cpu=int(sibling[3:]), sibling_busy_fraction=fraction)
    else:
        expected_receipt["cpu7_busy_fraction"] = fraction
    require(receipt == expected_receipt, "Isolation summary differs from raw CPU ticks")
    require((fraction <= 0.01) == expect_isolated, "Unexpected isolation result")

    repeated_row = None
    if expect_isolated:
        repeat = root / "weak-row"
        repeat_manifest = repeat / "manifest.json"
        repeat_epoch = json.loads(repeat_manifest.read_text())
        require(repeat_epoch["probes"] == epoch["probes"] and repeat_epoch["reference"] == reference,
                "The weak-row repeat used different probes or reference")
        require(repeat_epoch["frozen_manifest_sha256"] == epoch["frozen_manifest_sha256"] and
                sha256(repeat / "frozen-manifest.json") == epoch["frozen_manifest_sha256"],
                "The weak-row repeat used different fixtures")
        require(repeat_epoch["driver_sha256"] == epoch["driver_sha256"], "The weak-row repeat used a different driver")
        repeat_checks = json.loads((repeat / "isolation.json").read_text())
        require([check["stage"] for check in repeat_checks] == ["weak-row:start", "weak-row:end"] and
                all(not check["competing"] for check in repeat_checks), "Incomplete weak-row isolation checks")
        weak_row = next(row for row in schedule if row["key"] == rebuilt["groups"]["primary"]["weakest_row"]["key"])
        require(repeat_epoch["rows"] == [weak_row["key"]], "Repeated row differs from the weakest primary condition")
        orders = driver.ORDERS
        driver.ORDERS = {
            (name if pair == 0 else f"{name}{pair + 1}"): roles
            for pair in range(4)
            for name, roles in orders.items()
        }
        require(repeat_epoch["config"]["outer_orders"] == list(driver.ORDERS), "Weak-row process orders changed")
        weak_path = repeat / "rows" / str(weak_row["max_io"]) / weak_row["fixture"]["key"].replace("/", "_")
        repeated, repeated_trials = driver.capture_or_read_row(weak_path, weak_row, repeat_epoch, sha256(repeat_manifest))
        for report in repeated:
            require(report["baseline"]["callbacks"] == report["candidate"]["callbacks"] and
                    report["baseline"]["retained"] == report["candidate"]["retained"], "Repeat contract changed")
        repeated_row, _ = driver.summarize_row(weak_row, repeated, repeated_trials, driver.SEED)
        require(repeated_row == json.loads((repeat / "summary.json").read_text())["groups"]["primary"]["weakest_row"],
                "Weak-row summary differs from raw reports")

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
        "cpu": epoch["config"]["cpu"],
        "source_probe_sha256": {role: probe["sha256"] for role, probe in epoch["probes"].items()},
        "frozen_manifest_sha256": epoch["frozen_manifest_sha256"],
        "absolute_mib_s": totals,
        "weakest_relative_to_libzstd": {
            group: min(rows, key=lambda row: row["candidate_over_reference"])
            for group, rows in reference_rows.items()
        },
        "min_caller_buffer_ratio": min(row["ab"]["throughput_ratio"] for row in controls.values()),
        "control_pairs": {name: row["ab"]["outer_pairs"] for name, row in controls.items()},
        "caller_buffer_pass": all(row["ab"]["throughput_ratio"] >= 0.98 for row in controls.values()),
        "isolation": receipt,
        "eligible_for_adoption": expect_isolated,
        "weak_row_repeat": repeated_row,
    }


if __name__ == "__main__":
    root = Path(sys.argv[1]).resolve()
    epochs = {"initial": False, "recheck": False, "alternate": True}
    results = {name: replay(root / name, isolated) for name, isolated in epochs.items()}
    retained = list(results.values())
    for name in ("frozen_manifest_sha256", "source_probe_sha256"):
        if any(epoch[name] != retained[0][name] for epoch in retained[1:]):
            raise SystemExit(f"Epochs used different {name}")
    print(json.dumps(results, indent=2))
