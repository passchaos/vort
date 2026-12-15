"""Replay the packed Medium local-repeat screen and generated kernel identities."""
import hashlib
import itertools
import json
import re
from pathlib import Path
import sys
import tarfile

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT.parent / "zstd-pointer-reservoir-20261215"))
from replay import confidence, geomean, least_delayed_child, read_json, require, task_id, validate_report


def contents(archive, name):
    with archive.extractfile(name) as source:
        return source.read()


def replay_window(archive, manifest, plan, task, name, cpu, directory="screen"):
    prefix = f"{directory}/{name}-{cpu}"
    report = read_json(archive, f"{prefix}/summary.json")
    gate = plan["sampling"]
    config = manifest["config"] | {"cpu": cpu}
    strata = {key: [] for key in plan["contrasts"]}
    triples = []
    for draw, order in enumerate(plan["orders"]):
        selected, chosen = {}, {}
        for role in order:
            records = []
            executable = plan["probes"][role]
            digest = plan["watch"][executable]
            for child in range(gate["children_per_side"]):
                record = read_json(archive, f"{prefix}/draw{draw}-{role}-{child}.json")
                require(record["exit_code"] == 0 and record["argv"][:4] == ["taskset", "-c", str(cpu), executable],
                        "child exit or executable")
                stdout = record["stdout"]
                require(hashlib.sha256(stdout.encode()).hexdigest() == record["stdout_sha256"], "child stdout hash")
                data = json.loads(stdout)
                require(data == record["probe"], "probe output differs from receipt")
                validate_report(data, task, manifest | {"config": config, "probe_sha256": digest},
                                verify_files=False)
                records.append(data)
            selected[role] = least_delayed_child(records)
            chosen[role] = records[selected[role]]
        ratios = {}
        for key, (trial, base) in plan["contrasts"].items():
            ratios[key] = chosen[base]["summary"]["vort_median_ns"] / chosen[trial]["summary"]["vort_median_ns"]
            pairs = list(zip(chosen[trial]["pairs"], chosen[base]["pairs"], strict=True))
            require(all((t["first"], t["pair_id"]) == (b["first"], b["pair_id"]) for t, b in pairs),
                    "inner pair mismatch")
            strata[key].append({"pairs": [{"first": t["first"], "vort_ns": t["vort_ns"], "reference_ns": b["vort_ns"]}
                                          for t, b in pairs]})
        refs = {role: data["summary"]["reference_median_ns"] / data["summary"]["vort_median_ns"]
                for role, data in chosen.items()}
        triples.append({"order": order, "selected": selected, "ratios": ratios, "vs_libzstd": refs})
    require(triples == report["triples"], "selected triples mismatch")
    delta = [b - a for a, b in zip(report["before"], report["after"], strict=True)]
    require(len(delta) == 8 and min(delta) >= 0 and sum(delta) > 0, "invalid SMT ticks")
    sibling_busy = sum(delta[:3] + delta[5:]) / sum(delta)
    ratios = {key: geomean(triple["ratios"][key] for triple in triples) for key in plan["contrasts"]}
    require(ratios == report["ratios"] and sibling_busy == report["sibling_busy"], "window result differs")
    refs = {role: geomean(triple["vs_libzstd"][role] for triple in triples) for role in plan["probes"]}
    require(refs == report["vs_libzstd"], "matched libzstd contrast")
    return {"cpu": cpu, "sibling_busy": sibling_busy, "ratios": ratios, "vs_libzstd": refs}, strata


def main():
    with tarfile.open(ROOT / "raw.tar.xz", "r:xz") as archive:
        for stage in ("contracts", "probe-build", "public-api/check"):
            require(contents(archive, f"{stage}.exit").strip() == b"0", f"{stage} terminal state")
        plan = read_json(archive, "screen/plan.json")
        require(contents(archive, "screen/run.exit").strip() == b"2" and
                contents(archive, "screen-epoch2/run.exit").strip() == b"0", "two epoch exits")
        original = read_json(archive, "screen/result.json")
        second = read_json(archive, "screen-epoch2/result.json")
        require(not original["complete"] and second["complete"] and
                list(second["rows"]) == ["zstd_nci_65536_19_prepared"], "supplement scope")
        supplement_plan = read_json(archive, "screen-epoch2/plan.json")
        require(supplement_plan == plan | {"supplements": list(second["rows"])}, "supplement plan drift")
        identity = read_json(archive, "reproduction/source-identity.json")
        require(not identity["current_zstd_probe_changes"], "current baseline source drift")
        require(hashlib.sha256(contents(archive, "reproduction/candidate.patch")).hexdigest() ==
                identity["candidate_patch_sha256"], "candidate patch hash")
        require(hashlib.sha256(contents(archive, "packed-base.patch")).hexdigest() ==
                identity["packed_patch_sha256"], "packed patch hash")
        for line in contents(archive, "candidate-source.sha256").decode().splitlines():
            digest, name = line.split()
            require(hashlib.sha256(contents(archive, f"reproduction/source/{name}")).hexdigest() == digest,
                    f"candidate source {name}")
        all_orders = set(itertools.permutations(plan["probes"]))
        require(len(plan["orders"]) == len(all_orders) == plan["sampling"]["outer_rounds"] and
                {tuple(order) for order in plan["orders"]} == all_orders, "order balance")
        frozen = contents(archive, "reproduction/native-frozen.json")
        require(hashlib.sha256(frozen).hexdigest() == plan["manifest_sha256"], "manifest hash")
        manifest = json.loads(frozen)
        trial, trial_path = contents(archive, "candidate-probe.sha256").decode().split()
        packed = "d6a3e2c8cae609014a1aec7c5a08c0c1cdb05245926435d54823438310ad5723"
        require(plan["probes"]["local_reps"] == trial_path and plan["watch"][trial_path] == trial
                and plan["watch"][plan["probes"]["packed"]] == packed, "packed and candidate probe identities")
        codegen = read_json(archive, "codegen.json")
        require(codegen["packed"]["probe_sha256"] == packed and codegen["packed"]["bytes"] == 2920 and
                codegen["local_reps"]["probe_sha256"] == trial and codegen["local_reps"]["bytes"] == 5724,
                "generated kernel identities and sizes")
        for role in ("packed", "local_reps"):
            require(hashlib.sha256(contents(archive, f"{role}.asm")).hexdigest() ==
                    codegen[role]["asm_sha256"], "generated kernel assembly")
        require(contents(archive, "coverage/observe.exit").strip() == b"0", "route observer exit")
        routes = read_json(archive, "coverage/result.json")
        for label, expected in (("zstd_nci_65536_19_cold", 2), ("zstd_nci_65536_19_prepared", 3),
                                ("zstd_xml_65536_19_cold", 0)):
            receipt = read_json(archive, f"coverage/{label}.json")
            require(receipt["exit_code"] == 0 and receipt["probe_sha256"] == trial and
                    f"medium_calls={expected}" in receipt["stdout"] and routes[label] == expected,
                    "actual Medium route")
        tasks = {task_id(task): task for task in manifest["tasks"]}
        require(len(tasks) == 144, "correctness workload set")
        for name, task in tasks.items():
            record = read_json(archive, f"public-api/{name}.json")
            probe = plan["probes"]["local_reps"]
            require(record["exit_code"] == 0 and record["argv"][:4] == ["taskset", "-c", "7", probe],
                    "public correctness process")
            stdout = record["stdout"]
            require(hashlib.sha256(stdout.encode()).hexdigest() == record["stdout_sha256"] and
                    json.loads(stdout) == record["probe"], "public output receipt")
            config = manifest["config"] | {"cpu": 7, "rounds": 2, "warmup": 0}
            validate_report(record["probe"], task | {"iterations": 1},
                            manifest | {"config": config, "probe_sha256": plan["watch"][probe]},
                            verify_files=False)
        result = read_json(archive, "combined/result.json")
        require(result == json.loads((ROOT / "result.json").read_text()) and result["complete"], "summary and completion")
        gate = plan["sampling"]
        target_strata = {key: [] for key in plan["contrasts"]}
        results = {}
        windows = 0
        for name in plan["targets"] + plan["controls"]:
            row = result["rows"][name]
            epochs = [{"directory": "screen", **original["rows"][name]}]
            if original["rows"][name]["selected"] is None:
                require(name in second["rows"], "missing supplement")
                epochs.append({"directory": "screen-epoch2", **second["rows"][name]})
            require(row["epochs"] == epochs, "combined epochs differ")
            found = False
            for epoch in epochs:
                attempts = epoch["attempts"]
                windows += len(attempts)
                require([item["cpu"] for item in attempts] == gate["cpu_choices"][:len(attempts)], "attempt order")
                for attempt in attempts:
                    actual, strata = replay_window(archive, manifest, plan, tasks[name], name,
                                                   attempt["cpu"], epoch["directory"])
                    require(actual == attempt, "window receipt differs")
                    if actual["sibling_busy"] <= gate["sibling_busy_max"]:
                        require(not found and actual == attempts[-1] == epoch["selected"] == row["selected"]
                                and epoch == epochs[-1], "first eligible window")
                        found = True
                        results[name] = actual["ratios"]
                        if name in plan["targets"]:
                            for key in plan["contrasts"]:
                                target_strata[key].extend(strata[key])
                        break
                else:
                    require(epoch["selected"] is None and len(attempts) == len(gate["cpu_choices"]),
                            "exhausted unqualified epoch")
            require(found, f"{name} lacks a qualified window")
        for key in plan["contrasts"]:
            ratios = {name: values[key] for name, values in results.items()}
            gm = geomean(ratios[name] for name in plan["targets"])
            low, high = confidence(target_strata[key], gate["resamples"])
            control = geomean(ratios[name] for name in plan["controls"])
            advance = (key.endswith("_over_current") and gm >= 1.03 and low > 1 and
                       min(ratios[name] for name in plan["targets"]) >= 1.20 and min(ratios.values()) >= .98)
            expected = {"target_geomean": gm, "target_ci95": [low, high], "control_geomean": control,
                        "can_advance": advance}
            require(result["contrasts"][key] == expected, f"aggregate {key}")
        print(json.dumps({"windows": windows, "public_rows": len(tasks),
                          "children": windows * len(plan["orders"]) * len(plan["probes"]) * gate["children_per_side"],
                          "contrasts": result["contrasts"]}))


if __name__ == "__main__":
    main()
