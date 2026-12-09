"""Audit the frozen screen identities, raw pairs, and reported statistics."""
import argparse
import gzip
import hashlib
import json
import math
from pathlib import Path
import random
import statistics


ROOT = Path(__file__).resolve().parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--initial", action="store_true", help="Audit the excluded initial epoch separately")
PREFIX = "initial-" if parser.parse_args().initial else ""
MANIFEST = json.loads(gzip.decompress((ROOT / (PREFIX + "manifest.json.gz")).read_bytes()))
SUMMARY = json.loads((ROOT / (PREFIX + "summary.json")).read_text())
RECORDS = [json.loads(line) for line in gzip.decompress((ROOT / (PREFIX + "raw.jsonl.gz")).read_bytes()).splitlines()]
SCREENS = {}
PMU = {}


def equal(actual, expected):
    assert math.isclose(actual, expected, rel_tol=1e-12, abs_tol=1e-12), (actual, expected)


def validate_report(record, executable):
    report = record["report"]
    provenance = report["provenance"]
    assert provenance["executable_sha256"] == executable
    assert provenance["optimize"] == "ReleaseFast"
    assert provenance["zig_version"] == "0.16.0"
    assert provenance["target_cpu"] == "skylake+pku+sgx"
    assert provenance["cpu_affinity"] == "15"
    assert provenance["benchmark_threads"] == 1
    assert report["codec"] == "zstd"
    assert report["reference_version"] == "1.6.0"
    assert report["reference_paths"] == [MANIFEST["references"]["zstd"]["path"]]
    assert report["rounds"] == 6 and report["warmup"] == 2
    assert len(report["pairs"]) == 6 and len(report["warmup_pairs"]) == 2
    assert [pair["pair_id"] for pair in report["pairs"]] == list(range(2, 8))
    for pair in report["warmup_pairs"] + report["pairs"]:
        assert pair["first"] == ("vort" if pair["pair_id"] % 2 == 0 else "reference")
        assert pair["vort_ns"] > 0 and pair["reference_ns"] > 0
        assert pair["vort_mix"] == pair["reference_mix"]
    for field in ("every_iteration_count", "full_output_per_batch", "guards_per_batch", "input_unchanged_per_batch"):
        assert report["validation"][field]
    for side in ("vort", "reference"):
        equal(statistics.median(pair[side + "_ns"] for pair in report["pairs"]), report["summary"][side + "_median_ns"])
    return report


for record in RECORDS:
    if record["kind"] == "screen":
        variant = record["variant"]
        name = record["name"]
        key = (variant, name)
        assert key not in SCREENS
        SCREENS[key] = record
        label = "base" if name.endswith("-base.json") else "candidate"
        expected = MANIFEST["base_probe_sha256"] if label == "base" else MANIFEST["variants"][variant]["probe_sha256"]
        validate_report(record, expected)
    else:
        assert record["kind"] == "pmu"
        assert record["name"] not in PMU
        PMU[record["name"]] = record

assert len(SCREENS) == 768 and len(PMU) == 10
for variant, config in MANIFEST["variants"].items():
    assert hashlib.sha256((ROOT / (variant + ".patch")).read_bytes()).hexdigest() == config["patch_sha256"]
    rng = random.Random(0x1209)
    for lifecycle in config["lifecycles"]:
        logs, reference_logs = [], []
        for fixture in MANIFEST["fixtures"]:
            key = f"{fixture['name']}-{fixture['size']}-l{fixture['level']}-{lifecycle}"
            row, controls = [], []
            for pair in range(4):
                reports = {}
                for label in ("base", "candidate"):
                    record = SCREENS[variant, f"{key}-p{pair}-{label}.json"]
                    report = record["report"]
                    assert report["input_sha256"] == fixture["input_sha256"]
                    assert report["encoded_sha256"] == fixture["encoded_sha256"]
                    assert report["input_bytes"] == fixture["input_bytes"]
                    assert report["encoded_bytes"] == fixture["encoded_bytes"]
                    assert report["lifecycle"] == lifecycle
                    assert report["iterations"] == (100 if fixture["size"] == "65536" else 20)
                    assert record["argv"][:3] == ["taskset", "-c", "15"]
                    reports[label] = report["summary"]
                row.append(math.log(reports["base"]["vort_median_ns"] / reports["candidate"]["vort_median_ns"]))
                controls.append(math.log(reports["base"]["reference_median_ns"] / reports["candidate"]["reference_median_ns"]))
            logs.append(row)
            reference_logs.append(controls)
        observed = SUMMARY["candidates"][variant]["groups"][lifecycle]
        equal(math.exp(statistics.mean(statistics.mean(row) for row in logs)), observed["speedup_geomean"])
        equal(min(math.exp(statistics.mean(row)) for row in logs), observed["min_row"])
        equal(math.exp(statistics.mean(statistics.mean(row) for row in reference_logs)), observed["reference_drift"])
        bootstrap = sorted(math.exp(statistics.mean(statistics.mean(rng.choices(row, k=len(row))) for row in logs)) for _ in range(5000))
        equal(bootstrap[125], observed["ci95"][0])
        equal(bootstrap[4875], observed["ci95"][1])

for row in SUMMARY["pmu"]["rows"]:
    name = f"{row['label']}-{row['name']}-l{row['level']}.json"
    expected = MANIFEST["base_probe_sha256"] if row["label"] == "base" else MANIFEST["variants"][row["label"]]["probe_sha256"]
    report = validate_report(PMU[name], expected)
    assert report["iterations"] == 300 and report["lifecycle"] == "cold"
    assert not report["pmu"]["reference_counted"] and not report["pmu"]["scaled"]
    for pair in report["pairs"]:
        counters = pair["vort_counters"]
        assert counters["time_enabled"] == counters["time_running"] > 0
    for field in ("cycles", "instructions", "third_event"):
        equal(statistics.median(pair["vort_counters"][field] / report["iterations"] for pair in report["pairs"]), row[field])

print("Verified 768 screen reports, 10 PMU reports, fixture/probe identities, and paired statistics.")
