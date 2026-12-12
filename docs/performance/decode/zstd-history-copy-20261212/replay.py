"""Validate an extracted Zstd history-copy archive without running its probes."""
import contextlib
import importlib.util
import io
import json
import math
from pathlib import Path
import statistics
import sys
import tempfile


def replay(root, confirmation=None):
    spec = importlib.util.spec_from_file_location("callback_ab", root / "run-callback-ab.py")
    driver = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(driver)
    from evidence import require
    from fixtures import sha256

    matrix = root / "matrix"
    manifest = matrix / "manifest.json"
    frozen_path = matrix / "frozen-manifest.json"
    epoch = json.loads(manifest.read_text())
    frozen = json.loads(frozen_path.read_text())
    require(sha256(frozen_path) == epoch["frozen_manifest_sha256"], "Frozen fixture identity drift")
    require(sha256(root / "run-callback-ab.py") == epoch["driver_sha256"], "Driver identity drift")
    for name, digest in epoch["helper_sha256"].items():
        require(sha256(driver.decode_tools / name) == digest, "Use the frozen revision's helpers")
    fixtures, reference = driver.frozen_fixtures(frozen)
    require(reference == epoch["reference"], "Reference identity drift")
    rows = driver.schedule(fixtures)
    completed = []
    for row in rows:
        directory = matrix / "rows" / str(row["max_io"]) / row["fixture"]["key"].replace("/", "_")
        reports, trials = driver.capture_or_read_row(directory, row, epoch, sha256(manifest))
        for paired_reports in reports:
            before, after = paired_reports["baseline"], paired_reports["candidate"]
            require(before["callbacks"] == after["callbacks"], "Callback progress changed")
            require(before["retained"] == after["retained"], "Retained capacities changed")
        completed.append((row, reports, trials))
    summary_bytes = (matrix / "summary.json").read_bytes()
    csv_bytes = (matrix / "matrix.csv").read_bytes()
    with tempfile.TemporaryDirectory(prefix="vort-history-replay-") as temporary:
        rebuilt = Path(temporary)
        with contextlib.redirect_stdout(io.StringIO()):
            driver.publish(rebuilt, rows, completed, sha256(manifest))
        original, replayed = map(json.loads, (summary_bytes, (rebuilt / "summary.json").read_bytes()))
        require(original["complete"] and original["completed_rows"] == len(rows) == 84, "Incomplete callback rows")
        original.pop("driver_argv")
        replayed.pop("driver_argv")
        require(original == replayed and csv_bytes == (rebuilt / "matrix.csv").read_bytes(), "Callback statistics differ")

    controls = replay_controls(root, frozen, expected_rows=8, outer_pairs=2)
    check_isolation(root, [("callback", [f"{i}/84" for i in range(1, 85)]), ("oneshot", list(controls))])
    print(f"Verified 84 callback rows and 8 caller-buffer controls in {root}")
    if confirmation is not None:
        confirmed = replay_controls(confirmation, frozen, expected_rows=1, outer_pairs=4)
        check_isolation(confirmation, [("oneshot", list(confirmed))])
        print(f"Verified 4 extra caller-buffer pairs in {confirmation}")


def replay_controls(root, frozen, expected_rows, outer_pairs):
    from evidence import require, validate_report
    from matrix import task_id

    control = root / "one-shot-control"
    controls = json.loads((control / "summary.json").read_text())
    bindings = json.loads((control / "bindings.json").read_text())
    tasks = {task_id(task): task for task in frozen["tasks"]}
    require(len(controls["rows"]) == expected_rows, "Incomplete caller-buffer controls")
    ratios = {}
    for name in controls["rows"]:
        timings = []
        for index in range(outer_pairs):
            pair = {}
            for side, binding in bindings.items():
                stem = control / f"{name}.{index}.{side}.stdout.json"
                manifest_for_probe = {**frozen, "probe_sha256": binding["sha256"]}
                probe = validate_report(json.loads(stem.read_text()), tasks[name], manifest_for_probe, verify_files=False)
                pair[side] = probe["pairs"]
            timings.extend(math.log(base["vort_ns"] / candidate["vort_ns"])
                           for base, candidate in zip(pair["base"], pair["candidate"]))
        ratios[name] = math.exp(statistics.mean(timings))
    require(ratios == controls["rows"] and min(ratios.values()) == controls["minimum"], "Control statistics differ")
    require(controls["pass"] == (controls["minimum"] >= controls["floor"] == 0.98), "Control floor differs")
    return ratios


def check_isolation(root, phases):
    from evidence import require

    stages = [json.loads(line) for line in (root / "isolation.jsonl").read_text().splitlines()]
    expected_stages = [f"{phase}:{key}" for phase, keys in phases for key in ("start", *keys, "end")]
    require([stage["stage"] for stage in stages] == expected_stages, "Incomplete isolation checkpoints")
    paused = json.loads((root / "pause-groups.json").read_text())["paused"]
    require(all(stage["pids"] == sorted(map(int, paused)) for stage in stages), "Paused process identities changed")
    resumed = json.loads((root / "resume-groups.json").read_text())["groups"]
    require(set(resumed) == {process["group"] for process in paused.values()}, "Paused groups were not resumed")
    for phase, _keys in phases:
        require(json.loads((root / f"{phase}-exit.json").read_text())["exit_code"] == 0, "Benchmark phase failed")


if __name__ == "__main__":
    replay(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else None)
