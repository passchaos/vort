"""Verify and rebuild the cached-word Source decode A/B from raw samples."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import sys
import tempfile


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def replay(root):
    driver = load("callback_ab", root / "run-callback-ab.py")
    from evidence import require
    from fixtures import sha256

    matrix = root / "matrix"
    manifest = matrix / "manifest.json"
    frozen_path = matrix / "frozen-manifest.json"
    epoch = json.loads(manifest.read_text())
    epoch_sha = sha256(manifest)
    frozen = json.loads(frozen_path.read_text())
    require(sha256(frozen_path) == epoch["frozen_manifest_sha256"], "Frozen fixture identity drift")
    require(sha256(root / "run-callback-ab.py") == epoch["driver_sha256"], "Driver identity drift")
    for name, digest in epoch["helper_sha256"].items():
        require(sha256(driver.decode_tools / name) == digest, "Use the frozen revision's tools/decode helpers")
    fixtures, reference = driver.frozen_fixtures(frozen)
    require(reference == epoch["reference"], "Reference identity drift")
    schedule = driver.schedule(fixtures)
    expected_summary = json.loads((matrix / "summary.json").read_text())
    limit = expected_summary["completed_rows"]
    require(limit in (24, 84), "Wrong recorded matrix size")
    completed = []
    for row in schedule[:limit]:
        directory = matrix / "rows" / str(row["max_io"]) / row["fixture"]["key"].replace("/", "_")
        reports, trials = driver.capture_or_read_row(directory, row, epoch, epoch_sha)
        for report in reports:
            base, candidate = report["baseline"], report["candidate"]
            require(base["callbacks"] == candidate["callbacks"], "Callback progress changed")
            require(base["retained"] == candidate["retained"], "Retained capacities changed")
        completed.append((row, reports, trials))
    require(len(list((matrix / "rows").glob("*/*/row.json"))) == limit, "Unexpected recorded rows")
    with tempfile.TemporaryDirectory(prefix="vort-word-replay-") as temporary:
        output = Path(temporary)
        with contextlib.redirect_stdout(io.StringIO()):
            driver.publish(output, schedule, completed, epoch_sha)
        rebuilt = json.loads((output / "summary.json").read_text())
        expected_summary.pop("driver_argv")
        rebuilt.pop("driver_argv")
        require(expected_summary == rebuilt, "Callback summary does not match raw rows")
        require((matrix / "matrix.csv").read_bytes() == (output / "matrix.csv").read_bytes(),
                "Callback CSV does not match raw rows")
    phases = [("pilot", range(1, 25))]
    controls = None
    if limit == 84:
        phases.append(("full", range(25, 85)))
        control_replay = load("control_replay", root / "replay-controls.py")
        controls = control_replay.replay_controls(root, frozen, expected_rows=8, outer_pairs=None)
        with tempfile.TemporaryDirectory(prefix="vort-word-pilot-replay-") as temporary:
            output = Path(temporary)
            with contextlib.redirect_stdout(io.StringIO()):
                driver.publish(output, schedule, completed[:24], epoch_sha)
            recorded = json.loads((root / "pilot/summary.json").read_text())
            replayed = json.loads((output / "summary.json").read_text())
            recorded.pop("driver_argv")
            replayed.pop("driver_argv")
            require(recorded == replayed, "Pilot summary does not match raw rows")
    for phase, numbers in phases:
        receipt = root / phase
        expected = ["callback:start", *(f"callback:{i}/84" for i in numbers), "callback:end"]
        if phase == "full":
            expected.extend(["oneshot:start", *(f"oneshot:{key}" for key in controls), "oneshot:end"])
        stages = [json.loads(line) for line in (receipt / "isolation.jsonl").read_text().splitlines()]
        require([stage["stage"] for stage in stages] == expected, "Incomplete isolation checks")
        paused = json.loads((receipt / "pause-groups.json").read_text())["paused"]
        resumed = json.loads((receipt / "resume-groups.json").read_text())["groups"]
        require(all(stage["pids"] == sorted(map(int, paused)) for stage in stages), "Paused process identity changed")
        require(set(resumed) == {entry["group"] for entry in paused.values()}, "Paused groups were not resumed")
        require(json.loads((receipt / "callback-exit.json").read_text())["exit_code"] == 0, "A/B phase failed")
        if phase == "full":
            require(json.loads((receipt / "oneshot-exit.json").read_text())["exit_code"] == 0, "Control phase failed")
    print(f"Verified {limit} callback rows and {4 * limit} child reports in {root}")
    if controls:
        print("Verified 8 caller-buffer controls and 216 child reports")


if __name__ == "__main__":
    replay(Path(sys.argv[1]).resolve())
