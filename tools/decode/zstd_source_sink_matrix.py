"""Capture or replay the pinned Zstd source/sink matrix over frozen Silesia wires."""
import argparse
import csv
import fcntl
import hashlib
import json
import math
import os
from pathlib import Path
import statistics
import subprocess
import tempfile
from urllib.parse import quote_from_bytes

from evidence import bootstrap_log_mean, positive_integer, require, validate_manifest
from fixtures import LEVELS, SILESIA, sha256
from matrix import ROOT, child_total_ns, environment, least_delayed_child, source_state, write_json

SCHEDULE = {"65536": 32, "1048576": 8, "full": 1}
RETAINED_FIELDS = {"vort": ("decoder", "history", "staging", "literal_page", "sequence_page"),
                   "reference": ("context", "input_page", "output_page")}
EPOCH_SCHEMA = "vort.zstd.source-sink-matrix.v1"
PROBE_SCHEMA = "vort.zstd.source-sink-compare.v1"
SEED = 0x20261111


def digest(data):
    return hashlib.sha256(data).hexdigest()


def verify_source(state):
    require(state["revision"] and digest(json.dumps(state["sha256"], sort_keys=True).encode()) ==
            state["digest"], "Invalid source registry provenance")


def frozen_fixtures(frozen):
    validate_manifest(frozen)
    verify_source(frozen["source"])
    require(set(frozen["config"]["sizes"]) == SCHEDULE.keys(), "Expected all three frozen size classes")
    reference = frozen["references"]["zstd"]
    require(Path(reference["path"]).is_absolute() and reference["version"] and
            reference["source_revision"] and reference["header_sha256"] and
            reference["path"] in reference["file_sha256"], "Missing frozen libzstd provenance")
    fixtures = [fixture for fixture in frozen["fixtures"] if fixture["codec"] == "zstd"]
    require(len(fixtures) == len(SILESIA) * len(SCHEDULE) * len(LEVELS["zstd"]) == 72,
            "Expected 72 frozen Zstd fixtures")
    plain_metadata = {}
    for fixture in fixtures:
        size = fixture["size"]
        for count in ("input_bytes", "encoded_bytes"):
            require(positive_integer(fixture[count]), f"Invalid size for {fixture['key']}")
        require(size == "full" or fixture["input_bytes"] == int(size), "Frozen prefix size drift")
        for path in ("input_path", "encoded_input_path"):
            require(Path(fixture[path]).is_absolute(), f"Relative frozen path for {fixture['key']}")
        first_byte = fixture["input_first_byte"]
        require(type(first_byte) is int and 0 <= first_byte <= 255, "Invalid frozen first byte")
        require(fixture["scope"] == "silesia" and
                fixture["generator"] == {"api": "ZSTD_compress", "version": reference["version"],
                                         "level": fixture["level"]},
                f"Unexpected fixture generator for {fixture['key']}")
        plain = tuple(fixture[field] for field in ("input_path", "input_bytes",
                                                   "input_sha256", "input_first_byte"))
        require(plain_metadata.setdefault((fixture["name"], size), plain) == plain,
                f"Inconsistent frozen plain input for {fixture['key']}")
    return fixtures, reference


def verify_live_files(fixtures, reference):
    checked = {}
    for fixture in fixtures:
        for prefix, path_key in (("input", "input_path"), ("encoded", "encoded_input_path")):
            path = Path(fixture[path_key])
            if path not in checked:
                with path.open("rb") as source:
                    first_byte = source.read(1)
                checked[path] = (path.stat().st_size, sha256(path), first_byte)
            size, file_hash, first_byte = checked[path]
            require(size == fixture[f"{prefix}_bytes"] and file_hash == fixture[f"{prefix}_sha256"],
                    f"Frozen fixture bytes changed: {path}")
            if prefix == "input":
                require(first_byte == bytes([fixture["input_first_byte"]]), f"Wrong first byte: {path}")
    path = reference["path"]
    require(sha256(path) == reference["file_sha256"][path], "Frozen libzstd bytes changed")


def validate_config(config):
    require(type(config["cpu"]) is int and config["cpu"] >= 0 and
            positive_integer(config["max_io"]) and config["iterations"] == SCHEDULE,
            "Invalid CPU, callback cap or iteration schedule")
    require(positive_integer(config["rounds"]) and config["rounds"] >= 2 and
            config["rounds"] % 2 == 0 and type(config["warmup"]) is int and
            config["warmup"] >= 0 and config["warmup"] % 2 == 0,
            "Sampling counts must balance order")
    require(type(config["children"]) is int and config["children"] >= 3 and
            type(config["bootstrap"]) is int and config["bootstrap"] >= 100,
            "Expected at least three children and 100 bootstrap resamples")


def probe_argv(epoch, fixture, reference):
    config = epoch["config"]
    return [epoch["probe"], "--input", fixture["input_path"],
            "--encoded-input", fixture["encoded_input_path"], "--libzstd", reference["path"],
            "--read-size", str(config["max_io"]), "--write-size", str(config["max_io"]),
            "--iterations", str(config["iterations"][fixture["size"]]),
            "--rounds", str(config["rounds"]), "--warmup", str(config["warmup"])]


def validate_probe(report, fixture, reference, epoch, argv):
    config = epoch["config"]
    iterations = config["iterations"][fixture["size"]]
    expected = {key: fixture[key] for key in ("input_bytes", "encoded_bytes", "input_path",
                                              "encoded_input_path", "input_sha256", "encoded_sha256")}
    expected.update(schema=PROBE_SCHEMA, reference_version=reference["version"], iterations=iterations,
                    rounds=config["rounds"], warmup=config["warmup"],
                    read_size=config["max_io"], write_size=config["max_io"], reference_path=reference["path"],
                    lifecycle="retained-workspaces", vort_api="ZstdSourceSinkDecoder.init+pump",
                    reference_api="ZSTD_DCtx_reset(session_only)+ZSTD_decompressStream")
    for key, value in expected.items():
        require(type(report[key]) is type(value) and report[key] == value, f"Probe {key} mismatch")
    mapped = {path for path in report["loaded_shared_library_paths"] if Path(path).name.startswith("libzstd.so")}
    require(mapped == {reference["path"]}, "Wrong or mixed libzstd mapping")
    command = " ".join(quote_from_bytes(os.fsencode(arg), safe="-._/:=").replace("~", "%7E")
                       for arg in argv)
    expected_provenance = {
        "provenance_version": 1, "optimize": "ReleaseFast", "target_arch": "x86_64",
        "target_os": "linux", "target_abi": "gnu", "target_cpu": config["target_cpu"],
        "cpu_model": epoch["environment"]["cpu_model"], "zig_version": epoch["environment"]["zig_version"],
        "cpu_affinity": str(config["cpu"]), "affinity_cpu_count": 1, "benchmark_threads": 1,
        "codec_thread_policy": "single", "executable_sha256": epoch["probe_sha256"], "command": command,
    }
    for key, value in expected_provenance.items():
        require(type(report["provenance"][key]) is type(value) and report["provenance"][key] == value,
                f"Probe provenance {key} mismatch")
    for field in ("output_per_batch", "guards_per_batch", "exact_counts_per_decode"):
        require(report["validation"][field] is True, f"Missing probe validation: {field}")
    for side in ("vort", "reference"):
        counters = report["callbacks"][side]
        for direction, length in (("read", fixture["encoded_bytes"]), ("write", fixture["input_bytes"])):
            calls = counters[f"{direction}_calls"]
            transferred = counters[f"{direction}_bytes"]
            require(positive_integer(calls) and positive_integer(transferred) and
                    calls <= transferred <= calls * config["max_io"],
                    f"Unexpected {side} {direction} callback totals")
            # A seekable source can reread or skip ranges independently of logical consumption.
            if side == "reference" or direction == "write":
                require(transferred == length, f"Wrong {side} {direction} byte count")
    retained = report["retained"]
    require(set(retained) == set(RETAINED_FIELDS), "Missing retained workspace measurements")
    for side, fields in RETAINED_FIELDS.items():
        require(isinstance(retained[side], dict) and set(retained[side]) == set(fields) and
                all(type(value) is int and value >= 0 for value in retained[side].values()),
                f"Invalid {side} retained workspace fields")
    mix = (iterations * (fixture["input_bytes"] + fixture["input_first_byte"])) % (1 << 64)
    for field, offset, length in (("warmup_pairs", 0, config["warmup"]),
                                  ("pairs", config["warmup"], config["rounds"])):
        require(len(report[field]) == length, f"Dropped or extra {field}")
        for pair_id, pair in enumerate(report[field], offset):
            require(type(pair["pair_id"]) is int and pair["pair_id"] == pair_id and
                    pair["first"] == ("vort" if pair_id % 2 == 0 else "reference"), "Unbalanced pair order")
            for side in ("vort", "reference"):
                require(positive_integer(pair[f"{side}_ns"]) and type(pair[f"{side}_mix"]) is int and
                        pair[f"{side}_mix"] == mix, f"Invalid {side} pair time or mix")
            require(pair.get("vort_counters") is None, "Unexpected PMU counters in wall-time evidence")


def read_child(row_dir, index, fixture, reference, epoch, argv):
    try:
        files = {field: (row_dir / f"child{index}.{field}").read_bytes()
                 for field in ("stdout.json", "stderr.txt", "rss.txt")}
        report = json.loads(files["stdout.json"])
        validate_probe(report, fixture, reference, epoch, argv)
        rss = int(files["rss.txt"])
        require(rss >= 0, "Invalid isolated child RSS")
    except (KeyError, OSError, TypeError, ValueError) as error:
        raise ValueError(f"{row_dir}/child{index}: {error}") from error
    return report, {"sha256": {name: digest(data) for name, data in files.items()},
                    "rss_kib": rss, "total_ns": child_total_ns(report)}


def read_row(row_dir, fixture, reference, epoch, epoch_sha):
    argv = probe_argv(epoch, fixture, reference)
    record = json.loads((row_dir / "row.json").read_bytes())
    require((record["fixture_key"], record["epoch_manifest_sha256"], record["argv"]) ==
            (fixture["key"], epoch_sha, ["taskset", "-c", str(epoch["config"]["cpu"])] + argv),
            f"Wrong row binding: {row_dir}")
    reports, children = zip(*(read_child(row_dir, child, fixture, reference, epoch, argv)
                              for child in range(epoch["config"]["children"])))
    selected = least_delayed_child(reports)
    require(record["children"] == list(children) and record["selected"] == selected,
            f"Child hashes, RSS or selection changed: {row_dir}")
    return fixture, reports[selected], children[selected]["rss_kib"]


def capture_row(row_dir, fixture, reference, epoch, epoch_sha, timeout):
    # A failed attempt keeps its sidecars in this directory. A complete row
    # becomes visible only once all children and the binding have been checked.
    pending = Path(tempfile.mkdtemp(prefix=f".{row_dir.name}.", dir=row_dir.parent))
    argv = probe_argv(epoch, fixture, reference)
    pinned = ["taskset", "-c", str(epoch["config"]["cpu"])] + argv
    reports, children = [], []
    for index in range(epoch["config"]["children"]):
        prefix = pending / f"child{index}"
        rss = str(prefix) + ".rss.txt"
        command = ["timeout", "--kill-after=5", str(timeout), "/usr/bin/time", "-f", "%M", "-o", rss] + pinned
        with open(str(prefix) + ".stdout.json", "wb") as stdout, open(str(prefix) + ".stderr.txt", "wb") as stderr:
            result = subprocess.run(command, cwd=ROOT, stdout=stdout, stderr=stderr)
        require(result.returncode == 0, f"Probe child {index} exited {result.returncode}; see {pending}")
        report, child = read_child(pending, index, fixture, reference, epoch, argv)
        reports.append(report)
        children.append(child)
    write_json(pending / "row.json", {"fixture_key": fixture["key"], "epoch_manifest_sha256": epoch_sha,
                                     "argv": pinned, "children": children, "selected": least_delayed_child(reports)})
    pending.rename(row_dir)


def publish(out, epoch, fixtures, completed):
    groups = {}
    for fixture, report, _rss in completed:
        for group in ("all", f"size/{fixture['size']}", f"level/{fixture['level']}"):
            groups.setdefault(group, []).append(report)
    config = epoch["config"]
    stats = {group: dict(bootstrap_log_mean(reports, SEED + index, config["bootstrap"]), rows=len(reports))
             for index, (group, reports) in enumerate(sorted(groups.items()))}
    summary = {"schema": "vort.zstd.source-sink-matrix-summary.v1", "complete": len(completed) == len(fixtures),
               "completed_rows": len(completed), "expected_rows": len(fixtures), "max_io": config["max_io"],
               "groups": stats, "rss_scope": "whole isolated child including input/output and validation buffers",
               "selection_policy": "first minimum of summed Vort and reference time over measured pairs"}
    matrix = out / "matrix.csv"
    temporary = matrix.with_suffix(".csv.tmp")
    with temporary.open("w", newline="") as target:
        writer = csv.writer(target)
        callbacks = ("read_calls", "read_bytes", "write_calls", "write_bytes")
        writer.writerow(("name", "size", "level", "read_size", "write_size", "iterations", "input_bytes",
                         "encoded_bytes", "vort_median_ns", "reference_median_ns", "paired_time_ratio",
                         "rss_kib", "vort_retained_bytes", "reference_retained_bytes") +
                        tuple(f"{side}_{key}" for side in ("vort", "reference") for key in callbacks))
        for fixture, report, rss in completed:
            pairs = report["pairs"]
            paired_ratio = math.exp(statistics.mean(math.log(pair["vort_ns"] / pair["reference_ns"])
                                                    for pair in pairs))
            writer.writerow(tuple(fixture[key] for key in ("name", "size", "level")) +
                            tuple(report[key] for key in ("read_size", "write_size", "iterations",
                                                          "input_bytes", "encoded_bytes")) +
                            (statistics.median(pair["vort_ns"] for pair in pairs),
                             statistics.median(pair["reference_ns"] for pair in pairs), paired_ratio, rss) +
                            tuple(sum(report["retained"][side].values()) for side in ("vort", "reference")) +
                            tuple(report["callbacks"][side][key] for side in ("vort", "reference")
                                  for key in callbacks))
    temporary.replace(matrix)
    write_json(out / "summary.json", summary)
    print(json.dumps(summary), flush=True)


def assert_live_epoch(epoch):
    require(source_state() == epoch["source"], "Current source changed since epoch freeze")
    require(sha256(epoch["probe"]) == epoch["probe_sha256"], "Probe changed since epoch freeze")
    require(environment(epoch["config"]["cpu"]) == epoch["environment"], "Host policy changed since epoch freeze")


def execute(args, out):
    epoch_path = out / "manifest.json"
    frozen_path = out / "frozen-manifest.json"
    run = args.mode == "run"
    frozen_bytes = (Path(args.frozen_manifest) if run else frozen_path).read_bytes()
    frozen = json.loads(frozen_bytes)
    fixtures, reference = frozen_fixtures(frozen)
    frozen_sha = digest(frozen_bytes)
    if run:
        require(args.limit >= 0 and args.timeout > 0, "Invalid row limit or timeout")
        probe = Path(args.probe).resolve(strict=True)
        cpu = args.cpu if args.cpu is not None else frozen["config"]["cpu"]
        config = {"cpu": cpu, "target_cpu": frozen["config"]["target_cpu"], "max_io": args.max_io,
                  "iterations": SCHEDULE, "rounds": args.rounds, "warmup": args.warmup,
                  "children": args.children, "bootstrap": args.bootstrap}
        validate_config(config)
        require(cpu in os.sched_getaffinity(0), "Benchmark CPU is outside available affinity")
        verify_live_files(fixtures, reference)
        expected = {"schema": EPOCH_SCHEMA, "config": config, "frozen_manifest_sha256": frozen_sha,
                    "probe": str(probe), "probe_sha256": sha256(probe), "source": source_state(),
                    "environment": environment(cpu)}
        if not epoch_path.exists():
            temporary = frozen_path.with_suffix(".json.tmp")
            temporary.write_bytes(frozen_bytes)
            temporary.replace(frozen_path)
            write_json(epoch_path, expected)
    epoch_bytes = epoch_path.read_bytes()
    epoch_sha = digest(epoch_bytes)
    epoch = json.loads(epoch_bytes)
    require(epoch["schema"] == EPOCH_SCHEMA and epoch["frozen_manifest_sha256"] == frozen_sha and
            sha256(frozen_path) == frozen_sha, "Epoch or copied frozen manifest mismatch")
    validate_config(epoch["config"])
    verify_source(epoch["source"])
    if run:
        require(epoch == expected, "Run configuration, source, executable or host changed; use a separate epoch")
    rows = out / "rows"
    if run:
        rows.mkdir(exist_ok=True)
    completed = []
    for index, fixture in enumerate(fixtures):
        row_dir = rows / fixture["key"].replace("/", "_")
        if run and not row_dir.exists() and (not args.limit or index < args.limit):
            assert_live_epoch(epoch)
            capture_row(row_dir, fixture, reference, epoch, epoch_sha, args.timeout)
            print(f"row {index + 1}/{len(fixtures)} {fixture['key']}", flush=True)
        if row_dir.exists():
            completed.append(read_row(row_dir, fixture, reference, epoch, epoch_sha))
    if run:
        assert_live_epoch(epoch)
        verify_live_files(fixtures, reference)
    publish(out, epoch, fixtures, completed)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(dest="mode", required=True)
    run = modes.add_parser("run", help="start or resume a pinned benchmark epoch")
    run.add_argument("--frozen-manifest", required=True)
    run.add_argument("--probe", required=True)
    run.add_argument("--cpu", type=int, help="logical CPU (defaults to the frozen manifest CPU)")
    run.add_argument("--max-io", type=int, default=65536, help="callback cap in both directions")
    run.add_argument("--rounds", type=int, default=6)
    run.add_argument("--warmup", type=int, default=2)
    run.add_argument("--children", type=int, default=3)
    run.add_argument("--bootstrap", type=int, default=2000)
    run.add_argument("--timeout", type=int, default=180, help="maximum seconds per child")
    run.add_argument("--limit", type=int, default=0, help="only start rows in this prefix (zero is all 72)")
    replay = modes.add_parser("replay", help="verify evidence and regenerate the CSV and summary without a probe")
    for mode in (run, replay):
        mode.add_argument("--out-dir", required=True)
    args = parser.parse_args()
    out = Path(args.out_dir).resolve()
    try:
        if args.mode == "run":
            out.mkdir(parents=True, exist_ok=True)
        directory = os.open(out, os.O_RDONLY | os.O_DIRECTORY)
        try:
            fcntl.flock(directory, fcntl.LOCK_EX | fcntl.LOCK_NB)
            execute(args, out)
        finally:
            os.close(directory)
    except (KeyError, OSError, TypeError, ValueError) as error:
        raise SystemExit(str(error)) from error


if __name__ == "__main__":
    main()
