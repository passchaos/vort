"""Verify every child and replay the native active-entry copy screen."""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path, PurePosixPath
import statistics
import sys
import tarfile
import tempfile


def read(path):
    return json.loads(path.read_bytes())


def replay(root):
    sys.path.insert(0, str(root / "tools/decode"))
    from evidence import bootstrap_log_mean, validate_report
    from matrix import arguments, least_delayed_child, task_id

    frozen = read(root / "native-frozen.json")
    candidate = read(root / "candidate.json")
    assert hashlib.sha256((root / "source.patch").read_bytes()).hexdigest() == candidate["source_patch_sha256"]
    source = candidate["source"]
    assert hashlib.sha256(json.dumps(source["sha256"], sort_keys=True).encode()).hexdigest() == source["digest"]
    keys = {"nci-64k-prepared": "zstd_nci_65536_19_prepared",
            "osdb-64k-prepared": "zstd_osdb_65536_19_prepared",
            "mozilla-64k-prepared": "zstd_mozilla_65536_19_prepared",
            "nci-64k-cold": "zstd_nci_65536_19_cold",
            "x-ray-64k-prepared": "zstd_x-ray_65536_3_prepared",
            "mozilla-full-prepared": "zstd_mozilla_full_3_prepared"}
    tasks = {task_id(task): task for task in frozen["tasks"]}
    screen = read(root / "merged-screen.json")
    assert set(screen) == set(keys)
    selected = {}
    for name, status in screen.items():
        task = tasks[keys[name]]
        assert status["qualified"] in status["attempts"]
        qualified = []
        for label in status["attempts"]:
            assert (root / (label + ".exit")).read_text().strip() == "0"
            folder = root / label
            recorded = read(folder / "summary.json")
            probes = recorded["probes"]
            assert probes["base"]["sha256"] == frozen["probe_sha256"]
            assert probes["trial"]["sha256"] == candidate["executable_sha256"]
            pairs, strata = [], []
            expected_files = set()
            for outer in range(8):
                order = ["base", "trial"] if outer % 2 == 0 else ["trial", "base"]
                controls, times = {}, {}
                for role in order:
                    children = []
                    cfg = frozen["config"] | {"cpu": recorded["cpu"]}
                    for child in range(3):
                        filename = f"pair{outer}-{role}-{child}.json"
                        expected_files.add(filename)
                        raw = read(folder / filename)
                        argv = ["taskset", "-c", str(recorded["cpu"])] + arguments(
                            probes[role]["path"], task, frozen["references"], cfg)
                        assert raw["argv"] == argv
                        validate_report(raw["probe"], task,
                            frozen | {"config": cfg, "probe_sha256": probes[role]["sha256"]},
                            verify_files=False)
                        children.append(raw["probe"])
                    choice = least_delayed_child(children)
                    controls[role] = children[choice]
                    times[role] = {"selected": choice,
                                   "vort_median_ns": [c["summary"]["vort_median_ns"] for c in children]}
                inner = []
                for base, trial in zip(controls["base"]["pairs"], controls["trial"]["pairs"], strict=True):
                    assert base["first"] == trial["first"]
                    inner.append({"first": base["first"], "vort_ns": trial["vort_ns"],
                                  "reference_ns": base["vort_ns"]})
                strata.append({"pairs": inner})
                base, trial = controls["base"]["summary"], controls["trial"]["summary"]
                pairs.append({"order": order, "child_times": times,
                              "candidate_over_baseline": base["vort_median_ns"] / trial["vort_median_ns"],
                              "co_timed_libzstd": base["reference_median_ns"] / trial["reference_median_ns"]})
            assert {p.name for p in folder.glob("pair*.json")} == expected_files
            assert recorded["paired"] == pairs
            assert recorded["geomean_median_ratio"] == math.exp(statistics.mean(
                math.log(p["candidate_over_baseline"]) for p in pairs))
            assert recorded["reference_ratio"] == math.exp(statistics.mean(
                math.log(p["co_timed_libzstd"]) for p in pairs))
            assert recorded["bootstrap"] == bootstrap_log_mean(strata, seed=0x20261214, resamples=2000)
            isolation = read(root / (label + "-isolation.json"))
            assert set(isolation["initial"]) == set(isolation["paused"])
            assert all(v[0] in "TtZ" for v in isolation["paused"].values())
            assert all(v[0] not in "Tt" for v in isolation["resumed"].values())
            assert isolation["exit"] == 0
            if recorded["sibling_busy"] <= .01:
                qualified.append(label)
            if label == status["qualified"]:
                selected[name] = {"attempt": label,
                    "candidate_over_baseline": recorded["geomean_median_ratio"],
                    "co_timed_reference_ratio": recorded["reference_ratio"],
                    "paired_bootstrap": recorded["bootstrap"], "cpu": recorded["cpu"],
                    "sibling": recorded["sibling"], "sibling_busy": recorded["sibling_busy"]}
        assert status["qualified"] in qualified
    targets = ["nci-64k-cold", "nci-64k-prepared", "osdb-64k-prepared"]
    controls = ["mozilla-64k-prepared", "x-ray-64k-prepared", "mozilla-full-prepared"]
    def geom(names):
        return math.exp(statistics.mean(math.log(selected[name]["candidate_over_baseline"]) for name in names))
    result = {"complete": True, "adopted": False, "reason": "independent x-ray control is below 0.98x", "target_geomean": geom(targets),
              "control_geomean": geom(controls), "rows": selected,
              "targets": targets, "controls": controls}
    assert result == read(root / "aggregate.json")
    assert (root / "kernels.exit").read_text().strip() == "0"
    assert "12/12 tests passed" in (root / "kernels.log").read_text()
    assert (root / "medium.exit").read_text().strip() == "0"
    assert "13/13 tests passed" in (root / "medium.log").read_text()
    assert (root / "build.exit").read_text().strip() == "0"
    assert (root / "pilot.exit").read_text().strip() == "2"
    assert (root / "retime.exit").read_text().strip() == "0"
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--check", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="vort-active-cache-replay-") as name:
        root = Path(name)
        with tarfile.open(args.archive) as archive:
            for member in archive:
                path = PurePosixPath(member.name)
                assert member.isfile() and not path.is_absolute() and ".." not in path.parts
                target = root.joinpath(*path.parts)
                assert not target.exists()
                target.parent.mkdir(parents=True, exist_ok=True)
                with archive.extractfile(member) as source:
                    target.write_bytes(source.read())
        result = replay(root)
    if args.check:
        assert result == read(args.check)
    print(json.dumps({"targets": result["target_geomean"], "controls": result["control_geomean"],
                      "adopted": False}, indent=2))


if __name__ == "__main__":
    main()
