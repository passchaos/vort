"""Scan the initial stack offset by padding the environment with ASLR disabled.

Usage: PYTHONPATH=tools/decode python3 padscan.py MANIFEST PROBE TASK_KEY [STEP] [REPEATS]
Each pad length shifts the initial stack pointer by that many bytes (16-byte aligned).
Reports offsets where either participant is more than 1.25x slower than its median.
"""
import json
import os
from pathlib import Path
import statistics
import subprocess
import sys

from matrix import arguments


def main():
    manifest_path, probe, task_key = sys.argv[1:4]
    step = int(sys.argv[4]) if len(sys.argv) > 4 else 16
    repeats = int(sys.argv[5]) if len(sys.argv) > 5 else 2
    manifest = json.loads(Path(manifest_path).read_text())
    fixture_key, _, lifecycle = task_key.partition("@")
    task = next(t for t in manifest["tasks"] if t["fixture"]["key"] == fixture_key and (not lifecycle or t["lifecycle"] == lifecycle))
    argv = arguments(Path(probe).resolve(), task, manifest["references"], {**manifest["config"], "rounds": 2, "warmup": 0})
    base_env = {k: v for k, v in os.environ.items() if k != "LD_LIBRARY_PATH"}
    base_env["PYTHONDONTWRITEBYTECODE"] = "1"
    if task["fixture"]["codec"] == "brotli":
        base_env["LD_LIBRARY_PATH"] = str(Path(manifest["references"]["brotli"]["common"]).parent)
    command = ["setarch", "x86_64", "-R", "taskset", "-c", "15"] + argv
    results = []
    for pad in range(0, 4096, step):
        env = dict(base_env)
        env["VORT_STACK_PAD"] = "x" * pad
        vorts, refs = [], []
        for _ in range(repeats):
            result = subprocess.run(command, cwd="/home/passchaos/project-z/vort", capture_output=True, text=True, env=env, timeout=600)
            if result.returncode != 0:
                sys.exit(f"child failed ({result.returncode}): {result.stderr[-400:]}")
            pairs = json.loads(result.stdout)["pairs"]
            vorts.append(statistics.mean(p["vort_ns"] for p in pairs) / 1e6)
            refs.append(statistics.mean(p["reference_ns"] for p in pairs) / 1e6)
        results.append((pad, statistics.mean(vorts), statistics.mean(refs)))
    print(f"task={task_key} pad step={step} repeats={repeats} offsets={len(results)}")
    for side, index in (("vort", 1), ("ref", 2)):
        values = [row[index] for row in results]
        median = statistics.median(values)
        slow = [(row[0], row[index]) for row in results if row[index] > 1.25 * median]
        print(f"{side:4s} median={median:7.2f}ms  min={min(values):7.2f}  max={max(values):7.2f}  slow offsets(>1.25x): {len(slow)}  "
              + " ".join(f"pad={pad}(x{value/median:.2f})" for pad, value in slow))


if __name__ == "__main__":
    main()
