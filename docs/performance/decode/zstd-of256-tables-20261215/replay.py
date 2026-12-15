"""Recompute the selected rows and bootstrap from the archived raw reports."""
import hashlib
import json
import math
import re
from pathlib import Path
import statistics
import sys
import tarfile

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT.parents[3] / "tools" / "decode"))
from evidence import bootstrap_log_mean, require, validate_report
from matrix import least_delayed_child, task_id


def geomean(values):
    return math.exp(statistics.mean(map(math.log, values)))


def read_json(archive, name):
    with archive.extractfile(name) as source:
        return json.load(source)


def confidence(strata, resamples):
    low, high = bootstrap_log_mean(strata, seed=0x20261214, resamples=resamples)["ci95"]
    return [1 / high, 1 / low]


def replay_window(archive, manifest, task, name, cpu, gate, digests):
    prefix = f"screen/{name}-{cpu}"
    recorded = read_json(archive, f"{prefix}/summary.json")
    config = manifest["config"] | {"cpu": cpu}
    ratios, references, strata = [], [], []
    matched = {role: [] for role in digests}
    for draw in range(gate["outer_rounds"]):
        selected = {}
        for role, sha256 in digests.items():
            children = []
            for child in range(gate["children_per_side"]):
                record = read_json(archive, f"{prefix}/pair{draw}-{role}-{child}.json")
                require(record["exit_code"] == 0 and record["argv"][:3] == ["taskset", "-c", str(cpu)],
                        "child exit or affinity")
                stdout = record["stdout"]
                require(hashlib.sha256(stdout.encode()).hexdigest() == record["stdout_sha256"], "child stdout hash")
                report = json.loads(stdout)
                require(report == record["probe"], "decoded child report differs from stdout")
                validate_report(report, task, manifest | {"config": config, "probe_sha256": sha256},
                                verify_files=False)
                children.append(report)
            least = least_delayed_child(children)
            require(least == recorded["pairs"][draw]["children"][role]["selected"], "child selection")
            selected[role] = children[least]
        base, trial = selected["base"], selected["trial"]
        for role, data in selected.items():
            matched[role].append(data["summary"]["reference_median_ns"] / data["summary"]["vort_median_ns"])
        ratios.append(base["summary"]["vort_median_ns"] / trial["summary"]["vort_median_ns"])
        references.append(base["summary"]["reference_median_ns"] / trial["summary"]["reference_median_ns"])
        strata.append({"pairs": [
            {"first": left["first"], "vort_ns": right["vort_ns"], "reference_ns": left["vort_ns"]}
            for left, right in zip(base["pairs"], trial["pairs"], strict=True)
        ]})
    delta = [right - left for left, right in zip(recorded["before"], recorded["after"], strict=True)]
    require(len(delta) == 8 and min(delta) >= 0 and sum(delta) > 0, "SMT tick interval")
    row = {"cpu": cpu, "ratio": geomean(ratios), "ci95": confidence(strata, gate["resamples"]),
           "sibling_busy": sum(delta[:3] + delta[5:]) / sum(delta),
           "co_timed_reference_ratio": geomean(references)}
    require(row["ratio"] == recorded["ratio"] and row["sibling_busy"] == recorded["sibling_busy"],
            "window result differs from raw samples")
    return row, strata, {role: geomean(values) for role, values in matched.items()}


def main():
    with tarfile.open(ROOT / "raw.tar.xz", "r:xz") as archive:
        for name in ("layout-contracts", "fse-contracts", "source-contracts", "dictionary-contracts", "memory-contracts", "probe-build", "verify-public", "screen/run"):
            with archive.extractfile(f"{name}.exit") as receipt:
                require(receipt.read().strip() == b"0", f"{name} terminal exit")
        plan = read_json(archive, "screen/plan.json")
        with archive.extractfile("reproduction/native-frozen.json") as source:
            manifest_bytes = source.read()
        require(hashlib.sha256(manifest_bytes).hexdigest() == plan["frozen_manifest_sha256"], "fixture manifest hash")
        manifest = json.loads(manifest_bytes)
        identity = read_json(archive, "reproduction/identity.json")
        require(not identity["baseline_source_changes"], "baseline source drift")
        with archive.extractfile("reproduction/candidate.patch") as source:
            require(hashlib.sha256(source.read()).hexdigest() == identity["patch_sha256"], "candidate patch identity")
        source_files = read_json(archive, "source-before-probe-build.json")["files"]
        for path, digest in source_files.items():
            with archive.extractfile(f"reproduction/source/{path}") as source:
                require(hashlib.sha256(source.read()).hexdigest() == digest, "candidate source")
        codegen = read_json(archive, "codegen.json")
        require(codegen == json.loads((ROOT / "codegen.json").read_text()), "codegen receipt differs")
        digests = {"base": manifest["probe_sha256"], "trial": codegen["candidate_sha256"]}
        layout = read_json(archive, "layout.json")
        require(layout == codegen["layout"] == json.loads((ROOT / "layout.json").read_text()), "layout receipt")
        expected = {"table": (4112, 2064), "spec": (12384, 10336), "tables": (12376, 10328),
                    "frame": (13440, 11392), "cache": (50672, 42480), "workspace": (56344, 48152)}
        for name, (old, new) in expected.items():
            require(layout[name] == {"current": old, "of256": new}, "absolute layout")
        with archive.extractfile("layout-contracts.log") as log:
            require(b"table=4112/2064 spec=12384/10336 tables=12376/10328 frame=13440/11392 cache=50672/42480 workspace=56344/48152" in log.read(), "executed size assertions")
        cg = read_json(archive, "codegen/report.json")
        require(cg["current"]["probe_sha256"] == digests["base"] and cg["of256"]["probe_sha256"] == digests["trial"], "copy-code binaries")
        for role, report in cg.items():
            found = []
            for function in report["functions"]:
                with archive.extractfile("codegen/" + function["assembly"]) as asm:
                    data = asm.read()
                require(hashlib.sha256(data).hexdigest() == function["assembly_sha256"], "assembly identity")
                actual_instructions = [line.strip() for line in data.decode().splitlines()
                                       if re.search(r"\$0x(?:1010|810|3054|2854)", line)]
                require(actual_instructions == function["copy_size_instructions"], "copy instruction census")
                if "decodeRleSequencesCompressedBlockIntoBufferWithSequenceWorkspace" in function["symbol"]:
                    found.extend(function["copy_size_instructions"])
            require(len(found) > 0 and any(("$0x810" if role == "of256" else "$0x1010") in line for line in found), "copy sizes emitted")
            if role == "of256":
                require(any("$0x2854" in line for line in found), "compact state publication emitted")
        public_tasks = {task_id(task): task for task in manifest["tasks"]}
        require(len(public_tasks) == 144, "public correctness scope")
        for name, task in public_tasks.items():
            record = read_json(archive, f"public-api/{name}.json")
            require(record["exit_code"] == 0 and record["argv"][:4] == ["taskset", "-c", "7", next(path for path, sha in plan["watch"].items() if sha == digests["trial"])],
                    "public process receipt")
            stdout = record["stdout"]
            require(hashlib.sha256(stdout.encode()).hexdigest() == record["stdout_sha256"] and
                    json.loads(stdout) == record["probe"], "public stdout receipt")
            validate_report(record["probe"], task | {"iterations": 1}, manifest | {
                "config": manifest["config"] | {"cpu": 7, "rounds": 2, "warmup": 0},
                "probe_sha256": digests["trial"]}, verify_files=False)
        gate = plan["gate"]
        tasks = {task_id(task): task for task in manifest["tasks"]}
        result = read_json(archive, "screen/result.json")
        require(result == json.loads((ROOT / "result.json").read_text()), "result differs from archived producer")
        targets, controls, target_strata = [], [], []
        matched_reference = {}
        for name in gate["pilot_targets"] + gate["pilot_controls"]:
            row = result["rows"][name]
            attempts = row["attempts"]
            require([item["cpu"] for item in attempts] == gate["cpu_choices"][:len(attempts)], "attempt order")
            for attempt in attempts:
                actual, strata, matched = replay_window(archive, manifest, tasks[plan["workloads"][name]], name,
                                               attempt["cpu"], gate, digests)
                require(actual == attempt, "replayed attempt differs")
                if actual["sibling_busy"] <= gate["sibling_busy_max"]:
                    require(actual == attempts[-1] == row["selected"], "first eligible CPU selection")
                    matched_reference[name] = matched
                    break
            else:
                raise ValueError(f"{name} lacks a qualified window")
            if name in gate["pilot_targets"]:
                targets.append(actual["ratio"])
                target_strata.extend(strata)
            else:
                controls.append(actual["ratio"])
        low, high = confidence(target_strata, gate["resamples"])
        can_advance = geomean(targets) >= 1.03 and low > 1 and min(targets[:2]) >= 1.20 and min(targets + controls) >= .98
        require(result["complete"] and result["can_advance"] == can_advance and
                result["target_geomean"] == geomean(targets) and result["control_geomean"] == geomean(controls) and
                result["target_ci95"] == [low, high], "aggregate differs")
        require(matched_reference == json.loads((ROOT / "matched-reference.json").read_text()), "matched reference differs")
        children = sum(len(row["attempts"]) for row in result["rows"].values()) * gate["outer_rounds"] * gate["children_per_side"] * 2
        print(json.dumps({"rows": len(result["rows"]), "children": children, "public_rows": len(public_tasks),
                          "target_geomean": result["target_geomean"], "target_ci95": result["target_ci95"],
                          "control_geomean": result["control_geomean"], "can_advance": can_advance, "layout": layout, "matched_reference": matched_reference}))


if __name__ == "__main__":
    main()
