"""Run the probe at fixed stack pads under perf stat (ASLR off) and print counters per pad.

Usage: PYTHONPATH=tools/decode python3 padperf.py MANIFEST PROBE TASK_KEY EVENTS PAD [PAD ...]
"""
import csv
import io
import json
import os
from pathlib import Path
import statistics
import subprocess
import sys

from matrix import arguments


def main():
    manifest_path, probe, task_key, events, *pads = sys.argv[1:]
    manifest = json.loads(Path(manifest_path).read_text())
    fixture_key, _, lifecycle = task_key.partition("@")
    task = next(t for t in manifest["tasks"] if t["fixture"]["key"] == fixture_key and (not lifecycle or t["lifecycle"] == lifecycle))
    argv = arguments(Path(probe).resolve(), task, manifest["references"], {**manifest["config"], "rounds": 20, "warmup": 0})
    env = {k: v for k, v in os.environ.items() if k != "LD_LIBRARY_PATH"}
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    if task["fixture"]["codec"] == "brotli":
        env["LD_LIBRARY_PATH"] = str(Path(manifest["references"]["brotli"]["common"]).parent)
    names = events.split(",")
    print(f"{'pad':>5s} {'vort ms':>8s} {'ref ms':>7s} | " + " ".join(f"{n:>28s}" for n in names))
    for pad in pads:
        env["VORT_STACK_PAD"] = "x" * int(pad)
        command = ["/usr/bin/perf", "stat", "-x,", "-e", events, "--", "setarch", "x86_64", "-R", "taskset", "-c", "15"] + argv
        result = subprocess.run(command, cwd="/home/passchaos/project-z/vort", capture_output=True, text=True, env=env, timeout=600)
        if result.returncode != 0:
            sys.exit(f"child failed ({result.returncode}): {result.stderr[-400:]}")
        pairs = json.loads(result.stdout)["pairs"]
        vort = statistics.mean(p["vort_ns"] for p in pairs) / 1e6
        ref = statistics.mean(p["reference_ns"] for p in pairs) / 1e6
        counters = {}
        for row in csv.reader(io.StringIO(result.stderr)):
            if len(row) >= 3 and row[2] in names:
                counters[row[2]] = float(row[0])
        print(f"{pad:>5s} {vort:8.2f} {ref:7.2f} | " + " ".join(f"{counters.get(n, float('nan')):28.0f}" for n in names))


if __name__ == "__main__":
    main()
