"""Replay the packed Medium scalar-repeat screen and generated kernel identities."""
import hashlib
import itertools
import json
from pathlib import Path
import sys
import tarfile

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT.parent / "zstd-pointer-reservoir-20261215"))
from replay import confidence, geomean, least_delayed_child, read_json, require, task_id, validate_report


def contents(archive, name):
    with archive.extractfile(name) as source:
        return source.read()


def replay_window(archive, manifest, plan, task, name, cpu):
    prefix = f"screen/{name}-{cpu}"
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
        require(plan["probes"]["scalar_reps"] == trial_path and plan["watch"][trial_path] == trial
                and plan["watch"][plan["probes"]["packed"]] == packed, "packed and candidate probe identities")
        require(contents(archive, "scalar-x86.exit").strip() == b"0", "narrow target differential exit")
        codegen = read_json(archive, "codegen.json")
        require(codegen["packed"]["probe_sha256"] == packed and codegen["packed"]["bytes"] == 2920 and
                codegen["scalar_reps"]["probe_sha256"] == trial and codegen["scalar_reps"]["bytes"] == 3224,
                "generated kernel identities and sizes")
        for role in ("packed", "scalar_reps"):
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
        require(contents(archive, "next-audit/census.exit").strip() == b"0", "tree census terminal exit")
        census = read_json(archive, "next-audit/census.json")
        require(json.loads(contents(archive, "next-audit/census.stdout")) == census, "tree census stdout")
        expected_trees = [("sao-full-L3", 306, 15816, "ec78b8b8e9b0beb9c61083f508f10a193555e99fc77e87b137434892eb47d9f8"),
                          ("x-ray-65536-L3", 1, 51, "9db495a71155b2dcf84e32ca2f084bbd0d577f2079f9c70abddac11c63cba013"),
                          ("nci-65536-L19", 1, 33, "05ecd96dfb0067880698eacef78176eae7ee1da9ccfb16ea0729c9fb584b71ec")]
        require(len(census) == len(expected_trees), "census workload set")
        for item, (key, count, size, digest) in zip(census, expected_trees, strict=True):
            report = read_json(archive, f"next-audit/reports/{key}-prepared/report.json")
            descriptions = [bytes.fromhex(d["description_hex"]) for d in item["descriptions"]]
            require(item["key"] == key and item["encoded_sha256"] == report["encoded_sha256"] == digest and
                    item["count"] == len(descriptions) == count and item["unique"] == len(set(descriptions)) == count and
                    item["bytes"] == sum(map(len, descriptions)) == size, "tree identities and sizes")
            slots, next_slot, passes = [None] * 4, 0, []
            for _ in range(2):
                hits = misses = 0
                for desc in descriptions:
                    if desc in slots:
                        hits += 1
                    else:
                        slots[next_slot] = desc
                        next_slot = (next_slot + 1) % 4
                        misses += 1
                passes.append({"hits": hits, "misses": misses})
            require(passes == item["passes"] and passes[0] == {"hits": 0, "misses": count} and
                    passes[1] == ({"hits": 0, "misses": count} if count == 306 else {"hits": count, "misses": 0}),
                    "FIFO census reconstruction")
        tasks = {task_id(task): task for task in manifest["tasks"]}
        require(len(tasks) == 144, "correctness workload set")
        for name, task in tasks.items():
            record = read_json(archive, f"public-api/{name}.json")
            probe = plan["probes"]["scalar_reps"]
            require(record["exit_code"] == 0 and record["argv"][:4] == ["taskset", "-c", "7", probe],
                    "public correctness process")
            stdout = record["stdout"]
            require(hashlib.sha256(stdout.encode()).hexdigest() == record["stdout_sha256"] and
                    json.loads(stdout) == record["probe"], "public output receipt")
            config = manifest["config"] | {"cpu": 7, "rounds": 2, "warmup": 0}
            validate_report(record["probe"], task | {"iterations": 1},
                            manifest | {"config": config, "probe_sha256": plan["watch"][probe]},
                            verify_files=False)
        result = read_json(archive, "screen/result.json")
        require(result == json.loads((ROOT / "result.json").read_text()), "summary receipt")
        require(contents(archive, "screen/run.exit").strip() == (b"0" if result["complete"] else b"2"), "screen terminal exit")
        gate = plan["sampling"]
        target_strata = {key: [] for key in plan["contrasts"]}
        results = {}
        windows = 0
        for name in plan["targets"] + plan["controls"]:
            row = result["rows"][name]
            attempts = row["attempts"]
            windows += len(attempts)
            require([item["cpu"] for item in attempts] == gate["cpu_choices"][:len(attempts)], "attempt order")
            for attempt in attempts:
                actual, strata = replay_window(archive, manifest, plan, tasks[name], name, attempt["cpu"])
                require(actual == attempt, "window receipt differs")
                if actual["sibling_busy"] <= gate["sibling_busy_max"]:
                    require(actual == attempts[-1] == row["selected"], "first eligible window")
                    results[name] = actual["ratios"]
                    if name in plan["targets"]:
                        for key in plan["contrasts"]:
                            target_strata[key].extend(strata[key])
                    break
            else:
                require(row["selected"] is None and len(attempts) == len(gate["cpu_choices"]), "exhausted unqualified row")
        require(all(name in results for name in plan["targets"]), "qualified target pair required")
        complete = all(name in results for name in plan["targets"] + plan["controls"])
        require(result["complete"] == complete, "qualification completion")
        contrasts = {}
        for key in plan["contrasts"]:
            ratios = {name: values[key] for name, values in results.items()}
            gm = geomean(ratios[name] for name in plan["targets"])
            low, high = confidence(target_strata[key], gate["resamples"])
            control = geomean(ratios[name] for name in plan["controls"]) if complete else None
            advance = (complete and key.endswith("_over_current") and gm >= 1.03 and low > 1 and
                       min(ratios[name] for name in plan["targets"]) >= 1.20 and min(ratios.values()) >= .98)
            expected = {"target_geomean": gm, "target_ci95": [low, high], "control_geomean": control,
                        "can_advance": advance}
            if complete:
                require(result["contrasts"][key] == expected, f"aggregate {key}")
            else:
                require(not result["contrasts"], "incomplete producer has no aggregate")
            contrasts[key] = expected
        rejected_target = any(results[name]["scalar_reps_over_current"] < 1.20 for name in plan["targets"])
        print(json.dumps({"windows": windows, "public_rows": len(tasks),
                          "children": windows * len(plan["orders"]) * len(plan["probes"]) * gate["children_per_side"],
                          "performance_complete": complete, "qualified_rows": list(results),
                          "decision": "REJECT_TARGET_GAIN" if rejected_target else "CONTINUE_GATES",
                          "contrasts": contrasts}))



if __name__ == "__main__":
    main()
