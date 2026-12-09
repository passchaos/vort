#!/usr/bin/env python3
"""Informational paired screen; pass an empty output directory, never resume."""
import argparse
import csv
import datetime as dt
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import random
import re
import shutil
import statistics as stats
import subprocess
import sys


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(path):
    h = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def identify(path):
    path = Path(path).resolve(strict=True)
    return {"path": str(path), "sha256": digest(path), "bytes": path.stat().st_size}


def save(path, value):
    temporary = path.with_suffix(path.suffix + ".tmp")
    temporary.write_text(json.dumps(value, indent=2, allow_nan=False) + "\n")
    temporary.replace(path)


def now():
    return dt.datetime.now(dt.timezone.utc).isoformat()


def numbers(text):
    values = [int(item) for item in text.split(",")]
    require(values and len(values) == len(set(values)), "lists must be nonempty and unique")
    return values


def load_sample(path, binary, fixture, quality, args, libraries):
    data = json.loads(path.read_text())
    require((data["schema"], data["version"], data["codec"], data["round_count"]) ==
            ("vort.codec_encode_samples", 1, "brotli", 5), f"unsupported schema: {path}")
    require(len(data["rows"]) == 1, f"expected one row: {path}")
    row, provenance = data["rows"][0], data["provenance"]
    require(provenance["executable_sha256"] == binary["sha256"], "binary identity changed")
    require(provenance["cpu_affinity"] == str(args.cpu) and provenance["affinity_cpu_count"] == 1,
            "benchmark CPU affinity differs")
    require(provenance["benchmark_threads"] == 1 and provenance["codec_thread_policy"] == "single",
            "benchmark thread policy differs")
    require(row["input_sha256"] == fixture["sha256"] and row["input_bytes"] == fixture["bytes"],
            "benchmark input differs from fixture")
    require(row["iterations"] == args.iterations, "iteration count differs")
    settings = row["settings"]
    require(settings["planned_quality"] == quality and settings["reference_quality"] == quality and
            settings["vort_command_state_max_input_kib"] == (8 if quality >= 10 else 255) and
            settings["vort_command_state_override_requested"] == (8 if quality >= 10 else None),
            "requested settings differ")
    require(len(data["references"]) == 3, "expected three pinned libraries")
    for role, library in libraries.items():
        recorded = [item for item in data["references"] if item["role"] == "brotli_" + role]
        require(len(recorded) == 1 and recorded[0]["file_sha256"] == library["sha256"] and
                recorded[0]["canonical_file_path"] == library["path"], "reference identity differs")
    require(len(row["rounds"]) == 5, "expected five internal timing rounds")
    for index, sample in enumerate(row["rounds"]):
        require(sample["index"] == index and sample["vort_first"] == (index % 2 == 0),
                "internal timing order differs")
        for prefix in ("vort", "reference"):
            ns = sample[prefix + "_ns"]
            require(type(ns) is int and ns > 0, "invalid raw timing")
            require(sample[prefix + "_mix"] == row["wires"][prefix + "_bytes"] * args.iterations,
                    "timed wire length differs")
    for prefix in ("vort", "reference"):
        timings = [sample[prefix + "_ns"] for sample in row["rounds"]]
        require(row["summary"][prefix + "_median_ns"] == stats.median(timings), "median differs")
        require(re.fullmatch(r"[0-9a-f]{64}", row["wires"][prefix + "_sha256"]) is not None,
                "invalid wire SHA256")
    return data


def pair_ratio(baseline, candidate):
    left, right = baseline["rows"][0], candidate["rows"][0]
    for key in ("case", "input_bytes", "input_sha256", "iterations", "settings", "wires"):
        require(left[key] == right[key], f"pair mismatch in {key}: {left[key]!r} != {right[key]!r}")
    for key in ("optimize", "zig_version", "target_arch", "target_os", "target_abi", "target_cpu",
                "cpu_model", "cpu_affinity", "benchmark_threads", "codec_thread_policy"):
        require(baseline["provenance"][key] == candidate["provenance"][key], f"pair mismatch: {key}")
    require(baseline["timing"] == candidate["timing"], "timing contract differs")
    return stats.median([r["vort_ns"] for r in left["rounds"]]) / stats.median(
        [r["vort_ns"] for r in right["rounds"]])


def interval(values):
    ordered = sorted(values)
    return [ordered[int((len(ordered) - 1) * p)] for p in (0.025, 0.975)]


def summarize(rows):
    rng = random.Random(20261210)
    bootstrap = []
    for row in rows:
        ratios = row["paired_speed_ratios"]
        draws = [stats.median(rng.choices(ratios, k=len(ratios))) for _ in range(2000)]
        row.update(median_speed_ratio=stats.median(ratios), bootstrap95=interval(draws))
        bootstrap.append(draws)
    geomean = lambda values: math.exp(stats.mean(math.log(value) for value in values))
    worst = sorted(rows, key=lambda row: row["median_speed_ratio"])
    return {"schema": "vort.br.prepared_joint_literal_ab.v1", "acceptance": "informational_only",
            "ratio": "baseline_median_of_5_ns / candidate_median_of_5_ns; higher is faster",
            "bootstrap": "2000 fixed-seed paired outer-sample resamples within each row; percentile95",
            "geomean_bootstrap": "geomean of independently resampled row medians; fixed corpus",
            "limitations": "Small outer samples give coarse intervals; this does not approve a production path.",
            "wire_identity": "exact Vort and reference SHA256 and size checked for every pair",
            "geomean_speed_ratio": geomean(row["median_speed_ratio"] for row in rows),
            "geomean_bootstrap95": interval([geomean(draws[i] for draws in bootstrap) for i in range(2000)]),
            "control_scope": "all selected rows", "control_floor": 0.98,
            "rows_below_control_floor": sum(row["median_speed_ratio"] < 0.98 for row in rows),
            "worst_controls": [{k: row[k] for k in ("name", "size", "quality", "median_speed_ratio",
                                                     "bootstrap95")} for row in worst[:10]], "rows": rows}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for option in ("baseline", "candidate", "fixtures", "references", "output"):
        parser.add_argument("--" + option, required=True, type=Path)
    for option, default in (("rounds", 3), ("iterations", 3), ("cpu", 15), ("timeout", 600)):
        parser.add_argument("--" + option, type=int, default=default)
    parser.add_argument("--names", help="comma-separated fixture names; default all available names")
    parser.add_argument("--sizes", default="4096,16384,65536")
    parser.add_argument("--qualities", default="8,10,11")
    args = parser.parse_args()
    require(args.rounds > 0 and args.iterations > 0 and args.timeout > 0, "counts must be positive")
    require(args.cpu in os.sched_getaffinity(0), "requested CPU unavailable")
    sizes, qualities = numbers(args.sizes), numbers(args.qualities)
    require(all(size > 0 for size in sizes) and all(0 <= q <= 11 for q in qualities), "invalid matrix")
    taskset = shutil.which("taskset")
    require(taskset is not None, "taskset is required")
    binaries = {role: identify(getattr(args, role)) for role in ("baseline", "candidate")}
    require(all(os.access(binary["path"], os.X_OK) for binary in binaries.values()), "binary not executable")
    references = json.loads(args.references.read_text())["brotli"]
    libraries = {role: identify(args.references.resolve().parent / references[role])
                 for role in ("encoder", "decoder", "common")}
    for role, library in libraries.items():
        expected = references.get("file_sha256", {}).get(references[role])
        require(expected is None or expected == library["sha256"], f"pinned {role} hash differs")
    names = args.names.split(",") if args.names else sorted({m.group(1) for path in args.fixtures.glob("*.plain")
        if (m := re.fullmatch(r"(.+)\.(\d+)\.plain", path.name)) and int(m.group(2)) in sizes})
    require(names and len(names) == len(set(names)) and
            all(re.fullmatch(r"[A-Za-z0-9_.-]+", name) for name in names), "invalid fixture names")
    rows = []
    for name in names:
        for size in sizes:
            fixture = identify(args.fixtures / f"{name}.{size}.plain")
            require(fixture["bytes"] == size, f"fixture size differs: {fixture['path']}")
            rows.extend({"name": name, "size": size, "quality": q, "fixture": fixture,
                         "paired_speed_ratios": [], "pairs": []} for q in qualities)
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    require(not any(output.iterdir()), "output must be empty; partial campaigns are never resumed")
    raw = output / "raw"
    raw.mkdir()
    manifest = {"schema": "vort.br.prepared_joint_literal_campaign.v1", "started": now(),
                "status": "running", "argv": sys.argv, "cwd": str(Path.cwd()), "script": identify(__file__),
                "binaries": binaries, "references_file": identify(args.references), "references": references,
                "libraries": libraries, "cpu": args.cpu, "os": platform.platform(), "uname": list(platform.uname()),
                "cpuinfo": Path("/proc/cpuinfo").read_text(), "python": sys.version,
                "settings": {k: str(v) if isinstance(v, Path) else v for k, v in vars(args).items()},
                "matrix": [{k: v for k, v in row.items() if k not in ("pairs", "paired_speed_ratios")}
                           for row in rows], "processes": []}
    save(output / "manifest.json", manifest)
    try:
        for outer in range(args.rounds):
            for index, row in enumerate(rows):
                order = ("baseline", "candidate") if (outer + index) % 2 == 0 else ("candidate", "baseline")
                print(f"[{outer * len(rows) + index + 1}/{args.rounds * len(rows)}] "
                      f"{row['name']}.{row['size']} q{row['quality']} {'/'.join(order)}", flush=True)
                samples, pair = {}, {"round": outer, "order": order, "artifacts": {}}
                for role in order:
                    stem = raw / f"row{index:04d}.r{outer:03d}.{role}"
                    sample_path, csv_path = Path(str(stem) + ".json"), Path(str(stem) + ".csv")
                    command = [taskset, "-c", str(args.cpu), binaries[role]["path"],
                               "--planned-quality", str(row["quality"]), "--quality", str(row["quality"]),
                               "--iterations", str(args.iterations),
                               "--limit", str(row["size"]), "--path", row["fixture"]["path"],
                               "--samples-json", str(sample_path), "--csv", str(csv_path)]
                    if row["quality"] >= 10:
                        command.append("--command-state-max-input-kib=8")
                    for lib_role, library in libraries.items():
                        command.extend(["--libbrotli-" + lib_role, library["path"]])
                    record = {"role": role, "row": index, "round": outer, "argv": command, "started": now()}
                    manifest["processes"].append(record)
                    save(output / "manifest.json", manifest)
                    with Path(str(stem) + ".log").open("wb") as log:
                        result = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT, timeout=args.timeout)
                    record.update(returncode=result.returncode, finished=now())
                    require(result.returncode == 0, f"benchmark failed; see {stem}.log")
                    require(csv_path.is_file() and csv_path.stat().st_size > 0, "missing CSV output")
                    samples[role] = load_sample(sample_path, binaries[role], row["fixture"], row["quality"], args, libraries)
                    pair["artifacts"][role] = str(sample_path.relative_to(output))
                row["paired_speed_ratios"].append(pair_ratio(samples["baseline"], samples["candidate"]))
                row["pairs"].append(pair)
        summary = summarize(rows)
        save(output / "summary.json", summary)
        with (output / "summary.csv").open("w", newline="") as stream:
            writer = csv.writer(stream)
            writer.writerow(("name", "size", "quality", "median_speed_ratio", "bootstrap95_low", "bootstrap95_high"))
            for row in rows:
                writer.writerow((row["name"], row["size"], row["quality"], row["median_speed_ratio"], *row["bootstrap95"]))
        manifest["status"] = "complete_informational_only"
        print(f"Informational geomean {summary['geomean_speed_ratio']:.4f}x; "
              f"{summary['rows_below_control_floor']} rows below 0.98x; review {output / 'summary.json'}", flush=True)
    except BaseException as error:
        manifest.update(status="failed", error=f"{type(error).__name__}: {error}")
        raise
    finally:
        manifest["finished"] = now()
        save(output / "manifest.json", manifest)


if __name__ == "__main__":
    main()
