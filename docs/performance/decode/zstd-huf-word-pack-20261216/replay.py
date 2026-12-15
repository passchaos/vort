"""Replay word-packed Huffman and its independent field-read composition."""
import hashlib
import importlib.util
import itertools
import copy
import io
import json
from pathlib import Path, PurePosixPath
import re
import shlex
import struct
import sys
import tarfile

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parent
HELPERS = ROOT / "replay_support.py"
if HELPERS.is_file() and hashlib.sha256(HELPERS.read_bytes()).hexdigest() != "cc46ee36122573d357adb8caf18574a3cd2986feec465298fd62b7474a5683a7":
    raise ValueError("pinned replay support identity")
if not HELPERS.is_file():
    HELPERS = ROOT.parent / "zstd-pointer-reservoir-20261215" / "replay.py"
if not HELPERS.is_file():
    HELPERS = Path("/home/passchaos/project-z/vort/docs/performance/decode/"
                   "zstd-pointer-reservoir-20261215/replay.py")
spec = importlib.util.spec_from_file_location("_vort_word_replay_support", HELPERS)
helpers = importlib.util.module_from_spec(spec)
spec.loader.exec_module(helpers)
confidence, geomean, read_json = helpers.confidence, helpers.geomean, helpers.read_json
require, task_id = helpers.require, helpers.task_id
validate_report, least_delayed_child = helpers.validate_report, helpers.least_delayed_child

CURRENT_SHA = "f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c"
WORD_SHA = "1e661339422f59790a4a47d4123edfa4434ddc4d0673f59cb461a16c8877f6fc"
REFERENCE_SHA = "8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b"
ROLES = ("current", "word", "combined")
TARGETS = ("zstd_sao_full_3_cold", "zstd_sao_full_3_prepared",
           "zstd_dickens_1048576_3_prepared", "zstd_mozilla_full_3_prepared")
CONTROLS = ("zstd_nci_65536_19_cold", "zstd_x-ray_65536_3_prepared", "zstd_xml_65536_19_cold")
CONTRASTS = {"combined_over_current": ["combined", "current"],
             "word_over_current": ["word", "current"],
             "combined_over_word": ["combined", "word"]}
WORD_FILES = {"src/zstd.zig", "src/zstd/literals/huffman_word_pack.zig",
              "src/zstd/literals/huffman_word_five_asm.zig", "src/zstd/literals/huffman_word_pack_tests.zig"}
COMBINED_FILES = WORD_FILES | {"src/zstd/sequence/generic_execute.zig", "src/zstd/sequence/generic_reference.zig",
                             "src/zstd/sequence/generic_execute_tests.zig"}
CENSUS = {TARGETS[0]: (2, 109), TARGETS[1]: (3, 109), CONTROLS[1]: (3, 1), CONTROLS[0]: (2, 0)}
OWNER_SYMBOL = "zstd.literals.huffman_word_pack.execute"


class ArchivedSnapshot:
    """Read the xz stream once so child replay never seeks through ELF images."""
    def __init__(self, archive):
        self.members, self.data = [], {}
        names = set()
        for member in archive:
            if member.name == "records" and member.isdir():
                continue
            name = member.name.removeprefix("records/")
            require(name not in names, "duplicate archive members")
            names.add(name)
            normalized = copy.copy(member)
            normalized.name = name
            self.members.append(normalized)
            if member.isfile():
                with archive.extractfile(member) as source:
                    self.data[name] = source.read()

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
    if not complete:
        return {}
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


def decision(selected, contrasts, complete, key="combined_over_current"):
    if not complete:
        target_rows = {name: selected[name]["ratios"][key] for name in TARGETS if name in selected}
        reasons = []
        if any(target_rows[name] < 1.20 for name in TARGETS[:2] if name in target_rows):
            reasons.append("REJECT_TARGET_GAIN")
        regressions = {name: row["ratios"][key] for name, row in selected.items() if row["ratios"][key] < .98}
        if regressions:
            reasons.append("REJECT_ROW_REGRESSION")
        return {"candidate": "REJECT" if reasons else "INCOMPLETE", "qualification": "INCOMPLETE",
                "producer_complete": False, "reasons": reasons, "qualified_target_ratios": target_rows,
                "qualified_row_regressions": regressions,
                "missing_qualified_rows": [name for name in TARGETS + CONTROLS if name not in selected],
                "full144_confirmation_required": True}
    target_rows = {name: selected[name]["ratios"][key] for name in TARGETS[:2] if name in selected}
    control_rows = {name: row["ratios"][key] for name, row in selected.items()}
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


def validate_identity(archive, plan):
    identity = read_json(archive, "reproduction/source-identity.json")
    require(identity["base_revision"] == "def810e755b212d64afda0af484bbb9a4b132591", "word experiment source base")
    maps = {}
    for role, prefix, expected_files in (("word", "", WORD_FILES), ("combined", "combined/", COMBINED_FILES)):
        hashes = {}
        for line in contents(archive, prefix + "candidate-source.sha256").decode().splitlines():
            sha, path = line.split()
            require(path not in hashes, f"unique source identity: {role}")
            hashes[path] = sha
            require(digest(contents(archive, f"reproduction/{role}_source/{relative(path)}")) == sha,
                    f"separate source snapshot: {role}/{path}")
            if role == "combined":
                watched = [value for name, value in plan["watch"].items() if name.endswith("/" + path)]
                require(watched == [sha], f"combined source watch: {path}")
        require(set(hashes) == expected_files and identity[role]["source_sha256"] == hashes, f"source map: {role}")
        require(digest(contents(archive, f"reproduction/{role}.patch")) == identity[role]["patch_sha256"], f"patch hash: {role}")
        maps[role] = hashes
    require(all(maps["word"][path] == maps["combined"][path] for path in WORD_FILES - {"src/zstd.zig"})
            and maps["word"]["src/zstd.zig"] != maps["combined"]["src/zstd.zig"], "shared word mechanism and independent composition")
    frozen = contents(archive, "reproduction/native-frozen.json")
    require(digest(frozen) == plan["manifest_sha256"], "frozen manifest bytes")
    manifest = json.loads(frozen)
    word_sha, word_probe = contents(archive, "candidate-probe.sha256").decode().split()
    combined_sha, combined_probe = contents(archive, "combined/candidate-probe.sha256").decode().split()
    require(word_sha == WORD_SHA and re.fullmatch(r"[0-9a-f]{64}", combined_sha) is not None
            and combined_sha not in (CURRENT_SHA, WORD_SHA), "independent word and combined executables")
    require(tuple(plan["probes"]) == ROLES and plan["probes"]["current"] == manifest["probe"]
            and manifest["probe_sha256"] == CURRENT_SHA and plan["probes"]["word"] == word_probe
            and plan["probes"]["combined"] == combined_probe, "three actual probe paths")
    shas = {"current": CURRENT_SHA, "word": WORD_SHA, "combined": combined_sha}
    for role in ROLES:
        require(plan["watch"][plan["probes"][role]] == shas[role], f"frozen probe watch: {role}")
    reference = manifest["references"]["zstd"]
    library_paths = [name for name in ("reference/libzstd.so.1.6.0", "reproduction/reference/libzstd.so.1.6.0")
                     if name in archive.getnames()]
    require(reference["version"] == "1.6.0" and Path(reference["path"]).name == "libzstd.so.1.6.0"
            and reference["file_sha256"][reference["path"]] == REFERENCE_SHA
            and plan["watch"][reference["path"]] == REFERENCE_SHA
            and library_paths and all(digest(contents(archive, name)) == REFERENCE_SHA for name in library_paths),
            "actual pinned competitor library snapshot")
    images = {}
    for role in ROLES:
        raw = contents(archive, f"reproduction/elf/{role}.elf")
        require(digest(raw) == shas[role], f"actual whole executable hash: {role}")
        images[role] = ELFImage(raw)
    return manifest, shas, images


def parse_instructions(raw, address, size):
    instructions = []
    for line in raw.decode().splitlines():
        match = re.match(r"^\s*([0-9a-f]+):\s*((?:[0-9a-f]{2}(?:\s+|$))+)(.*?)\s*$", line)
        if match:
            instructions.append((int(match[1], 16), bytes.fromhex(match[2]), match[3]))
    code = b"".join(row[1] for row in instructions)
    require(instructions and instructions[0][0] == address and len(code) == size
            and all(right[0] == left[0] + len(left[1]) for left, right in zip(instructions, instructions[1:])),
            "complete contiguous owner function bytes")
    return instructions, code


def replay_codegen(archive, plan, shas, images):
    summaries, loops = {}, {}
    for role, prefix in (("word", ""), ("combined", "combined/")):
        report = read_json(archive, prefix + "codegen.json")
        require(report["candidate_sha256"] == shas[role] and report["symbol"] == OWNER_SYMBOL
                and type(report["address"]) is int and report["bytes"] > 0
                and report["performance_claim"] is False, f"owner codegen identity: {role}")
        raw = contents(archive, prefix + "codegen/word-owner.asm")
        require(digest(raw) == report["asm_sha256"], f"owner full-ASM snapshot hash: {role}")
        text = raw.decode()
        headers = re.findall(r"^(.+):\s+file format elf64-x86-64$", text, re.MULTILINE)
        require(headers == [plan["probes"][role]]
                and f"{report['address']:016x} <{OWNER_SYMBOL}>:" in text, f"actual owner symbol and binary: {role}")
        instructions, code = parse_instructions(raw, report["address"], report["bytes"])
        require(digest(code) == report["code_sha256"]
                and images[role].function(OWNER_SYMBOL, report["address"], len(code)) == code,
                f"actual ELF full-function code binding: {role}")
        operations = [row for row in instructions if row[2]]
        candidates = []
        for row in operations:
            target = re.match(r"jmp\s+([0-9a-f]+)\b", row[2])
            if target and int(target[1], 16) < row[0]:
                body = [item for item in operations if int(target[1], 16) <= item[0] <= row[0]]
                if sum(item[2].startswith("pshufb") for item in body) == 4:
                    candidates.append(body)
        require(len(candidates) == 1, f"one actual backward word-pack loop: {role}")
        loop = candidates[0]
        texts = [row[2] for row in loop]
        facts = {"instructions": len(texts),
                 "lookup_loads": sum("movzwl" in row and "%r14,%rax,2" in row for row in texts),
                 "word_inserts": sum(row.startswith("pinsrw") for row in texts),
                 "word_initializers": sum(row.startswith("movd") and "%eax,%xmm" in row for row in texts),
                 "shuffles": sum(row.startswith("pshufb") for row in texts),
                 "dword_stores": sum(row.startswith("movd") and "%xmm" in row and "),%xmm" not in row and "(" in row for row in texts),
                 "byte_stores": sum(row.startswith("pextrb") and "(" in row for row in texts),
                 "count_shifts": sum(bool(re.search(r"\bshr\w*\s+\$0x[68],", row)) for row in texts),
                 "explicit_stack_refs": sum("%rbp" in row or "%rsp" in row for row in texts),
                 "calls": sum(row.startswith("call") for row in texts)}
        require(report["loop_start"] == loop[0][0] and report["loop_end"] == loop[-1][0]
                and report["loop"] == facts, f"independently reconstructed loop receipt: {role}")
        require(facts["lookup_loads"] == 20 and facts["word_inserts"] == 16 and facts["word_initializers"] == 4
                and facts["shuffles"] == facts["dword_stores"] == facts["byte_stores"] == 4
                and facts["count_shifts"] == facts["explicit_stack_refs"] == facts["calls"] == 0,
                "declared word-pack mechanism")
        initializers = [re.fullmatch(r"movd\s+%eax,%xmm([6-9])", row) for row in texts]
        inserts = [re.fullmatch(r"pinsrw\s+\$0x([1-4]),%eax,%xmm([6-9])", row) for row in texts]
        require(sorted(match[1] for match in initializers if match) == ["6", "7", "8", "9"]
                and sorted((int(match[1], 16), int(match[2])) for match in inserts if match) ==
                [(lane, stream) for lane in range(1, 5) for stream in range(6, 10)], "five raw words per stream")
        shifts = [re.fullmatch(r"shr\w*\s+\$0x([0-9a-f]+),%rax", row) for row in texts]
        require(sorted(int(match[1], 16) for match in shifts if match) == [3] * 4 + [53] * 20,
                "prefix and refill shifts only")
        first_store = next(index for index, row in enumerate(texts) if row.startswith("pshufb"))
        shift_counts = [re.fullmatch(r"shlx\s+%rax,%(rdx|r12|r13|r15),%(rdx|r12|r13|r15)", row)
                        for row in texts[:first_store]]
        require(sorted((match[1], match[2]) for match in shift_counts if match) ==
                sorted([(register, register) for register in ("rdx", "r12", "r13", "r15") for _ in range(5)]),
                "raw-word low count drives every original reservoir")
        refill_counts = [re.fullmatch(r"shlx\s+%rax,%(rdx|r12|r13|r15),%(rdx|r12|r13|r15)", row)
                         for row in texts[first_store:]]
        require(sorted((match[1], match[2]) for match in refill_counts if match) ==
                sorted((register, register) for register in ("rdx", "r12", "r13", "r15")), "four original ordered refills")
        loop_code = b"".join(row[1] for row in instructions if loop[0][0] <= row[0] <= loop[-1][0])
        loops[role] = loop_code
        summaries[role] = {"address": report["address"], "bytes": len(code), "code_sha256": digest(code),
                           "asm_sha256": digest(raw), "loop_sha256": digest(loop_code), "loop": facts}
    require(loops["word"] == loops["combined"], "composition retains the exact private word loop")
    return summaries


def validate_private_words(archive):
    source = contents(archive, "reproduction/word_source/src/zstd/literals/huffman_word_pack.zig").decode()
    asm_source = contents(archive, "reproduction/word_source/src/zstd/literals/huffman_word_five_asm.zig").decode()
    require(re.search(r"pub const Lookup\s*=\s*lookup_mod\.CompleteTable\(11\)", source)
            and "words: *[Lookup.len]u16" in source and "var words: [Lookup.len]u16" in source
            and "@byteSwap(values)" in source, "bounded private count-low conversion source")
    require(".cc = true" in asm_source and ".memory = true" in asm_source,
            "declared flags and memory effects of volatile word loop")
    match = re.search(r"const symbol_mask:\s*@Vector\(16,\s*u8\)\s*=\s*\.\{([^}]+)\};", asm_source)
    require(match is not None, "explicit immutable word symbol mask")
    mask = [int(value.strip(), 0) for value in match[1].split(",") if value.strip()]
    require(mask == [1, 3, 5, 7, 9] + [128] * 11, "exact five-symbol PSHUFB mask")
    for count in range(1, 12):
        for symbol in range(256):
            public = symbol | count << 8
            private = int.from_bytes(public.to_bytes(2, "little"), "big")
            require(private == count | symbol << 8 and private & 63 == count
                    and private.to_bytes(2, "little") == bytes([count, symbol]), "all raw count-low words")
    fixtures = {}
    for width in (8, 9, 10, 11):
        words = []
        for index in range(2048):
            prefix = index >> (11 - width)
            symbol = (prefix * 37 + prefix // 8 + 17) & 255
            words.append(width | symbol << 8)
        raw = b"".join(word.to_bytes(2, "little") for word in words)
        require(len(raw) == 4096, "exact private uint16 table extent")
        for index in range(0, 2044, 5):
            vector = b"".join(word.to_bytes(2, "little") for word in words[index:index + 5]) + b"\0" * 6
            shuffled = bytes(0 if selector & 128 else vector[selector & 15] for selector in mask)
            require(shuffled[:5] == bytes(word >> 8 for word in words[index:index + 5])
                    and shuffled[5:] == b"\0" * 11, "four-byte plus one-byte exact symbol extraction")
        fixtures[str(width)] = digest(raw)
    return {"entries": 2048, "bytes": 4096, "count_symbol_pairs": 2816,
            "deterministic_fixture_table_sha256": fixtures, "performance_claim": False}


def replay_census(archive, manifest, plan, codegen):
    observed = read_json(archive, "coverage/result.json")
    require(isinstance(observed, list) and [row["key"] for row in observed] == list(CENSUS), "four word-only GDB rows")
    word_probe = plan["probes"]["word"]
    run_root = Path(word_probe).parents[2]
    config = manifest["config"] | {"cpu": 5, "rounds": 2, "warmup": 0}
    tasks = {task_id(task): task for task in manifest["tasks"]}
    receipt_hashes = {}
    for row, (name, (decodes, calls)) in zip(observed, CENSUS.items(), strict=True):
        prefix = f"coverage/{name}"
        counts = read_json(archive, prefix + "/counts.json")
        require(contents(archive, prefix + "/exit").strip() == b"0"
                and counts == {"hits": calls * decodes, "exit_code": 0}, "terminal exact GDB counter")
        task = tasks[name] | {"iterations": 1}
        argv = read_json(archive, prefix + "/command.json")
        expected = ["taskset", "-c", "5", "gdb", "-q", "-batch", "-x",
                    str(run_root / prefix / "observe.gdb"), "--args"] + arguments(word_probe, task, manifest, config)
        require(argv == expected, "word-only debugger executable and public API arguments")
        script = contents(archive, prefix + "/observe.gdb").decode()
        expected_script = ("set pagination off\nset confirm off\npython\nimport gdb,json\nhits=0\n"
                           "class Counter(gdb.Breakpoint):\n def stop(self):\n  global hits\n  hits+=1\n  return False\n"
                           f'Counter("*{hex(codegen["word"]["address"])}",internal=True)\n')
        run = "run " + shlex.join(arguments(word_probe, task, manifest, config)[1:]) + " > " + shlex.quote(str(run_root / prefix / "probe.stdout"))
        expected_script += "gdb.execute(" + repr(run) + ")\ncode=int(gdb.parse_and_eval(\"$_exitcode\"))\n"
        expected_script += "open(" + repr(str(run_root / prefix / "counts.json")) + ',"w").write(json.dumps(dict(hits=hits,exit_code=code)))\nend\nquit\n'
        require(script == expected_script, "exact GDB entry breakpoint, redirected public report and exit receipt")
        probe = contents(archive, prefix + "/probe.stdout")
        validate_report(json.loads(probe), task, manifest | {"config": config, "probe_sha256": WORD_SHA}, verify_files=False)
        require(row == {"key": name, "hits": calls * decodes, "decodes": decodes, "calls_per_decode": calls,
                        "executable_sha256": WORD_SHA, "address": codegen["word"]["address"]},
                "word executable and per-decode actual census")
        receipt_hashes[name] = {key: digest(contents(archive, prefix + "/" + key))
                                for key in ("counts.json", "probe.stdout", "observe.gdb", "stdout", "stderr")}
    return {"rows": observed, "receipt_sha256": receipt_hashes, "performance_claim": False}


def main():
    metadata_path = ROOT / "archive.json"
    metadata = json.loads(metadata_path.read_text()) if metadata_path.is_file() else None
    if metadata is not None:
        raw = (ROOT / "raw.tar.xz").read_bytes()
        require(metadata["schema"] == "vort.zstd-huf-word-pack-archive.v1"
                and digest(raw) == metadata["archive_sha256"] and len(raw) == metadata["compressed_bytes"],
                "outer raw archive identity")
        for filename, key in (("result.json", "result_identity"), ("replay_support.py", "statistics_support_identity")):
            data = (ROOT / filename).read_bytes()
            require(metadata[key] == {"bytes": len(data), "sha256": digest(data)}, f"outer preserved identity: {filename}")
    with tarfile.open(ROOT / "raw.tar.xz", "r|xz") as raw_archive:
        archive = ArchivedSnapshot(raw_archive)
        hashes = read_json(archive, "artifact-index.json")
        require(set(hashes) == set(archive.data) - {"artifact-index.json"}, "complete internal archive hash coverage")
        if metadata is not None:
            require(metadata["members"] == len(archive.getnames()) and metadata["indexed_files"] == len(hashes),
                    "outer archive and index member counts")
        for name, receipt in hashes.items():
            raw = contents(archive, relative(name))
            require(receipt == {"sha256": digest(raw), "bytes": len(raw)}, f"internal archived file bytes/hash: {name}")
        for stage in ("contracts", "probe-build", "verify-public", "coverage/observe", "public-api/check",
                      "combined/word-contracts", "combined/field-contracts", "combined/probe-build",
                      "combined/verify-public", "combined/public-api/check"):
            require(exit_code(archive, stage) == 0, f"successful terminal stage: {stage}")
        plan = read_json(archive, "screen/plan.json")
        validate_plan(plan)
        manifest, shas, images = validate_identity(archive, plan)
        tasks = {task_id(task): task for task in manifest["tasks"]}
        require(len(tasks) == len(manifest["tasks"]) == 144
                and all(task["fixture"]["codec"] == "zstd" for task in tasks.values()), "144 original-wire public tasks")
        config = manifest["config"] | {"cpu": 7, "rounds": 2, "warmup": 0}
        public_rows = {}
        names = archive.getnames()
        for role, directory in (("word", "public-api"), ("combined", "combined/public-api")):
            receipts = {name for name in names if name.startswith(directory + "/zstd_") and name.endswith(".json")}
            require(receipts == {f"{directory}/{name}.json" for name in tasks}, f"all and only 144 public receipts: {role}")
            for name, task in tasks.items():
                probe_receipt(archive, f"{directory}/{name}.json", task | {"iterations": 1}, manifest,
                              config, plan["probes"][role], shas[role])
            public_rows[role] = len(receipts)
        codegen = replay_codegen(archive, plan, shas, images)
        private_words = validate_private_words(archive)
        census = replay_census(archive, manifest, plan, codegen)
        for name in TARGETS + CONTROLS:
            fixture = tasks[name]["fixture"]
            for path_key, sha_key in (("input_path", "input_sha256"), ("encoded_input_path", "encoded_sha256")):
                require(plan["watch"][fixture[path_key]] == fixture[sha_key], f"original screen fixture: {name}")
        producer_bytes = contents(archive, "screen/result.json")
        require(producer_bytes == (ROOT / "result.json").read_bytes(), "preserved producer result bytes")
        result = json.loads(producer_bytes)
        selected, target_strata, windows = replay_rows(archive, manifest, plan, tasks, result)
        complete = len(selected) == len(TARGETS + CONTROLS)
        require(result["complete"] is complete and exit_code(archive, "screen/run") == (0 if complete else 2),
                "producer completion and terminal screen state")
        contrasts = reconstruct_contrasts(selected, target_strata, plan["sampling"], complete)
        require(result["contrasts"] == (contrasts if complete else {}), "all three direct producer contrasts")
        for directory in ("screen", "coverage", "public-api", "combined/public-api"):
            hash_map(archive, directory, "artifact-hashes.json", optional=True)
        print(json.dumps({"complete": complete, "windows": windows, "children": windows * 6 * 3 * 3, "public_rows": public_rows,
                          "public288": sum(public_rows.values()), "qualified_rows": selected, "contrasts": contrasts,
                          "decisions": {"word": decision(selected, contrasts, complete, "word_over_current"),
                                        "combined": decision(selected, contrasts, complete)},
                          "codegen": codegen, "private_word_table": private_words, "word_only_census": census,
                          "producer_result_sha256": digest(producer_bytes)}, sort_keys=True))


if __name__ == "__main__":
    main()
