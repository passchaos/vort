#!/usr/bin/env python3
"""Paired A/B driver for the Vort deflate ladder harness.

Both binaries are the same harness built from two source trees, so the only
difference is library code. Each round runs base then candidate on the same
(case, level) row, alternating which one goes first, and the row ratio is the
median of the per-round `base_ns / cand_ns` pairs. That keeps both sides inside
the same machine-load window instead of comparing two separate sessions.

usage: compare.py --base PATH --cand PATH --input IMG[,IMG...] --levels 1-9
                   [--repeat N] [--rounds N] [--csv OUT] [--pin CPU]

Every row also reports the encoded byte counts and SHA-256 of both sides so a
ratio is never accepted from a tree that changed the wire.
"""
import argparse
import csv
import io
import json
import os
import statistics
import subprocess
import sys

FIELDS = [
    "case", "variant", "input_bytes", "level", "lifecycle", "encoded_bytes",
    "sha256", "repeats", "distinct_outputs", "min_ns", "median_ns", "max_ns",
    "decoded_ok", "matches_reference_lifecycle",
]


def run(binary, inputs, levels, repeat, warmup, pin):
    cmd = [binary]
    for path in inputs:
        cmd += ["--input", path]
    cmd += ["--levels", levels, "--repeat", str(repeat), "--warmup", str(warmup),
            "--mode", "fresh", "--no-decode"]
    if pin is not None:
        cmd = ["taskset", "-c", str(pin)] + cmd
    out = subprocess.run(cmd, capture_output=True, text=True, check=True).stdout
    rows = {}
    for row in csv.DictReader(io.StringIO(out)):
        rows[(row["case"], int(row["level"]))] = row
    return rows


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", required=True)
    ap.add_argument("--cand", required=True)
    ap.add_argument("--input", required=True)
    ap.add_argument("--levels", default="1,2,3,4,5,6,7,8,9")
    ap.add_argument("--repeat", type=int, default=3)
    ap.add_argument("--warmup", type=int, default=1)
    ap.add_argument("--rounds", type=int, default=3)
    ap.add_argument("--pin", type=int, default=12)
    ap.add_argument("--csv", default=None)
    args = ap.parse_args()

    inputs = args.input.split(",")
    base_first = True
    pairs = {}
    for round_index in range(args.rounds):
        order = [("base", args.base), ("cand", args.cand)]
        if not base_first:
            order.reverse()
        base_first = not base_first
        for role, binary in order:
            rows = run(binary, inputs, args.levels, args.repeat, args.warmup, args.pin)
            for key, row in rows.items():
                slot = pairs.setdefault(key, {"base": [], "cand": []})
                slot[role].append(row)

    print(f"{'case':<22}{'lvl':>4}{'base_B':>9}{'cand_B':>9}{'d%':>8}{'base_us':>10}{'cand_us':>10}{'ratio':>8}  wire")
    results = []
    mismatches = 0
    for (case, level) in sorted(pairs, key=lambda k: (k[0], k[1])):
        slot = pairs[(case, level)]
        base_rows, cand_rows = slot["base"], slot["cand"]
        ratios = []
        for base_row, cand_row in zip(base_rows, cand_rows):
            base_ns = int(base_row["median_ns"])
            cand_ns = int(cand_row["median_ns"])
            if base_ns and cand_ns:
                ratios.append(base_ns / cand_ns)
        ratio = statistics.median(ratios)
        base_bytes = int(base_rows[0]["encoded_bytes"])
        cand_bytes = int(cand_rows[0]["encoded_bytes"])
        wire_ok = all(r["encoded_bytes"] == base_rows[0]["encoded_bytes"] and r["sha256"] == base_rows[0]["sha256"]
                      for r in base_rows + cand_rows)
        if not wire_ok:
            mismatches += 1
        delta = 100.0 * (cand_bytes - base_bytes) / base_bytes
        base_us = statistics.median(int(r["median_ns"]) for r in base_rows) / 1000.0
        cand_us = statistics.median(int(r["median_ns"]) for r in cand_rows) / 1000.0
        print(f"{os.path.basename(case):<22}{level:>4}{base_bytes:>9}{cand_bytes:>9}{delta:>+7.2f}%"
              f"{base_us:>10.1f}{cand_us:>10.1f}{ratio:>8.3f}  {'same' if wire_ok else 'CHANGED'}")
        results.append({
            "case": case, "level": level, "base_bytes": base_bytes, "cand_bytes": cand_bytes,
            "delta_pct": delta, "base_us": base_us, "cand_us": cand_us, "speed_ratio": ratio,
            "wire": "same" if wire_ok else "changed",
            "rounds": len(ratios), "ratio_min": min(ratios), "ratio_max": max(ratios),
        })

    if args.csv:
        with open(args.csv, "w", newline="") as handle:
            writer = csv.DictWriter(handle, fieldnames=list(results[0]))
            writer.writeheader()
            writer.writerows(results)
    print(f"\nrows={len(results)} wire_mismatches={mismatches}")
    return 0 if mismatches == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
