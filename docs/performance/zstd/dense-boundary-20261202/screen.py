#!/usr/bin/env python3
"""Interleaved whole-call dense-boundary screen with exact fixture/reference validation."""
import argparse
import json
import math
from pathlib import Path
import random
import statistics
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(ROOT / "tools/decode"))
from evidence import validate_report
from matrix import environment, source_state
from fixtures import sha256

KEYS = [
    "zstd/mozilla/1048576/3", "zstd/mozilla/1048576/19",
    "zstd/mozilla/65536/3", "zstd/nci/1048576/3",
    "zstd/sao/1048576/3", "zstd/ooffice/1048576/3",
    "zstd/xml/65536/3", "zstd/dickens/65536/19",
    "zstd/mozilla/full/3",
]


def write_json(path, value):
    temporary = path.with_suffix(path.suffix + ".tmp")
    temporary.write_text(json.dumps(value, indent=2) + "\n")
    temporary.replace(path)


def interval(pairs, seed):
    rng = random.Random(seed)
    strata = [[p["log_speedup"] for p in pairs if p["order"][0] == order]
              for order in ("baseline", "candidate")]
    means = sorted(statistics.mean([value for group in strata
                                   for value in rng.choices(group, k=len(group))]) for _ in range(10000))
    return [math.exp(means[249]), math.exp(means[9749])]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--candidate", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--pairs", type=int, default=6)
    args = parser.parse_args()
    if args.pairs < 4 or args.pairs % 2:
        raise ValueError("Require at least four balanced external pairs")
    args.output.mkdir(parents=True, exist_ok=False)
    frozen = json.loads(args.manifest.read_text())
    fixtures = {f["key"]: f for f in frozen["fixtures"]}
    reference = frozen["references"]["zstd"]
    for path, expected in reference["file_sha256"].items():
        assert sha256(path) == expected, path
    probes = {"baseline": args.baseline.resolve(), "candidate": args.candidate.resolve()}
    probe_hashes = {key: sha256(path) for key, path in probes.items()}
    snapshot = source_state()
    manifest = {
        "schema": "vort.zstd.dense-boundary-screen.v1", "status": "running",
        "performance_acceptance": False, "source": snapshot, "environment": environment(15),
        "fixture_manifest_sha256": sha256(args.manifest), "probe_sha256": probe_hashes,
        "references": frozen["references"], "config": {"cpu": 15, "rounds": 2, "warmup": 2,
                                                       "target_cpu": frozen["config"]["target_cpu"]},
        "external_pairs": args.pairs, "rows": [],
        "declared_target": "Mozilla 1 MiB L3 whole-call cold and prepared",
        "gate": {"target_geomean_min": 1.03, "target_ci_lower_min": 1.0,
                 "known_weak_row_min": 1.20, "control_floor": 0.98,
                 "dedicated_host_required": True},
    }
    checkpoint = args.output / "receipt.json"
    write_json(checkpoint, manifest)
    for row_index, key in enumerate(KEYS):
        fixture = fixtures[key]
        for path_key, hash_key in (("input_path", "input_sha256"), ("encoded_input_path", "encoded_sha256")):
            assert sha256(fixture[path_key]) == fixture[hash_key]
        iterations = max(2, (128 * 1024 * 1024) // fixture["input_bytes"])
        if key == "zstd/mozilla/1048576/3":
            iterations = 512
        for lifecycle in ("cold", "prepared"):
            row = {"fixture": fixture, "lifecycle": lifecycle, "iterations": iterations, "pairs": []}
            tag = key.replace("/", "_") + "_" + lifecycle
            for pair_id in range(args.pairs):
                order = ("baseline", "candidate") if pair_id % 2 == 0 else ("candidate", "baseline")
                pair = {"pair_id": pair_id, "order": list(order), "observations": {}}
                for variant in order:
                    name = f"{tag}_{pair_id}_{variant}"
                    output = args.output / (name + ".json")
                    command = ["taskset", "-c", "15", str(probes[variant]), "--codec", "zstd",
                               "--input", fixture["input_path"], "--encoded-input", fixture["encoded_input_path"],
                               "--iterations", str(iterations), "--rounds", "2", "--warmup", "2",
                               "--lifecycle", lifecycle, "--reference", reference["path"], "--output", str(output)]
                    with (args.output / (name + ".stdout")).open("wb") as stdout, (args.output / (name + ".stderr")).open("wb") as stderr:
                        result = subprocess.run(command, cwd=ROOT, stdout=stdout, stderr=stderr, timeout=180)
                    if result.returncode:
                        raise ValueError(f"Failed {name}: {result.returncode}")
                    report = json.loads(output.read_text())
                    context = {**manifest, "probe_sha256": probe_hashes[variant]}
                    validate_report(report, {"fixture": fixture, "lifecycle": lifecycle, "iterations": iterations}, context)
                    assert report["provenance"]["cpu_affinity"] == "15"
                    times = [p["vort_ns"] for p in report["pairs"]]
                    pair["observations"][variant] = {"command": command, "exit_code": result.returncode,
                         "report_sha256": sha256(output), "vort_ns": times,
                         "mean_log_ns": statistics.mean(math.log(t) for t in times)}
                pair["log_speedup"] = pair["observations"]["baseline"]["mean_log_ns"] - pair["observations"]["candidate"]["mean_log_ns"]
                row["pairs"].append(pair)
            logs = [p["log_speedup"] for p in row["pairs"]]
            row["geometric_speedup"] = math.exp(statistics.mean(logs))
            row["median_speedup"] = math.exp(statistics.median(logs))
            row["paired_bootstrap_95"] = interval(row["pairs"], 0x20261201 + 2 * row_index + (lifecycle == "prepared"))
            manifest["rows"].append(row)
            write_json(checkpoint, manifest)
            print(f"{tag}: {row['geometric_speedup']:.5f}x ci={row['paired_bootstrap_95']}", flush=True)
    assert source_state() == snapshot, "Source changed during sampling"
    assert {key: sha256(path) for key, path in probes.items()} == probe_hashes
    for path, expected in reference["file_sha256"].items():
        assert sha256(path) == expected
    targets = [row for row in manifest["rows"] if row["fixture"]["key"] == KEYS[0]]
    controls = [row for row in manifest["rows"] if row not in targets]
    manifest["target_geomean"] = math.exp(statistics.mean(math.log(row["geometric_speedup"]) for row in targets))
    manifest["target_weakest"] = min(row["geometric_speedup"] for row in targets)
    manifest["controls_below_floor"] = [row["fixture"]["key"] + "/" + row["lifecycle"]
                                        for row in controls if row["geometric_speedup"] < 0.98]
    manifest["status"] = "complete"
    write_json(checkpoint, manifest)
    print("zstd_retention_screen=complete rows=18 acceptance=false", flush=True)


if __name__ == "__main__":
    main()
