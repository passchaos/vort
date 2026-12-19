"""Measure identical wires on alternating processes and paired implementation batches."""
import argparse
import gzip
import hashlib
import json
import os
from pathlib import Path
import random
import statistics as st
import subprocess
import time


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def percentile(values, p):
    values = sorted(values)
    return values[round(p * (len(values) - 1))]


def cpu_ticks():
    # Linux /proc/stat user, nice, system, idle, iowait, irq, softirq, steal.
    with open("/proc/stat") as stats:
        return {f[0]: list(map(int, f[1:9])) for line in stats
                if (f := line.split()) and f[0] in {"cpu7", "cpu15"}}


parser = argparse.ArgumentParser()
parser.add_argument("baseline", type=Path)
parser.add_argument("candidate", type=Path)
parser.add_argument("fixtures", type=Path)
parser.add_argument("reference", type=Path)
parser.add_argument("out", type=Path)
parser.add_argument("--pairs", type=int, default=8)
args = parser.parse_args()
assert os.sched_getaffinity(0) == {7}, "timing requires exactly CPU 7"
args.out.mkdir(parents=True, exist_ok=True)
bins = {"B": args.baseline.resolve(), "C": args.candidate.resolve()}
identities = {key: sha256(path) for key, path in bins.items()}
identities["reference"] = sha256(args.reference)
fixtures = json.loads((args.fixtures / "fixtures.json").read_text())
rows = {}
reports = []
row_keys = [(name, life) for name in fixtures for life in ["cold", "prepared"]]
for pair in range(args.pairs):
    order = row_keys if pair % 2 == 0 else list(reversed(row_keys))
    for name, life in order:
        row = rows.setdefault((name, life), [])
        child = {}
        for side in ("BC" if (pair + row_keys.index((name, life))) % 2 == 0 else "CB"):
            iterations = 100000 if name == "outer-raw" else 6000
            cmd = [str(bins[side]), "--codec", "zstd", "--input", str(args.fixtures / (name + ".plain")),
                   "--encoded-input", str(args.fixtures / (name + ".zst")), "--iterations", str(iterations),
                   "--rounds", "8", "--warmup", "2", "--lifecycle", life, "--reference", str(args.reference)]
            ticks = cpu_ticks()
            start = time.monotonic_ns()
            r = json.loads(subprocess.check_output(cmd))
            elapsed_ns = time.monotonic_ns() - start
            delta = {cpu: [end - begin for begin, end in zip(ticks[cpu], after)]
                     for cpu, after in cpu_ticks().items()}
            assert (r["reference_version"], r["encoded_sha256"], r["input_sha256"]) == (
                "1.6.0", fixtures[name]["wire_sha256"], fixtures[name]["plain_sha256"])
            assert len(r["pairs"]) == 8 and all(s["vort_mix"] == s["reference_mix"] for s in r["pairs"])
            assert r["vort_api"].startswith("NativeFrameDecoder")
            reports.append(dict(process_pair=pair, row=name, side=side, elapsed_ns=elapsed_ns, cpu_ticks=delta, report=r))
            samples = r["pairs"]
            child[side] = (st.median(s["vort_ns"] / iterations for s in samples),
                           st.median(s["reference_ns"] / iterations for s in samples),
                           st.median(s["reference_ns"] / s["vort_ns"] for s in samples))
        row.append(child)
    print(f"finished {pair+1}/{args.pairs} process pairs", flush=True)
    with gzip.open(args.out / "raw.jsonl.gz", "wt") as f:
        for report in reports:
            f.write(json.dumps(report, separators=(",", ":")) + "\n")

results = {}
rng = random.Random(20261219)
for (name, life), children in rows.items():
    direct = [c["B"][0] / c["C"][0] for c in children]
    normalized = [c["C"][2] / c["B"][2] for c in children]
    result = {key: st.median(c[side][i] for c in children)
              for key, side, i in [("baseline_ns", "B", 0), ("candidate_ns", "C", 0),
                                   ("reference_ns", "C", 1), ("candidate_over_reference", "C", 2)]}
    result["candidate_over_baseline"] = st.geometric_mean(direct)
    result["normalized"] = st.geometric_mean(normalized)
    result["paired_ratios"] = direct
    result["normalized_ratios"] = normalized
    results[name + "." + life] = result

target = [results[row + ".cold"]["paired_ratios"] for row in ("rle-zero", "raw-zero")]
# Resample paired child-process rounds jointly, with equal weight for each target wire.
geomeans = [st.geometric_mean(s) for s in zip(*target)]
draws = [st.geometric_mean(rng.choices(geomeans, k=len(geomeans))) for _ in range(10000)]
summary = dict(binaries=identities, target_geomean=st.geometric_mean(geomeans),
               target_ci95=[percentile(draws, 0.025), percentile(draws, 0.975)], rows=results)
(args.out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
