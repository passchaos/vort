"""Independently replay archived Generic field-wide evidence without writes."""
import hashlib
import importlib.util
import itertools
import json
import copy
import io
from pathlib import Path, PurePosixPath
import re
import sys
import struct
import tarfile

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parent
HELPERS = ROOT / "replay_support.py"
if not HELPERS.is_file():
    HELPERS = ROOT.parent / "zstd-pointer-reservoir-20261215" / "replay.py"
if not HELPERS.is_file():
    HELPERS = Path("/home/passchaos/project-z/vort/docs/performance/decode/"
                   "zstd-pointer-reservoir-20261215/replay.py")
spec = importlib.util.spec_from_file_location("_vort_pointer_replay", HELPERS)
helpers = importlib.util.module_from_spec(spec)
spec.loader.exec_module(helpers)
confidence, geomean, read_json = helpers.confidence, helpers.geomean, helpers.read_json
require, task_id = helpers.require, helpers.task_id
validate_report, least_delayed_child = helpers.validate_report, helpers.least_delayed_child

CURRENT_SHA = "f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c"
OBJECT_SHA = "4cb5415788e2235dae71c4f8368d1fb90a643c95c8fcb517795fcd832208aaf2"
REFERENCE_SHA = "8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b"
ROLES = ("current", "object", "field_wide")
TARGETS = ("zstd_sao_full_3_cold", "zstd_sao_full_3_prepared",
           "zstd_dickens_1048576_3_prepared", "zstd_mozilla_full_3_prepared")
CONTROLS = ("zstd_nci_65536_19_cold", "zstd_x-ray_65536_3_prepared", "zstd_xml_65536_19_cold")
CONTRASTS = {"field_wide_over_current": ["field_wide", "current"],
             "object_over_current": ["object", "current"],
             "field_wide_over_object": ["field_wide", "object"]}
SOURCE_FILES = {"src/zstd.zig", "src/zstd/sequence/generic_execute.zig",
                "src/zstd/sequence/generic_reference.zig", "src/zstd/sequence/generic_execute_tests.zig",
                "src/zstd/sequence/bit_reader.zig", "tools/zstd/decode_coverage.zig"}
CENSUS_KEYS = ("sao-full-L3-cold", "sao-full-L3-prepared", "x-ray-65536-L3-cold",
               "x-ray-65536-L3-prepared", "nci-65536-L19-cold", "nci-65536-L19-prepared")
BASELINE_GAPS = {"build.zig", "build/zstd_decode_coverage.zig", "src/snappy/match_copy.zig", "src/zstd.zig",
                 "src/zstd/decode/coverage.zig", "src/zstd/decode/coverage_tests.zig",
                 "tools/zstd/decode_coverage.zig", "tools/zstd/decode_coverage/files.zig"}
BASE_REVISION = "1c58a13708eee4194b570689ea1568eeb33492a9"
PRODUCTION_EPOCH = "8e9f46beab8d882ebae7aa49990653bcabe65f70"


class ArchivedSnapshot:
    """Read the xz stream once so child replay never seeks through ELF images."""
    def __init__(self, archive):
        self.members, self.data = [], {}
        names = set()
        for member in archive:
            require(member.name not in names, "duplicate archive members")
            names.add(member.name)
            self.members.append(member)
            if member.isfile():
                with archive.extractfile(member) as source:
                    self.data[member.name] = source.read()

    def getnames(self):
        return [member.name for member in self.members]

    def getmembers(self):
        return self.members

    def extractfile(self, name):
        name = name.name if isinstance(name, tarfile.TarInfo) else name
        return io.BytesIO(self.data[name]) if name in self.data else None


def contents(archive, name):
    if isinstance(archive, ArchivedSnapshot):
        require(name in archive.data, f"missing archive file: {name}")
        return archive.data[name]
    source = archive.extractfile(name)
    require(source is not None, f"missing archive file: {name}")
    with source:
        return source.read()


def digest(data):
    return hashlib.sha256(data).hexdigest()


def exit_code(archive, stage):
    data = contents(archive, stage + ".exit").strip()
    require(data in (b"0", b"2"), f"nonterminal or failed exit: {stage}")
    return int(data)


def relative(name):
    path = PurePosixPath(name)
    require(not path.is_absolute() and ".." not in path.parts, "unsafe snapshot name")
    return name


def hash_map(archive, directory, filename, optional=False):
    name = f"{directory}/{filename}"
    if optional and name not in archive.getnames():
        return
    hashes = read_json(archive, name)
    for path, expected in hashes.items():
        require(digest(contents(archive, f"{directory}/{relative(path)}")) == expected,
                f"snapshot hash: {directory}/{path}")


def arguments(executable, task, manifest, config):
    fixture = task["fixture"]
    return [executable, "--codec", fixture["codec"], "--input", fixture["input_path"],
            "--encoded-input", fixture["encoded_input_path"],
            "--iterations", str(task["iterations"]), "--rounds", str(config["rounds"]),
            "--warmup", str(config["warmup"]), "--lifecycle", task["lifecycle"],
            "--reference", manifest["references"]["zstd"]["path"]]


def probe_receipt(archive, name, task, manifest, config, executable, sha):
    record = read_json(archive, name)
    expected_argv = ["taskset", "-c", str(config["cpu"])] + arguments(executable, task, manifest, config)
    require(record["exit_code"] == 0 and record["argv"] == expected_argv,
            f"probe process identity: {name}")
    stdout = record["stdout"]
    require(digest(stdout.encode()) == record["stdout_sha256"], f"stdout hash: {name}")
    report = json.loads(stdout)
    require(report == record["probe"], f"receipt/report mismatch: {name}")
    validate_report(report, task, manifest | {"config": config, "probe_sha256": sha},
                    verify_files=False)
    return report


def source_identity(archive):
    paths = [name for name in ("source-identity.json", "reproduction/source-identity.json")
             if name in archive.getnames()]
    require(paths, "archived source identity")
    identity = read_json(archive, paths[0])
    for name in paths[1:]:
        require(read_json(archive, name) == identity, "identical source identity copies")
    return identity


def validate_identity(archive, plan):
    identity = source_identity(archive)
    require(len(identity["baseline_production_gap_paths"]) == len(BASELINE_GAPS)
            and set(identity["baseline_production_gap_paths"]) == BASELINE_GAPS,
            "exact declared baseline production source gaps")
    require(identity["base_revision"] == BASE_REVISION and identity["production_epoch"] == PRODUCTION_EPOCH,
            "source revision and production epoch")
    require(digest(contents(archive, "reproduction/candidate.patch")) == identity["candidate_patch_sha256"],
            "candidate patch hash")
    source_hashes = {}
    for line in contents(archive, "candidate-source.sha256").decode().splitlines():
        sha, name = line.split()
        require(name not in source_hashes, "duplicate candidate source identity")
        source_hashes[name] = sha
        require(digest(contents(archive, f"reproduction/source/{relative(name)}")) == sha,
                f"candidate source snapshot: {name}")
        watched = [value for path, value in plan["watch"].items() if path.endswith("/" + name)]
        require(watched == [sha], f"screen source identity: {name}")
    require(set(source_hashes) == SOURCE_FILES and identity["candidate_source_sha256"] == source_hashes,
            "six source snapshots and identity map")
    frozen = contents(archive, "reproduction/native-frozen.json")
    require(digest(frozen) == plan["manifest_sha256"], "frozen manifest bytes")
    manifest = json.loads(frozen)
    candidate_sha, candidate_probe = contents(archive, "candidate-probe.sha256").decode().split()
    require(tuple(plan["probes"]) == ROLES and plan["probes"]["current"] == manifest["probe"]
            and manifest["probe_sha256"] == CURRENT_SHA
            and plan["probes"]["field_wide"] == candidate_probe, "three probe roles")
    require(identity["object_executable_sha256"] == OBJECT_SHA, "frozen object boundary probe")
    for sha in (candidate_sha, identity["diagnostic_executable_sha256"]):
        require(re.fullmatch(r"[0-9a-f]{64}", sha) is not None, "executable digest syntax")
    for role, sha in zip(ROLES, (CURRENT_SHA, OBJECT_SHA, candidate_sha), strict=True):
        require(plan["watch"][plan["probes"][role]] == sha, f"probe identity: {role}")
    reference = manifest["references"]["zstd"]
    library_snapshots = [name for name in ("reference/libzstd.so.1.6.0", "reproduction/reference/libzstd.so.1.6.0")
                         if name in archive.getnames()]
    require(reference["version"] == "1.6.0" and Path(reference["path"]).name == "libzstd.so.1.6.0"
            and reference["file_sha256"][reference["path"]] == REFERENCE_SHA
            and plan["watch"][reference["path"]] == REFERENCE_SHA
            and library_snapshots and all(digest(contents(archive, name)) == REFERENCE_SHA for name in library_snapshots),
            "pinned reference library snapshot")
    return manifest, candidate_sha, identity


def validate_plan(plan):
    gate = plan["sampling"]
    require(plan["targets"] == list(TARGETS) and plan["controls"] == list(CONTROLS)
            and plan["contrasts"] == CONTRASTS, "target, control, or contrast scope drift")
    orders = set(itertools.permutations(ROLES))
    require(len(plan["orders"]) == len(orders) == gate["outer_rounds"] == 6
            and {tuple(order) for order in plan["orders"]} == orders, "six balanced permutations")
    require(gate["cpu_choices"] == [11, 2, 13, 4, 6] and gate["sibling_busy_max"] == .01
            and gate["children_per_side"] == 3 and gate["warmup"] == 2
            and gate["measured"] == 6 and gate["resamples"] == 2000
            and gate["no_performance_selected_retries"] is True, "fixed sampling protocol")
    require(gate["target_geomean_min"] == 1.03 and gate["sao_cold_and_prepared_min"] == 1.20
            and gate["every_control_min"] == .98 and gate["every_row_min"] == .98
            and gate["full_rows"] == 144 and plan["full144_confirmation_required"] is True,
            "acceptance threshold or confirmation scope drift")


def replay_window(archive, manifest, plan, task, name, cpu):
    prefix = f"screen/{name}-{cpu}"
    recorded = read_json(archive, f"{prefix}/summary.json")
    require(recorded["cpu"] == cpu and recorded["sibling"] == (cpu + 8) % 16
            and recorded["host"] == manifest["environment"] | {"logical_cpu": cpu},
            f"window host identity: {prefix}")
    config = manifest["config"] | {"cpu": cpu, "rounds": 6, "warmup": 2}
    strata = {key: [] for key in CONTRASTS}
    triples = []
    for draw, order in enumerate(plan["orders"]):
        selected, chosen = {}, {}
        for role in order:
            executable = plan["probes"][role]
            sha = plan["watch"][executable]
            children = [probe_receipt(archive, f"{prefix}/draw{draw}-{role}-{child}.json",
                                      task, manifest, config, executable, sha)
                        for child in range(plan["sampling"]["children_per_side"])]
            selected[role] = least_delayed_child(children)
            chosen[role] = children[selected[role]]
        ratios = {}
        for key, (trial, base) in CONTRASTS.items():
            ratios[key] = chosen[base]["summary"]["vort_median_ns"] / chosen[trial]["summary"]["vort_median_ns"]
            pairs = list(zip(chosen[trial]["pairs"], chosen[base]["pairs"], strict=True))
            require(all((t["first"], t["pair_id"]) == (b["first"], b["pair_id"]) for t, b in pairs),
                    f"inner pair identity: {prefix}/{draw}/{key}")
            strata[key].append({"pairs": [{"first": t["first"], "vort_ns": t["vort_ns"],
                                           "reference_ns": b["vort_ns"]} for t, b in pairs]})
        refs = {role: chosen[role]["summary"]["reference_median_ns"] /
                chosen[role]["summary"]["vort_median_ns"] for role in ROLES}
        triples.append({"order": order, "selected": selected, "ratios": ratios, "vs_libzstd": refs})
    require(triples == recorded["triples"], f"all selected triples: {prefix}")
    before, after = recorded["before"], recorded["after"]
    require(len(before) == len(after) == 8 and all(type(tick) is int for tick in before + after),
            f"SMT tick shape: {prefix}")
    delta = [right - left for left, right in zip(before, after, strict=True)]
    require(min(delta) >= 0 and sum(delta) > 0, f"SMT tick interval: {prefix}")
    sibling_busy = sum(delta[:3] + delta[5:]) / sum(delta)
    ratios = {key: geomean(triple["ratios"][key] for triple in triples) for key in CONTRASTS}
    refs = {role: geomean(triple["vs_libzstd"][role] for triple in triples) for role in ROLES}
    require(ratios == recorded["ratios"] and refs == recorded["vs_libzstd"]
            and sibling_busy == recorded["sibling_busy"], f"window aggregates: {prefix}")
    return {"cpu": cpu, "sibling_busy": sibling_busy, "ratios": ratios, "vs_libzstd": refs}, strata


def replay_rows(archive, manifest, plan, tasks, result):
    gate = plan["sampling"]
    require(set(result["rows"]) == set(TARGETS + CONTROLS), "producer workload rows")
    selected, target_strata, windows, snapshots = {}, {key: [] for key in CONTRASTS}, 0, set()
    for name in TARGETS + CONTROLS:
        row = result["rows"][name]
        attempts = row["attempts"]
        require(0 < len(attempts) <= len(gate["cpu_choices"])
                and [item["cpu"] for item in attempts] == gate["cpu_choices"][:len(attempts)],
                f"ordered CPU attempts: {name}")
        eligible = []
        for index, attempt in enumerate(attempts):
            actual, strata = replay_window(archive, manifest, plan, tasks[name], name, attempt["cpu"])
            require(actual == attempt, f"attempt receipt: {name}/{attempt['cpu']}")
            windows += 1
            snapshots.add(f"screen/{name}-{attempt['cpu']}/summary.json")
            if actual["sibling_busy"] <= gate["sibling_busy_max"]:
                eligible.append(index)
                selected[name] = actual
                if name in TARGETS:
                    for key in CONTRASTS:
                        target_strata[key].extend(strata[key])
        if eligible:
            require(eligible == [len(attempts) - 1] and row["selected"] == attempts[-1],
                    f"first eligible window selection: {name}")
        else:
            require(len(attempts) == len(gate["cpu_choices"]) and row["selected"] is None,
                    f"missing qualifier must exhaust five CPUs: {name}")
    archived_windows = {name for name in archive.getnames() if name.startswith("screen/")
                        and name.endswith("/summary.json")}
    require(archived_windows == snapshots, "unreplayed or missing attempted windows")
    return selected, target_strata, windows


def reconstruct_contrasts(selected, target_strata, gate, complete):
    targets_complete = all(name in selected for name in TARGETS)
    results = {}
    for key in CONTRASTS:
        ratios = {name: row["ratios"][key] for name, row in selected.items()}
        target_gm = geomean(ratios[name] for name in TARGETS) if targets_complete else None
        ci = confidence(target_strata[key], gate["resamples"]) if targets_complete else None
        control_gm = geomean(ratios[name] for name in CONTROLS) if complete else None
        advance = bool(complete and key.endswith("_over_current") and target_gm >= 1.03
                       and ci[0] > 1 and all(ratios[name] >= 1.20 for name in TARGETS[:2])
                       and min(ratios.values()) >= .98)
        results[key] = {"target_geomean": target_gm, "target_ci95": ci,
                        "control_geomean": control_gm, "can_advance": advance}
    return results


def decision(selected, contrasts, complete):
    key = "field_wide_over_current"
    target_rows = {name: selected[name]["ratios"][key] for name in TARGETS[:2] if name in selected}
    control_rows = {name: selected[name]["ratios"][key] for name in CONTROLS if name in selected}
    aggregate = contrasts[key]
    if any(value < 1.20 for value in target_rows.values()):
        verdict = "REJECT_TARGET_GAIN"
    elif any(value < .98 for value in control_rows.values()):
        verdict = "REJECT_CONTROL_REGRESSION"
    elif aggregate["target_geomean"] is not None and aggregate["target_geomean"] < 1.03:
        verdict = "REJECT_TARGET_GAIN"
    elif aggregate["target_ci95"] is not None and aggregate["target_ci95"][0] <= 1:
        verdict = "REJECT_TARGET_CONFIDENCE"
    elif not complete:
        verdict = "PARTIAL_UNQUALIFIED"
    else:
        require(aggregate["can_advance"], "unclassified complete acceptance state")
        verdict = "ADVANCE_TO_FULL144_CONFIRMATION"
    return {"candidate": verdict, "producer_complete": complete,
            "qualified_target_ratios": target_rows,
            "missing_qualified_rows": [name for name in TARGETS + CONTROLS if name not in selected],
            "full144_confirmation_required": True}



class ELFImage:
    def __init__(self, raw):
        self.raw = raw
        require(len(raw) >= 64 and raw[:7] == b"\x7fELF\x02\x01\x01"
                and struct.unpack_from("<H", raw, 18)[0] == 62, "ELF64 little-endian x86 executable")
        phoff, shoff = struct.unpack_from("<QQ", raw, 32)
        phsize, phcount, shsize, shcount = struct.unpack_from("<HHHH", raw, 54)
        require(phsize == 56 and shsize == 64 and phcount > 0 and shcount > 0
                and phoff + phsize * phcount <= len(raw) and shoff + shsize * shcount <= len(raw), "ELF tables")
        self.loads = []
        for index in range(phcount):
            kind, flags, offset, address, _, size, _, _ = struct.unpack_from("<IIQQQQQQ", raw, phoff + index * phsize)
            if kind == 1 and flags & 1:
                require(offset + size <= len(raw), "ELF executable segment bounds")
                self.loads.append((offset, address, size))
        sections = [struct.unpack_from("<IIQQQQIIQQ", raw, shoff + index * shsize) for index in range(shcount)]
        self.symbols = {}
        for section in sections:
            if section[1] != 2:
                continue
            offset, size, link, entry_size = section[4], section[5], section[6], section[9]
            require(entry_size == 24 and size % entry_size == 0 and offset + size <= len(raw)
                    and link < len(sections), "ELF symbol table bounds")
            strings = sections[link]
            require(strings[4] + strings[5] <= len(raw), "ELF symbol string table bounds")
            text = raw[strings[4]:strings[4] + strings[5]]
            for at in range(offset, offset + size, entry_size):
                name_at, info, _, _, address, byte_count = struct.unpack_from("<IBBHQQ", raw, at)
                if info & 15 != 2:
                    continue
                require(name_at < len(text), "ELF function symbol name")
                end = text.find(b"\0", name_at)
                require(end >= 0, "ELF symbol string terminator")
                name = text[name_at:end].decode()
                self.symbols.setdefault(name, set()).add((address, byte_count))

    def function(self, symbol, address, size):
        require((address, size) in self.symbols.get(symbol, set()), "full ELF function symbol value and size")
        slices = [self.raw[offset + address - base:offset + address - base + size]
                  for offset, base, span in self.loads if base <= address and address + size <= base + span]
        require(len(slices) == 1, "function maps to one complete executable segment")
        return slices[0]


def replay_codegen(archive, plan, candidate_sha, identity):
    report = read_json(archive, "codegen.json")
    require(report["candidate_sha256"] == candidate_sha and report["baseline_sha256"] == CURRENT_SHA
            and report["object_sha256"] == OBJECT_SHA
            and report["diagnostic_sha256"] == identity["diagnostic_executable_sha256"]
            and report["performance_claim"] is False and report["full_program_equivalence_claim"] is False,
            "codegen identities and explicit static scope")
    digests = {"frozen": CURRENT_SHA, "object": OBJECT_SHA, "field": candidate_sha,
               "diagnostic": identity["diagnostic_executable_sha256"]}
    if "current_source_sha256" in report:
        require(re.fullmatch(r"[0-9a-f]{64}", report["current_source_sha256"]) is not None, "clean current executable identity")
        digests["current"] = report["current_source_sha256"]
    images = {}
    names = set(archive.getnames())
    for role, sha in digests.items():
        name = f"reproduction/elf/{role}.elf"
        if name in names:
            raw = contents(archive, name)
            require(digest(raw) == sha, f"actual archived ELF hash: {role}")
            images[role] = ELFImage(raw)
    require(isinstance(report["functions"], dict) and report["functions"], "recorded generated functions")
    summary, machine_code = {}, {}
    run_root = Path(plan["probes"]["field_wide"]).parents[2]
    origins = {"frozen": plan["probes"]["current"], "object": plan["probes"]["object"],
               "field": plan["probes"]["field_wide"],
               "current": str(run_root / "current-install" / "bin" / "vort-decode-compare")}
    for key, function in report["functions"].items():
        role = ("frozen" if key.startswith(("current_", "frozen_")) else
                "current" if key.startswith("live_") else
                "object" if key.startswith("object_") else "field" if key.startswith("field_") else None)
        require(role is not None, f"declared codegen function role: {key}")
        path = relative(function["asm_path"])
        paths = [name for name in (path, "codegen/" + path) if name in names]
        require(paths, f"assembly snapshot: {key}")
        raw = contents(archive, paths[0])
        require(all(digest(contents(archive, name)) == function["asm_sha256"] for name in paths), f"assembly hash: {key}")
        text = raw.decode()
        headers = re.findall(r"^(.+):\s+file format elf64-x86-64$", text, re.MULTILINE)
        address = function["address"]
        require(type(address) is int and address >= 0 and len(headers) == 1 and headers[0] == origins[role]
                and f"{address:016x} <{function['symbol']}>:" in text, f"actual function origin/symbol: {key}")
        instructions = []
        for line in text.splitlines():
            match = re.match(r"^\s*([0-9a-f]+):\s*((?:[0-9a-f]{2}(?:\s+|$))+)(.*?)\s*$", line)
            if match:
                instructions.append((int(match[1], 16), bytes.fromhex(match[2]), match[3]))
        code = b"".join(row[1] for row in instructions)
        require(instructions and instructions[0][0] == address and len(code) == function["bytes"]
                and all(right[0] == left[0] + len(left[1]) for left, right in zip(instructions, instructions[1:]))
                and digest(code) == function["code_sha256"], f"full contiguous machine code: {key}")
        operations = [row[2] for row in instructions if row[2]]
        branches = sum(bool(re.match(r"j(?!mp\b)[a-z]+\b", operation)) for operation in operations)
        stack_refs = sum(bool(re.search(r"%r(?:bp|sp)\b", operation)) for operation in operations)
        require(function["instructions"] == len(operations) and function["conditional_branches"] == branches
                and function["explicit_stack_refs"] == stack_refs, f"static instruction receipt: {key}")
        if role in images:
            require(images[role].function(function["symbol"], address, len(code)) == code,
                    f"actual ELF full-function machine bytes: {key}")
        machine_code[key] = code
        summary[key] = {"bytes": len(code), "instructions": len(operations), "conditional_branches": branches,
                        "explicit_stack_refs": stack_refs, "asm_sha256": digest(raw), "code_sha256": digest(code),
                        "elf_byte_binding": role in images}
    return summary, report, machine_code, sorted(images)


DIAGNOSTIC_SCOPE = ("One instrumented public decoder call: actual LargeFour Huffman calls and five named sequence "
                    "executor acceptances; ordinals are Huffman-call ordinals, sequence_counts are accepted "
                    "implementation calls; X2 internal reservoirs and other routes are outside scope; prepared priming is unrecorded")
VALIDATION_SCOPE = "Full output byte equality, exact written count, both 64-byte guards and both original input byte snapshots after every decode"
SEQUENCE_PATHS = ["medium", "compact", "dense", "wide", "generic"]


def integer(value):
    return type(value) is int and 0 <= value < 1 << 64


def four(values):
    return isinstance(values, list) and len(values) == 4 and all(integer(value) for value in values)


def validate_output(validation, size):
    require(validation["written"] == size and validation["decode_error"] is None, "exact diagnostic output size")
    for key in ("written_exact", "output_matches_expected", "prefix_guard_unchanged", "suffix_guard_unchanged",
                "input_unchanged", "encoded_input_unchanged"):
        require(validation[key] is True, f"full diagnostic output/guards/input check: {key}")


def validate_diagnostic(report, task, argv, manifest, diagnostic_sha):
    fixture = task["fixture"]
    require(report["schema_version"] == 1 and report["diagnostic"] == "vort-zstd-decode-coverage"
            and report["scope"] == DIAGNOSTIC_SCOPE and report["performance_claim"] is False
            and report["performance_notice"] == "Diagnostic instrumentation excludes timing, throughput and performance claims",
            "diagnostic scope and exclusion from performance")
    for key in ("input_path", "encoded_input_path", "input_bytes", "encoded_bytes", "input_sha256", "encoded_sha256"):
        require(report[key] == fixture[key], f"diagnostic original fixture: {key}")
    require(report["decoded_sha256"] == fixture["input_sha256"] and report["executable_sha256"] == diagnostic_sha
            and report["executable_identity_available"] is True, "decoded bytes and separate diagnostic identity")
    require(report["complete"] is True and report["observer_complete"] is True
            and report["record_count"] == len(report["records"]) <= 4096 and report["record_capacity"] == 4096
            and report["record_storage_bytes"] == 1703936
            and all(report[key] == 0 for key in ("dropped", "orphan_events", "unfinished_attempts"))
            and report["active_attempt"] is report["active_tail"] is None, "complete bounded diagnostic observer")
    require(report["codec_threads"] == 1 and report["compile_single_threaded"] is True
            and report["input_limit_bytes"] == 268435456 and report["guard_bytes"] == 64
            and report["validation_scope"] == VALIDATION_SCOPE, "diagnostic resource and validation scope")
    prepared = task["lifecycle"] == "prepared"
    require(report["lifecycle"] == task["lifecycle"] and report["priming_decode_count"] == int(prepared)
            and report["recorded_decode_count"] == 1, "one recorded decode and unrecorded priming")
    validate_output(report["validation"], fixture["input_bytes"])
    if prepared:
        validate_output(report["priming_validation"], fixture["input_bytes"])
    else:
        require(report["priming_validation"] is None, "cold diagnostic priming state")
    require(report["sequence_path_order"] == SEQUENCE_PATHS and len(report["sequence_counts"]) == 5
            and all(integer(value) for value in report["sequence_counts"])
            and report["sequence_paths"] == dict(zip(SEQUENCE_PATHS, report["sequence_counts"])),
            "all accepted sequence executor counts")
    expected_provenance = {"provenance_version": 1, "optimize": "ReleaseFast",
                           "zig_version": manifest["environment"]["zig_version"], "target_arch": "x86_64",
                           "target_os": "linux", "target_abi": "gnu", "target_cpu": manifest["config"]["target_cpu"],
                           "cpu_model": manifest["environment"]["cpu_model"], "cpu_affinity": "7",
                           "affinity_cpu_count": 1, "benchmark_threads": 1, "codec_thread_policy": "single",
                           "executable_sha256": diagnostic_sha, "command": " ".join(argv[3:])}
    require(report["provenance"] == expected_provenance, "diagnostic command and source target provenance")
    null_fields = ["reader_bits_initial", "positions_initial", "ends", "reader_admitted", "reservoir_offsets",
                   "initial_eight", "initial_five", "reader_bits_after_bulk", "positions_after_bulk"]
    backing_base = None
    for index, record in enumerate(report["records"]):
        header = record["header"]
        require(record["ordinal"] == index and record["completed"] is True
                and record["route"] in ("x1", "x2", "wide_x2") and integer(record["source_offset"])
                and record["source_offset"] < fixture["encoded_bytes"], "completed original-input Huffman call")
        require(integer(header["width"]) and 1 <= header["width"] <= 11
                and integer(header["regenerated_size"]) and header["regenerated_size"] > 0
                and integer(header["compressed_size"]) and integer(header["sequence_count"])
                and four(header["stream_addresses"]) and four(header["stream_lengths"])
                and all(length > 0 for length in header["stream_lengths"]), "bounded four-stream header")
        current_base = header["stream_addresses"][0] - record["source_offset"]
        backing_base = current_base if backing_base is None else backing_base
        require(current_base == backing_base
                and all(header["stream_addresses"][stream] + header["stream_lengths"][stream] ==
                        header["stream_addresses"][stream + 1] for stream in range(3))
                and record["source_offset"] + sum(header["stream_lengths"]) <= fixture["encoded_bytes"]
                and sum(header["stream_lengths"]) <= header["compressed_size"], "contiguous original backing streams")
        require(integer(record["eight_batches"]) and integer(record["five_batches"])
                and four(record["tail_batches_five"]), "nonnegative actual batch counts")
        if record["route"] != "x1":
            require(all(record[key] is None for key in null_fields) and record["eight_batches"] == record["five_batches"] == 0
                    and record["tail_batches_five"] == [0] * 4, "X2 scope remains unobserved")
            continue
        bits, positions, ends = record["reader_bits_initial"], record["positions_initial"], record["ends"]
        segment = (header["regenerated_size"] + 3) // 4
        require(four(bits) and positions == [stream * segment for stream in range(4)]
                and ends == [segment, 2 * segment, 3 * segment, header["regenerated_size"]], "X1 output segments")
        admitted = all(value > 56 for value in bits)
        require(record["reader_admitted"] is admitted
                and all(0 < value <= length * 8 for value, length in zip(bits, header["stream_lengths"])), "X1 bit admission")
        if not admitted:
            require(all(record[key] is None for key in ("reservoir_offsets", "initial_eight", "initial_five",
                                                       "reader_bits_after_bulk", "positions_after_bulk"))
                    and record["eight_batches"] == record["five_batches"] == 0, "unadmitted X1 reservoir state")
            after = positions
        else:
            offsets = [(value + 7) // 8 - 8 for value in bits]
            require(record["reservoir_offsets"] == offsets, "exact original reservoir offsets")
            available = ends[3] - positions[3]
            eight = header["width"] <= 7 and available >= 8 and all(value >= 7 for value in offsets)
            five = available >= 5 and all(value >= 7 for value in offsets)
            require(record["initial_eight"] is eight and record["initial_five"] is five
                    and (eight or record["eight_batches"] == 0) and (five or record["five_batches"] == 0), "actual batch guards")
            after = record["positions_after_bulk"]
            advance = 8 * record["eight_batches"] + 5 * record["five_batches"]
            require(four(after) and four(record["reader_bits_after_bulk"])
                    and all(final - initial == advance for initial, final in zip(positions, after))
                    and all(final <= end for final, end in zip(after, ends))
                    and all(0 <= final <= initial for final, initial in zip(record["reader_bits_after_bulk"], bits)),
                    "actual bulk output and bit progress")
        require(all(5 * batches <= end - position for batches, position, end in
                    zip(record["tail_batches_five"], after, ends)), "tail batches fit remaining output")


def replay_census(archive, manifest, plan, tasks, identity):
    summary = read_json(archive, "coverage/result.json")
    require(isinstance(summary, list) and [row["key"] for row in summary] == list(CENSUS_KEYS), "six diagnostic summary rows")
    diagnostic_sha = identity["diagnostic_executable_sha256"]
    run_root = Path(plan["probes"]["field_wide"]).parents[2]
    executable = str(run_root / "diagnostic-install" / "bin" / "vort-zstd-decode-coverage")
    sao = {"fields": [233508, 233163], "zero": [134105, 42], "wide": [99242, 232765],
           "physical_tail": [161, 356], "width_fallback": [0, 0], "truncated": [0, 0],
           "original_byte_spans": [[0, 23992, 29578, 45584, 249, 0, 0, 0, 0, 0],
                                   [0, 177679, 55442, 0, 0, 0, 0, 0, 0, 0]]}
    empty = {key: [0, 0] for key in ("fields", "zero", "wide", "physical_tail", "width_fallback", "truncated")}
    empty["original_byte_spans"] = [[0] * 10, [0] * 10]
    reports, recomputed, report_hashes = {}, [], {}
    for key in CENSUS_KEYS:
        lifecycle = key.rsplit("-", 1)[1]
        name, size, level = key.rsplit("-", 3)[:3]
        task_name = f"zstd_{name}_{size}_{level[1:]}_{lifecycle}"
        task = tasks[task_name]
        prefix = f"coverage/{key}"
        expected_files = {f"{prefix}/{name}" for name in ("report.json", "command.json", "stdout", "stderr", "exit")}
        actual_files = {member.name for member in archive.getmembers() if member.isfile() and member.name.startswith(prefix + "/")}
        require(actual_files == expected_files, f"complete diagnostic receipt files: {key}")
        argv = read_json(archive, f"{prefix}/command.json")
        expected_argv = ["taskset", "-c", "7", executable, "--input", task["fixture"]["input_path"],
                         "--encoded-input", task["fixture"]["encoded_input_path"], "--lifecycle", lifecycle,
                         "--output", str(run_root / prefix / "report.json")]
        require(argv == expected_argv and contents(archive, f"{prefix}/exit").strip() == b"0"
                and contents(archive, f"{prefix}/stdout") == contents(archive, f"{prefix}/stderr") == b"", "diagnostic terminal process")
        raw = contents(archive, f"{prefix}/report.json")
        report = json.loads(raw)
        validate_diagnostic(report, task, argv, manifest, diagnostic_sha)
        expected = sao if key.startswith("sao-") else empty
        counts = [0, 0, 82, 109, 115] if key.startswith("sao-") else (
            [0, 0, 0, 1, 0] if key.startswith("x-ray-") else [1, 0, 0, 0, 0])
        require(report["generic_field_census"] == expected and report["sequence_counts"] == counts, f"actual field and path census: {key}")
        census = report["generic_field_census"]
        for field in range(2):
            require(census["fields"][field] == sum(census[name][field] for name in
                    ("zero", "wide", "physical_tail", "width_fallback", "truncated"))
                    and sum(census["original_byte_spans"][field]) == census["wide"][field] + census["physical_tail"][field],
                    "complete field categories and physical spans")
        reports[key] = report
        report_hashes[key] = digest(raw)
        recomputed.append({"key": key, "census": census, "sequence_counts": counts, "executable_sha256": diagnostic_sha})
    require(summary == recomputed, "diagnostic summary reconstructed from all six reports")
    for key in CENSUS_KEYS[::2]:
        cold, prepared = reports[key], reports[key.removesuffix("cold") + "prepared"]
        left, right = copy.deepcopy(cold["records"]), copy.deepcopy(prepared["records"])
        for record in left + right:
            record["header"].pop("stream_addresses")
        require(left == right and cold["sequence_counts"] == prepared["sequence_counts"]
                and cold["generic_field_census"] == prepared["generic_field_census"], "cold/prepared recorded semantics")
    return {"reports": recomputed, "report_sha256": report_hashes, "performance_claim": False}


def replay_bridge(archive, manifest, plan, identity, report, machine_code, elf_roles):
    bridge_names = {"decodeFourStreamHuffmanReservoirNative": 2919,
                    "decodeLargeFourStreamHuffmanNative": 2670,
                    "tryDecodeGenericSplitHuffmanSequences": 1210, "readModeSequence": 2293}
    status = {"verified": False, "scope": "four selected decoder full-function machine-code bodies only",
              "full_program_equivalence_claim": False, "elf_images_verified": elf_roles,
              "machine_code_equivalence_verified": False, "current_source_files_verified": False,
              "current_build_verified": False}
    if "baseline_bridge" not in report:
        return status | {"reason": "bridge evidence absent"}
    require(set(report["baseline_bridge"]) == set(bridge_names), "exact four-function bridge scope")
    missing = [f"{role}_{name}" for name in bridge_names for role in ("frozen", "live")
               if f"{role}_{name}" not in machine_code]
    if missing:
        return status | {"reason": "missing full-function bridge bodies", "missing": missing}
    comparisons = {}
    for name, byte_count in bridge_names.items():
        old, new = machine_code["frozen_" + name], machine_code["live_" + name]
        recorded = report["baseline_bridge"][name]
        require(report["functions"]["frozen_" + name]["symbol"] == "zstd." + name
                and report["functions"]["live_" + name]["symbol"] == "zstd." + name
                and len(old) == recorded["bytes"] == byte_count
                and recorded["frozen_sha256"] == digest(old) and recorded["current_sha256"] == digest(new),
                f"full bridge function identity: {name}")
        equal = old == new
        require(recorded["equal"] is equal, f"independently compared bridge bytes: {name}")
        comparisons[name] = {"bytes": len(old), "frozen_sha256": digest(old), "current_sha256": digest(new), "equal": equal}
    status["machine_code_equivalence_verified"] = all(row["equal"] for row in comparisons.values())
    status["functions"] = comparisons
    status["current_source_sha256"] = report["current_source_sha256"]
    if "current_source_executable_sha256" in identity:
        require(identity["current_source_executable_sha256"] == report["current_source_sha256"], "current source probe identity")
    names = set(archive.getnames())
    current_files = identity.get("current_source_files")
    if isinstance(current_files, dict) and len(current_files) == 7 and "src/zstd.zig" in current_files:
        require(current_files["src/zstd.zig"] != identity["candidate_source_sha256"]["src/zstd.zig"],
                "current main source fingerprint must be separate from candidate source")
        missing_sources = []
        for path, sha in current_files.items():
            name = f"reproduction/current-source/{relative(path)}"
            if name not in names:
                missing_sources.append(path)
            else:
                require(digest(contents(archive, name)) == sha, f"separate current main source snapshot: {path}")
        status["current_source_files_verified"] = not missing_sources
        status["current_source_files"] = current_files
        if missing_sources:
            status["missing_current_source_files"] = missing_sources
    build_names = {"current-build.exit", "current-build.command.json", "current-build.stdout", "current-build.stderr"}
    if build_names <= names:
        build_exit = contents(archive, "current-build.exit").strip()
        status["current_build_exit"] = build_exit.decode()
        argv = read_json(archive, "current-build.command.json")
        run_root = Path(plan["probes"]["field_wide"]).parents[2]
        require(argv[:2] == ["taskset", "-c"] and argv[3:5] == ["zig", "build"]
                and "build-decode-compare" in argv and "-Dtarget=x86_64-linux-gnu" in argv
                and "-Doptimize=ReleaseFast" in argv and "-Dcpu=" + manifest["config"]["target_cpu"] in argv
                and "--prefix" in argv and argv[argv.index("--prefix") + 1] == str(run_root / "current-install"),
                "clean current-source build command")
        status["current_build_verified"] = build_exit == b"0"
        status["current_build_stdout_sha256"] = digest(contents(archive, "current-build.stdout"))
        status["current_build_stderr_sha256"] = digest(contents(archive, "current-build.stderr"))
    if "current_source_root" in identity:
        require(identity["current_source_root"] == "/home/passchaos/project-z/vort", "actual current main source root")
        status["current_source_root"] = identity["current_source_root"]
    status["verified"] = status["machine_code_equivalence_verified"] and status["current_source_files_verified"] and status["current_build_verified"]
    if not status["verified"]:
        status["reason"] = "incomplete or unequal current-source bridge evidence"
    return status


def main():
    with tarfile.open(ROOT / "raw.tar.xz", "r|xz") as raw_archive:
        archive = ArchivedSnapshot(raw_archive)
        names = archive.getnames()
        require(len(names) == len(set(names)), "duplicate archive members")
        index = read_json(archive, "artifact-index.json")
        require(set(index) == set(names) - {"artifact-index.json"}, "complete archive identity index")
        for name, expected in index.items():
            data = contents(archive, name)
            require(expected == {"bytes": len(data), "sha256": digest(data)}, "archive member identity: " + name)
        metadata = json.loads((ROOT / "archive.json").read_bytes())
        raw = (ROOT / "raw.tar.xz").read_bytes()
        require(metadata["bytes"] == len(raw) and metadata["sha256"] == digest(raw)
                and metadata["indexed_files"] == len(index), "published archive identity")
        for stage in ("contracts-final", "probe-build-final", "verify-public", "public-api/check", "coverage/observe"):
            require(exit_code(archive, stage) == 0, f"successful terminal stage: {stage}")
        plan = read_json(archive, "screen/plan.json")
        validate_plan(plan)
        manifest, candidate_sha, identity = validate_identity(archive, plan)
        for directory in ("screen", "coverage"):
            hash_map(archive, directory, "scripts.sha256.json", optional=True)
            hash_map(archive, directory, "artifact-hashes.json", optional=True)
        codegen, codegen_report, machine_code, elf_roles = replay_codegen(archive, plan, candidate_sha, identity)
        tasks = {task_id(task): task for task in manifest["tasks"]}
        require(len(tasks) == len(manifest["tasks"]) == 144
                and all(task["fixture"]["codec"] == "zstd" for task in tasks.values()), "144 public API tasks")
        public_files = {name for name in names if name.startswith("public-api/zstd_") and name.endswith(".json")}
        require(public_files == {f"public-api/{name}.json" for name in tasks}, "all and only 144 public receipts")
        config = manifest["config"] | {"cpu": 7, "rounds": 2, "warmup": 0}
        for name, task in tasks.items():
            probe_receipt(archive, f"public-api/{name}.json", task | {"iterations": 1}, manifest, config,
                          plan["probes"]["field_wide"], candidate_sha)
        census = replay_census(archive, manifest, plan, tasks, identity)
        for name in TARGETS + CONTROLS:
            fixture = tasks[name]["fixture"]
            for path_key, sha_key in (("input_path", "input_sha256"), ("encoded_input_path", "encoded_sha256")):
                require(plan["watch"][fixture[path_key]] == fixture[sha_key], f"screen original fixture: {name}")
        producer_bytes = contents(archive, "screen/result.json")
        require(producer_bytes == (ROOT / "result.json").read_bytes(), "preserved producer result bytes")
        result = json.loads(producer_bytes)
        selected, target_strata, windows = replay_rows(archive, manifest, plan, tasks, result)
        complete = len(selected) == len(TARGETS + CONTROLS)
        require(result["complete"] is complete and exit_code(archive, "screen/run") == (0 if complete else 2),
                "producer completion and terminal screen exit")
        contrasts = reconstruct_contrasts(selected, target_strata, plan["sampling"], complete)
        require(result["contrasts"] == (contrasts if complete else {}), "all three producer contrasts")
        bridge = replay_bridge(archive, manifest, plan, identity, codegen_report, machine_code, elf_roles)
        print(json.dumps({"windows": windows, "children": windows * 6 * 3 * 3, "public144": len(tasks),
                          "qualified_rows": selected, "census": census, "codegen": codegen,
                          "contrasts": contrasts, "decision": decision(selected, contrasts, complete),
                          "current_source_bridge": bridge,
                          "baseline_production_gap_paths": sorted(BASELINE_GAPS),
                          "producer_result_sha256": digest(producer_bytes)}, sort_keys=True))


if __name__ == "__main__":
    main()
