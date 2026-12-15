"""Pure matched-lifecycle report and seven-row statistics replay."""
import ast
from functools import lru_cache
import hashlib
import json
import math
from pathlib import PurePosixPath
import random
import re
import statistics

CONFIG = {}
CANDIDATES = {}
BASE_REVISION = ""


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(blob):
    return hashlib.sha256(blob).hexdigest()


def document(files, path):
    require(path in files, "missing sampling evidence: " + path)
    return json.loads(files[path])


def pure_tools(files):
    for path, digest in CONFIG["tools"].items():
        require(sha(files[path]) == digest, "sampling tool identity: " + path)
    return load_functions(files["tool-source/evidence.py"], files["tool-source/matrix.py"])


def gm(values):
    return math.exp(statistics.mean(math.log(x) for x in values))


class ArchivePath(PurePosixPath):
    def resolve(self, *args, **kwargs):
        require(self.is_absolute() and ".." not in self.parts, "absolute archived provenance path")
        return self


def no_pmu(report, config):
    require(config.get("perf_group") is None and report["sampling_mode"] == "paired-wall-time"
            and report["pmu"] is None, "paired wall-time report must contain no PMU samples")


@lru_cache(maxsize=4)
def load_functions(evidence, matrix):
    namespace = {"math": math, "random": random, "statistics": statistics, "Path": ArchivePath, "validate_pmu": no_pmu}
    for source, names in ((evidence, {"require", "positive_integer", "median", "reference_files", "validate_report", "bootstrap_log_mean"}),
                          (matrix, {"child_total_ns", "least_delayed_child", "arguments"})):
        tree = ast.parse(source)
        nodes = [n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name in names]
        require({n.name for n in nodes} == names, "preserved pure tool function inventory")
        # No imports or other top-level statements are compiled or executed.
        exec(compile(ast.Module(body=nodes, type_ignores=[]), "<hash-pinned-pure-tool-functions>", "exec"), namespace)
    return namespace


@lru_cache(maxsize=128)
def cached_bootstrap(serialized):
    tools = load_functions(bytes.fromhex(_TOOL_EVIDENCE_HEX), bytes.fromhex(_TOOL_MATRIX_HEX))
    return tools["bootstrap_log_mean"](json.loads(serialized), seed=0x20261214, resamples=2000)


def bootstrap(rows):
    return cached_bootstrap(json.dumps(rows, separators=(",", ":")))


def task_for(manifest, workload):
    names = {"sao-full-cold": ("sao", "full", 3, "cold"), "sao-full-prepared": ("sao", "full", 3, "prepared"),
             "dickens-1m-prepared": ("dickens", "1048576", 3, "prepared"), "mozilla-full-prepared": ("mozilla", "full", 3, "prepared"),
             "nci-64k-cold": ("nci", "65536", 19, "cold"), "x-ray-64k-prepared": ("x-ray", "65536", 3, "prepared"), "xml-64k-cold": ("xml", "65536", 19, "cold")}
    name, size, level, lifecycle = names[workload]
    tasks = [t for t in manifest["tasks"] if t["fixture"]["key"] == f"zstd/{name}/{size}/{level}" and t["lifecycle"] == lifecycle]
    require(len(tasks) == 1, "one exact frozen lifecycle task")
    return tasks[0]


def verify_window(files, label, manifest, tools, candidate):
    summary = document(files, label + "/summary.json")
    match = re.fullmatch(r"(.+)-(\d+)-throughput", label)
    require(match is not None, "throughput window label")
    workload, cpu = match[1], int(match[2])
    require(cpu in CONFIG["gate"]["cpu_choices"] and summary["cpu"] == cpu, "fixed CPU choice and window affinity")
    task, cfg = task_for(manifest, workload), manifest["config"] | {"cpu": cpu}
    require(summary["fixture"] == task["fixture"]["key"], "window fixture")
    expected_probes = {"base": {"path": manifest["probe"], "sha256": manifest["probe_sha256"]},
                       "trial": {"path": candidate["executable"], "sha256": candidate["executable_sha256"]}}
    require(summary["probes"] == expected_probes, "window probe identities")
    require(summary["host_before"] == summary["host_after"] == manifest["environment"] | {"logical_cpu": cpu}, "host policy remained unchanged across window")
    sibling = (cpu + 8) % 16
    ticks = summary["sibling_activity_samples"]
    require(summary["sibling"] == sibling and len(ticks) == 2 and all(x["cpu"] == sibling for x in ticks), "two original sibling tick samples")
    before, after = (x["ticks"] for x in ticks)
    require(len(before) == len(after) == 8 and all(type(x) is int and x >= 0 for x in before + after)
            and all(a >= b for a, b in zip(after, before)), "eight raw monotonic CPU tick fields")
    busy = lambda x: sum(x[:3] + x[5:])
    rate = (busy(after) - busy(before)) / max(1, sum(after) - sum(before))
    require(rate == summary["sibling_busy"], "SMT busy fraction recomputed from raw ticks")
    require(files[label + ".exit"].strip() == b"0", "window subprocess exit receipt")
    argv = document(files, label + ".command.json")
    require(len(argv) == 6 and argv[1] == "-B" and PurePosixPath(argv[2]).name == "measure.py"
            and argv[-3:] == [str(cpu), workload, "throughput"], "window command scope")
    require(len(summary["paired"]) == 8, "eight outer AB/BA rounds")
    expected_names = {f"pair{i}-{role}-{child}.json" for i in range(8) for role in ("base", "trial") for child in range(3)}
    actual_names = {n[len(label) + 1:] for n in files if n.startswith(label + "/") and n != label + "/summary.json"}
    require(actual_names == expected_names, "all 48 child reports retained")
    strata, reconstructed = [], []
    for i, outer in enumerate(summary["paired"]):
        order = ["base", "trial"] if i % 2 == 0 else ["trial", "base"]
        require(outer["order"] == order and set(outer["child_times"]) == {"base", "trial"}, "outer AB/BA order")
        selected = {}
        for role in order:
            reports = []
            for child in range(3):
                raw = document(files, f"{label}/pair{i}-{role}-{child}.json")
                require(set(raw) == {"argv", "stderr", "probe"} and isinstance(raw["stderr"], str), "raw child receipt fields")
                expected_argv = ["taskset", "-c", str(cpu)] + tools["arguments"](expected_probes[role]["path"], task, manifest["references"], cfg)
                require(raw["argv"] == expected_argv, "raw child argv matches frozen lifecycle")
                tools["validate_report"](raw["probe"], task, manifest | {"config": cfg, "probe_sha256": expected_probes[role]["sha256"]}, verify_files=False)
                reports.append(raw["probe"])
            index = tools["least_delayed_child"](reports)
            record = {"selected": index, "vort_median_ns": [r["summary"]["vort_median_ns"] for r in reports]}
            require(outer["child_times"][role] == record, "least-delayed child uses combined Vort+reference time")
            selected[role] = reports[index]
        base, trial = selected["base"], selected["trial"]
        require([p["first"] for p in base["pairs"]] == [p["first"] for p in trial["pairs"]], "selected child inner order match")
        row = {"pairs": [{"first": b["first"], "vort_ns": t["vort_ns"], "reference_ns": b["vort_ns"]}
                         for b, t in zip(base["pairs"], trial["pairs"], strict=True)]}
        strata.append(row)
        ratio = base["summary"]["vort_median_ns"] / trial["summary"]["vort_median_ns"]
        reference = base["summary"]["reference_median_ns"] / trial["summary"]["reference_median_ns"]
        require(outer["candidate_over_baseline"] == ratio and outer["co_timed_libzstd"] == reference, "outer ratios from selected complete medians")
        reconstructed.append((ratio, reference))
    stat = bootstrap(strata)
    require(summary["bootstrap"] == stat and summary["geomean_median_ratio"] == gm(x[0] for x in reconstructed)
            and summary["reference_ratio"] == gm(x[1] for x in reconstructed), "window median GM and paired bootstrap replay")
    return summary, strata


def verify_pilot(files, variant="nonoverlap", expected_windows=9):
    global _TOOL_EVIDENCE_HEX, _TOOL_MATRIX_HEX
    tools = pure_tools(files)
    _TOOL_EVIDENCE_HEX, _TOOL_MATRIX_HEX = files["tool-source/evidence.py"].hex(), files["tool-source/matrix.py"].hex()
    manifest, candidate = document(files, "native-frozen.json"), document(files, "candidate.json")
    require(manifest["schema"] == "vort.decode-matrix.v1" and manifest["probe_sha256"] == document(files, "registry.json")["primary_sha256"]
            == "f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c", "primary f49 probe identity")
    reference = manifest["references"]["zstd"]
    require(reference["version"] == "1.6.0" and reference["file_sha256"][reference["path"]]
            == "ff67de9643e7cc0ce88265af3a6f4503c09ef107c094186980484751914ac9c8", "pinned reference library identity")
    require(manifest["config"]["rounds"] == 6 and manifest["config"]["warmup"] == 2
            and manifest["config"]["children"] == 3
            and (candidate["executable"], candidate["executable_sha256"]) == CANDIDATES[variant]
            and candidate["source_patch_sha256"] == CONFIG[variant]["patch_sha256"], "candidate and matched sampling schedule")
    require(candidate["source"]["revision"] == BASE_REVISION and candidate["source"]["sha256"] == document(files, "source-identity.json"), "candidate binds complete frozen source state")
    ready = document(files, "ready.json")
    require(ready == {"validation_terminal": True, "source_identity_sha256": CONFIG[variant]["identity_sha256"],
                      "candidate_sha256": candidate["executable_sha256"], "timing_started": False, "codegen_requirements_passed": True}, "pre-pilot ready receipt")
    selection = document(files, "selection.json")
    gate = CONFIG["gate"]
    workloads = gate["pilot_targets"] + gate["pilot_controls"]
    require(set(selection) == set(workloads), "fixed seven-row selection inventory")
    window_names = {n[:-len("/summary.json")] for n in files if n.endswith("-throughput/summary.json")}
    require(len(window_names) == expected_windows, "retained window count including SMT rejects")
    windows = {label: verify_window(files, label, manifest, tools, candidate) for label in sorted(window_names)}
    rows, strata, rejected, attempted = {}, [], [], set()
    for workload in workloads:
        item = selection[workload]
        require(1 <= len(item["attempts"]) <= len(gate["cpu_choices"]), "bounded attempt count")
        for index, attempt in enumerate(item["attempts"]):
            label = workload + "-" + str(gate["cpu_choices"][index]) + "-throughput"
            require(attempt["window"] == label and label in windows and label not in attempted, "fixed CPU retry order without replacement")
            attempted.add(label)
            qualified = windows[label][0]["sibling_busy"] <= gate["sibling_busy_max"]
            require(attempt["qualified"] is qualified, "SMT qualification comes only from raw ticks")
            if index + 1 < len(item["attempts"]):
                require(not qualified, "no performance-selected retry after qualification")
            if not qualified:
                rejected.append(label)
        label = item["selected"]
        require(label == item["attempts"][-1]["window"] and item["attempts"][-1]["qualified"] is True, "first qualified window selected")
        summary, target_strata = windows[label]
        low, high = summary["bootstrap"]["ci95"]
        rows[workload] = {"qualified": True, "window": label, "candidate_over_baseline": summary["geomean_median_ratio"],
                          "throughput_ci95": [1 / high, 1 / low], "cpu": summary["cpu"], "sibling_busy": summary["sibling_busy"]}
        if workload in gate["pilot_targets"]:
            strata.extend(target_strata)
    require(attempted == window_names and len(rejected) == expected_windows - len(workloads) and len(strata) == 32, "all rejects retained and exactly 32 target strata")
    target = [rows[n]["candidate_over_baseline"] for n in gate["pilot_targets"]]
    control = [rows[n]["candidate_over_baseline"] for n in gate["pilot_controls"]]
    stat = bootstrap(strata)
    low, high = stat["ci95"]
    advances = (gm(target) >= gate["target_geomean_min"] and high < gate["target_time_ci_high_max"]
                and rows["sao-full-cold"]["candidate_over_baseline"] >= gate["sao_cold_and_prepared_min"]
                and rows["sao-full-prepared"]["candidate_over_baseline"] >= gate["sao_cold_and_prepared_min"]
                and min(control) >= gate["every_control_min"] and min(target + control) >= gate["every_row_min"])
    aggregate = {"complete": True, "adopted": False, "full144_completed": False, "rows": rows,
                 "target_geomean": gm(target), "control_geomean": gm(control), "target_throughput_ci95": [1 / high, 1 / low],
                 "screen_can_advance": advances, "target_time_bootstrap": stat}
    require(document(files, "aggregate.json") == aggregate, "aggregate replay preserves all unchanged performance gates")
    if variant == "nonoverlap" or "decision.json" in files:
        decision = document(files, "decision.json")
        require(decision["schema"] == CONFIG["decision_schema"] and decision["adopted"] is False
                and decision["screen_can_advance"] is advances and decision["full144_run"] is False
                and decision["target_geomean"] == aggregate["target_geomean"] and decision["target_ci95"] == aggregate["target_throughput_ci95"]
                and decision["controls_geomean"] == aggregate["control_geomean"], "declared complete pilot rejects advance/full144/adoption")
    require(files["pilot.exit"].strip() == b"0" and document(files, "state.json") == {"phase": "complete", "terminal": True, "exit": 0}, "complete pilot terminal receipts")
    return {"windows_verified": expected_windows, "qualified_windows": 7, "SMT_rejected_windows": rejected, "child_reports_verified": 48 * expected_windows,
            "target_bootstrap_strata": 32, "aggregate": aggregate, "archived_timing_complete": True,
            "measurement_scope": manifest["environment"]["host_policy"], "screen_can_advance": advances}
