#!/usr/bin/env python3
"""Replay the frozen 7aea36c baseline; never execute the measured probe.

The archive contains its measured-revision Python validators, so offline replay
does not need the original fixtures, libraries, executable, or current helpers.
--verify-live additionally hashes those external files. Historical Git blobs are
checked when the frozen commit is available; current HEAD is never substituted.
"""
import argparse
from collections import defaultdict
from contextlib import contextmanager
import copy
import csv
import hashlib
import importlib
import io
import json
import math
from pathlib import Path
import re
import statistics
import subprocess
import sys
import tarfile
import tempfile

HERE = Path(__file__).resolve().parent
REVISION = "7aea36c41805e81e72e309f97d01073e98b33afa"
SOURCE_DIGEST = "e1398363d8433807e50ed2a5dc22b8001481a3a94e62b623fb5ce634590436c0"
PROBE_SHA256 = "3be3e8b57050c9137a25bac491759e33e11d8ecbd50e652a3682a9119aeeeab6"
BUILD = "zig build -j2 build-decode-compare -Doptimize=ReleaseFast -Dcpu=skylake+pku+sgx"
HELPERS = tuple("tools/decode/" + name + ".py" for name in ("evidence", "matrix", "fixtures", "pmu_evidence"))
CONFIG = dict(cpu=15, target_cpu="skylake+pku+sgx", rounds=6, warmup=2,
              sizes=["65536", "1048576", "full"], lifecycles=["cold", "prepared"],
              iterations={"65536": 100, "1048576": 20, "full": 1}, children=3)
RSS_SCOPE = "whole isolated child including loaded libraries, input/output buffers, validation and contexts; not codec-only heap"
SELECTION = "first minimum of sum(vort_ns + reference_ns) over all six measured pairs; three children; warmup excluded"
RESAMPLES, AGGREGATE_SEED = 2000, 0x20261210
COUNTS = {"fixtures": 216, "selected_reports": 360, "raw_children": 1080,
          "raw_measured_pairs": 6480, "raw_warmup_pairs": 2160, "selected_measured_pairs": 2160,
          "rss_sidecars": 1440, "empty_stderr_sidecars": 1440, "row_members": 3600, "archive_members": 3609}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha_bytes(value):
    return hashlib.sha256(value).hexdigest()


def identity(path):
    path = Path(path)
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return {"sha256": digest.hexdigest(), "bytes": path.stat().st_size}


def json_bytes(value):
    return (json.dumps(value, indent=2, allow_nan=False) + "\n").encode()


def find_repo(folder=HERE):
    return next((p for p in (folder, *folder.parents) if (p / ".git").exists()), None)


def source_git_audit(manifest, repo):
    """Hash historical blobs in one persistent git process, without checkout."""
    unavailable = {"available": False, "verified_files": 0, "blob_registry_sha256": None}
    if repo is None or subprocess.run(["git", "cat-file", "-e", REVISION + "^{commit}"], cwd=repo,
                                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode:
        return unavailable
    tree = subprocess.check_output(["git", "ls-tree", "-rz", REVISION], cwd=repo)
    blobs = {}
    for record in tree.split(b"\0"):
        if record:
            meta, name = record.split(b"\t", 1)
            _, kind, object_id = meta.split()
            if kind == b"blob":
                blobs[name.decode()] = object_id.decode()
    expected = manifest["source"]["sha256"]
    require(set(expected) <= set(blobs), "Frozen source registry contains files absent from Git revision")
    selected = {name: blobs[name] for name in sorted(expected)}
    with subprocess.Popen(["git", "cat-file", "--batch"], cwd=repo, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE) as child:
        for name, object_id in selected.items():
            child.stdin.write((object_id + "\n").encode())
            child.stdin.flush()
            reported, kind, length = child.stdout.readline().split()
            require(reported.decode() == object_id and kind == b"blob", "Unexpected Git batch object")
            content = child.stdout.read(int(length))
            require(len(content) == int(length) and child.stdout.read(1) == b"\n", "Truncated Git object")
            require(sha_bytes(content) == expected[name], "Frozen Git blob SHA256 mismatch: " + name)
        child.stdin.close()
        require(child.wait() == 0, "Git source audit failed")
    return {"available": True, "verified_files": len(selected),
            "blob_registry_sha256": sha_bytes(json.dumps(selected, sort_keys=True).encode())}


def check_registry(files):
    manifest = json.loads(files["matrix/manifest.json"])
    initial = json.loads(files["epoch/initial.json"])
    source = manifest["source"]
    require(source["revision"] == initial["revision"] == REVISION, "Wrong frozen revision")
    require(source["digest"] == SOURCE_DIGEST == sha_bytes(json.dumps(source["sha256"], sort_keys=True).encode()),
            "Wrong frozen source registry digest")
    require(manifest["probe_sha256"] == initial["probe_sha256"] == PROBE_SHA256, "Wrong frozen executable")
    require(initial["build"] == BUILD, "Frozen compiler flags differ")
    require(len(source["sha256"]) == 2340, "Source registry coverage changed")
    for name in HELPERS:
        require(sha_bytes(files[name]) == source["sha256"][name], "Archived validator differs from frozen source: " + name)
    return manifest


@contextmanager
def measured_helpers(files):
    """Import only the four hash-bound helper snapshots, never their main()."""
    names = [Path(name).stem for name in HELPERS]
    saved = {name: sys.modules.pop(name, None) for name in names}
    with tempfile.TemporaryDirectory(prefix="vort-decode-baseline-replay-") as directory:
        for name in HELPERS:
            (Path(directory) / Path(name).name).write_bytes(files[name])
        sys.path.insert(0, directory)
        try:
            yield importlib.import_module("evidence"), importlib.import_module("matrix")
        finally:
            sys.path.remove(directory)
            for name, previous in saved.items():
                sys.modules.pop(name, None)
                if previous is not None:
                    sys.modules[name] = previous


def encoded_argument(argument):
    safe = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._/:="
    return "".join(chr(byte) if byte in safe else f"%{byte:02X}" for byte in argument.encode())


def validate_probe(probe, task, manifest, evidence, matrix):
    evidence.validate_report(probe, task, manifest, verify_files=False)
    codec = task["fixture"]["codec"]
    exact = codec == "deflate"
    require(probe["warmup_unit"] == "paired-batches-with-iterations-decodes-per-side", "Warmup lifecycle drift")
    require(probe["exact_consumption"] == dict(vort=exact, reference=exact), "Exact consumption claim drift")
    require(probe["validation"] == dict(every_iteration_count=True, full_output_per_batch=True, guards_per_batch=True,
            input_unchanged_per_batch=True, exact_consumption_per_batch=exact,
            prepared_priming=task["lifecycle"] == "prepared"), "Guard/output/priming claims drift")
    require(all(type(v) is bool for v in (*probe["validation"].values(), *probe["exact_consumption"].values())), "Nonboolean validation claim")
    origins = {"deflate": "declared-pinned-header", "zstd": "queried-ZSTD_versionString",
               "brotli": "queried-BrotliEncoderVersion+BrotliDecoderVersion"}
    abis = {"deflate": "opaque-libdeflate_decompressor;LIBDEFLATE_SUCCESS=0;decompress_ex",
            "zstd": "ZSTD-public-C-ABI", "brotli": "Brotli-public-C-ABI"}
    require(probe["reference_version_origin"] == origins[codec] and probe["reference_abi"] == abis[codec], "Reference ABI/origin drift")
    if codec == "brotli":
        abi = probe["brotli_encoder_abi_version"]
        require(f"{abi >> 24}.{(abi >> 12) & 0xfff}.{abi & 0xfff}" == probe["reference_version"], "Brotli encoded ABI version drift")
    else:
        require(probe["brotli_encoder_abi_version"] is None and probe["brotli_decoder_abi_version"] is None, "Unexpected Brotli ABI")
    command = matrix.arguments(manifest["probe"], task, manifest["references"], manifest["config"])
    require(probe["provenance"]["command"] == " ".join(map(encoded_argument, command)), "Probe command provenance drift")


def labels(group):
    keys = ("lifecycle_match", "vort_api", "reference_api", "reference_version", "reference_version_origin", "reference_abi")
    result = {key: group[0]["probe"][key] for key in keys}
    require(all(all(row["probe"][key] == value for key, value in result.items()) for row in group), "Mixed API lifecycle aggregate")
    return result


def group_details(group, statistics_row, matrix):
    result = {**statistics_row, **labels(group)}
    result["ci95_quantity"] = "Vort/reference time ratio"
    result["throughput_ratio_ci95"] = [1 / result["ci95"][1], 1 / result["ci95"][0]]
    for side in ("vort", "reference"):
        rates = [row["task"]["fixture"]["input_bytes"] * row["task"]["iterations"] * 1e9 /
                 (pair[side + "_ns"] * (1 << 20)) for row in group for pair in row["probe"]["pairs"]]
        result[side + "_mib_per_second_geomean"] = math.exp(statistics.mean(map(math.log, rates)))
    rss = [row["rss_kib"] for row in group]
    result["paired_child_rss_kib"] = dict(min=min(rss), median=statistics.median(rss), max=max(rss))
    worst = max(group, key=lambda row: statistics.mean(math.log(p["vort_ns"] / p["reference_ns"]) for p in row["probe"]["pairs"]))
    result["weakest_task"] = matrix.task_id(worst["task"])
    result["weakest_throughput_ratio"] = math.exp(statistics.mean(math.log(p["reference_ns"] / p["vort_ns"]) for p in worst["probe"]["pairs"]))
    return result


def validate_epoch(files, recompute=True):
    manifest = check_registry(files)
    require(manifest["config"] == CONFIG, "Frozen 360-row sampling schedule differs")
    host = manifest["environment"]
    require(host["governor"] == "powersave" and host["logical_cpu"] == 15 and host["zig_version"] == "0.16.0", "Frozen host/power/compiler metadata differs")
    original_summary = json.loads(files["matrix/summary.json"])
    with measured_helpers(files) as (evidence, matrix):
        evidence.validate_manifest(manifest)
        require(len(manifest["tasks"]) == 360 and len(manifest["fixtures"]) == 216, "Incomplete matrix")
        for codec, reference in manifest["references"].items():
            require(re.fullmatch(r"[0-9a-f]{40}", reference["source_revision"]) and reference["compiler"] and reference["flags"], "Missing reference build provenance")
            require(set(reference["file_sha256"]) == set(evidence.reference_files(reference, codec)) and
                    all(re.fullmatch(r"[0-9a-f]{64}", h) for h in reference["file_sha256"].values()), "Reference file identity registry differs")
        for fixture in manifest["fixtures"]:
            codec, level = fixture["codec"], fixture["level"]
            if codec == "deflate":
                generator = dict(api="python.zlib.compressobj", version="1.2.11", level=level, window_bits=-15)
            elif codec == "zstd":
                generator = dict(api="ZSTD_compress", version=manifest["references"][codec]["version"], level=level)
            else:
                generator = dict(api="BrotliEncoderCompress", version=manifest["references"][codec]["version"], quality=level, window_bits=22, mode="generic")
            require(fixture["generator"] == generator, "Frozen wire generator parameters differ")
            require(0 <= fixture["input_first_byte"] <= 255 and fixture["input_bytes"] > 0 and fixture["encoded_bytes"] > 0 and
                    all(re.fullmatch(r"[0-9a-f]{64}", fixture[k]) for k in ("input_sha256", "encoded_sha256")), "Invalid fixture identity")
            require(fixture["size"] == "full" or fixture["input_bytes"] == int(fixture["size"]), "Truncated fixed-size fixture")
        require(original_summary["schema"] == "vort.decode-matrix-summary.v1" and original_summary["complete"] and
                original_summary["completed_rows"] == original_summary["expected_rows"] == 360, "Incomplete original summary")
        require(all(original_summary[k] == v for k, v in matrix.timing_metadata(CONFIG).items()), "Timing scope differs")
        expected = set(HELPERS) | {"matrix/manifest.json", "matrix/summary.json", "matrix/matrix.csv", "epoch/initial.json", "epoch/matrix.log"}
        for task in manifest["tasks"]:
            base = "rows/" + matrix.task_id(task)
            expected.update(base + suffix for suffix in (".json", ".children.json", ".rss.txt", ".stderr.txt"))
            expected.update(base + f".child{i}" + suffix for i in range(3) for suffix in (".rss.txt", ".stderr.txt"))
        require(set(files) == expected and len(files) == 3609, "Dropped, extra or unexpected archive members")
        rows, spreads, selected_counts = [], [], [0, 0, 0]
        for task in manifest["tasks"]:
            base = "rows/" + matrix.task_id(task)
            row, children = json.loads(files[base + ".json"]), json.loads(files[base + ".children.json"])
            require(row["task"] == task, "Row task binding differs")
            validate_probe(row["probe"], task, manifest, evidence, matrix)
            require(row["argv"] == ["taskset", "-c", "15"] + matrix.arguments(manifest["probe"], task, manifest["references"], CONFIG), "Row invocation differs")
            require(type(row["rss_kib"]) is int and row["rss_scope"] == RSS_SCOPE and
                    math.isfinite(row["completed_unix"]) and row["completed_unix"] > 0, "Row RSS/completion scope differs")
            require(len(children) == row["children"]["count"] == 3, "Raw child count differs")
            require(type(row["children"]["selected"]) is int, "Noninteger child selection")
            totals = []
            for index, child in enumerate(children):
                require(type(child["index"]) is int and child["index"] == index, "Raw child order differs")
                validate_probe(child["probe"], task, manifest, evidence, matrix)
                require(type(child["rss_kib"]) is int and child["rss_kib"] == int(files[base + f".child{index}.rss.txt"]) > 0, "Child RSS differs")
                require(files[base + f".child{index}.stderr.txt"] == b"", "Nonempty child stderr")
                totals.append(matrix.child_total_ns(child["probe"]))
            require(totals == row["children"]["total_ns"], "Combined child times differ")
            selected = matrix.least_delayed_child([child["probe"] for child in children])
            require(selected == row["children"]["selected"], "Fixed least-combined-time child selection differs")
            require(children[selected]["probe"] == row["probe"] and children[selected]["rss_kib"] == row["rss_kib"], "Selected child report differs")
            require(files[base + ".rss.txt"] == files[base + f".child{selected}.rss.txt"] and files[base + ".stderr.txt"] == b"", "Selected sidecars differ")
            selected_counts[selected] += 1
            spreads.append(max(totals) / min(totals))
            rows.append(row)
        csv_reader = csv.DictReader(io.StringIO(files["matrix/matrix.csv"].decode()))
        require(csv_reader.fieldnames == ["codec", "name", "size", "level", "lifecycle", "input_bytes", "encoded_bytes",
                "vort_median_ns", "reference_median_ns", "time_ratio", "rss_kib"], "CSV column schema differs")
        csv_rows = list(csv_reader)
        require(len(csv_rows) == len(rows), "CSV silently dropped rows")
        for csv_row, row in zip(csv_rows, rows):
            fixture, probe = row["task"]["fixture"], row["probe"]
            values = {key: fixture[key] for key in ("codec", "name", "size", "level", "input_bytes", "encoded_bytes")}
            values.update(lifecycle=row["task"]["lifecycle"], **probe["summary"],
                          time_ratio=probe["summary"]["vort_median_ns"] / probe["summary"]["reference_median_ns"], rss_kib=row["rss_kib"])
            require(csv_row == {key: str(value) for key, value in values.items()}, "CSV row/median/ratio differs")
        log_lines = files["epoch/matrix.log"].decode().splitlines()
        require(json.loads(log_lines[-1]) == original_summary, "Campaign log final summary differs")
        progress = [line for line in log_lines if line.startswith("row ")]
        expected_progress = [f"row {i + 1}/360 {matrix.task_id(row['task'])}: median-time-ratio="
                             f"{row['probe']['summary']['vort_median_ns'] / row['probe']['summary']['reference_median_ns']:.4f} "
                             f"child-spread={spreads[i]:.3f}" for i, row in enumerate(rows)]
        require(progress == expected_progress, "Campaign progress omits/reorders rows or changes reported statistics")
        if not recompute:
            return manifest, None, None
        size_stats = evidence.summarize(rows, resamples=RESAMPLES)
        require(size_stats == original_summary["groups"], "Original size-group CIs do not reproduce")
        groups, size_groups = defaultdict(list), defaultdict(list)
        for row in rows:
            key = row["task"]["fixture"]["codec"] + "/" + row["task"]["lifecycle"]
            groups[key].append(row)
            size_groups[key + "/" + row["task"]["fixture"]["size"]].append(row)
        summary = {**original_summary, "frozen_revision": REVISION, "source_registry_sha256": SOURCE_DIGEST,
                   "probe_sha256": PROBE_SHA256, "selection_policy": SELECTION, "environment": host,
                   "groups": {key: group_details(size_groups[key], stats, matrix) for key, stats in size_stats.items()}}
        aggregate = {"schema": "vort.decode-frozen-aggregate.v1", "frozen_revision": REVISION,
                     "selection_policy": SELECTION, "rss_scope": RSS_SCOPE,
                     "ci_scope": "Fixed rows and fixed selected children; order-stratified timing resampling only, excluding child-selection, host and corpus uncertainty",
                     "groups": {}, "children": {"per_row": 3, "selected_rows": 360, "raw_children": 1080,
                     "selected_measured_pairs": 2160, "raw_measured_pairs": 6480, "raw_warmup_pairs": 2160,
                     "selected_index_counts": selected_counts, "max_total_time_spread": max(spreads),
                     "median_total_time_spread": statistics.median(spreads)}}
        for index, (key, group) in enumerate(sorted(groups.items())):
            stats = evidence.bootstrap_log_mean([row["probe"] for row in group], AGGREGATE_SEED + index, RESAMPLES)
            aggregate["groups"][key] = group_details(group, {"rows": len(group), **stats}, matrix)
        return manifest, summary, aggregate


def verify_live(manifest):
    checked = {}
    for fixture in manifest["fixtures"]:
        for path_key, hash_key, size_key in (("input_path", "input_sha256", "input_bytes"), ("encoded_input_path", "encoded_sha256", "encoded_bytes")):
            path, expected = fixture[path_key], {"sha256": fixture[hash_key], "bytes": fixture[size_key]}
            if path not in checked:
                checked[path] = identity(path)
            require(checked[path] == expected, "Live fixture identity changed: " + path)
        with Path(fixture["input_path"]).open("rb") as handle:
            require(handle.read(1) == bytes([fixture["input_first_byte"]]), "Live fixture first byte differs")
    for reference in manifest["references"].values():
        for path, digest in reference["file_sha256"].items():
            checked[path] = identity(path)
            require(checked[path]["sha256"] == digest, "Live reference identity changed: " + path)
    checked[manifest["probe"]] = identity(manifest["probe"])
    require(checked[manifest["probe"]]["sha256"] == PROBE_SHA256, "Live probe identity changed")
    return checked


def read_archive(path, expected_members=3609):
    with tarfile.open(path, "r:xz") as archive:
        members = archive.getmembers()
        require(len(members) == len({m.name for m in members}) == expected_members, "Duplicate or missing tar members")
        require(all(m.isfile() and not Path(m.name).is_absolute() and ".." not in Path(m.name).parts for m in members), "Unsafe/non-file archive member")
        return {member.name: archive.extractfile(member).read() for member in members}


def validate_diagnostics(files, baseline_manifest, baseline_manifest_bytes):
    """Validate archived semantic diagnostics without executing probes."""
    def read(name):
        require(name in files, "Missing diagnostic artifact: " + name)
        return json.loads(files[name])

    def uint(value):
        return type(value) is int and 0 <= value < 1 << 64

    def fraction(n, d):
        return n / d if d else None

    def coverage(pair_count, eligible, decoded):
        return {"paired_literals": 2 * pair_count,
                "eligible_literal_fraction": fraction(2 * pair_count, eligible),
                "decoded_byte_fraction": fraction(2 * pair_count, decoded)}

    overlay = {
        "build.zig", "build/br_decode_mozilla.zig", "src/br.zig",
        "src/br/diagnostics/meta_blocks.zig", "src/br/diagnostics/meta_blocks_tests.zig",
        "build/br_literal_pair_diagnostics.zig", "src/br/diagnostics/literal_pairs.zig",
        "src/br/diagnostics/literal_pairs_tests.zig",
        "tools/br/decode_mozilla/literal_pair_probe.zig",
        "tools/br/decode_mozilla/literal_pair_wasm_gate.js",
    }
    expected = {"coverage/index.json", "scope-coverage/index.json", "scope-source.json",
                "scope-probe.identity.json", "legacy-probe.identity.json", "provenance.json",
                "logs/literal-pair-scope-native-gate.log", "logs/literal-pair-scope-wasm-gate.log"}
    expected.update("sources/" + name for name in overlay)
    source, provenance = read("scope-source.json"), read("provenance.json")
    legacy_id, scope_id = read("legacy-probe.identity.json"), read("scope-probe.identity.json")
    legacy, scoped = read("coverage/index.json"), read("scope-coverage/index.json")
    baseline_hash = sha_bytes(baseline_manifest_bytes)
    require(source["base"] == legacy["source_revision"] == REVISION[:7], "Wrong diagnostic base")
    require(set(source["files"]) == overlay, "Wrong diagnostic source overlay")
    for name, digest in source["files"].items():
        require(sha_bytes(files["sources/" + name]) == digest, "Diagnostic source hash: " + name)
    require(source["command"] == "zig build -j2 build-br-literal-pair-probe -Doptimize=ReleaseFast -Dcpu=skylake+pku+sgx",
            "Wrong diagnostic build command")
    require(provenance["legacy_source_status"] == "recorded-base-and-hash-bound-executable; exact modified source unavailable",
            "Legacy diagnostic source scope changed")
    require(provenance["scope_source_status"] == "recorded-base-plus-hash-bound-ten-file-overlay",
            "Scoped diagnostic source scope changed")
    for family, probe_identity in (("legacy", legacy_id), ("scope", scope_id)):
        require(probe_identity["path"] == provenance[family + "_probe_path"] and Path(probe_identity["path"]).is_absolute(),
                "Wrong diagnostic executable path")
        require(uint(probe_identity["bytes"]) and probe_identity["bytes"] > 0, "Wrong diagnostic executable size")
        require(type(probe_identity["sha256"]) is str and len(probe_identity["sha256"]) == 64
                and all(c in "0123456789abcdef" for c in probe_identity["sha256"]), "Wrong executable digest")
    require(legacy_id["sha256"] == legacy["probe_sha256"] == "8eff5b0ae4d5fba96a426bd5b881c86f3bfbb77ccf87c15ec7dac08f3cfe2218",
            "Legacy diagnostic executable binding drift")
    require(scope_id["sha256"] == source["probe_sha256"], "Scoped diagnostic executable binding drift")
    require(legacy["fixture_manifest_sha256"] == baseline_hash, "Diagnostic baseline manifest changed")
    require(legacy["diagnostic_only"] is True and scoped["diagnostic_only"] is True, "Diagnostic scope missing")
    require(scoped["source_binding"] == "../scope-source.json", "Wrong scoped source binding")
    fixtures = {f["key"]: f for f in baseline_manifest["fixtures"] if f["codec"] == "brotli"}
    require(len(fixtures) == 72 and len(legacy["rows"]) == 72 and len(scoped["rows"]) == 144, "Incomplete diagnostic matrix")
    inline_routes = {"single_external_literal", "external_auxiliary_zero_postfix", "external_auxiliary_postfix", "external_generic"}
    all_routes = inline_routes | {"flat_literal_tail", "wide9_literal", "paired_wide_literal", "wide10_generic_literal", "generic_prepared", "small_generic"}
    pair_fields = {"pairs", "singles", "singleton_misses", "long_code_misses", "wide_pair_misses", "long_code_literals", "required_table_bytes"}
    sums = ("literal_symbols", "eligible_literals", "runs", "segments")
    maxima = ("max_code_bits", "max_run_literals", "max_segment_literals")
    general = ("meta_block_index", "route", "tree_count", "context_independent", "literal_symbols", "code_length_histogram",
               "max_code_bits", "runs", "segments", "max_run_literals", "max_segment_literals")
    reports, summaries = {}, {}
    build = {"mode": "ReleaseFast", "zig_version": "0.16.0", "target_arch": "x86_64", "target_os": "linux",
             "target_abi": "gnu", "target_cpu_model": "skylake", "pointer_bits": 64, "single_threaded": False}
    guard_scope = "Guards cover caller wire and public validation output; private diagnostic buffers are not guarded"
    source_scope = "An external runner must bind its source digest and build command to executable_sha256"
    legacy_argv0 = legacy["rows"][0]["argv"][0]
    for old, index in ((True, legacy), (False, scoped)):
        for row in index["rows"]:
            label = "legacy_inline" if old else row["scope"].replace("-", "_")
            require(label in {"legacy_inline", "inline_external", "all_prepared"}, "Unknown diagnostic scope")
            scope = "inline_external" if old else label
            limit = 256 if scope == "all_prepared" else 8
            fixture = row["fixture"]
            key = fixture["key"]
            require(key in fixtures and fixture == fixtures[key], "Diagnostic fixture metadata drift")
            require((label, key) not in reports and row["exit_code"] == 0, "Duplicate or failed diagnostic row")
            stem = key.replace("/", "_")
            folder = "coverage" if old else "scope-coverage"
            filename = ("" if old else row["scope"] + "_") + stem + ".json"
            name = folder + "/" + filename
            expected.update((name, name[:-5] + ".stderr"))
            require(Path(row["report"]).name == filename and Path(row["report"]).parent.name == folder, "Diagnostic report path mismatch")
            argv = [legacy_argv0 if old else scope_id["path"], "--input", fixture["encoded_input_path"],
                    "--plain", fixture["input_path"], "--output", row["report"], "--tree-limit", str(limit)]
            if not old:
                require(type(row["limit"]) is int and row["limit"] == limit
                        and row["scope"] in {"inline-external", "all-prepared"}, "Wrong diagnostic scope limit")
                argv += ["--scope", row["scope"]]
            require(row["argv"] == argv and files[name[:-5] + ".stderr"] == b"", "Diagnostic argv or stderr changed")
            report = read(name)
            reports[label, key] = report
            require(report["schema"] == "vort.brotli.literal-pair-coverage.v1" and report["diagnostic"] is True
                    and report["producer_wire_reused_without_recompression"] is True, "Wrong diagnostic report contract")
            for actual, frozen in (("input_path", "encoded_input_path"), ("plain_path", "input_path"),
                                   ("wire_bytes", "encoded_bytes"), ("plain_bytes", "input_bytes"),
                                   ("wire_sha256", "encoded_sha256"), ("plain_sha256", "input_sha256")):
                require(report[actual] == fixture[frozen], "Diagnostic wire/plain identity drift")
            probe_identity = legacy_id if old else scope_id
            require(report["executable_sha256"] == probe_identity["sha256"] and report["executable_bytes"] == probe_identity["bytes"],
                    "Diagnostic report executable mismatch")
            require(report["executable_identity_origin"] == "SHA-256 of complete Linux /proc/self/exe bytes; capture failure is fatal"
                    and report["source"] == {"runtime_source_sha256": None, "scope": source_scope}, "Diagnostic executable/source origin changed")
            require(report["build"] == build and report["limits"] == {"max_file_bytes": 268435456, "max_output_len": fixture["input_bytes"]}
                    and report["window_bits"] == fixture["generator"]["window_bits"], "Diagnostic build or bounds drift")
            require(report["tree_limit"] == limit and (("scope" not in report) if old else report["scope"] == scope), "Diagnostic scope mismatch")
            validation = report["validation"]
            require(validation["api"] == "br.decodeStreamInto" and validation["output_written"] == fixture["input_bytes"]
                    and validation["guard_bytes_per_side"] == 64 and validation["scope"] == guard_scope, "Wrong diagnostic validation scope")
            require(all(validation[k] is True for k in ("output_matches_complete_plain", "diagnostic_output_matches_complete_plain",
                    "wire_unchanged_after_decode_and_replay", "wire_guards", "output_guards")), "Diagnostic output/guard validation missing")
            interpretation = report["interpretation"]
            require(all(interpretation[k] is False for k in ("throughput_measured", "stage_timers_reported", "heap_measured"))
                    and interpretation["singleton_codes_excluded_from_pairs"] is True, "Diagnostic interpretation overstated")
            total = dict.fromkeys(("compressed_meta_blocks", "eligible_meta_blocks", "eligible_tree_count", "compressed_decoded_bytes") + sums + maxima, 0)
            total.update(code_length_histogram=[0] * 16, w10=dict.fromkeys(pair_fields, 0), w11=dict.fromkeys(pair_fields, 0))
            previous = -1
            for block in report["blocks"]:
                s, decoded = block["stats"], block["decoded_bytes"]
                require(uint(decoded) and uint(s["meta_block_index"]) and s["meta_block_index"] > previous, "Diagnostic block order/size")
                previous = s["meta_block_index"]
                require(s["route"] in all_routes and type(s["context_independent"]) is bool and type(s["eligible"]) is bool
                        and type(s["tree_count"]) is int and 1 <= s["tree_count"] <= 256, "Diagnostic block geometry")
                require(s["tree_limit"] == limit and (("scope" not in s) if old else s["scope"] == scope), "Diagnostic block scope")
                if not old:
                    require(s["pair_count_interpretation"] == "abstract_greedy_two_code_potential" and s["w10_minimum_root_bits"] == 9
                            and s["w11_minimum_root_bits"] == 10 and s["root_width_verified"] is False, "Diagnostic root feasibility overstated")
                eligible = (s["route"] in inline_routes if scope == "inline_external" else s["route"] != "small_generic")
                eligible = eligible and s["context_independent"] and s["tree_count"] <= limit
                require(s["eligible"] == eligible and all(uint(s[k]) for k in sums + maxima), "Wrong diagnostic eligibility/count")
                hist, literals = s["code_length_histogram"], s["literal_symbols"]
                require(len(hist) == 16 and all(uint(n) for n in hist) and sum(hist) == literals <= decoded
                        and s["eligible_literals"] == (literals if eligible else 0), "Diagnostic literal histogram/count")
                require(s["max_code_bits"] == max((i for i, n in enumerate(hist) if n), default=0) and
                        0 <= s["runs"] <= s["segments"] <= literals and s["max_segment_literals"] <= s["max_run_literals"] <= literals,
                        "Diagnostic maxima/run counts")
                for width, bytes_per_tree in ((10, 4096), (11, 8192)):
                    w = "w" + str(width)
                    p = s[w]
                    require(set(p) == pair_fields and all(uint(n) for n in p.values()), "Invalid diagnostic pair counters")
                    require(2 * p["pairs"] + p["singles"] == s["eligible_literals"] and
                            p["required_table_bytes"] == (s["tree_count"] * bytes_per_tree if eligible else 0), "Pair conservation/table geometry")
                    require(p["singleton_misses"] == (hist[0] if eligible else 0) and
                            p["long_code_literals"] == (sum(hist[width + 1:]) if eligible else 0) and
                            p["singleton_misses"] + p["long_code_misses"] + p["wide_pair_misses"] <= p["singles"], "Diagnostic miss accounting")
                    require(block[w + "_coverage"] == coverage(p["pairs"], s["eligible_literals"], decoded), "Block coverage drift")
                    for k in pair_fields:
                        total[w][k] += p[k]
                total["compressed_meta_blocks"] += 1
                total["eligible_meta_blocks"] += int(eligible)
                total["eligible_tree_count"] += s["tree_count"] if eligible else 0
                total["compressed_decoded_bytes"] += decoded
                for k in sums:
                    total[k] += s[k]
                for k in maxima:
                    total[k] = max(total[k], s[k])
                total["code_length_histogram"] = [a + b for a, b in zip(total["code_length_histogram"], hist)]
            require(total == report["aggregate"]["counts"] and total["compressed_decoded_bytes"] <= fixture["input_bytes"],
                    "Diagnostic block aggregate does not reproduce")
            for w in ("w10", "w11"):
                require(report["aggregate"][w + "_coverage"] == coverage(total[w]["pairs"], total["eligible_literals"], fixture["input_bytes"]),
                        "Diagnostic aggregate coverage drift")
            summary = summaries.setdefault(label, dict.fromkeys(("rows", "blocks", "eligible_blocks", "decoded_bytes", "literal_symbols",
                                        "eligible_literals", "w10_pairs", "w11_pairs", "w10_table_bytes_sum", "w11_table_bytes_sum"), 0))
            for field, value in (("rows", 1), ("blocks", len(report["blocks"])), ("eligible_blocks", total["eligible_meta_blocks"]),
                                 ("decoded_bytes", fixture["input_bytes"]), ("literal_symbols", total["literal_symbols"]),
                                 ("eligible_literals", total["eligible_literals"])):
                summary[field] += value
            for w in ("w10", "w11"):
                summary[w + "_pairs"] += total[w]["pairs"]
                summary[w + "_table_bytes_sum"] += total[w]["required_table_bytes"]
    require(set(reports) == {(scope, key) for scope in ("legacy_inline", "inline_external", "all_prepared") for key in fixtures},
            "Missing diagnostic scope/fixture")
    for key in fixtures:
        a, b, c = (reports[scope, key] for scope in ("legacy_inline", "inline_external", "all_prepared"))
        require(a["aggregate"] == b["aggregate"] and len(a["blocks"]) == len(b["blocks"]) == len(c["blocks"]), "Legacy/scoped inline semantic drift")
        for x, y, z in zip(a["blocks"], b["blocks"], c["blocks"]):
            require(all(y["stats"][k] == v for k, v in x["stats"].items()) and x["decoded_bytes"] == y["decoded_bytes"] == z["decoded_bytes"]
                    and x["w10_coverage"] == y["w10_coverage"] and x["w11_coverage"] == y["w11_coverage"], "Legacy/scoped inline block drift")
            require(all(y["stats"][k] == z["stats"][k] for k in general), "Scope changed decoded semantics")
    require(set(files) == expected and len(files) == 450, "Diagnostic archive member set differs")
    require(b"37/37 tests passed" in files["logs/literal-pair-scope-native-gate.log"] and
            b"All 37 tests passed." in files["logs/literal-pair-scope-wasm-gate.log"], "Diagnostic gate logs incomplete")
    for summary in summaries.values():
        for w in ("w10", "w11"):
            summary[w + "_coverage"] = coverage(summary[w + "_pairs"], summary["eligible_literals"], summary["decoded_bytes"])
    return {"scopes": summaries, "baseline_manifest_sha256": baseline_hash, "source_binding": provenance,
            "scope_source_file_count": len(overlay), "legacy_probe": legacy_id, "scope_probe": scope_id,
            "legacy_inline_semantics_equal_scoped_inline": True,
            "offline_scope": "Verifies recorded counters, conservation, eligibility and aggregation; per-literal order was not saved, so greedy simulation is not rerun",
            "root_interpretation": {"pair_counts": "abstract_greedy_two_code_potential", "root_width_verified": False,
                                    "w10_minimum_root_bits": 9, "w11_minimum_root_bits": 10,
                                    "table_bytes_are_capacity_sum_not_peak_heap": True, "throughput_measured": False}}


def validate_published(summary, aggregate, expected_summary, expected_aggregate):
    require(summary == expected_summary, "Published size-group summary differs")
    require(aggregate == expected_aggregate, "Published codec/lifecycle aggregate differs")


def negative_tests(files, manifest, summary, aggregate):
    """Mutate data after archive transport checks to exercise semantic checks."""
    first = manifest["tasks"][0]
    base = "rows/" + first["fixture"]["key"].replace("/", "_") + "_" + first["lifecycle"]
    original = json.loads(files[base + ".json"])
    children = json.loads(files[base + ".children.json"])
    other = (original["children"]["selected"] + 1) % 3
    cases = []
    changed = dict(files)
    del changed[base + ".json"]
    cases.append(("dropped row", changed))
    for label, mutate in (
        ("changed median", lambda row: row["probe"]["summary"].__setitem__("vort_median_ns", 1)),
        ("changed provenance", lambda row: row["probe"]["provenance"].__setitem__("cpu_affinity", "14")),
    ):
        row, changed = copy.deepcopy(original), dict(files)
        mutate(row)
        changed[base + ".json"] = json_bytes(row)
        cases.append((label, changed))
    raw, changed = copy.deepcopy(children), dict(files)
    raw[other]["probe"]["validation"]["guards_per_batch"] = False
    changed[base + ".children.json"] = json_bytes(raw)
    cases.append(("unselected child guards", changed))
    row, changed = copy.deepcopy(original), dict(files)
    row["children"]["selected"] = other
    row["probe"], row["rss_kib"] = children[other]["probe"], children[other]["rss_kib"]
    changed[base + ".json"] = json_bytes(row)
    changed[base + ".rss.txt"] = files[base + f".child{other}.rss.txt"]
    cases.append(("nonminimum child with internally consistent row", changed))
    registry, changed = copy.deepcopy(manifest), dict(files)
    registry["source"]["sha256"]["build.zig"] = "0" * 64
    registry["source"]["digest"] = sha_bytes(json.dumps(registry["source"]["sha256"], sort_keys=True).encode())
    changed["matrix/manifest.json"] = json_bytes(registry)
    cases.append(("forged source registry", changed))
    for label, changed in cases:
        try:
            validate_epoch(changed, recompute=False)
        except (ValueError, KeyError):
            continue
        raise ValueError("Negative test unexpectedly accepted: " + label)
    damaged = copy.deepcopy(aggregate)
    next(iter(damaged["groups"].values()))["ci95"][0] *= 2
    try:
        validate_published(summary, damaged, summary, aggregate)
    except ValueError:
        pass
    else:
        raise ValueError("Negative test unexpectedly accepted: changed aggregate CI")
    return [label for label, _ in cases] + ["changed aggregate CI"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", nargs="?", type=Path, default=HERE)
    parser.add_argument("--verify-live", action="store_true")
    parser.add_argument("--negative-tests", action="store_true")
    parser.add_argument("--repo", type=Path, help="Optional repository providing frozen Git objects")
    args = parser.parse_args()
    folder = args.folder.resolve()
    package = json.loads((folder / "manifest.json").read_text())
    require(package["schema"] == "vort.decode-frozen-package.v1" and package["frozen_revision"] == REVISION, "Wrong package epoch")
    require(set(package["files"]) == {"raw.tar.xz", "diagnostics.tar.xz", "summary.json", "aggregate.json", "pack.py", "verify.py"}, "Package artifact coverage")
    for name, expected in package["files"].items():
        require(identity(folder / name) == expected, "Package artifact identity differs: " + name)
    files = read_archive(folder / "raw.tar.xz")
    manifest, summary, aggregate = validate_epoch(files)
    diagnostic_files = read_archive(folder / "diagnostics.tar.xz", 450)
    aggregate["diagnostics"] = validate_diagnostics(diagnostic_files, manifest, files["matrix/manifest.json"])
    validate_published(json.loads((folder / "summary.json").read_text()),
                       json.loads((folder / "aggregate.json").read_text()), summary, aggregate)
    require(package["source_registry_sha256"] == SOURCE_DIGEST and package["selection_policy"] == SELECTION, "Package source/selection claim differs")
    require(package["environment"] == manifest["environment"] and package["references"] == manifest["references"], "Package host/reference claims differ")
    require(package["probe"]["sha256"] == PROBE_SHA256 and package["build_command"] == BUILD, "Package executable/build claim differs")
    require(package["counts"] == COUNTS and package["probe_path_at_measurement"] == manifest["probe"], "Package counts/probe path differ")
    require(package["diagnostics"] == dict(archive_members=450, legacy_reports=72, scoped_reports=144,
            scope_source_registry_member="scope-source.json", throughput_measured=False), "Diagnostic package scope differs")
    require(package["source_registry_member"] == "matrix/manifest.json#source" and
            package["frozen_git_blob_audit"]["available"] is True and package["frozen_git_blob_audit"]["verified_files"] == 2340 and
            re.fullmatch(r"[0-9a-f]{64}", package["frozen_git_blob_audit"]["blob_registry_sha256"]), "Package Git source binding differs")
    live_paths = {f[k] for f in manifest["fixtures"] for k in ("input_path", "encoded_input_path")}
    live_paths.update(p for r in manifest["references"].values() for p in r["file_sha256"])
    live_paths.add(manifest["probe"])
    require(package["live_files_verified_at_packaging"] == len(live_paths) + 2, "Live identity coverage claim differs")
    audit = source_git_audit(manifest, args.repo or find_repo(folder))
    if audit["available"]:
        require(audit == package["frozen_git_blob_audit"], "Historical Git source audit differs")
    live = verify_live(manifest) if args.verify_live else None
    if live is not None:
        require(live[manifest["probe"]] == package["probe"], "Live executable size/hash differs")
        for role in ("scope", "legacy"):
            probe = json.loads(diagnostic_files[role + "-probe.identity.json"])
            require(identity(probe["path"]) == {k: probe[k] for k in ("sha256", "bytes")}, "Live diagnostic probe identity differs")
    if args.negative_tests:
        print("Negative mutations rejected: " + ", ".join(negative_tests(files, manifest, summary, aggregate)), flush=True)
    print(f"PASS: frozen {REVISION[:7]}; 360 selected rows; 1080 raw children; 6480 raw measured pairs; "
          f"all RSS/stderr; 15 size groups + 5 lifecycle groups; Git source files {audit['verified_files']}; "
          f"216 diagnostic reports; live files {len(live) + 2 if live is not None else 'not requested'}", flush=True)


if __name__ == "__main__":
    main()
