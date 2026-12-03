"""Sweep many fresh children over one decode-matrix task and report slow-mode hits.

Usage: PYTHONPATH=tools/decode python3 sweep.py MANIFEST PROBE TASK_KEY COUNT [--no-aslr] [--cpu N]
A child is a hit when either side's mean batch time exceeds 1.25x that side's median over the sweep.
"""
import argparse
import json
import os
from pathlib import Path
import statistics
import subprocess
import sys

from matrix import arguments


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("probe", type=Path)
    parser.add_argument("task_key")
    parser.add_argument("count", type=int)
    parser.add_argument("--no-aslr", action="store_true")
    parser.add_argument("--cpu", type=int, default=15)
    opts = parser.parse_args()
    manifest = json.loads(opts.manifest.read_text())
    fixture_key, _, lifecycle = opts.task_key.partition("@")
    task = next(t for t in manifest["tasks"] if t["fixture"]["key"] == fixture_key and (not lifecycle or t["lifecycle"] == lifecycle))
    argv = arguments(opts.probe, task, manifest["references"], {**manifest["config"], "rounds": 2, "warmup": 0})
    env = {k: v for k, v in os.environ.items() if k != "LD_LIBRARY_PATH"}
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    if task["fixture"]["codec"] == "brotli":
        env["LD_LIBRARY_PATH"] = str(Path(manifest["references"]["brotli"]["common"]).parent)
    prefix = ["setarch", "x86_64", "-R"] if opts.no_aslr else []
    command = prefix + ["/usr/bin/time", "-f", "%M", "-o", "/dev/null", "taskset", "-c", str(opts.cpu)] + argv
    children = []
    for _ in range(opts.count):
        result = subprocess.run(command, cwd="/home/passchaos/project-z/vort", capture_output=True, text=True, env=env, timeout=600)
        if result.returncode != 0:
            sys.exit(f"child failed ({result.returncode}): {result.stderr[-400:]}")
        pairs = json.loads(result.stdout)["pairs"]
        children.append((statistics.mean(p["vort_ns"] for p in pairs), statistics.mean(p["reference_ns"] for p in pairs)))
    vort = [v / 1e6 for v, _ in children]
    ref = [r / 1e6 for _, r in children]
    mv, mr = statistics.median(vort), statistics.median(ref)
    hits = [(i, v, r) for i, (v, r) in enumerate(zip(vort, ref)) if v > 1.25 * mv or r > 1.25 * mr]
    print(f"task={opts.task_key} children={opts.count} aslr={'off' if opts.no_aslr else 'on'}  vort median={mv:.2f}ms (min {min(vort):.2f}, max {max(vort):.2f})  ref median={mr:.2f}ms (min {min(ref):.2f}, max {max(ref):.2f})")
    print(f"hits (>1.25x median): {len(hits)}")
    for i, v, r in hits:
        print(f"  child {i:4d}: vort={v:7.2f}ms (x{v/mv:.2f})  ref={r:7.2f}ms (x{r/mr:.2f})")


if __name__ == "__main__":
    main()
