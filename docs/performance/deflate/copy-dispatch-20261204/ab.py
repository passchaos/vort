"""A/B two probe builds on selected decode-matrix rows with the matrix's least-delayed-child rule.

Usage: PYTHONPATH=tools/decode python3 ab.py MANIFEST PROBE_OLD PROBE_NEW KEY[@lifecycle] ...
Each row runs three fresh children per probe with the matrix's rounds and warmup; the child with
the smallest combined batch time represents the probe. Prints Vort and reference batch times.
"""
import json
import os
from pathlib import Path
import statistics
import subprocess
import sys

from matrix import arguments, child_total_ns, least_delayed_child


def measure(probe, task, manifest, env):
    reports = []
    for _ in range(3):
        argv = arguments(probe, task, manifest["references"], manifest["config"])
        command = ["/usr/bin/time", "-f", "%M", "-o", "/dev/null", "taskset", "-c", "15"] + argv
        result = subprocess.run(command, cwd="/home/passchaos/project-z/vort", capture_output=True, text=True, env=env, timeout=600)
        if result.returncode != 0:
            sys.exit(f"child failed ({result.returncode}): {result.stderr[-400:]}")
        reports.append(json.loads(result.stdout))
    chosen = reports[least_delayed_child(reports)]
    pairs = chosen["pairs"]
    return statistics.mean(p["vort_ns"] for p in pairs) / 1e6, statistics.mean(p["reference_ns"] for p in pairs) / 1e6


def main():
    manifest_path, old, new, *keys = sys.argv[1:]
    manifest = json.loads(Path(manifest_path).read_text())
    old, new = Path(old).resolve(), Path(new).resolve()
    base_env = {k: v for k, v in os.environ.items() if k != "LD_LIBRARY_PATH"}
    base_env["PYTHONDONTWRITEBYTECODE"] = "1"
    print(f"{'row':34s} {'old vort':>9s} {'new vort':>9s} {'new/old':>8s} {'old ref':>8s} {'new ref':>8s}")
    ratios = []
    for key in keys:
        fixture_key, _, lifecycle = key.partition("@")
        task = next(t for t in manifest["tasks"] if t["fixture"]["key"] == fixture_key and (not lifecycle or t["lifecycle"] == lifecycle))
        env = dict(base_env)
        if task["fixture"]["codec"] == "brotli":
            env["LD_LIBRARY_PATH"] = str(Path(manifest["references"]["brotli"]["common"]).parent)
        ov, orf = measure(old, task, manifest, env)
        nv, nrf = measure(new, task, manifest, env)
        ratios.append(nv / ov)
        print(f"{key:34s} {ov:9.2f} {nv:9.2f} {nv/ov:8.3f} {orf:8.2f} {nrf:8.2f}", flush=True)
    print(f"geomean new/old Vort time: {statistics.geometric_mean(ratios):.4f}  (below 1 is faster)")


if __name__ == "__main__":
    main()
