"""Replay the frozen Generic Spec/State pilot from archived reports only."""
import hashlib
import importlib.util
import json
from pathlib import Path, PurePosixPath
import re
import sys
import tarfile

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parent
HELPERS = ROOT.parent / "zstd-canonical-complete11-20261215" / "replay.py"
if not HELPERS.is_file():
    HELPERS = Path("/home/passchaos/project-z/vort/docs/performance/decode/"
                   "zstd-canonical-complete11-20261215/replay.py")
spec = importlib.util.spec_from_file_location("_vort_canonical_replay", HELPERS)
helpers = importlib.util.module_from_spec(spec)
spec.loader.exec_module(helpers)
confidence, geomean, read_json = helpers.confidence, helpers.geomean, helpers.read_json
require, task_id = helpers.require, helpers.task_id
validate_report, least_delayed_child = helpers.validate_report, helpers.least_delayed_child
bootstrap_log_mean = helpers.bootstrap_log_mean

CURRENT_SHA = "f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c"
REFERENCE_SHA = "8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b"
TARGETS = ["sao-full-cold", "sao-full-prepared", "dickens-1m-prepared", "mozilla-full-prepared"]
CONTROLS = ["nci-64k-cold", "x-ray-64k-prepared", "xml-64k-cold"]
WORKLOADS = {"sao-full-cold": "zstd_sao_full_3_cold", "sao-full-prepared": "zstd_sao_full_3_prepared",
             "dickens-1m-prepared": "zstd_dickens_1048576_3_prepared",
             "mozilla-full-prepared": "zstd_mozilla_full_3_prepared",
             "nci-64k-cold": "zstd_nci_65536_19_cold", "x-ray-64k-prepared": "zstd_x-ray_65536_3_prepared",
             "xml-64k-cold": "zstd_xml_65536_19_cold"}
CENSUS = {"zstd_sao_full_3_cold": (2, 115), "zstd_sao_full_3_prepared": (3, 115),
          "zstd_nci_65536_19_cold": (2, 0), "zstd_xml_65536_19_cold": (2, 0)}
SOURCE_FILES = {"src/zstd.zig", "src/zstd/sequence/generic_execute.zig",
                "src/zstd/sequence/generic_reference.zig", "src/zstd/sequence/generic_execute_tests.zig"}


def contents(archive, name):
    source = archive.extractfile(name)
    require(source is not None, f"missing archive file: {name}")
    with source:
        return source.read()


def digest(data):
    return hashlib.sha256(data).hexdigest()


def relative(name):
    path = PurePosixPath(name)
    require(not path.is_absolute() and ".." not in path.parts, "unsafe snapshot name")
    return name


def arguments(executable, task, manifest, config):
    fixture = task["fixture"]
    return [executable, "--codec", "zstd", "--input", fixture["input_path"],
            "--encoded-input", fixture["encoded_input_path"], "--iterations", str(task["iterations"]),
            "--rounds", str(config["rounds"]), "--warmup", str(config["warmup"]),
            "--lifecycle", task["lifecycle"], "--reference", manifest["references"]["zstd"]["path"]]


def probe_receipt(archive, name, task, manifest, config, executable, sha):
    record = read_json(archive, name)
    require(record["exit_code"] == 0 and record["argv"] == ["taskset", "-c", str(config["cpu"])] +
            arguments(executable, task, manifest, config), f"probe process identity: {name}")
    require(digest(record["stdout"].encode()) == record["stdout_sha256"], f"probe stdout hash: {name}")
    report = json.loads(record["stdout"])
    require(report == record["probe"], f"receipt/probe mismatch: {name}")
    validate_report(report, task, manifest | {"config": config, "probe_sha256": sha}, verify_files=False)
    return report


def validate_plan(plan):
    gate = plan["gate"]
    require(plan["workloads"] == WORKLOADS and gate["pilot_targets"] == TARGETS
            and gate["pilot_controls"] == CONTROLS, "frozen seven-row scope")
    require(plan["fixture_policy"] == "original compressed bytes, no recompression", "original wire policy")
    require(gate["cpu_choices"] == [11, 2, 13, 4, 6] and gate["sibling_busy_max"] == .01
            and gate["outer_rounds"] == 8 and gate["children_per_side"] == 3
            and gate["warmup"] == 2 and gate["measured"] == 6 and gate["resamples"] == 2000
            and gate["no_performance_selected_retries"] is True, "frozen paired sampling")
    require(gate["target_geomean_min"] == 1.03 and gate["target_time_ci_high_max"] == 1
            and gate["sao_cold_and_prepared_min"] == 1.20 and gate["every_control_min"] == .98
            and gate["every_row_min"] == .98 and gate["full_rows"] == 144
            and gate["full_geomean_min"] == 1.03 and gate["full_ci_excludes_parity"] is True,
            "acceptance or confirmation threshold drift")


def validate_identity(archive, plan):
    identity = read_json(archive, "reproduction/identity.json")
    require(not identity["baseline_source_changes"], "baseline source drift")
    require(digest(contents(archive, "reproduction/candidate.patch")) == identity["patch_sha256"],
            "candidate patch hash")
    source_hashes = {}
    for line in contents(archive, "candidate-source.sha256").decode().splitlines():
        sha, path = line.split()
        require(path not in source_hashes, "duplicate source identity")
        source_hashes[path] = sha
        require(digest(contents(archive, f"reproduction/source/{relative(path)}")) == sha,
                f"candidate source snapshot: {path}")
        watched = [value for name, value in plan["watch"].items() if name.endswith("/" + path)]
        require(watched == [sha], f"screen source identity: {path}")
    require(set(source_hashes) == SOURCE_FILES, "four source files")
    frozen = contents(archive, "reproduction/native-frozen.json")
    require(digest(frozen) == plan["frozen_manifest_sha256"], "frozen manifest bytes")
    manifest = json.loads(frozen)
    require(manifest["probe_sha256"] == CURRENT_SHA and plan["watch"][manifest["probe"]] == CURRENT_SHA,
            "unchanged current probe identity")
    candidate_sha, candidate_probe = contents(archive, "candidate-probe.sha256").decode().split()
    require(re.fullmatch(r"[0-9a-f]{64}", candidate_sha) is not None
            and plan["watch"][candidate_probe] == candidate_sha, "candidate executable identity")
    reference = manifest["references"]["zstd"]
    require(reference["version"] == "1.6.0" and Path(reference["path"]).name == "libzstd.so.1.6.0"
            and reference["file_sha256"][reference["path"]] == REFERENCE_SHA
            and plan["watch"][reference["path"]] == REFERENCE_SHA
            and digest(contents(archive, "reproduction/reference/libzstd.so.1.6.0")) == REFERENCE_SHA,
            "pinned reference library snapshot")
    require(manifest["config"]["rounds"] == plan["gate"]["measured"]
            and manifest["config"]["warmup"] == plan["gate"]["warmup"], "frozen inner sampling")
    return manifest, candidate_sha, candidate_probe


def replay_codegen(archive, manifest, candidate_sha, candidate_probe):
    codegen = read_json(archive, "codegen.json")
    report = read_json(archive, "codegen/report.json")
    require(codegen["candidate_sha256"] == candidate_sha and codegen["functions"] == report,
            "codegen report and candidate identity")
    require(set(report) == {"current", "generic"}, "codegen roles")
    sizes = {"current": {"wrapper": 1210, "reader": 2293},
             "generic": {"wrapper": 194, "reader": 2293, "kernel": 3896}}
    symbols = {"wrapper": "zstd.tryDecodeGenericSplitHuffmanSequences", "reader": "zstd.readModeSequence",
               "kernel": "zstd.sequence.generic_execute.Root(zstd.GenericExecuteSupport).runNative"}
    summary = {}
    for role, expected in sizes.items():
        row = report[role]
        sha, executable = (CURRENT_SHA, manifest["probe"]) if role == "current" else (candidate_sha, candidate_probe)
        require(row["sha256"] == sha and row["probe"] == executable
                and set(row["functions"]) == set(expected), f"generated-code identity: {role}")
        summary[role] = {}
        for key, byte_count in expected.items():
            function = row["functions"][key]
            raw = contents(archive, f"codegen/{relative(function['asm'])}")
            require(digest(raw) == function["asm_sha256"] and function["bytes"] == byte_count
                    and function["symbol"] == symbols[key], f"assembly hash/metadata: {role}/{key}")
            text = raw.decode()
            require(f"{executable}:     file format elf64-x86-64" in text
                    and f"{function['address']} <{function['symbol']}>:" in text,
                    f"disassembly origin: {role}/{key}")
            instructions = []
            for line in text.splitlines():
                match = re.match(r"^\s*([0-9a-f]+):\s*((?:[0-9a-f]{2}(?:\s+|$))+)(.*?)\s*$", line)
                if match:
                    instructions.append((int(match[1], 16), len(bytes.fromhex(match[2]))))
            require(instructions and instructions[0][0] == int(function["address"], 16)
                    and sum(count for _, count in instructions) == byte_count
                    and all(right[0] == left[0] + left[1] for left, right in zip(instructions, instructions[1:])),
                    f"contiguous function bytes: {role}/{key}")
            summary[role][key] = {"bytes": byte_count, "asm_sha256": digest(raw)}
    return report, summary


def replay_census(archive, manifest, candidate_sha, candidate_probe, tasks, codegen):
    census = read_json(archive, "coverage/result.json")
    require(set(census) == set(CENSUS), "four census rows")
    functions = codegen["generic"]["functions"]
    script = contents(archive, "coverage/observe.gdb")
    expected_script = ("set confirm off\nset debuginfod enabled off\nset disable-randomization off\n"
                       "set $wrapper=0\nset $kernel=0\n"
                       f"break *0x{functions['wrapper']['address']}\ncommands\nsilent\n"
                       "set $wrapper=$wrapper+1\ncontinue\nend\n"
                       f"break *0x{functions['kernel']['address']}\ncommands\nsilent\n"
                       "set $kernel=$kernel+1\ncontinue\nend\nrun\n"
                       'printf "wrapper_calls=%d kernel_calls=%d\\n",$wrapper,$kernel\n').encode()
    require(script == expected_script, "exact wrapper/kernel debugger script")
    original_script = str(Path(candidate_probe).parents[2] / "coverage" / "observe.gdb")
    config = manifest["config"] | {"cpu": 7, "rounds": 2, "warmup": 0}
    for name, (decodes, calls) in CENSUS.items():
        record = read_json(archive, f"coverage/{name}.json")
        task = tasks[name] | {"iterations": 1}
        expected_argv = ["taskset", "-c", "7", "gdb", "-q", "-nx", "-batch", "-x", original_script,
                         "--args"] + arguments(candidate_probe, task, manifest, config)
        require(record["exit_code"] == 0 and record["probe_sha256"] == candidate_sha
                and record["argv"] == expected_argv, f"debugger process identity: {name}")
        stdout = record["stdout"]
        expected_counts = (str(decodes * calls), str(decodes * calls))
        require(re.findall(r"^wrapper_calls=(\d+) kernel_calls=(\d+)$", stdout, re.MULTILINE) == [expected_counts],
                f"exact wrapper/kernel calls: {name}")
        expected = {"decodes": decodes, "wrapper_per_decode": calls, "kernel_per_decode": calls}
        require(census[name] == expected, f"per-decode census: {name}")
        start = re.search(r'\{\s*"schema"\s*:', stdout)
        require(start is not None, f"embedded debugger probe: {name}")
        report, _ = json.JSONDecoder().raw_decode(stdout[start.start():])
        validate_report(report, task, manifest | {"config": config, "probe_sha256": candidate_sha}, verify_files=False)
        # Original GDB receipts embed stdout without an independent stdout hash.
        # Debugger durations are never included in the performance strata.
        if "stdout_sha256" in record:
            require(digest(stdout.encode()) == record["stdout_sha256"], f"debugger stdout hash: {name}")
    return census


def replay_window(archive, manifest, plan, task, name, cpu, candidate_sha, candidate_probe):
    prefix = f"screen/{name}-{cpu}"
    recorded = read_json(archive, f"{prefix}/summary.json")
    require(recorded["workload"] == name and recorded["task"] == task and recorded["cpu"] == cpu
            and recorded["host"]["logical_cpu"] == cpu
            and recorded["host"]["zig_version"] == manifest["environment"]["zig_version"]
            and recorded["host"]["cpu_model"] == manifest["environment"]["cpu_model"],
            f"window workload and host: {prefix}")
    gate = plan["gate"]
    config = manifest["config"] | {"cpu": cpu}
    digests = {"base": CURRENT_SHA, "trial": candidate_sha}
    probes = {"base": manifest["probe"], "trial": candidate_probe}
    pairs, strata = [], []
    matched = {role: [] for role in digests}
    require(len(recorded["pairs"]) == gate["outer_rounds"], f"all outer pairs: {prefix}")
    for draw in range(gate["outer_rounds"]):
        order = ["base", "trial"] if draw % 2 == 0 else ["trial", "base"]
        selected, chosen, selections = {}, {}, {}
        for role in order:
            reports = [probe_receipt(archive, f"{prefix}/pair{draw}-{role}-{child}.json", task, manifest,
                                     config, probes[role], digests[role])
                       for child in range(gate["children_per_side"])]
            selected[role] = least_delayed_child(reports)
            chosen[role] = reports[selected[role]]
            totals = [sum(pair["vort_ns"] + pair["reference_ns"] for pair in report["pairs"]) for report in reports]
            selections[role] = {"selected": selected[role], "combined_measured_ns": totals}
        base, trial = chosen["base"], chosen["trial"]
        inner = list(zip(base["pairs"], trial["pairs"], strict=True))
        require(all((b["first"], b["pair_id"]) == (t["first"], t["pair_id"]) for b, t in inner),
                f"matched inner pairs: {prefix}/{draw}")
        strata.append({"pairs": [{"first": b["first"], "vort_ns": t["vort_ns"], "reference_ns": b["vort_ns"]}
                                  for b, t in inner]})
        pairs.append({"order": order, "children": selections,
                      "candidate_over_baseline": base["summary"]["vort_median_ns"] / trial["summary"]["vort_median_ns"],
                      "reference_ratio": base["summary"]["reference_median_ns"] / trial["summary"]["reference_median_ns"]})
        for role, report in chosen.items():
            matched[role].append(report["summary"]["reference_median_ns"] / report["summary"]["vort_median_ns"])
    require(pairs == recorded["pairs"], f"balanced AB/BA and selected children: {prefix}")
    before, after = recorded["before"], recorded["after"]
    require(len(before) == len(after) == 8 and all(type(tick) is int for tick in before + after),
            f"SMT tick shape: {prefix}")
    delta = [right - left for left, right in zip(before, after, strict=True)]
    require(min(delta) >= 0 and sum(delta) > 0, f"SMT tick interval: {prefix}")
    bootstrap = bootstrap_log_mean(strata, seed=0x20261214, resamples=gate["resamples"])
    low, high = bootstrap["ci95"]
    row = {"cpu": cpu, "ratio": geomean(pair["candidate_over_baseline"] for pair in pairs),
           "ci95": [1 / high, 1 / low], "sibling_busy": sum(delta[:3] + delta[5:]) / sum(delta),
           "co_timed_reference_ratio": geomean(pair["reference_ratio"] for pair in pairs)}
    require(bootstrap == recorded["bootstrap_time"] and all(recorded[key] == value for key, value in row.items()),
            f"paired bootstrap and window result: {prefix}")
    return row, strata, {role: geomean(values) for role, values in matched.items()}


def main():
    with tarfile.open(ROOT / "raw.tar.xz", "r:xz") as archive:
        names = archive.getnames()
        require(len(names) == len(set(names)), "duplicate archive members")
        for stage in ("contracts-final", "narrow-contracts", "probe-build-ready", "verify-public",
                      "public-api/check", "coverage/observe", "screen/run"):
            require(contents(archive, stage + ".exit").strip() == b"0", f"successful terminal stage: {stage}")
        plan = read_json(archive, "screen/plan.json")
        validate_plan(plan)
        manifest, candidate_sha, candidate_probe = validate_identity(archive, plan)
        codegen, codegen_summary = replay_codegen(archive, manifest, candidate_sha, candidate_probe)
        tasks = {task_id(task): task for task in manifest["tasks"]}
        require(len(tasks) == len(manifest["tasks"]) == 144
                and all(task["fixture"]["codec"] == "zstd" for task in tasks.values()), "144 public tasks")
        public_files = {name for name in names if name.startswith("public-api/zstd_") and name.endswith(".json")}
        require(public_files == {f"public-api/{name}.json" for name in tasks}, "all and only 144 public receipts")
        config = manifest["config"] | {"cpu": 7, "rounds": 2, "warmup": 0}
        for name, task in tasks.items():
            probe_receipt(archive, f"public-api/{name}.json", task | {"iterations": 1}, manifest,
                          config, candidate_probe, candidate_sha)
        census = replay_census(archive, manifest, candidate_sha, candidate_probe, tasks, codegen)
        producer_bytes = contents(archive, "screen/result.json")
        require(producer_bytes == (ROOT / "result.json").read_bytes(), "preserved producer result bytes")
        result = json.loads(producer_bytes)
        require(set(result["rows"]) == set(TARGETS + CONTROLS) and result["complete"] is True, "complete seven rows")
        selected, target_strata, matched_reference, snapshots = {}, [], {}, set()
        windows = 0
        for name in TARGETS + CONTROLS:
            task = tasks[WORKLOADS[name]]
            fixture = task["fixture"]
            for path_key, sha_key in (("input_path", "input_sha256"), ("encoded_input_path", "encoded_sha256")):
                require(plan["watch"][fixture[path_key]] == fixture[sha_key], f"watched original fixture: {name}")
            row = result["rows"][name]
            attempts = row["attempts"]
            require(0 < len(attempts) <= 5 and [attempt["cpu"] for attempt in attempts] ==
                    plan["gate"]["cpu_choices"][:len(attempts)], f"ordered CPU attempts: {name}")
            qualifiers = []
            for index, attempt in enumerate(attempts):
                actual, strata, matched = replay_window(archive, manifest, plan, task, name, attempt["cpu"],
                                                        candidate_sha, candidate_probe)
                require(actual == attempt, f"replayed attempt: {name}/{attempt['cpu']}")
                windows += 1
                snapshots.add(f"screen/{name}-{attempt['cpu']}/summary.json")
                if actual["sibling_busy"] <= plan["gate"]["sibling_busy_max"]:
                    qualifiers.append(index)
                    selected[name], matched_reference[name] = actual, matched
                    if name in TARGETS:
                        target_strata.extend(strata)
            require(qualifiers == [len(attempts) - 1] and row["selected"] == attempts[-1],
                    f"first eligible CPU: {name}")
        archived_windows = {name for name in names if name.startswith("screen/") and name.endswith("/summary.json")}
        require(archived_windows == snapshots, "every attempted window replayed")
        targets = [selected[name]["ratio"] for name in TARGETS]
        controls = [selected[name]["ratio"] for name in CONTROLS]
        gm, control_gm = geomean(targets), geomean(controls)
        ci = confidence(target_strata, plan["gate"]["resamples"])
        advance = gm >= 1.03 and ci[0] > 1 and min(targets[:2]) >= 1.20 and min(targets + controls) >= .98
        require(result["target_geomean"] == gm and result["target_ci95"] == ci
                and result["control_geomean"] == control_gm and result["can_advance"] is advance,
                "complete aggregate and unchanged acceptance gate")
        external_matched = ROOT / "matched-reference.json"
        if external_matched.is_file():
            require(json.loads(external_matched.read_text()) == matched_reference, "external matched reference ratios")
        if "matched-reference.json" in names:
            require(read_json(archive, "matched-reference.json") == matched_reference, "archived matched reference ratios")
        verdict = "REJECT_TARGET_GAIN" if gm < 1.03 or min(targets[:2]) < 1.20 else (
            "REJECT_CONTROL_REGRESSION" if min(targets + controls) < .98 else (
                "REJECT_TARGET_CONFIDENCE" if ci[0] <= 1 else "ADVANCE_TO_FULL144_CONFIRMATION"))
        print(json.dumps({"rows": len(selected), "windows": windows,
                          "children": windows * plan["gate"]["outer_rounds"] * plan["gate"]["children_per_side"] * 2,
                          "public_rows": len(tasks), "target_geomean": gm, "target_ci95": ci,
                          "control_geomean": control_gm, "census": census, "can_advance": advance,
                          "matched_reference": matched_reference, "codegen": codegen_summary, "decision": verdict,
                          "producer_result_sha256": digest(producer_bytes)}, sort_keys=True))


if __name__ == "__main__":
    main()
