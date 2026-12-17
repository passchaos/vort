"""Verify unchanged full IPC values/wires, then retain all five interleaved pairs."""
import csv
import hashlib
import json
import math
import pathlib
import statistics
import subprocess

ROOT = pathlib.Path(__file__).resolve().parent
BINS = {mode: ROOT / mode for mode in ("before", "after")}
READER = pathlib.Path("/tmp/boltha-ipc-lz4-fast.a1yj4C/final/arrow-rs-ipc-compressed-write")
CACHED = pathlib.Path("/tmp/boltha-ipc-zstd-round-20261217/boltha-current")
CODECS = ("zstd", "lz4")
ITERATIONS = 1024
CPU = "15"

def invoke(args, log):
    log.write("$ " + " ".join(map(str, args)) + "\n")
    log.flush()
    result = subprocess.run(list(map(str, args)), text=True, capture_output=True)
    log.write(result.stdout + result.stderr + f"exit_code={result.returncode}\n")
    log.flush()
    result.check_returncode()
    return result.stdout

assert json.loads((ROOT / "verify-inline-fixed-receipt.json").read_text())["exit_code"] == 0
assert json.loads((ROOT / "build-after-inline-fixed-receipt.json").read_text())["exit_code"] == 0
assert all(check["exit_code"] == 0 for check in json.loads((ROOT / "tests-inline-fixed-receipts.json").read_text()))

checks = json.loads((ROOT / "generated-code-inline-fixed-checks.json").read_text())
assert all(value for key,value in checks.items() if key != "after_binary_sha256")
assert hashlib.sha256(BINS["after"].read_bytes()).hexdigest() == checks["after_binary_sha256"]

samples = {(codec, mode): [] for codec in CODECS for mode in BINS}
with (ROOT / "samples.csv").open("w", newline="") as table, (ROOT / "timing.log").open("w") as log:
    output = csv.writer(table, lineterminator="\n")
    output.writerow(["trial", "ordinal", "codec", "mode", "bytes", "iterations", "elapsed_ns", "rows_per_second"])
    ordinal = 0
    for trial in range(1, 6):
        codecs = CODECS if trial % 2 else CODECS[::-1]
        for codec in codecs:
            modes = tuple(BINS)
            if (trial + CODECS.index(codec)) % 2 == 0:
                modes = modes[::-1]
            for mode in modes:
                ordinal += 1
                row = invoke(["taskset", "-c", CPU, BINS[mode], "bench", codec, str(ITERATIONS)], log).strip().split(",")
                reported, size, count, elapsed, throughput = row
                assert reported == "boltha" and int(count) == ITERATIONS, row
                assert int(size) == (ROOT / f"{mode}.{codec}.stream.arrow").stat().st_size, row
                output.writerow([trial, ordinal, codec, mode, size, count, elapsed, throughput])
                table.flush()
                samples[codec, mode].append(int(elapsed))
                print(f"trial={trial} order={ordinal} {codec} {mode} ns={elapsed} rows/s={throughput}", flush=True)

summary = {}
with (ROOT / "paired.csv").open("w", newline="") as table:
    writer = csv.writer(table, lineterminator="\n")
    writer.writerow(["codec", "trial", "before_ns", "after_ns", "before_over_after"])
    for codec in CODECS:
        before = samples[codec, "before"]
        after = samples[codec, "after"]
        ratios = [b / a for b, a in zip(before, after)]
        for trial, b, a, ratio in zip(range(1, 6), before, after, ratios):
            writer.writerow([codec, trial, b, a, ratio])
        logs = [math.log(ratio) for ratio in ratios]
        mean = statistics.mean(logs)
        half_width = 2.7764451051977987 * statistics.stdev(logs) / math.sqrt(5)
        summary[codec] = {
            "bytes": (ROOT / f"after.{codec}.stream.arrow").stat().st_size,
            "before_ns": before, "after_ns": after, "paired_ratios": ratios,
            "geomean_ratio": math.exp(mean),
            "median_time_ratio": statistics.median(before) / statistics.median(after),
            "median_paired_ratio": statistics.median(ratios),
            "paired_log_t_95_ci": [math.exp(mean-half_width), math.exp(mean+half_width)],
            "worst_pair": min(ratios), "wins": sum(ratio > 1 for ratio in ratios),
        }
summary["decision"] = "PASS_PRIMARY_CONTROLS_REQUIRED" if summary["zstd"]["geomean_ratio"] >= 1.03 and summary["zstd"]["paired_log_t_95_ci"][0] > 1.0 and summary["lz4"]["geomean_ratio"] >= 0.98 else "REJECT"
summary["baseline_median_rows_per_second"] = statistics.median([16384 * ITERATIONS * 1000000000 // elapsed for elapsed in samples["zstd", "before"]])
summary["baseline_correspondence_ratio"] = summary["baseline_median_rows_per_second"] / 3503713
summary["baseline_correspondence_pass"] = abs(summary["baseline_correspondence_ratio"] - 1.0) <= 0.15
if not summary["baseline_correspondence_pass"]:
    summary["decision"] = "INCONCLUSIVE_BASELINE_CORRESPONDENCE"
summary["scope"] = "full Boltha IPC stream write; all 5 pairs retained; warmed 256; 1024 timed writes; CPU15"
(ROOT / "summary.json").write_text(json.dumps(summary, indent=2)+"\n")
print(json.dumps(summary, indent=2), flush=True)
