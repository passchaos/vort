#!/usr/bin/env python3
"""Capture or replay the rolling-history-index A/B screen."""

import argparse
import json
import math
from pathlib import Path
import random
import statistics
import subprocess
from datetime import datetime, timezone

import stable_input_matrix as probe


PROBE_PAIRS = 4
probe.PAIRS = PROBE_PAIRS
IO_MODES = ("copy", "stable")
RAW_CONTROLS = {"mozilla", "nci", "ooffice", "samba", "x-ray", "xml"}
TARGET = "skylake+pku+sgx"
HOST = Path("/sys/devices/system/cpu")


def specs(hashes):
    rows = []
    for row in probe.matrix(hashes):
        if row["selection"] == "raw":
            if row["corpus_file"] not in RAW_CONTROLS or row["input_chunk"] != 65536:
                continue
            row["iterations"] *= 8
        row["warmup"] = 1
        rows.append(row)
    random.Random(0).shuffle(rows)
    return rows


def cpu_state(cpu):
    cpu_dir = HOST / f"cpu{cpu}"
    siblings = (cpu_dir / "topology/thread_siblings_list").read_text().strip()
    cpu_labels = set()
    for part in siblings.split(","):
        low, _, high = part.partition("-")
        cpu_labels.update(f"cpu{entry}" for entry in range(int(low), int(high or low) + 1))
    tunables = {
        "governor": cpu_dir / "cpufreq/scaling_governor",
        "no_turbo": HOST / "intel_pstate/no_turbo",
    }
    return {
        "siblings": siblings,
        "per_cpu_ticks": [line for line in Path("/proc/stat").read_text().splitlines()
                          if line.startswith("cpu") and line.split()[0] in cpu_labels],
        **{key: path.read_text().strip() for key, path in tunables.items() if path.exists()},
    }


def capture(directory, corpus, cpu):
    hashes = probe.corpus_hashes(corpus)
    binaries = {variant: str((directory / variant).resolve()) for variant in ("base", "candidate")}
    patch = directory / "candidate.patch"
    if subprocess.check_output(["git", "diff", "--binary"]) != patch.read_bytes():
        raise ValueError("the working diff does not match the candidate")
    manifest = {
        "schema": "vort.zstd.fast_history_index.v1",
        "started_at_utc": datetime.now(timezone.utc).isoformat(),
        "base_revision": subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip(),
        "patch_sha256": probe.sha256_file(patch),
        "probe_sha256": {variant: probe.sha256_file(Path(path)) for variant, path in binaries.items()},
        "command_template": probe.COMMAND,
        "input_sha256": hashes,
        "corpus": str(corpus.resolve()),
        "cpu": cpu,
        "host": probe.host_cpu(cpu),
        "initial_cpu_state": cpu_state(cpu),
    }
    (directory / "manifest.json").write_text(probe.json_text(manifest))
    with (directory / "raw.jsonl").open("x") as raw:
        for index, row in enumerate(specs(hashes)):
            order = ("base", "candidate") if index % 2 == 0 else ("candidate", "base")
            runs = []
            for variant in (*order, *reversed(order)):
                values = dict(row, cpu=cpu, probe=binaries[variant], input=corpus / row["corpus_file"],
                              pairs=PROBE_PAIRS)
                argv = [argument.format_map(values) for argument in probe.COMMAND]
                result = json.loads(subprocess.check_output(argv, text=True))
                result["corpus_file"] = row["corpus_file"]
                runs.append({"variant": variant, "result": result})
            record = {"spec": row, "runs": runs}
            validate(record, row, manifest, index)
            raw.write(json.dumps(record) + "\n")
            raw.flush()
            if (index + 1) % 10 == 0:
                print(f"{index + 1} rows", flush=True)
    for variant, path in binaries.items():
        if probe.sha256_file(Path(path)) != manifest["probe_sha256"][variant]:
            raise ValueError(f"{variant} executable changed")
    finish = {"finished_at_utc": datetime.now(timezone.utc).isoformat(), **cpu_state(cpu)}
    (directory / "end-cpu-state.json").write_text(probe.json_text(finish))


def validate(record, expected, manifest, index):
    if record["spec"] != expected:
        raise ValueError("row definition changed")
    order = ["base", "candidate", "candidate", "base"]
    if index % 2:
        order = ["candidate", "base", "base", "candidate"]
    if [run["variant"] for run in record["runs"]] != order:
        raise ValueError("invalid subprocess order")
    wires = set()
    for run in record["runs"]:
        row = run["result"]
        probe.validate_row(row, expected)
        metadata = row["provenance"]
        fixed = {
            "executable_sha256": manifest["probe_sha256"][run["variant"]],
            "target_cpu": TARGET, "target_arch": "x86_64", "target_abi": "gnu", "target_os": "linux",
            "optimize": "ReleaseFast", "zig_version": "0.16.0", "codec_thread_policy": "single",
            "benchmark_threads": 1, "cpu_affinity": str(manifest["cpu"]),
            "cpu_model": manifest["host"]["model"],
        }
        if any(metadata[key] != value for key, value in fixed.items()):
            raise ValueError(f"unexpected provenance in {probe.row_label(expected)}")
        if (row["window_log"], row["block_size"], row["content_checksum"], row["content_size"]) != (
            19, 131072, True, True,
        ):
            raise ValueError("frame geometry changed")
        wires.add((row["wire_len"], row["wire_sha256"]))
    if len(wires) != 1:
        raise ValueError(f"wire differs in {probe.row_label(expected)}")


def row_samples(record, mode):
    results = []
    for first, second in (record["runs"][:2], record["runs"][2:]):
        base, candidate = (first, second) if first["variant"] == "base" else (second, first)
        t0, t1 = (run["result"]["pairs"] for run in (base, candidate))
        results.extend(math.log(b[mode + "_ns"] / c[mode + "_ns"]) for b, c in zip(t0, t1, strict=True))
    return results


def group_stats(records, mode):
    samples = [row_samples(record, mode) for record in records]
    means = [statistics.mean(values) for values in samples]
    worst = min(range(len(means)), key=means.__getitem__)
    rng = random.Random(123)
    draws = []
    for _ in range(2000):
        # Each stratum fixes subprocess order and stable/copy order.
        total = sum(rng.choice(values[start:stop:2]) + rng.choice(values[start:stop:2])
                    for values in samples for start, stop in ((0, 4), (1, 4), (4, 8), (5, 8)))
        draws.append(total / (8 * len(samples)))
    peak_reduction = []
    throughputs = {"base": [], "candidate": []}
    for record in records:
        groups = {v: [] for v in ("base", "candidate")}
        log_rates = {v: [] for v in ("base", "candidate")}
        spec = record["spec"]
        batch_mib = spec["input_len"] * spec["iterations"] / (1024 * 1024)
        for run in record["runs"]:
            variant = run["variant"]
            groups[variant].append(run["result"][mode + "_peak_bytes"])
            log_rates[variant].extend(math.log(1e9 * batch_mib / pair[mode + "_ns"])
                                      for pair in run["result"]["pairs"])
        for variant, values in log_rates.items():
            throughputs[variant].append(statistics.mean(values))
        peak_reduction.append(statistics.mean(groups["base"]) - statistics.mean(groups["candidate"]))
    return {
        "rows": len(records),
        "speed_ratio": math.exp(statistics.mean(means)),
        "median_row_speed_ratio": math.exp(statistics.median(means)),
        "fixed_row_95": probe.interval(draws),
        "worst_speed_ratio": math.exp(means[worst]),
        "worst_row": probe.row_label(records[worst]["spec"]),
        "rows_below_0_98": sum(value < math.log(0.98) for value in means),
        "median_peak_reduction_bytes": statistics.median(peak_reduction),
        "geomean_mib_per_second": {key: math.exp(statistics.mean(values))
                                   for key, values in throughputs.items()},
    }


def replay(directory):
    manifest = json.loads((directory / "manifest.json").read_text())
    rows = specs(manifest["input_sha256"])
    records = [json.loads(line) for line in (directory / "raw.jsonl").read_text().splitlines()]
    groups = {}
    for index, (record, expected) in enumerate(zip(records, rows, strict=True)):
        validate(record, expected, manifest, index)
        for mode in IO_MODES:
            row = record["spec"]
            group = f"{row['selection']}/{row['input_len']}/{row['lifecycle']}/{mode}"
            groups.setdefault(group, []).append(record)
    return {key: group_stats(records, key.rsplit("/", 1)[1]) for key, records in sorted(groups.items())}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--corpus", type=Path)
    parser.add_argument("--cpu", type=int, default=15)
    args = parser.parse_args()
    if args.corpus is not None:
        capture(args.directory, args.corpus, args.cpu)
    print(probe.json_text(replay(args.directory)), end="")
