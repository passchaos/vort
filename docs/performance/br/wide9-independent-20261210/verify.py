#!/usr/bin/env python3
"""Offline wide9 evidence replay. No benchmark or decoder executable is run."""
import argparse
from contextlib import contextmanager
import copy
import hashlib
import importlib
import importlib.util
import json
import math
from pathlib import Path
import random
import statistics
import struct
import subprocess
import sys
import tarfile
import tempfile

HERE = Path(__file__).resolve().parent
BASE = "7aea36c41805e81e72e309f97d01073e98b33afa"
BASE_PROBE = "3be3e8b57050c9137a25bac491759e33e11d8ecbd50e652a3682a9119aeeeab6"
PROTOTYPE = "166fa257ac2350a17291b28d0368fe26cc22c6639b7942543ed1c484a0bf3689"
INTEGRATED = "d1265874c68d6953b63f5a722d0fade70d6a2be94a1804aa7aaecce594794619"
COMMITTED = "d7826de594ccd3ec494b5c289f5c8eac7132afca"
HELPERS = tuple("tools/decode/" + name + ".py" for name in ("matrix", "evidence", "fixtures", "pmu_evidence"))
TARGETS = ["brotli/x-ray/65536/6", "brotli/sao/full/6", "brotli/mozilla/full/6"]
CROSS = ["zstd/mozilla/1048576/3", "deflate/mr/65536/6", "zstd/nci/65536/19"]
THRESHOLDS = dict(target_geomean=1.03, cliff_key=TARGETS[0], cliff_speedup=1.2,
                  control_floor=0.98, full_brotli_geomean_lower_ci=1.0)
PROTOCOL_HASHES = {
    "full_matrix.py": "0337b1ea90d4b90f13483610ab19dc260bf8d851e9ccb0ea2e47749ac08ca8f0",
    "full-spec.json": "1628146e969c555308498158e85849e4a1fa105dd82acc431ebfee1a1251e523",
    "support/baseline_verify.py": "f2f055bfaf21cde979eb51a03833a37495b0b0dcaa665e7462d98aea27b319ec",
    "full_matrix_isolated.py": "093f6c1d8a18fc8ad77866667d65b78efa296115f3c40016b3666637eeb4f865",
    "isolation.py": "6aa170550075931d3d78e28eb2cc8e14181ed20eb187180da5313d7980a9709b",
    "confirm_control.py": "b1536499bba91e4f5641d8fc0acfb1ce5c7a11dad3aaa518e1a4dd8031e5988b",
    "control-confirmation/plan.json": "662a86d884f25a3c32ee7012068a8505ac693d3d1f8092c564843aa71ed4c23b",
    "isolation_regression.py": "388f55d4eac7b633f00e3cb7e456915eaa4357aadaa90e1f6a95a7ae43db1db5",
    "isolation-regression.json": "bc6fdeeca0dd2c03dda3f3e2c4abc2665436ebb1aac0736ee55db335406e262a",
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def identity(path):
    path = Path(path)
    return {"sha256": sha(path.read_bytes()), "bytes": path.stat().st_size}


def read_json(root, name):
    return json.loads((root / name).read_text())


def geometric(values):
    return math.exp(statistics.mean(math.log(v) for v in values))


@contextmanager
def helpers(root):
    names = ("matrix", "evidence", "fixtures", "pmu_evidence")
    previous = {name: sys.modules.pop(name, None) for name in names}
    directory = str(root / "tools/decode")
    sys.path.insert(0, directory)
    try:
        evidence, matrix = importlib.import_module("evidence"), importlib.import_module("matrix")
        spec = importlib.util.spec_from_file_location("wide9_baseline_contracts", root / "support/baseline_verify.py")
        binding = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(binding)
        yield evidence, matrix, binding
    finally:
        sys.path.remove(directory)
        for name, module in previous.items():
            sys.modules.pop(name, None)
            if module is not None:
                sys.modules[name] = module


def check_value(value, task, base, probe, digest, tools, perf_group=None):
    evidence, matrix, binding = tools
    bound = copy.deepcopy(base)
    bound["probe"], bound["probe_sha256"] = probe, digest
    if perf_group is not None:
        bound["config"]["perf_group"] = perf_group
    command = ["taskset", "-c", "15", *matrix.arguments(probe, task, base["references"], bound["config"])]
    require(value["argv"] == command, "Raw invocation differs")
    binding.validate_probe(value["report"], task, bound, evidence, matrix)
    return value["report"]


def verify_sources(root, base):
    for name, digest in PROTOCOL_HASHES.items():
        require(sha((root / name).read_bytes()) == digest, "Frozen verification protocol changed: " + name)
    prototype, integrated = read_json(root, "source.json"), read_json(root, "integrated-source.json")
    require(base["source"]["revision"] == prototype["base_revision"] == BASE, "Baseline/prototype source differs")
    require(base["probe_sha256"] == prototype["baseline"]["sha256"] == BASE_PROBE, "Baseline executable differs")
    require(prototype["executable"]["sha256"] == PROTOTYPE and integrated["probe_sha256"] == INTEGRATED, "Variant executable differs")
    require(set(prototype["files"]) == {"src/br.zig", "src/br/format/code_sections.zig", "src/br/decoder/wide9_independent_tests.zig"}, "Prototype overlay incomplete")
    require(set(integrated["files"]) == set(prototype["files"]) | {"build.zig"}, "Integrated overlay incomplete")
    committed = read_json(root, "committed-source.json")
    require(committed["commit"] == COMMITTED and committed["matches_frozen_integrated_files"] is True and
            committed["files"] == integrated["files"] and committed["measured_probe_sha256"] == INTEGRATED,
            "Committed source no longer matches the measured overlay")
    for label, source in (("prototype", prototype), ("integrated", integrated)):
        for name, digest in source["files"].items():
            require(sha((root / "sources" / label / name).read_bytes()) == digest, "Source overlay hash differs: " + label + "/" + name)
    for name in HELPERS:
        require(sha((root / name).read_bytes()) == base["source"]["sha256"][name], "Frozen decode helper differs")
    require(sha(json.dumps(base["source"]["sha256"], sort_keys=True).encode()) == base["source"]["digest"], "Baseline source registry differs")
    require(read_json(root, "references.json") == base["references"], "Reference pin registry differs")
    sections = read_json(root, "executable-section-identity.json")
    require(sections["all_executable_sections_identical"] is True and sections["prototype"] == sections["integrated"], "Executable section identity claim differs")
    require(sections["scope"] == "machine code and virtual addresses; debug/source file identities differ", "Section identity scope differs")
    for values in sections["prototype"].values():
        require(values["address"] >= 0 and values["bytes"] > 0 and len(values["sha256"]) == 64, "Invalid section identity")
    require(".vort_br_wide_lookup9_independent" in sections["prototype"], "Independent section absent")
    stack = read_json(root, "stack-codegen.json")
    require(set(stack) == {"base", "candidate"} and all(row["scope"] == "static prologue reservation only; not dynamic maximum call-chain stack"
            for rows in stack.values() for row in rows), "Static stack reservation labeled as measured stack")
    wasm = read_json(root, "wide9-wasm-validation.json")
    require(wasm["exit_code"] == 0 and wasm["target"] == "wasm32-wasi" and wasm["stack_measured"] is False, "Prototype WASI contract differs")
    require(wasm["source_hashes"] == prototype["files"], "WASI source binding differs")
    log = (root / "wide9-wasm-run.log").read_text()
    require(f"All {wasm['tests_passed']} tests passed." in log and all(name + "...OK" in log for name in wasm["required_tests"]), "Prototype WASI tests missing")
    for name in ("br-wide9-wasm.json", "br-wide-tiers-wasm.json"):
        result = read_json(root, "validation/" + name)
        require(result["schema"] == "vort-wasi-tests-v1" and result["status"] == "ok" and
                result["pointer_bits"] == 32 and result["results"] and
                all(row["exit_code"] == 0 and row["wasm_bytes"] > 0 and len(row["wasm_sha256"]) == 64
                    for row in result["results"]), "Integrated WASI execution evidence differs")
    require("1795/1796 tests passed (1 skipped)" in (root / "full-br-tests.log").read_text(), "Full native Brotli completion missing")
    require("Build Summary: 36/36 steps succeeded; 85/85 tests passed" in (root / "integrated-gates-fixed.log").read_text(), "Final integrated gate completion missing")
    return prototype, integrated


def verify_screen(root, base, tools):
    fixtures = read_json(root, "screen-fixtures.json")
    frozen = {f["key"]: f for f in base["fixtures"]}
    require(len(fixtures) == len({f["key"] for f in fixtures}) == 9 and all(f == frozen[f["key"]] for f in fixtures), "Screen fixture coverage differs")
    old = read_json(root, "candidate-screen/manifest.json")
    meta = read_json(root, "candidate-screen-pinned/manifest.json")
    require(meta["pairs"] == 4 and meta["lifecycles"] == ["cold"] and meta["rounds"] == 6 and meta["warmup"] == 2 and meta["cpu"] == 15, "Screen schedule differs")
    require(meta["fixtures"] == old["fixtures"] == fixtures and meta["references"] == old["references"] == base["references"], "Screen epoch fixture/reference drift")
    require(meta["probes"] == old["probes"] and meta["probes"]["base"]["sha256"] == BASE_PROBE and
            meta["probes"]["candidate"]["sha256"] == PROTOTYPE, "Screen source executable drift")
    require(meta["loader_policy"] == "Brotli LD_LIBRARY_PATH pinned to selected common-library directory" and "loader_policy" not in old, "Loader epochs conflated")
    rows, expected, old_expected, rejected = [], {"manifest.json", "rows.json", "summary.json"}, {"manifest.json"}, []
    for fixture_index, fixture in enumerate(fixtures):
        task = {"fixture": fixture, "iterations": base["config"]["iterations"][fixture["size"]], "lifecycle": "cold"}
        key = f"{fixture['codec']}-{fixture['name']}-{fixture['size']}-l{fixture['level']}-cold"
        row = dict(key=key, fixture_key=fixture["key"], lifecycle="cold", speedups=[], reference_drift=[], normalized_speedups=[])
        for pair in range(4):
            selected = {}
            for label in (("base", "candidate") if pair % 2 == 0 else ("candidate", "base")):
                name = f"{key}-p{pair}-{label}.json"
                expected.add(name)
                value = read_json(root, "candidate-screen-pinned/" + name)
                selected[label] = check_value(value, task, base, meta["probes"][label]["path"], meta["probes"][label]["sha256"], tools)["summary"]
                if fixture_index == 0 or (fixture_index == 1 and pair == 0 and label == "base"):
                    old_expected.add(name)
                    old_value = read_json(root, "candidate-screen/" + name)
                    try:
                        check_value(old_value, task, base, old["probes"][label]["path"], old["probes"][label]["sha256"], tools)
                    except ValueError as error:
                        require(str(error) == "Mixed reference library closure" and fixture_index == 1, "Unexpected rejected-epoch failure")
                        rejected.append(name)
            speed = selected["base"]["vort_median_ns"] / selected["candidate"]["vort_median_ns"]
            drift = selected["base"]["reference_median_ns"] / selected["candidate"]["reference_median_ns"]
            row["speedups"].append(speed)
            row["reference_drift"].append(drift)
            row["normalized_speedups"].append(speed / drift)
        row["speedup_geomean"] = geometric(row["speedups"])
        row["reference_drift_geomean"] = geometric(row["reference_drift"])
        rows.append(row)
    require({p.name for p in (root / "candidate-screen-pinned").iterdir()} == expected and
            {p.name for p in (root / "candidate-screen").iterdir()} == old_expected and len(rejected) == 1, "Screen raw coverage/rejection differs")
    require(rows == read_json(root, "candidate-screen-pinned/rows.json"), "Screen paired rows do not reproduce")
    rng = random.Random(0x1209)
    logs = [[math.log(v) for v in row["speedups"]] for row in rows]
    samples = sorted(math.exp(statistics.mean(statistics.mean(rng.choices(v, k=len(v))) for v in logs)) for _ in range(5000))
    stats = dict(speedup_geomean=math.exp(statistics.mean(statistics.mean(v) for v in logs)), ci95=[samples[125], samples[4875]],
                 min_row=min(row["speedup_geomean"] for row in rows), reference_drift=geometric(row["reference_drift_geomean"] for row in rows))
    summary = read_json(root, "candidate-screen-pinned/summary.json")
    require(summary["rows"] == 9 and summary["groups"] == {"cold": stats}, "Screen confidence interval differs")
    return {"rows": 9, "raw_reports": 72, "children_per_variant_pair": 1, "rss_stderr_recorded": False,
            "stats": stats, "rejected_epoch": {"raw_reports": 9, "invalid_loader_reports": rejected,
            "included_in_performance_results": False, "original_runner_preserved": False}}


def verify_pmu(root, base, tools):
    fixtures = read_json(root, "screen-fixtures.json")
    expected, rows = {"summary.json"}, []
    for fixture in fixtures:
        if fixture["key"] not in (TARGETS[0], TARGETS[1]):
            continue
        task = dict(fixture=fixture, iterations=100 if fixture["size"] == "65536" else 2, lifecycle="cold")
        for group in ("branches", "branch-misses"):
            samples = {"base": [], "candidate": []}
            for pair in range(3):
                for label in ("base", "candidate"):
                    name = fixture["key"].replace("/", "-") + f"-{group}-p{pair}-{label}.json"
                    expected.update((name, name[:-5] + ".stderr.txt"))
                    value = read_json(root, "pmu/" + name)
                    require((root / "pmu" / (name[:-5] + ".stderr.txt")).read_bytes() == b"", "PMU stderr not empty")
                    probe = read_json(root, "candidate-screen-pinned/manifest.json")["probes"][label]["path"]
                    report = check_value(value, task, base, probe, BASE_PROBE if label == "base" else PROTOTYPE, tools, group)
                    samples[label].extend(pair["vort_counters"] for pair in report["pairs"])
            row = dict(key=fixture["key"], group=group, scope="Vort only; excludes full output validation; no throughput conclusion from PMU timing")
            for field in ("cycles", "instructions", "third_event"):
                b, c = (statistics.median(sample[field] for sample in samples[label]) for label in ("base", "candidate"))
                row[field] = dict(base_per_call=b / task["iterations"], candidate_per_call=c / task["iterations"], candidate_over_base=c / b)
            rows.append(row)
    require({p.name for p in (root / "pmu").iterdir()} == expected and len(expected) == 49, "PMU sample coverage differs")
    require(read_json(root, "pmu/summary.json") == rows, "PMU counter summary differs")
    return rows


def sample_summary(group, seed):
    logs = [[math.log(pair["speedup"]) for pair in row["pairs"]] for row in group]
    rng = random.Random(seed)
    samples = sorted(math.exp(statistics.mean(statistics.mean(rng.choices(v, k=len(v))) for v in logs)) for _ in range(5000))
    return dict(rows=len(group), speedup_geomean=math.exp(statistics.mean(statistics.mean(v) for v in logs)),
                ci95=[samples[125], samples[4875]], minimum_row=min(row["speedup_geomean"] for row in group),
                reference_drift_geomean=geometric(row["reference_drift_geomean"] for row in group))


def verify_quarantine(root):
    quarantine = read_json(root, "timing-quarantine.json")
    require(quarantine["schema"] == "vort.wide9-timing-quarantine.v1" and quarantine["timing_eligible"] is False and
            quarantine["epochs"] == ["full-matrix", "control-confirmation"], "Invalid epochs must remain quarantined")
    expected = {"full-matrix/manifest.json", "full-matrix/rows.json", "full-matrix/summary.json",
                "control-confirmation/plan.json", "control-confirmation/summary.json"}
    require(set(quarantine["original_artifact_sha256"]) == expected, "Quarantine artifact coverage differs")
    for name, digest in quarantine["original_artifact_sha256"].items():
        require(sha((root / name).read_bytes()) == digest, "Original quarantined result was rewritten: " + name)
    old_pause = read_json(root, "paused-build.json")
    missed = quarantine["omitted_compiler_observed_at_correction"]
    require(quarantine["original_paused_pids"] == old_pause["pids"] and missed["pid"] not in old_pause["pids"] and
            missed["ppid"] in old_pause["pids"] and missed["command"] == "zig" and missed["state"] == "R" and
            missed["cpu_ticks"] > 0 and missed["starttime"] > 0, "Missing compiler isolation failure evidence")
    require(quarantine["policy"] == "Retain every original sample and original gate result, including confirmation acceptance=true, as inadmissible timing evidence. Do not pool into the corrected isolated epoch. Output and guard validation remain recorded correctness observations.", "Quarantine adoption policy differs")
    require(read_json(root, "full-matrix/summary.json")["gates"]["controls"] is False and
            read_json(root, "control-confirmation/summary.json")["acceptance"] is True, "Original gate outcomes must be preserved")
    return quarantine


def verify_isolation(root, manifest):
    paused = read_json(root, "paused-build-corrected.json")
    require(paused["schema"] == "vort.build-isolation.v2" and manifest["background_policy"] == paused, "Corrected pause binding differs")
    require(manifest["isolation_helper_sha256"] == PROTOCOL_HASHES["isolation.py"] == sha((root / "isolation.py").read_bytes()) and
            manifest["producer_sha256"] == PROTOCOL_HASHES["full_matrix_isolated.py"] == sha((root / "full_matrix_isolated.py").read_bytes()), "Isolation helper/producer hash differs")
    require(paused["pids"] == sorted(set(paused["pids"])) and len(paused["pids"]) == 5 and
            paused["root_pid"] in paused["pids"] and [p["pid"] for p in paused["at_pause"]] == paused["pids"], "Corrected PID set differs")
    require(paused["clock_ticks_per_second"] == 100 and paused["paused_unix"] > 0 and
            paused["discovery"] == "Fixed-point PPID closure across all /proc process entries; covers children spawned by any parent thread", "Isolation discovery scope differs")
    known = {p["pid"]: p for p in paused["at_pause"]}
    closure = {paused["root_pid"]}
    while True:
        expanded = closure | {pid for pid, p in known.items() if p["ppid"] in closure}
        if expanded == closure:
            break
        closure = expanded
    require(closure == set(paused["pids"]), "Recorded PID set is not its own PPID closure")
    tids = []
    for p in paused["at_pause"]:
        require(p["state"] in ("T", "t", "Z") and p["starttime"] > 0 and p["cpu_ticks"] >= 0 and
                p["thread_ids"] == sorted(set(p["thread_ids"])) and p["pid"] in p["thread_ids"], "Invalid paused process/thread identity")
        tids.extend(p["thread_ids"])
    require(len(tids) == len(set(tids)) == 53, "Corrected thread coverage differs")
    missed = read_json(root, "timing-quarantine.json")["omitted_compiler_observed_at_correction"]
    require(missed["pid"] in known and known[missed["pid"]]["starttime"] == missed["starttime"] and
            known[missed["pid"]]["cpu_ticks"] >= missed["cpu_ticks"], "Corrected isolation omitted the previously missed compiler")
    checks = read_json(root, "full-matrix-isolated/isolation-checks.json")
    stages = [f"{phase}:{i}" for i in range(1, 79) for phase in ("before", "after")] + ["completion"]
    require(len(checks) == 157 and [c["stage"] for c in checks] == stages, "Dropped, extra or reordered isolation checkpoint")
    previous_time = paused["paused_unix"]
    for check in checks:
        require(check["checked_unix"] >= previous_time and check["processes"] == 5 and
                check["cpu_ticks_unchanged"] is True and check["all_build_processes_stopped"] is True, "Invalid isolation checkpoint attestation")
        previous_time = check["checked_unix"]
        require(check["observed"] == paused["at_pause"], "PID/starttime/ticks/thread IDs/state drift at " + check["stage"])
    regression = read_json(root, "isolation-regression.json")
    require(regression["status"] == "passed" and regression["both_processes_stopped"] is True and
            regression["worker_child_pid"] not in regression["leader_thread_children"] and
            set(regression["ppid_discovered"]) == {regression["parent_pid"], regression["worker_child_pid"]}, "Worker-thread child regression not reproduced")
    finished = read_json(root, "isolated-matrix-exit.json")
    summary = read_json(root, "full-matrix-isolated/summary.json")
    require(finished["exit_code"] == 0 and finished["complete"] is True and finished["checks"] == 157 and
            finished["all_gates_pass"] == all(summary["gates"].values()) and
            finished["summary_sha256"] == sha((root / "full-matrix-isolated/summary.json").read_bytes()), "Isolated completion/exit binding differs")
    resumed = read_json(root, "resumed-build-corrected.json")
    require(len(resumed["resumed_pids"]) == len(set(resumed["resumed_pids"])) == 5 and
            set(resumed["resumed_pids"]) == set(paused["pids"]) and resumed["resumed_unix"] >= previous_time and
            resumed["after_corrected_isolated_matrix_exit_0"] is True, "Corrected build tree not fully resumed after completion")
    return dict(checkpoints=157, owned_processes=5, owned_threads=53, cpu_ticks_unchanged=True,
                measured_epoch_exit_code=finished["exit_code"], resumed_after_completion=resumed,
                producer_sha256=manifest["producer_sha256"], isolation_helper_sha256=manifest["isolation_helper_sha256"],
                scope="Recorded process identities, CPU ticks, thread IDs and process states match every checkpoint; frozen helper checks each thread state and other active Zig processes at those checkpoints, not continuously across the whole system",
                per_thread_state_storage="Thread IDs retained; individual thread states are checked by the hash-bound helper but not separately serialized")


def confirmation_statistics(group, seed):
    logs = [[math.log(p["speedup"]) for p in row["pairs"]] for row in group]
    rng = random.Random(seed)
    samples = sorted(math.exp(statistics.mean(statistics.mean(rng.choices(v, k=len(v))) for v in logs)) for _ in range(5000))
    return dict(rows=len(group), outer_pairs=sum(map(len, logs)), speedup_geomean=math.exp(statistics.mean(statistics.mean(v) for v in logs)),
                ci95=[samples[125], samples[4875]], minimum_row=min(math.exp(statistics.mean(v)) for v in logs))


def verify_confirmation(root, base, original_summary, tools):
    plan = read_json(root, "control-confirmation/plan.json")
    full = read_json(root, "full-matrix/manifest.json")
    rows = read_json(root, "full-matrix/rows.json")
    key = "brotli-dickens-full-11-cold"
    require(plan["schema"] == "vort.wide9-control-confirmation.v1" and plan["key"] == key and
            (plan["additional_pairs"], plan["retained_original_pairs"], plan["children"], plan["rounds"], plan["warmup"], plan["cpu"]) ==
            (20, 4, 3, 6, 2, 15), "Fixed confirmation schedule changed")
    require(plan["full_manifest_sha256"] == sha((root / "full-matrix/manifest.json").read_bytes()) and
            plan["full_rows_sha256"] == sha((root / "full-matrix/rows.json").read_bytes()) and
            plan["probes"] == full["probes"] and plan["probe_paths"] == full["probe_paths"] and
            plan["background_policy"] == full["background_policy"], "Confirmation original epoch binding differs")
    require(plan["stopping_rule"] == "Exactly twenty additional balanced AB/BA outer pairs; no stop on apparent success and no further extension under this plan" and
            plan["scope"] == "Development-host fixed-row observational bootstrap; confirmation was predeclared after an imprecise initial control estimate, not a sequentially adjusted confidence guarantee", "Confirmation stopping/statistical scope differs")
    original = next(row for row in rows if row["key"] == key)
    task = next(t for t in full["spec"]["tasks"] if t["fixture"]["key"] == original["fixture_key"] and t["lifecycle"] == "cold")
    require(plan["task"] == task and len(original["pairs"]) == 4, "Confirmation task/original pairs differ")
    expected, added = set(), []
    for pair in range(4, 24):
        selected = {}
        for label in (("base", "candidate") if pair % 2 == 0 else ("candidate", "base")):
            children = []
            for child in range(3):
                name = f"{key}-p{pair}-{label}-c{child}.json"
                expected.update((name, name[:-5] + ".rss.txt", name[:-5] + ".stderr.txt"))
                value = read_json(root, "control-confirmation/raw/" + name)
                require(value["exit_code"] == 0 and type(value["rss_kib"]) is int and value["rss_kib"] > 0 and
                        int((root / "control-confirmation/raw" / (name[:-5] + ".rss.txt")).read_text()) == value["rss_kib"] and
                        (root / "control-confirmation/raw" / (name[:-5] + ".stderr.txt")).read_bytes() == b"", "Confirmation child/sidecar differs")
                check_value(value, task, base, full["probe_paths"][label], full["probes"][label], tools)
                children.append(value)
            chosen = tools[1].least_delayed_child([c["report"] for c in children])
            selected[label] = {**children[chosen], "child": chosen}
        b, c = (selected[label]["report"]["summary"] for label in ("base", "candidate"))
        speed, drift = b["vort_median_ns"] / c["vort_median_ns"], b["reference_median_ns"] / c["reference_median_ns"]
        added.append(dict(speedup=speed, reference_drift=drift, normalized_speedup=speed / drift, base=b, candidate=c,
                     children={label: selected[label]["child"] for label in selected}, rss_kib={label: selected[label]["rss_kib"] for label in selected}))
    require({p.name for p in (root / "control-confirmation/raw").iterdir()} == expected and len(expected) == 360,
            "Confirmation must retain exactly 120 fresh children")
    require(read_json(root, "control-confirmation/additional-pairs.json") == added, "Confirmation selected pairs differ")
    pooled = copy.deepcopy(original)
    pooled["pairs"] += added
    require(len(pooled["pairs"]) == 24 and pooled["pairs"][:4] == original["pairs"], "Original control pairs excluded")
    amended = [pooled if row["key"] == key else row for row in rows]
    new_only = confirmation_statistics([{"pairs": added}], 0x1210)
    pooled_stats = confirmation_statistics([pooled], 0x1211)
    gates = dict(initial_target=original_summary["gates"]["target_geomean"] and original_summary["gates"]["target_ci_excludes_parity"],
                 initial_cliff=original_summary["gates"]["cliff"], initial_whole_brotli=original_summary["gates"]["whole_brotli_positive"],
                 other_controls=all(row["speedup_geomean"] >= 0.98 for row in rows if not row["target"] and row["key"] != key),
                 new_control_lower_ci=new_only["ci95"][0] >= 0.98, pooled_control_lower_ci=pooled_stats["ci95"][0] >= 0.98)
    result = dict(schema="vort.wide9-confirmation-summary.v1", complete=True, new_only=new_only, pooled_control=pooled_stats,
                  full_brotli_with_all_control_pairs=confirmation_statistics([row for row in amended if row["codec"] == "brotli"], 0x1212),
                  all_controls_with_all_control_pairs=confirmation_statistics([row for row in amended if not row["target"]], 0x1213),
                  gates=gates, acceptance=all(gates.values()), original_full_controls_gate=False,
                  interpretation=plan["scope"], no_original_samples_excluded=True)
    require(read_json(root, "control-confirmation/summary.json") == result, "Original confirmation statistics changed")
    return result


def verify_full(root, base, integrated, tools, folder="full-matrix", isolated=False):
    spec, manifest = read_json(root, "full-spec.json"), read_json(root, folder + "/manifest.json")
    require((spec["pairs"], spec["children"], spec["rounds"], spec["warmup"], spec["cpu"], spec["seed"]) == (4, 3, 6, 2, 15, 4617), "Full matrix sampling policy differs")
    require(spec["targets"] == TARGETS and spec["acceptance"] == THRESHOLDS, "Full matrix targets or gates changed")
    baseline_tasks = {(t["fixture"]["key"], t["lifecycle"]): t for t in base["tasks"]}
    expected_tasks = {(f["key"], "cold") for f in base["fixtures"] if f["codec"] == "brotli"} | {(k, life) for k in CROSS for life in ("cold", "prepared")}
    require(len(spec["tasks"]) == len(expected_tasks) == 78 and {(t["fixture"]["key"], t["lifecycle"]) for t in spec["tasks"]} == expected_tasks and
            all(t == baseline_tasks[t["fixture"]["key"], t["lifecycle"]] for t in spec["tasks"]), "Full task matrix missing, duplicated or changed")
    require(manifest["schema"] == ("vort.wide9-paired.v2" if isolated else "vort.wide9-paired.v1") and manifest["spec"] == spec and manifest["baseline"] == base["source"] and
            manifest["candidate"] == integrated and manifest["references"] == base["references"] and manifest["environment"] == base["environment"], "Full matrix epoch drift")
    require(manifest["probes"] == dict(base=BASE_PROBE, candidate=INTEGRATED) and set(manifest["probe_paths"]) == {"base", "candidate"}, "Full matrix executable binding differs")
    require(manifest["loader"] == "LD_LIBRARY_PATH pinned to Brotli common parent" and manifest["rss_scope"] ==
            "whole isolated child including validation and libraries; not codec-only heap", "Full matrix loader/RSS policy differs")
    if isolated:
        isolation_result = verify_isolation(root, manifest)
    else:
        isolation_result = None
        paused = read_json(root, "paused-build.json")
        require(manifest["background_policy"] == paused and paused["root_pid"] in paused["pids"] and
                len(paused["pids"]) == len(set(paused["pids"])) == 3 and
                [p["pid"] for p in paused["at_pause"]] == paused["pids"] and
                all(p["state"] in ("T", "t") for p in paused["at_pause"]) and paused["paused_unix"] > 0, "Old pause record differs")
    rows, expected = [], set()
    reference_rows = {"base": [], "candidate": []}
    for task in spec["tasks"]:
        fixture = task["fixture"]
        key = fixture["key"].replace("/", "-") + "-" + task["lifecycle"]
        row = dict(key=key, fixture_key=fixture["key"], codec=fixture["codec"], lifecycle=task["lifecycle"], target=fixture["key"] in TARGETS,
                   pairs=[], input_bytes=fixture["input_bytes"], encoded_bytes=fixture["encoded_bytes"])
        reference_pairs = {"base": [], "candidate": []}
        for pair in range(4):
            selected = {}
            for label in (("base", "candidate") if pair % 2 == 0 else ("candidate", "base")):
                children = []
                for child in range(3):
                    name = f"{key}-p{pair}-{label}-c{child}.json"
                    expected.update((name, name[:-5] + ".rss.txt", name[:-5] + ".stderr.txt"))
                    value = read_json(root, folder + "/raw/" + name)
                    require(value["exit_code"] == 0 and type(value["rss_kib"]) is int and value["rss_kib"] > 0, "Failed child/RSS")
                    require(int((root / folder / "raw" / (name[:-5] + ".rss.txt")).read_text()) == value["rss_kib"] and
                            (root / folder / "raw" / (name[:-5] + ".stderr.txt")).read_bytes() == b"", "Full child sidecars differ")
                    check_value(value, task, base, manifest["probe_paths"][label], manifest["probes"][label], tools)
                    children.append(value)
                chosen = tools[1].least_delayed_child([child["report"] for child in children])
                selected[label] = {**children[chosen], "child": chosen}
                if isolated and fixture["codec"] == "brotli":
                    reference_pairs[label].extend(children[chosen]["report"]["pairs"])
            b, c = (selected[label]["report"]["summary"] for label in ("base", "candidate"))
            speed, drift = b["vort_median_ns"] / c["vort_median_ns"], b["reference_median_ns"] / c["reference_median_ns"]
            row["pairs"].append(dict(speedup=speed, reference_drift=drift, normalized_speedup=speed / drift, base=b, candidate=c,
                    children={label: selected[label]["child"] for label in selected}, rss_kib={label: selected[label]["rss_kib"] for label in selected}))
        row["speedup_geomean"] = geometric(pair["speedup"] for pair in row["pairs"])
        row["reference_drift_geomean"] = geometric(pair["reference_drift"] for pair in row["pairs"])
        rows.append(row)
        if isolated and fixture["codec"] == "brotli":
            for label, pairs in reference_pairs.items():
                require(len(pairs) == 24, "Reference point estimator dropped inner pairs")
                rate = lambda side, p: fixture["input_bytes"] * task["iterations"] * 1e9 / (p[side + "_ns"] * (1 << 20))
                reference_rows[label].append(dict(time=statistics.mean(math.log(p["vort_ns"] / p["reference_ns"]) for p in pairs),
                    vort=statistics.mean(math.log(rate("vort", p)) for p in pairs),
                    reference=statistics.mean(math.log(rate("reference", p)) for p in pairs)))
    require({p.name for p in (root / folder / "raw").iterdir()} == expected and len(expected) == 5616, "Full raw tuple coverage differs")
    require(read_json(root, folder + "/rows.json") == rows, "Full paired rows or selected children differ")
    groups = {"target": [r for r in rows if r["target"]], "brotli": [r for r in rows if r["codec"] == "brotli"],
              "controls": [r for r in rows if not r["target"]], "cross_codec": [r for r in rows if r["codec"] != "brotli"]}
    summary = dict(schema="vort.wide9-paired-summary.v2" if isolated else "vort.wide9-paired-summary.v1",
            method="5000 fixed-row paired-log bootstrap resamples of outer AB/BA pairs; three children per variant with least-combined-time selection",
            seed=4617, complete=True, groups={name: sample_summary(group, 4617 + i) for i, (name, group) in enumerate(groups.items())}, rows=[])
    for i, row in enumerate(rows):
        summary["rows"].append({"key": row["key"], "target": row["target"], **sample_summary([row], 4617 + i + 10)})
    cliff = next(row for row in rows if row["fixture_key"] == TARGETS[0])
    summary["gates"] = dict(target_geomean=summary["groups"]["target"]["speedup_geomean"] >= 1.03,
            target_ci_excludes_parity=summary["groups"]["target"]["ci95"][0] > 1, cliff=cliff["speedup_geomean"] >= 1.2,
            controls=summary["groups"]["controls"]["minimum_row"] >= 0.98, whole_brotli_positive=summary["groups"]["brotli"]["ci95"][0] > 1)
    summary["interpretation"] = "Development host observation on declared target; no claim of industry parity or dedicated-host certification"
    require(read_json(root, folder + "/summary.json") == summary, "Full bootstrap CI or gate does not reproduce")
    return summary, isolation_result, reference_rows


def verify_reference_points(root, base, reference_rows):
    points = read_json(root, "current-brotli-reference.json")
    require(points["schema"] == "vort.wide9-reference-points.v1" and points["epoch"] == "full-matrix-isolated" and
            points["rows"] == 72 and points["lifecycle"] == "matched-cold" and points["reference"] == base["references"]["brotli"] and
            points["probes"] == {"base": BASE_PROBE, "candidate": INTEGRATED}, "Reference point cohort/source differs")
    require(points["method"] == "Equal fixed-row log means of four selected outer children per variant and all six measured Vort/reference pairs; no new timing and no ranking confidence interval claimed", "Reference estimator scope differs")
    require(set(points["groups"]) == {"base", "candidate"}, "Reference point variants differ")
    for label, rows in reference_rows.items():
        require(len(rows) == 72, "Reference estimator must keep all 72 equally weighted rows")
        ratio = math.exp(statistics.mean(row["time"] for row in rows))
        expected = dict(time_ratio=ratio, throughput_ratio=1 / ratio,
                        vort_mib_s=math.exp(statistics.mean(row["vort"] for row in rows)),
                        reference_mib_s=math.exp(statistics.mean(row["reference"] for row in rows)))
        require(set(points["groups"][label]) == set(expected), "Reference points must not acquire unrelated CI fields")
        for name, value in expected.items():
            require(math.isclose(points["groups"][label][name], value, rel_tol=2e-13), "Reference point does not reproduce: " + label + "/" + name)
    return points


def elf_layout(path):
    data = Path(path).read_bytes()
    require(data[:6] == b"\x7fELF\x02\x01", "Expected little-endian ELF64")
    header = struct.unpack_from("<16sHHIQQQIHHHHHH", data)
    offset, stride, count, names_index = header[6], header[11], header[12], header[13]
    sections = [struct.unpack_from("<IIQQQQIIQQ", data, offset + i * stride) for i in range(count)]
    strings = data[sections[names_index][4]:sections[names_index][4] + sections[names_index][5]]
    names = [strings[s[0]:strings.index(0, s[0])].decode() for s in sections]
    return data, sections, names


def elf_executable_sections(path):
    data, sections, names = elf_layout(path)
    result = {}
    for section, name in zip(sections, names):
        if section[2] & 4:
            result[name] = dict(address=section[3], bytes=section[5], sha256=sha(data[section[4]:section[4] + section[5]]))
    return result


def elf_brotli_text_union(path):
    data, sections, names = elf_layout(path)
    ranges, dedicated = [], {}
    total = 0
    for section, name in zip(sections, names):
        if section[2] & 4:
            total += section[5]
            if name.startswith(".vort_br_"):
                dedicated[name] = section[5]
                ranges.append((section[3], section[3] + section[5]))
        if section[1] in (2, 11):
            strings = sections[section[6]]
            table = data[strings[4]:strings[4] + strings[5]]
            for offset in range(section[4], section[4] + section[5], section[9]):
                name_offset, info, _, section_index, address, size = struct.unpack_from("<IBBHQQ", data, offset)
                symbol = table[name_offset:table.index(0, name_offset)].decode()
                if info & 15 == 2 and size and symbol.startswith("br.") and section_index < len(sections) and sections[section_index][2] & 4:
                    ranges.append((address, address + size))
    merged = []
    for start, end in sorted(ranges):
        if merged and start <= merged[-1][1]:
            merged[-1][1] = max(merged[-1][1], end)
        else:
            merged.append([start, end])
    return dict(brotli_exclusive_code_bytes=sum(end - start for start, end in merged), all_executable_section_bytes=total,
                dedicated_brotli_sections=dedicated, merged_brotli_code_ranges=merged)


def verify_codec_text(root):
    metric = read_json(root, "codec-text.json")
    require(metric["scope"] == "Union of br.* function symbol ranges plus complete .vort_br_* executable sections; includes their padding, excludes shared Huffman/match-copy/stdlib functions", "Codec text union definition differs")
    codegen = read_json(root, "codegen.json")
    for label in ("base", "candidate"):
        row = metric[label]
        ranges = row["merged_brotli_code_ranges"]
        require(ranges and all(0 <= start < end for start, end in ranges) and
                all(a[1] < b[0] for a, b in zip(ranges, ranges[1:])), "Codec ranges overlap or are not a normalized union")
        require(sum(end - start for start, end in ranges) == row["brotli_exclusive_code_bytes"] <= row["all_executable_section_bytes"], "Codec union byte count differs")
        sections = codegen["baseline" if label == "base" else label]["sections"]
        require(all(row["dedicated_brotli_sections"].get(name) == size for name, size in sections.items()
                    if name.startswith(".vort_br_")), "Recorded focused Brotli section sizes differ")
        if label == "candidate":
            executable = read_json(root, "executable-section-identity.json")["integrated"]
            require(row["dedicated_brotli_sections"] == {name: value["bytes"] for name, value in executable.items()
                    if name.startswith(".vort_br_")}, "Complete candidate Brotli section set differs")
    require(metric["brotli_exclusive_growth"] == metric["candidate"]["brotli_exclusive_code_bytes"] / metric["base"]["brotli_exclusive_code_bytes"] - 1 and
            metric["whole_executable_growth"] == metric["candidate"]["all_executable_section_bytes"] / metric["base"]["all_executable_section_bytes"] - 1, "Code-size growth arithmetic differs")
    return metric


def validate(root, live=False, repo=None):
    base = read_json(root, "baseline-manifest.json")
    with helpers(root) as tools:
        tools[0].validate_manifest(base)
        prototype, integrated = verify_sources(root, base)
        quarantine = verify_quarantine(root)
        screen, pmu = verify_screen(root, base, tools), verify_pmu(root, base, tools)
        old_full, _, _ = verify_full(root, base, integrated, tools)
        confirmation = verify_confirmation(root, base, old_full, tools)
        full, isolation, reference_rows = verify_full(root, base, integrated, tools, "full-matrix-isolated", True)
        reference_points = verify_reference_points(root, base, reference_rows)
        codec_text = verify_codec_text(root)
        git_repo = repo or tools[2].find_repo(HERE)
        if git_repo is not None and subprocess.run(["git", "cat-file", "-e", COMMITTED + "^{commit}"], cwd=git_repo,
                                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0:
            for name, digest in integrated["files"].items():
                require(sha(subprocess.check_output(["git", "show", COMMITTED + ":" + name], cwd=git_repo)) == digest, "Committed Git source blob differs: " + name)
        if live:
            tools[2].verify_live(base)
            sections = read_json(root, "executable-section-identity.json")
            paths = read_json(root, "support/executables.json")
            for label, digest in (("prototype", PROTOTYPE), ("integrated", INTEGRATED)):
                require(identity(paths[label])["sha256"] == digest and elf_executable_sections(paths[label]) == sections[label], "Live executable/section identity differs")
            require(elf_brotli_text_union(base["probe"]) == codec_text["base"] and
                    elf_brotli_text_union(paths["integrated"]) == codec_text["candidate"], "Live ELF Brotli text union differs")
        return dict(schema="vort.wide9-archive-summary.v2", baseline_revision=BASE,
                    source_binding={"prototype": prototype, "integrated": integrated, "committed": read_json(root, "committed-source.json")},
                    screen=screen, pmu=pmu, full_matrix=full,
                    current_brotli_reference_points=reference_points,
                    codec_text=codec_text,
                    counts=dict(full_raw_children=1872, full_outer_pairs=312, full_selected_reports=624,
                                full_measured_inner_pairs=11232, isolation_checkpoints=157,
                                quarantined_full_raw_children=1872, quarantined_confirmation_raw_children=120,
                                pinned_screen_reports=72, pmu_reports=24, rejected_epoch_reports=9),
                    timing_eligibility={"full-matrix": False, "control-confirmation": False, "full-matrix-isolated": True},
                    timing_quarantine=quarantine,
                    quarantined_results={"full-matrix": {"timing_eligible": False, "original_summary": old_full},
                                         "control-confirmation": {"timing_eligible": False, "original_summary": confirmation}},
                    adoption_gate_source="full-matrix-isolated only; no pooling with quarantined epochs",
                    performance_gates_pass=all(full["gates"].values()),
                    background_policy=read_json(root, "paused-build-corrected.json"),
                    isolation_verification=isolation,
                    section_identity_scope="Offline checks recorded executable section identities; --verify-live rereads ELF bytes without modifying them")


def extract_package(folder, destination):
    manifest = read_json(folder, "manifest.json")
    require(manifest["schema"] == "vort.wide9-evidence-package.v2", "Wrong wide9 package schema")
    require(set(manifest["files"]) == {"evidence.tar.xz", "summary.json", "pack.py", "verify.py"}, "Package file identity coverage differs")
    for name, expected in manifest["files"].items():
        require(identity(folder / name) == expected, "Archive artifact changed: " + name)
    with tarfile.open(folder / "evidence.tar.xz", "r:xz") as archive:
        members = archive.getmembers()
        require(len(members) == len({m.name for m in members}) == manifest["archive_members"], "Duplicate/missing archive members")
        for member in members:
            require(member.isfile() and not Path(member.name).is_absolute() and ".." not in Path(member.name).parts, "Unsafe archive member")
            require(Path(member.name).suffix not in {".bin", ".wasm", ".wire", ".plain"} and not member.name.endswith("-probe"), "Forbidden executable/fixture archive member")
            target = destination / member.name
            target.parent.mkdir(parents=True, exist_ok=True)
            content = archive.extractfile(member).read()
            require(not content.startswith((b"\x7fELF", b"\0asm")), "Binary artifact in text evidence archive")
            target.write_bytes(content)
    expected_sources = set(HELPERS) | set(PROTOCOL_HASHES) | {"screen.py", "pmu.py"}
    for label, filename in (("prototype", "source.json"), ("integrated", "integrated-source.json")):
        expected_sources.update("sources/" + label + "/" + name for name in read_json(destination, filename)["files"])
    require(set(manifest["source_members"]) == expected_sources, "Runner/helper/overlay source coverage differs")
    registry = {name: sha((destination / name).read_bytes()) for name in manifest["source_members"]}
    require(registry == manifest["source_members"], "Frozen runner/helper source differs")
    return manifest


def negative_tests(root):
    """Mutate only the temporary extracted archive, restoring each file."""
    manifest = read_json(root, "full-matrix-isolated/manifest.json")
    results = []

    def reject(name, relative, mutate, check):
        path = root / relative
        original = path.read_bytes()
        value = json.loads(original)
        mutate(value)
        path.write_text(json.dumps(value))
        try:
            try:
                check()
            except (ValueError, KeyError, FileNotFoundError):
                results.append(name)
            else:
                raise ValueError("Negative mutation was accepted: " + name)
        finally:
            path.write_bytes(original)

    reject("quarantine admission", "timing-quarantine.json", lambda q: q.__setitem__("timing_eligible", True),
           lambda: verify_quarantine(root))
    reject("missing quarantine epoch", "timing-quarantine.json", lambda q: q["epochs"].pop(), lambda: verify_quarantine(root))
    checks = "full-matrix-isolated/isolation-checks.json"
    for name, mutate in (
        ("missing checkpoint", lambda c: c.pop()),
        ("reordered stages", lambda c: c[0].__setitem__("stage", "after:1")),
        ("CPU ticks advanced", lambda c: c[0]["observed"][2].__setitem__("cpu_ticks", c[0]["observed"][2]["cpu_ticks"] + 1)),
        ("PID reuse", lambda c: c[0]["observed"][0].__setitem__("starttime", c[0]["observed"][0]["starttime"] + 1)),
        ("omitted descendant", lambda c: c[0]["observed"].pop()),
        ("thread set drift", lambda c: c[0]["observed"][0]["thread_ids"].append(999999999)),
        ("running process", lambda c: c[0]["observed"][0].__setitem__("state", "R")),
        ("false quiet assertion", lambda c: c[0].__setitem__("all_build_processes_stopped", False)),
    ):
        reject(name, checks, mutate, lambda: verify_isolation(root, manifest))
    helper = root / "isolation.py"
    original = helper.read_bytes()
    helper.write_bytes(original + b"\n# altered helper\n")
    try:
        try:
            verify_isolation(root, manifest)
        except ValueError:
            results.append("changed isolation helper")
        else:
            raise ValueError("Changed isolation helper accepted")
    finally:
        helper.write_bytes(original)
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", nargs="?", type=Path, default=HERE)
    parser.add_argument("--verify-live", action="store_true")
    parser.add_argument("--negative-tests", action="store_true")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="vort-wide9-offline-") as directory:
        root = Path(directory)
        manifest = extract_package(args.folder.resolve(), root)
        result = validate(root, args.verify_live)
        require(result == read_json(args.folder, "summary.json"), "Published archive summary differs")
        require(manifest["counts"] == result["counts"], "Package coverage counts differ")
        require(manifest["timing_eligibility"] == result["timing_eligibility"], "Quarantine admission policy differs")
        if args.negative_tests:
            print("Negative mutations rejected: " + ", ".join(negative_tests(root)), flush=True)
        print("PASS: isolated v2 78-row matrix, 1872 raw children, 157 isolation checkpoints and fixed CIs/gates; "
              "old 78-row matrix plus 120-child confirmation preserved timing-ineligible; screen/PMU/source/code identity", flush=True)


if __name__ == "__main__":
    main()
