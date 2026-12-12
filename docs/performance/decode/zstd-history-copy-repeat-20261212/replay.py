"""Rebuild the paired callback and fixed-path control reports offline."""
import importlib.util
import json
from pathlib import Path
import sys


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def replay_controls(root, frozen, expected_rows, outer_pairs):
    del outer_pairs  # The new schedule has more independent process pairs.
    from evidence import require, validate_manifest, validate_report
    from fixtures import sha256
    from matrix import arguments, task_id

    driver = load("fixed_path_controls", root / "run-controls.py")
    control = root / "controls"
    manifest = json.loads((control / "manifest.json").read_text())
    summary = json.loads((control / "summary.json").read_text())
    status = json.loads((control / "status.json").read_text())
    frozen_path = root / "matrix/frozen-manifest.json"
    require(manifest["frozen_manifest"]["sha256"] == sha256(frozen_path), "Control fixture manifest changed")
    validate_manifest(frozen)
    require(manifest["schedule"] == driver.schedule(), "Fixed control schedule changed")
    require(len(manifest["rows"]) == expected_rows, "Incomplete caller-buffer controls")
    tasks = {task_id(task): task for task in frozen["tasks"]}
    references = frozen["references"]
    require(manifest["references"] == references, "Control references changed")
    raw_pairs = iter((control / "pairs.jsonl").read_text().splitlines())
    seen = set()
    measurements = {}
    for key, attempts in manifest["schedule"].items():
        setup = manifest["rows"][key]
        task = tasks[key]
        require(setup["task"] == task, "Control task changed")
        argv = arguments(Path(manifest["alias"]), task, references, manifest["config"])
        env = driver.child_environment(task["fixture"]["codec"], references)
        require(setup["argv"] == argv and setup["env"] == env, "Control command or environment changed")
        by_comparison = {"ab": [], "aa": []}
        for attempt in attempts:
            pair = json.loads(next(raw_pairs))
            comparison = attempt["comparison"]
            require(pair["row"] == key and all(pair[k] == v for k, v in attempt.items()),
                    "Control process order changed")
            reports = {}
            for slot in attempt["order"]:
                role = "candidate" if comparison == "ab" and slot == "B" else "baseline"
                binding = manifest["bindings"][role]
                stem = f"{key}.{attempt['block']:02}.{comparison}.{slot}"
                relative = f"children/{stem}.json"
                require(pair["children"][slot] == {"binding": role, "record": relative},
                        "Control process binding changed")
                require(relative not in seen, "Duplicate control process")
                seen.add(relative)
                child = json.loads((control / relative).read_text())
                require(child["returncode"] == 0 and child["executable_sha256"] == binding["sha256"] and
                        child["alias_target"] == binding["path"], "Control child failed or changed")
                require(child["execve_filename"] == manifest["alias"] and
                        child["expected_at_execfn"] == manifest["alias"] and child["argv"] == argv and
                        child["env"] == env and child["cwd"] == manifest["cwd"], "Child launch context changed")
                require(child["raw_stdout"] == f"{stem}.stdout.json" and child["raw_stderr"] == f"{stem}.stderr",
                        "Control child raw file changed")
                require((control / "children" / child["raw_stderr"]).is_file(), "Child stderr missing")
                report = json.loads((control / "children" / child["raw_stdout"]).read_text())
                reports[slot] = validate_report(report, task, {
                    **frozen,
                    "config": manifest["config"],
                    "probe_sha256": binding["sha256"],
                }, verify_files=False)
                require(report["provenance"]["command"] == driver.command_provenance(argv),
                        "Actual control child arguments changed")
            for label in ("vort", "reference"):
                timings, ratio = driver.pair_timings(reports, f"{label}_ns")
                require(pair[f"{label}_ns"] == timings and pair[f"{label}_log_ratio"] == ratio,
                        "Control ratio does not match raw timings")
            by_comparison[comparison].append(pair)
        measurements[key] = by_comparison
    require(next(raw_pairs, None) is None, "Extra control process pair")
    require(status["complete"] and status["exit_code"] == 0 and
            status["completed_children"] == len(seen) == 216, "Control process inventory incomplete")
    require(driver.summarize(measurements) == summary, "Control statistics differ")
    return summary["rows"]


if __name__ == "__main__":
    prior = load("previous_replay", Path("docs/performance/decode/zstd-history-copy-20261212/replay.py"))
    prior.replay_controls = replay_controls
    prior.replay(Path(sys.argv[1]).resolve())
