#!/usr/bin/env python3
"""Measure and replay the Zstd incremental stable-input Silesia matrix."""

import argparse
from datetime import datetime, timezone
import hashlib
from itertools import product
import json
import math
import os
from pathlib import Path
import platform
import random
import re
import statistics
import subprocess
import sys


PROBE_SCHEMA = "vort.zstd.stable_input.v1"
MANIFEST_SCHEMA = "vort.zstd.stable_input_manifest.v1"
SUMMARY_SCHEMA = "vort.zstd.stable_input_summary.v1"
CORPUS_FILES = (
    "dickens", "mozilla", "mr", "nci", "ooffice", "osdb", "reymont",
    "samba", "sao", "webster", "x-ray", "xml",
)
ITERATIONS = {64 * 1024: 32, 1024 * 1024: 4}
INPUT_CHUNKS = (4 * 1024, 64 * 1024)
OUTPUT_CHUNK = 64 * 1024
SELECTIONS = ("fast", "raw")
LIFECYCLES = ("cold", "reused")
PAIRS = 8
WARMUP = 2
ORDERS = ("copy-first", "stable-first")
BOOTSTRAP_DRAWS = 2000
BOOTSTRAP_SEED = 0
METRICS = ("peak_bytes", "block_capacity", "history_capacity")
ROW_KEYS = ("corpus_file", "input_len", "input_chunk", "selection", "lifecycle")
COMMAND = (
    "taskset", "-c", "{cpu}", "{probe}", "--input", "{input}",
    "--input-len", "{input_len}", "--input-chunk", "{input_chunk}",
    "--selection", "{selection}", "--lifecycle", "{lifecycle}",
    "--iterations", "{iterations}", "--pairs", "{pairs}", "--warmup", "{warmup}",
)


def json_text(value):
    return json.dumps(value, indent=2, sort_keys=True) + "\n"


def sha256_file(path):
    digest = hashlib.sha256()
    with path.open("rb") as file:
        for chunk in iter(lambda: file.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def is_sha256(value):
    return isinstance(value, str) and re.fullmatch(r"[0-9a-f]{64}", value) is not None


def corpus_hashes(corpus_dir):
    hashes = {}
    for name in CORPUS_FILES:
        path = corpus_dir / name
        with path.open("rb") as file:
            prefix = file.read(max(ITERATIONS))
        if len(prefix) != max(ITERATIONS):
            raise ValueError(f"{path} contains {len(prefix)} bytes, expected at least {max(ITERATIONS)}")
        hashes[name] = {
            str(size): hashlib.sha256(prefix[:size]).hexdigest() for size in ITERATIONS
        }
    return hashes


def matrix(input_hashes):
    for name, size, chunk, selection, lifecycle in product(
        CORPUS_FILES, ITERATIONS, INPUT_CHUNKS, SELECTIONS, LIFECYCLES,
    ):
        yield {
            "corpus_file": name,
            "schema": PROBE_SCHEMA,
            "input_len": size,
            "input_chunk": chunk,
            "output_chunk": OUTPUT_CHUNK,
            "selection": selection,
            "lifecycle": lifecycle,
            "iterations": ITERATIONS[size],
            "warmup": WARMUP,
            "input_sha256": input_hashes[name][str(size)],
        }


def row_label(row):
    return "/".join(str(row[key]) for key in ROW_KEYS)


def validate_row(row, expected):
    label = row_label(expected)
    if not isinstance(row, dict):
        raise ValueError(f"{label}: expected one JSON object")
    for key, value in expected.items():
        if type(row.get(key)) is not type(value) or row[key] != value:
            raise ValueError(f"{label}: {key} is {row.get(key)!r}, expected {value!r}")
    if not is_sha256(row.get("wire_sha256")):
        raise ValueError(f"{label}: invalid wire_sha256")

    def check_integer(values, key, minimum):
        value = values.get(key)
        if type(value) is not int or value < minimum:
            raise ValueError(f"{label}: {key} must be an integer >= {minimum}, got {value!r}")

    check_integer(row, "wire_len", 1)
    for path in ("copy", "stable"):
        for metric in METRICS:
            check_integer(row, f"{path}_{metric}", 0)

    pairs = row.get("pairs")
    if not isinstance(pairs, list) or len(pairs) != PAIRS:
        raise ValueError(f"{label}: expected {PAIRS} timing pairs")
    previous_order = None
    for pair in pairs:
        if not isinstance(pair, dict) or pair.get("order") not in ORDERS:
            raise ValueError(f"{label}: invalid timing pair {pair!r}")
        if pair["order"] == previous_order:
            raise ValueError(f"{label}: timing pairs must alternate copy-first and stable-first")
        previous_order = pair["order"]
        check_integer(pair, "copy_ns", 1)
        check_integer(pair, "stable_ns", 1)


def host_cpu(cpu):
    for section in Path("/proc/cpuinfo").read_text().split("\n\n"):
        fields = dict(line.split(":", 1) for line in section.splitlines() if ":" in line)
        fields = {key.strip(): value.strip() for key, value in fields.items()}
        if fields.get("processor") == str(cpu):
            return {"model": fields.get("model name"), "features": fields.get("flags", fields.get("Features"))}
    return {"model": platform.processor() or None, "features": None}


def command_config():
    return {
        "argv_template": list(COMMAND),
        "corpus_files": list(CORPUS_FILES),
        "iterations_by_input_len": {str(size): count for size, count in ITERATIONS.items()},
        "input_chunks": list(INPUT_CHUNKS),
        "output_chunk": OUTPUT_CHUNK,
        "selections": list(SELECTIONS),
        "lifecycles": list(LIFECYCLES),
        "pairs": PAIRS,
        "warmup": WARMUP,
        "threads": 1,
    }


def run(args):
    cpu = args.cpu
    if cpu not in os.sched_getaffinity(0):
        raise ValueError(f"CPU {cpu} is outside this process's affinity")

    out_dir = args.out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    for name in ("manifest.json", "raw.jsonl", "summary.json"):
        if (out_dir / name).exists():
            raise ValueError(f"benchmark evidence already exists at {out_dir / name}")

    corpus_dir = args.corpus_dir.resolve()
    probe = args.probe.resolve()
    input_hashes = corpus_hashes(corpus_dir)
    specs = list(matrix(input_hashes))
    runner = Path(__file__).resolve()
    repo_dir = runner.parents[2]

    def git(*args):
        return subprocess.check_output(["git", *args], cwd=repo_dir, text=True)

    manifest = {
        "schema": MANIFEST_SCHEMA,
        "captured_at_utc": datetime.now(timezone.utc).isoformat(),
        "git_commit": git("rev-parse", "HEAD").strip(),
        "git_status_porcelain": git("status", "--porcelain=v1", "--untracked-files=normal").splitlines(),
        "runner_sha256": sha256_file(runner),
        "probe": str(probe),
        "probe_sha256": sha256_file(probe),
        "cpu": cpu,
        "host": {"machine": platform.machine(), "kernel": platform.release(), **host_cpu(cpu)},
        "python_version": platform.python_version(),
        "corpus_dir": str(corpus_dir),
        "input_sha256": input_hashes,
        "command_config": command_config(),
        "row_count": len(specs),
    }
    with (out_dir / "manifest.json").open("x") as file:
        file.write(json_text(manifest))
    with (out_dir / "raw.jsonl").open("x") as raw:
        for index, expected in enumerate(specs, start=1):
            name = expected["corpus_file"]
            values = dict(expected, cpu=cpu, probe=probe, input=corpus_dir / name, pairs=PAIRS)
            command = [argument.format_map(values) for argument in COMMAND]
            result = subprocess.run(command, capture_output=True, text=True)
            if result.returncode != 0:
                raise ValueError(f"{row_label(expected)}: probe exited {result.returncode}: {result.stderr.strip()}")
            try:
                row = json.loads(result.stdout)
            except json.JSONDecodeError as error:
                raise ValueError(f"{row_label(expected)}: invalid probe JSON: {error}") from error
            if isinstance(row, dict):
                row.setdefault("corpus_file", name)
            validate_row(row, expected)
            raw.write(json.dumps(row, separators=(",", ":")) + "\n")
            raw.flush()
            if index == len(specs) or name != specs[index]["corpus_file"]:
                print(f"{index}/{len(specs)} rows through {name}", file=sys.stderr, flush=True)
    if sha256_file(probe) != manifest["probe_sha256"]:
        raise ValueError("the probe changed while the matrix was running")
    replay(out_dir)


def distribution(values):
    return {"median": statistics.median(values), "min": min(values), "max": max(values)}


def interval(draws):
    ordered = sorted(draws)
    bounds = []
    for quantile in (0.025, 0.975):
        index = (len(ordered) - 1) * quantile
        lower = math.floor(index)
        width = ordered[lower + 1] - ordered[lower]
        bounds.append(math.exp(ordered[lower] + (index - lower) * width))
    return bounds


def row_distribution(row, rng):
    log_ratios = {order: [] for order in ORDERS}
    for pair in row["pairs"]:
        log_ratios[pair["order"]].append(math.log(pair["copy_ns"] / pair["stable_ns"]))
    copy_first, stable_first = [log_ratios[order] for order in ORDERS]
    center = statistics.fmean(copy_first + stable_first)
    draws = [
        statistics.fmean(
            rng.choices(copy_first, k=len(copy_first)) + rng.choices(stable_first, k=len(stable_first))
        )
        for _ in range(BOOTSTRAP_DRAWS)
    ]
    return center, draws


def summarize_group(group):
    centers = [center for _, center, _ in group]
    draws_by_row = [draws for _, _, draws in group]
    draws = [statistics.fmean(draw) for draw in zip(*draws_by_row)]
    slowest, slowest_center, _ = min(group, key=lambda entry: entry[1])
    resources = {}
    for metric in METRICS:
        copy = [row[f"copy_{metric}"] for row, _, _ in group]
        stable = [row[f"stable_{metric}"] for row, _, _ in group]
        resources[metric] = {
            "copy": distribution(copy),
            "stable": distribution(stable),
            "stable_minus_copy": distribution([after - before for before, after in zip(copy, stable)]),
        }
    return {
        "rows": len(group),
        "speedup_geomean": math.exp(statistics.fmean(centers)),
        "speedup_ci95": interval(draws),
        "row_speedup": distribution([math.exp(center) for center in centers]),
        "slowest_row": {**{key: slowest[key] for key in ROW_KEYS}, "speedup": math.exp(slowest_center)},
        "wire_len": distribution([row["wire_len"] for row, _, _ in group]),
        "resources": resources,
    }


def summarize_rows(rows):
    rng = random.Random(BOOTSTRAP_SEED)
    observations = [(row, *row_distribution(row, rng)) for row in rows]
    groups = []
    for selection, lifecycle, size in product(SELECTIONS, LIFECYCLES, ITERATIONS):
        keys = {"selection": selection, "lifecycle": lifecycle, "input_len": size}
        group = [entry for entry in observations if all(entry[0][key] == value for key, value in keys.items())]
        groups.append({**keys, **summarize_group(group)})
    return {
        "schema": SUMMARY_SCHEMA,
        "speedup": "copy_ns / stable_ns",
        "confidence_interval": {
            "method": "95% percentile bootstrap of paired log ratios within fixed row and execution-order strata",
            "draws": BOOTSTRAP_DRAWS,
            "seed": BOOTSTRAP_SEED,
        },
        "overall": summarize_group(observations),
        "groups": groups,
        "row_summaries": [
            {
                **{key: row[key] for key in ROW_KEYS},
                "speedup_geomean": math.exp(center),
                "speedup_ci95": interval(draws),
                "copy_ns_per_iteration": distribution([pair["copy_ns"] / row["iterations"] for pair in row["pairs"]]),
                "stable_ns_per_iteration": distribution([pair["stable_ns"] / row["iterations"] for pair in row["pairs"]]),
            }
            for row, center, draws in observations
        ],
    }


def replay(out_dir):
    manifest_path = out_dir / "manifest.json"
    raw_path = out_dir / "raw.jsonl"
    manifest = json.loads(manifest_path.read_text())
    if manifest["schema"] != MANIFEST_SCHEMA or manifest["command_config"] != command_config():
        raise ValueError("unrecognized manifest schema or command configuration")
    input_hashes = manifest["input_sha256"]
    for name, size in product(CORPUS_FILES, ITERATIONS):
        if not is_sha256(input_hashes[name][str(size)]):
            raise ValueError(f"invalid recorded input_sha256 for {name}/{size}")
    specs = list(matrix(input_hashes))
    with raw_path.open() as raw:
        rows = [json.loads(line) for line in raw]
    if len(rows) != len(specs) or manifest["row_count"] != len(specs):
        raise ValueError(f"expected {len(specs)} recorded rows, got {len(rows)}")
    for row, expected in zip(rows, specs):
        validate_row(row, expected)
    summary = summarize_rows(rows)
    summary["manifest_sha256"] = sha256_file(manifest_path)
    summary["raw_sha256"] = sha256_file(raw_path)
    temporary = out_dir / "summary.json.tmp"
    temporary.write_text(json_text(summary))
    temporary.replace(out_dir / "summary.json")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    subcommands = parser.add_subparsers(dest="command", required=True)
    run_parser = subcommands.add_parser("run", help="capture paired probe samples")
    run_parser.add_argument("--corpus-dir", type=Path, required=True)
    run_parser.add_argument("--probe", type=Path, required=True)
    run_parser.add_argument("--cpu", type=int, required=True)
    run_parser.add_argument("--out-dir", type=Path, required=True)
    replay_parser = subcommands.add_parser("replay", help="recompute a summary from captured samples")
    replay_parser.add_argument("--out-dir", type=Path, required=True)
    args = parser.parse_args()
    try:
        if args.command == "run":
            run(args)
        else:
            replay(args.out_dir)
    except (KeyError, OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"{parser.prog}: {error}\n")


if __name__ == "__main__":
    main()
