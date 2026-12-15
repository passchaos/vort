"""Independently replay archived packed Medium plus OF256 evidence without writes."""
import hashlib
import importlib.util
import itertools
import json
from pathlib import Path, PurePosixPath
import re
import sys
import tarfile

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parent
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
PACKED_SHA = "d6a3e2c8cae609014a1aec7c5a08c0c1cdb05245926435d54823438310ad5723"
REFERENCE_SHA = "8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b"
ROLES = ("current", "packed", "packed_of256")
TARGETS = ("zstd_nci_65536_19_cold", "zstd_nci_65536_19_prepared")
CONTROLS = ("zstd_sao_full_3_cold", "zstd_sao_full_3_prepared",
            "zstd_dickens_1048576_3_prepared", "zstd_mozilla_full_3_prepared",
            "zstd_x-ray_65536_3_prepared", "zstd_xml_65536_19_cold")
CONTRASTS = {"packed_of256_over_current": ["packed_of256", "current"],
             "packed_over_current": ["packed", "current"],
             "packed_of256_over_packed": ["packed_of256", "packed"]}
CENSUS = {TARGETS[0]: 2, TARGETS[1]: 3, CONTROLS[0]: 0, CONTROLS[-1]: 0}


def contents(archive, name):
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


def validate_identity(archive, plan):
    identity = read_json(archive, "reproduction/source-identity.json")
    require(not identity["baseline_source_changes"], "current baseline source drift")
    require(digest(contents(archive, "reproduction/candidate.patch")) == identity["patch_sha256"],
            "candidate patch hash")
    source_hashes = {}
    for line in contents(archive, "candidate-source.sha256").decode().splitlines():
        sha, name = line.split()
        require(name not in source_hashes, "duplicate candidate source identity")
        source_hashes[name] = sha
        require(digest(contents(archive, f"reproduction/source/{relative(name)}")) == sha,
                f"candidate source hash: {name}")
        watched = [value for path, value in plan["watch"].items() if path.endswith("/" + name)]
        require(watched == [sha], f"source identity differs from screen: {name}")
    require(set(source_hashes) == {"src/zstd.zig", "src/zstd/sequence/dense_execute.zig",
                                  "src/zstd/sequence/dense_prepared.zig",
                                  "src/zstd/sequence/medium_dense_tests.zig",
                                  "src/zstd/sequence/fse_table.zig",
                                  "src/zstd/sequence/fse_table_tests.zig"},
            "candidate source scope")
    frozen = contents(archive, "reproduction/native-frozen.json")
    require(digest(frozen) == plan["manifest_sha256"], "frozen manifest hash")
    manifest = json.loads(frozen)
    candidate_sha, candidate_path = contents(archive, "candidate-probe.sha256").decode().split()
    require(re.fullmatch(r"[0-9a-f]{64}", candidate_sha) is not None, "candidate digest syntax")
    require(tuple(plan["probes"]) == ROLES and plan["probes"]["current"] == manifest["probe"]
            and manifest["probe_sha256"] == CURRENT_SHA
            and plan["probes"]["packed_of256"] == candidate_path, "probe roles and frozen baseline")
    for role, sha in zip(ROLES, (CURRENT_SHA, PACKED_SHA, candidate_sha), strict=True):
        require(plan["watch"][plan["probes"][role]] == sha, f"executable identity: {role}")
    reference = manifest["references"]["zstd"]
    reference_path = reference["path"]
    require(reference["version"] == "1.6.0" and Path(reference_path).name == "libzstd.so.1.6.0"
            and reference["file_sha256"][reference_path] == REFERENCE_SHA
            and plan["watch"][reference_path] == REFERENCE_SHA, "pinned libzstd identity")
    require(digest(contents(archive, "reproduction/reference/libzstd.so.1.6.0")) == REFERENCE_SHA,
            "archived libzstd bytes")
    return manifest, candidate_sha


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
    require(recorded["cpu"] == cpu and recorded["host"]["logical_cpu"] == cpu
            and recorded["host"]["zig_version"] == manifest["environment"]["zig_version"]
            and recorded["host"]["cpu_model"] == manifest["environment"]["cpu_model"],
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


def replay_codegen(archive, plan, candidate_sha):
    report = read_json(archive, "codegen/report.json")
    require(set(report) == {"packed", "packed_of256"}, "two generated-code roles")
    expected_copies = {"packed": [0x1010, 0x1010, 0x1010, 0x3054],
                       "packed_of256": [0x1010, 0x810, 0x1010, 0x2854]}
    expected_stack = {"packed": [0x3158, 8], "packed_of256": [0x2958, 8]}
    symbol = "zstd.sequence.dense_prepared.Root(zstd.DenseExecuteSupport(true)).runNative"
    summary = {}
    for role in ("packed", "packed_of256"):
        row = report[role]
        sha = PACKED_SHA if role == "packed" else candidate_sha
        require(row["sha256"] == sha and row["probe"] == plan["probes"][role]
                and row["symbol"] == symbol and row["bytes"] == 2920, f"codegen identity: {role}")
        raw = contents(archive, f"codegen/{role}.asm")
        require(digest(raw) == row["asm_sha256"], f"assembly snapshot hash: {role}")
        text = raw.decode()
        require(f"{row['probe']}:     file format elf64-x86-64" in text
                and f"{row['address']} <{symbol}>:" in text, f"disassembly origin: {role}")
        instructions = []
        for line in text.splitlines():
            match = re.match(r"^\s*([0-9a-f]+):\s*((?:[0-9a-f]{2}(?:\s+|$))+)(.*?)\s*$", line)
            if match:
                instructions.append((int(match[1], 16), bytes.fromhex(match[2]), match[3], line.strip()))
        require(instructions and instructions[0][0] == int(row["address"], 16)
                and sum(len(item[1]) for item in instructions) == 2920
                and all(right[0] == left[0] + len(left[1])
                        for left, right in zip(instructions, instructions[1:])), f"instruction byte span: {role}")
        copies, reservations = [], []
        copy_lines, reservation_lines = [], []
        for index, (address, encoding, instruction, original) in enumerate(instructions):
            copy = re.fullmatch(r"mov\s+\$0x([0-9a-f]+),%edx", instruction)
            if copy:
                value = int(copy[1], 16)
                require(encoding == b"\xba" + value.to_bytes(4, "little"), f"copy immediate encoding: {role}")
                following = [item for item in instructions[index + 1:] if item[2].startswith("call")]
                require(following and following[0][0] - address < 0x20
                        and "<compiler_rt.memcpy.memcpyFast>" in following[0][2], f"copy call destination: {role}")
                copies.append(value)
                copy_lines.append(original)
            reservation = re.fullmatch(r"sub\s+\$0x([0-9a-f]+),%rsp", instruction)
            if reservation:
                value = int(reservation[1], 16)
                expected = b"\x48\x83\xec" + value.to_bytes(1, "little") if value < 128 else b"\x48\x81\xec" + value.to_bytes(4, "little")
                require(encoding == expected, f"stack immediate encoding: {role}")
                reservations.append(value)
                reservation_lines.append(original)
        require(copy_lines == row["copy_instructions"] and reservation_lines == row["stack_reservations"],
                f"reconstructed assembly receipts: {role}")
        require(copies == expected_copies[role] and reservations == expected_stack[role], f"static copy/stack contract: {role}")
        summary[role] = {"bytes": 2920, "copy_bytes": copies, "copy_bytes_total": sum(copies),
                         "static_stack_bytes": reservations[0], "asm_sha256": digest(raw)}
    require(summary["packed"]["copy_bytes_total"] - summary["packed_of256"]["copy_bytes_total"] == 4096
            and summary["packed"]["static_stack_bytes"] - summary["packed_of256"]["static_stack_bytes"] == 2048,
            "OF256 static copy and stack reductions")
    return report, summary


def replay_census(archive, manifest, plan, candidate_sha, tasks, codegen):
    observed = read_json(archive, "coverage/result.json")
    require(observed == CENSUS, "exact four-row native census")
    row = codegen["packed_of256"]
    script = contents(archive, "coverage/observe.gdb")
    expected_script = ("set confirm off\nset debuginfod enabled off\nset disable-randomization off\n"
                       f"set $native=0\nbreak *0x{row['address']}\ncommands\nsilent\n"
                       "set $native=$native+1\ncontinue\nend\nrun\n"
                       'printf "native_calls=%d\\n",$native\n').encode()
    require(script == expected_script, "exact GDB entry address and counter script")
    executable = plan["probes"]["packed_of256"]
    original_script = str(Path(executable).parents[2] / "coverage" / "observe.gdb")
    config = manifest["config"] | {"cpu": 7, "rounds": 2, "warmup": 0}
    rows = {}
    for name, native_calls in CENSUS.items():
        receipt = read_json(archive, f"coverage/{name}.json")
        task = tasks[name] | {"iterations": 1}
        expected_argv = ["taskset", "-c", "7", "gdb", "-q", "-nx", "-batch", "-x",
                         original_script, "--args"] + arguments(executable, task, manifest, config)
        require(receipt["exit_code"] == 0 and receipt["argv"] == expected_argv
                and receipt["probe_sha256"] == candidate_sha, f"exact debugger receipt: {name}")
        stdout = receipt["stdout"]
        require(re.findall(r"^native_calls=(\d+)$", stdout, re.MULTILINE) == [str(native_calls)],
                f"native counter: {name}")
        start = re.search(r'\{\s*"schema"\s*:', stdout)
        require(start is not None, f"embedded debugger report: {name}")
        report, _ = json.JSONDecoder().raw_decode(stdout[start.start():])
        validate_report(report, task, manifest | {"config": config, "probe_sha256": candidate_sha}, verify_files=False)
        # These original receipts embed stdout and do not carry a separate
        # stdout digest. Hash the archived string without inventing a receipt.
        rows[name] = {"native_calls": native_calls, "stdout_sha256": digest(stdout.encode())}
    return {"rows": rows, "script_sha256": digest(script), "debugger_timings_for_throughput": False}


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
                       and ci[0] > 1 and all(ratios[name] >= 1.20 for name in TARGETS)
                       and min(ratios.values()) >= .98)
        results[key] = {"target_geomean": target_gm, "target_ci95": ci,
                        "control_geomean": control_gm, "can_advance": advance}
    return results


def decision(selected, contrasts, complete):
    key = "packed_of256_over_current"
    target_rows = {name: selected[name]["ratios"][key] for name in TARGETS if name in selected}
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
    else:
        require(aggregate["can_advance"], "unclassified complete acceptance state")
        verdict = "ADVANCE_TO_FULL144_CONFIRMATION"
    return {"candidate": verdict, "producer_complete": complete,
            "qualified_target_ratios": target_rows,
            "missing_qualified_rows": [name for name in TARGETS + CONTROLS if name not in selected],
            "full144_confirmation_required": True}


def main():
    with tarfile.open(ROOT / "raw.tar.xz", "r:xz") as archive:
        names = archive.getnames()
        require(len(names) == len(set(names)), "duplicate archive members")
        for stage in ("medium-contracts-final", "of256-contracts", "probe-build-final",
                      "verify-public", "public-api/check", "coverage/observe"):
            require(exit_code(archive, stage) == 0, f"successful terminal stage: {stage}")
        plan = read_json(archive, "screen/plan.json")
        validate_plan(plan)
        manifest, candidate_sha = validate_identity(archive, plan)
        for directory in ("screen", "coverage"):
            hash_map(archive, directory, "scripts.sha256.json", optional=True)
            hash_map(archive, directory, "artifact-hashes.json", optional=True)
        tasks = {task_id(task): task for task in manifest["tasks"]}
        require(len(tasks) == len(manifest["tasks"]) == 144
                and all(task["fixture"]["codec"] == "zstd" for task in tasks.values()), "144 public API tasks")
        for name in TARGETS + CONTROLS:
            fixture = tasks[name]["fixture"]
            for path_key, sha_key in (("input_path", "input_sha256"), ("encoded_input_path", "encoded_sha256")):
                require(plan["watch"][fixture[path_key]] == fixture[sha_key], f"screen fixture identity: {name}")
        public_files = {name for name in names if name.startswith("public-api/zstd_") and name.endswith(".json")}
        require(public_files == {f"public-api/{name}.json" for name in tasks}, "all and only 144 public receipts")
        public_config = manifest["config"] | {"cpu": 7, "rounds": 2, "warmup": 0}
        for name, task in tasks.items():
            probe_receipt(archive, f"public-api/{name}.json", task | {"iterations": 1}, manifest,
                          public_config, plan["probes"]["packed_of256"], candidate_sha)
        codegen, static_summary = replay_codegen(archive, plan, candidate_sha)
        census = replay_census(archive, manifest, plan, candidate_sha, tasks, codegen)
        producer_bytes = contents(archive, "screen/result.json")
        require(producer_bytes == (ROOT / "result.json").read_bytes(), "preserved producer result bytes")
        result = json.loads(producer_bytes)
        selected, target_strata, windows = replay_rows(archive, manifest, plan, tasks, result)
        complete = len(selected) == len(TARGETS + CONTROLS)
        require(complete and result["complete"] is True and exit_code(archive, "screen/run") == 0,
                "producer completion and terminal screen exit")
        contrasts = reconstruct_contrasts(selected, target_strata, plan["sampling"], complete)
        require(result["contrasts"] == (contrasts if complete else {}), "producer aggregate reconstruction")
        print(json.dumps({"windows": windows, "children": windows * 6 * 3 * 3,
                          "public144": len(tasks), "qualified_rows": selected, "census": census, "codegen": static_summary,
                          "contrasts": contrasts, "decision": decision(selected, contrasts, complete),
                          "producer_result_sha256": digest(producer_bytes)}, sort_keys=True))


if __name__ == "__main__":
    main()
