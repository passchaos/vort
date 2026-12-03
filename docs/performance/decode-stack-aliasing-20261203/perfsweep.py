"""Sweep fresh children under perf stat and contrast slow-mode children against fast ones.

Usage: PYTHONPATH=tools/decode python3 perfsweep.py MANIFEST PROBE TASK_KEY COUNT [--rounds R]
"""
import argparse
import csv
import io
import json
import os
from pathlib import Path
import statistics
import subprocess
import sys

from matrix import arguments

EVENTS = "instructions,cycles,branches,branch-misses,dTLB-load-misses,dTLB-store-misses,iTLB-load-misses,L1-dcache-load-misses,L1-icache-load-misses,LLC-loads,LLC-load-misses,LLC-stores"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("probe", type=Path)
    parser.add_argument("task_key")
    parser.add_argument("count", type=int)
    parser.add_argument("--rounds", type=int, default=20)
    parser.add_argument("--events", default=EVENTS)
    parser.add_argument("--dump", type=Path)
    opts = parser.parse_args()
    manifest = json.loads(opts.manifest.read_text())
    fixture_key, _, lifecycle = opts.task_key.partition("@")
    task = next(t for t in manifest["tasks"] if t["fixture"]["key"] == fixture_key and (not lifecycle or t["lifecycle"] == lifecycle))
    argv = arguments(opts.probe, task, manifest["references"], {**manifest["config"], "rounds": opts.rounds, "warmup": 0})
    env = {k: v for k, v in os.environ.items() if k != "LD_LIBRARY_PATH"}
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    if task["fixture"]["codec"] == "brotli":
        env["LD_LIBRARY_PATH"] = str(Path(manifest["references"]["brotli"]["common"]).parent)
    command = ["/usr/bin/perf", "stat", "-x,", "-e", opts.events, "--", "taskset", "-c", "15"] + argv
    children = []
    for _ in range(opts.count):
        result = subprocess.run(command, cwd="/home/passchaos/project-z/vort", capture_output=True, text=True, env=env, timeout=600)
        if result.returncode != 0:
            sys.exit(f"child failed ({result.returncode}): {result.stderr[-400:]}")
        pairs = json.loads(result.stdout)["pairs"]
        counters = {}
        for row in csv.reader(io.StringIO(result.stderr)):
            if len(row) >= 3 and row[2] in opts.events.split(","):
                try:
                    counters[row[2]] = float(row[0].replace(",", ""))
                except ValueError:
                    pass
        children.append((statistics.mean(p["vort_ns"] for p in pairs) / 1e6, statistics.mean(p["reference_ns"] for p in pairs) / 1e6, counters))
    if opts.dump:
        opts.dump.write_text(json.dumps(children))
    mr = statistics.median(r for _, r, _ in children)
    mv = statistics.median(v for v, _, _ in children)
    slow = [c for c in children if c[1] > 1.25 * mr or c[0] > 1.25 * mv]
    fast = [c for c in children if c not in slow]
    print(f"children={opts.count} rounds={opts.rounds}  vort median={mv:.2f}ms  ref median={mr:.2f}ms  slow={len(slow)}")
    names = opts.events.split(",")
    print(f"{'event':26s} {'fast median':>14s} " + " ".join(f"{'slow#' + str(i):>14s}" for i in range(len(slow))))
    for name in names:
        med = statistics.median(c[2][name] for c in fast if name in c[2])
        cells = " ".join(f"{c[2].get(name, float('nan'))/med:14.3f}" for c in slow)
        print(f"{name:26s} {med:14.0f} {cells}")
    for i, (v, r, _) in enumerate(slow):
        print(f"slow#{i}: vort={v:.2f}ms (x{v/mv:.2f}) ref={r:.2f}ms (x{r/mr:.2f})")


if __name__ == "__main__":
    main()
