"""Rebuild the Zstd Source output history comparison from the retained child reports."""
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


def isolation(root, cpu, control_names, has_source=True):
    from evidence import require

    checks = [json.loads(line) for line in (root / "isolation.jsonl").read_text().splitlines()]
    expected = ["start"]
    if has_source:
        expected += ["source:start", *(f"source:{index}/84" for index in range(1, 85)), "source:end"]
    if control_names is not None:
        expected += ["caller-buffer:start", *(f"caller-buffer:{key}" for key in control_names), "caller-buffer:end"]
    expected.append("end")
    require([check["stage"] for check in checks] == expected, "Incomplete isolation checks")
    require(all(not check["competing"] for check in checks), "Competing builds or tests observed")

    receipt = json.loads((root / "isolation-summary.json").read_text())
    selected = f"cpu{cpu}"
    sibling = f"cpu{receipt['sibling_cpu']}"
    require(selected != sibling and all(set(check["ticks"]) == {selected, sibling} for check in checks),
            "Unexpected CPU isolation observations")
    by_stage = {check["stage"]: check["ticks"][sibling] for check in checks}

    def busy_fraction(first, last):
        start, end = by_stage[first], by_stage[last]
        delta = [after - before for before, after in zip(start, end)]
        return (sum(delta) - delta[3] - delta[4]) / sum(delta)

    require(receipt == {
        "checkpoints": len(checks),
        "competing_build_checks": 0,
        "sibling_cpu": int(sibling[3:]),
        "sibling_busy_fraction": busy_fraction("start", "end"),
    }, "Isolation summary differs from raw CPU ticks")

    phases = {}
    if has_source:
        phases["source"] = busy_fraction("source:start", "source:end")
    if control_names is not None:
        phases["caller-buffer"] = busy_fraction("caller-buffer:start", "caller-buffer:end")
    return receipt, phases


def replay_batches(root, driver, schedule, epoch, epoch_sha):
    from evidence import require
    from fixtures import sha256

    matrix = root / "matrix"
    proof = json.loads((matrix / "segments.json").read_text())
    require(proof["runner_sha256"] == sha256(root / "run-segmented.py"), "Segmented runner changed")
    require(proof["manifest_sha256"] == epoch_sha and proof["cpu"] == epoch["config"]["cpu"],
            "Segmented manifest changed")
    require(proof["threshold"] == 0.01 and proof["batch_rows"] == 7, "Segment checks changed")
    require(len(proof["batches"]) == len(schedule)//7, "Incomplete isolation batches")
    cpu = f"cpu{proof['cpu']}"
    sibling = f"cpu{proof['sibling_cpu']}"
    require(cpu != sibling, "Expected an independent SMT sibling")
    accepted_busy = accepted_ticks = rejected = 0
    for index, batch_proof in enumerate(proof["batches"]):
        batch = schedule[index*7:index*7+7]
        require(batch_proof["rows"] == [row["key"] for row in batch], "Batch membership changed")
        attempts = batch_proof["attempts"]
        require(1 <= len(attempts) <= 8, "Unexpected attempt count")
        for number, attempt in enumerate(attempts,1):
            relative = Path("segments")/f"{index:02}"/f"{number:02}"
            require(attempt["directory"] == str(relative), "Attempt order changed")
            before, after = attempt["before"],attempt["after"]
            require(before["stage"] == "start" and after["stage"] == "end" and
                    set(before["ticks"]) == set(after["ticks"]) == {cpu,sibling}, "Unexpected interval")
            delta = [b-a for a,b in zip(before["ticks"][sibling],after["ticks"][sibling])]
            ticks = sum(delta)
            require(ticks > 0 and all(n >= 0 for n in delta), "Invalid interval counters")
            busy = ticks - delta[3] - delta[4]
            passed = busy/ticks <= 0.01 and not before["competing"] and not after["competing"]
            require(attempt["passed"] == passed == (number == len(attempts)), "Expected first eligible batch")
            for row in batch:
                row_path = Path(str(row["max_io"]))/row["fixture"]["key"].replace("/", "_")
                trial = matrix/relative/row_path
                driver.capture_or_read_row(trial,row,epoch,epoch_sha)
                if passed:
                    require((trial/"row.json").read_bytes() == (matrix/"rows"/row_path/"row.json").read_bytes(),
                            "Published row differs from the accepted raw attempt")
            if passed:
                accepted_busy += busy
                accepted_ticks += ticks
            else:
                rejected += 1
    fraction = accepted_busy/accepted_ticks
    return {"kind":"fixed-batches", "qualified_batches":len(proof["batches"]), "sibling_cpu":proof["sibling_cpu"],
            "sibling_busy_fraction":fraction, "rejected_batches":rejected}, {"source":fraction}


def replay(root):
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
    focus = {}
    history_as_output = root.name.startswith("history-output")
    for row in schedule:
        directory = matrix / "rows" / str(row["max_io"]) / row["fixture"]["key"].replace("/", "_")
        reports, trials = driver.capture_or_read_row(directory, row, epoch, epoch_sha)
        for report in reports:
            baseline, candidate = report["baseline"], report["candidate"]
            require(baseline["callbacks"] == candidate["callbacks"], "Callback byte or call counts changed")
            require(baseline["retained"] == candidate["retained"], "Retained workspace sizes changed")
            require(not baseline.get("history_as_output", False) and
                    candidate["history_as_output"] == history_as_output, "Unexpected Source history policy")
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
        if row["key"] in ("65536/zstd/x-ray/full/19", "65536/zstd/dickens/65536/3", "65536/zstd/xml/65536/19", "65536/zstd/ooffice/1048576/19"):
            focus[row["key"]] = {
                **row_metrics,
                "candidate_over_baseline": row_metrics["candidate"] / row_metrics["baseline"],
                "candidate_over_reference": row_metrics["candidate"] / row_metrics["reference"],
            }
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

    controls_root = root if (root / "controls").is_dir() else root.parent / "combined"
    override = root / "caller-buffer-replay-directory.txt"
    if override.is_file():
        name = override.read_text().strip()
        require(Path(name).name == name and name not in ("", ".", ".."), "Invalid control directory")
        controls_root = root.parent / name
    replay_controls = load("control_replay", controls_root / "replay-controls.py")
    controls = replay_controls.replay_controls(controls_root, frozen, expected_rows=8, outer_pairs=None)
    control_manifest = json.loads((controls_root / "controls/manifest.json").read_text())
    require(control_manifest["frozen_manifest"]["sha256"] == epoch["frozen_manifest_sha256"],
            "Separately observed controls use different frozen files")
    elf = json.loads((controls_root / "elf-comparison.json").read_text())
    local_elf = json.loads((root / "elf-comparison.json").read_text())
    for role in ("baseline", "candidate"):
        key = f"{role}_sha256"
        require(control_manifest["bindings"][role]["sha256"] == elf[key] == local_elf[key],
                "Control executable identity changed")
    require(elf["program_headers_identical"] and elf["allocated_sections_identical"], "Control load layout changed")
    require(elf["first_different_load_offsets"] == [], "Control load segments changed")
    source_cpu = epoch["config"]["cpu"]
    control_cpu = control_manifest["config"]["cpu"]
    if (matrix / "segments.json").is_file():
        receipt, phases = replay_batches(root, driver, schedule, epoch, epoch_sha)
    else:
        receipt, phases = isolation(root, source_cpu, controls if (root / "controls").is_dir() else None)
    original_phases = dict(phases)
    control_receipt = receipt
    if controls_root != root:
        control_receipt, control_phases = isolation(
            controls_root, control_cpu, controls, has_source=(controls_root / "matrix/manifest.json").is_file(),
        )
        phases["caller-buffer"] = control_phases["caller-buffer"]
    isolated = all(fraction <= 0.01 for fraction in phases.values())

    repeated_row = None
    if (root / "weak-row").is_dir():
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
        "history_as_output": history_as_output,
        "focus_mib_s": focus,
        "weakest_relative_to_libzstd": {
            group: min(rows, key=lambda row: row["candidate_over_reference"])
            for group, rows in reference_rows.items()
        },
        "min_caller_buffer_ratio": min(row["ab"]["throughput_ratio"] for row in controls.values()),
        "control_pairs": {name: row["ab"]["outer_pairs"] for name, row in controls.items()},
        "caller_buffer_pass": all(row["ab"]["throughput_ratio"] >= 0.98 for row in controls.values()),
        "isolation": receipt,
        "phase_sibling_busy_fraction": phases,
        "original_phase_sibling_busy_fraction": original_phases,
        "caller_buffer_directory": controls_root.name,
        "caller_buffer_cpu": control_cpu,
        "caller_buffer_isolation": control_receipt,
        "isolation_qualified": isolated,
        "weak_row_repeat": repeated_row,
    }


if __name__ == "__main__":
    root = Path(sys.argv[1]).resolve()
    epochs = sorted(path for path in root.iterdir() if path.is_dir() and (path / "matrix/manifest.json").is_file())
    if (root / "matrix/manifest.json").is_file():
        epochs.insert(0, root)
    if not epochs:
        raise SystemExit("Missing campaign")
    results = {path.name if path != root else "initial": replay(path) for path in epochs}
    retained = list(results.values())
    for epoch in retained[1:]:
        if epoch["frozen_manifest_sha256"] != retained[0]["frozen_manifest_sha256"]:
            raise SystemExit("Epochs used different frozen fixtures")
        if epoch["source_probe_sha256"]["baseline"] != retained[0]["source_probe_sha256"]["baseline"]:
            raise SystemExit("Epochs used different baseline probes")
    print(json.dumps(results, indent=2))
