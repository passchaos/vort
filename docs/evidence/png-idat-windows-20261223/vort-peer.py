#!/usr/bin/env python3
"""Run prepared borrowed-IDAT Vort APIs in one pinned process per PNG."""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import statistics
import struct
import subprocess
import zlib


HERE = Path(__file__).resolve().parent
CASES = ("kodim17.png", "lorem_ipsum_screenshot.png")
ARMS = ("streaming", "windowed")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2) + "\n")


def png_plan(path, oracle, iterations):
    data = path.read_bytes()
    require(sha(data) == oracle["input"], f"{path}: PNG hash mismatch")
    require(data[:8] == b"\x89PNG\r\n\x1a\n", f"{path}: PNG signature")
    pos, chunks, idats = 8, [], []
    while pos < len(data):
        n, kind = struct.unpack_from(">I4s", data, pos)
        start, stop = pos + 8, pos + 8 + n
        require(stop + 4 <= len(data), f"{path}: truncated {kind!r}")
        crc, = struct.unpack_from(">I", data, stop)
        require(zlib.crc32(data[pos + 4:stop]) == crc, f"{path}: {kind!r} CRC")
        chunks.append(kind)
        if kind == b"IDAT":
            idats.append([start, n])
        pos = stop + 4
    require(chunks[0] == b"IHDR" and chunks[-1] == b"IEND" and
            chunks.count(b"IHDR") == chunks.count(b"IEND") == 1, f"{path}: PNG structure")
    first = chunks.index(b"IDAT")
    require(chunks[first:first + len(idats)] == [b"IDAT"] * len(idats), f"{path}: IDAT sequence")
    width, height, depth, color, compression, filters, interlace = struct.unpack_from(">IIBBBBB", data, 16)
    require((depth, compression, filters, interlace) == (8, 0, 0, 0) and color in (2, 6),
            f"{path}: expected non-interlaced 8-bit RGB or RGBA")
    row_bytes = width * (3 if color == 2 else 4)
    require(height * row_bytes == oracle["bytes"], f"{path}: manifest raster shape")
    return dict(path=str(path), width=width, height=height, depth=depth, color=color,
                row_bytes=row_bytes, output_bytes=oracle["bytes"], input_sha256=oracle["input"],
                pixel_sha256=oracle["pixels"], idats=idats, idat_bytes=sum(n for _, n in idats),
                iterations=iterations or oracle["iterations"])


def checked_reports(work, rows, rounds, phase, cpu):
    require(len(rows) == 2 * (rounds + 2), "missing arm/round")
    require(len({r["pid"] for r in rows}) == 1 and rows[0]["pid"] > 0, "worker PID changed")
    timing = {arm: [] for arm in ARMS}
    scratch = {}
    ratios = []
    for cycle in range(rounds + 2):
        warmup = cycle < 2
        number = cycle if warmup else cycle - 2
        pair = {}
        for position, row in enumerate(rows[2 * cycle:2 * cycle + 2]):
            arm = ARMS[(number + phase + position) % 2]
            require((row["arm"], row["warmup"], row["round"]) == (arm, warmup, number), "AB/BA order")
            require(row["cpu_before"] == row["cpu_after"] == cpu, "CPU migration")
            require(row["iterations"] == (1 if warmup else work["iterations"]) and row["elapsed_ns"] > 0,
                    "sample length")
            require(row["idat_count"] == len(work["idats"]) and row["zlib_input_read"] == work["idat_bytes"],
                    "IDAT consumption")
            require(row["rows"] == work["height"] and row["output_bytes"] == work["output_bytes"] and
                    row["sha256"] == work["pixel_sha256"], "full raster oracle")
            buffers = {key: row[key] for key in ("history_bytes", "filtered_row_bytes", "previous_row_bytes")}
            wanted_row = work["row_bytes"] if arm == "streaming" else 0
            require(buffers["filtered_row_bytes"] == buffers["previous_row_bytes"] == wanted_row and
                    buffers["history_bytes"] > 0 and sum(buffers.values()) == row["scratch_bytes"], "scratch contract")
            require(scratch.setdefault(arm, buffers) == buffers, "scratch size changed")
            pair[arm] = row["elapsed_ns"]
            if not warmup:
                timing[arm].append(row["elapsed_ns"] / row["iterations"])
        if not warmup:
            ratios.append(pair["streaming"] / pair["windowed"])
    return dict(worker_pid=rows[0]["pid"], idat_count=len(work["idats"]), idat_bytes=work["idat_bytes"],
                output_bytes=work["output_bytes"], pixel_sha256=work["pixel_sha256"],
                scratch={arm: buffers | {"total_bytes": sum(buffers.values())} for arm, buffers in scratch.items()},
                median_ns_per_decode={arm: statistics.median(values) for arm, values in timing.items()},
                median_paired_speedup=statistics.median(ratios)), ratios


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--output", type=Path, required=True)
    p.add_argument("--worker", type=Path, default=HERE / "vort-peer")
    p.add_argument("--stats", type=Path, default=HERE / "pair-stats")
    p.add_argument("--manifest", type=Path, default=HERE / "manifest.json")
    p.add_argument("--image-root", type=Path, default=Path("/home/passchaos/Work/image-png/tests/benches"))
    p.add_argument("--cpu", type=int, default=6)
    p.add_argument("--rounds", type=int, default=16)
    p.add_argument("--iterations", type=int, help="override the fixture's locked batch length")
    args = p.parse_args()
    require(args.rounds >= 16 and args.rounds % 2 == 0, "need an even number of at least 16 pairs")
    require(args.iterations is None or args.iterations > 0, "invalid iterations")
    worker = args.worker.resolve()
    require(os.access(worker, os.X_OK), f"missing worker: {worker}")
    os.sched_setaffinity(0, {args.cpu})
    require(os.sched_getaffinity(0) == {args.cpu}, "CPU affinity")
    manifest = json.loads(args.manifest.read_text())
    cases = {name: png_plan((args.image_root / name).resolve(), manifest[name], args.iterations) for name in CASES}
    directory = args.output.resolve()
    directory.mkdir(parents=True)
    stats = args.stats.resolve()
    use_stats = os.access(stats, os.X_OK)
    write_json(directory / "plan.json", dict(
        worker=str(worker), worker_sha256=sha(worker.read_bytes()), harnessz_stats=str(stats),
        stats_sha256=sha(stats.read_bytes()) if use_stats else None, manifest_sha256=sha(args.manifest.read_bytes()),
        source_sha256={n: sha((HERE / n).read_bytes()) for n in ("vort-peer.py", "vort-peer.zig", "build-vort-peer.sh")},
        kernel=platform.release(), architecture=platform.machine(), cpu=args.cpu, rounds=args.rounds, cases=cases,
        clock="CLOCK_PROCESS_CPUTIME_ID", arms=list(ARMS), warmup_pairs=2, warmup_iterations=1,
        order="AB/BA on alternating pairs, inverted for the second fixture", ratio="streaming ns / windowed ns",
        policy=dict(ignore_adler=False, allow_trailing_data=False, enforce_window_distance=True),
        timed_scope="prepared IDAT slices, reusable output and caller-owned scratch; result sizes checked on every call",
        hash_scope="complete raster after every arm batch, outside the timer"))
    records, summary = [], {}
    for phase, (name, work) in enumerate(cases.items()):
        cmd = [str(worker), work["path"], work["input_sha256"], work["pixel_sha256"], str(work["width"]),
               str(work["height"]), str(work["depth"]), str(work["color"]), str(args.rounds),
               str(work["iterations"]), str(phase), str(len(work["idats"]))]
        for offset, size in work["idats"]:
            cmd.extend((str(offset), str(size)))
        raw = directory / (name + ".jsonl")
        with raw.open("w") as stream:
            subprocess.run(cmd, stdout=stream, check=True)
        rows = [json.loads(line) for line in raw.read_text().splitlines()]
        summary[name], ratios = checked_reports(work, rows, args.rounds, phase, args.cpu)
        records.append(dict(cohort="vort-prepared-idat", fixture=name, peer="streaming", ratios=ratios))
        print(f"{name}: {len(ratios)} pairs, median streaming/windowed {statistics.median(ratios):.4f}x", flush=True)
    ratio_file = directory / "ratios.json"
    write_json(ratio_file, records)
    if use_stats:
        text = subprocess.check_output([str(stats), str(ratio_file)], text=True)
        (directory / "harnessz.jsonl").write_text(text)
        recalculated = [json.loads(line) for line in text.splitlines()]
        require(len(recalculated) == len(records), "missing harnessz rows")
        for record, row in zip(records, recalculated):
            require(all(row[k] == record[k] for k in ("cohort", "fixture", "peer")) and
                    row["pairs"] == len(record["ratios"]), "harnessz row identity")
            require(math.isclose(row["median"], statistics.median(record["ratios"]), rel_tol=1e-12) and
                    math.isclose(row["geomean"], statistics.geometric_mean(record["ratios"]), rel_tol=1e-12),
                    "harnessz paired statistic mismatch")
            summary[row["fixture"]]["harnessz"] = row
    else:
        print(f"pair-stats executable unavailable; ratio input is {ratio_file}", flush=True)
    write_json(directory / "summary.json", summary)


if __name__ == "__main__":
    main()
