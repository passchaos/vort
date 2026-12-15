"""Replay the three-way Wide pipeline screen from original reports."""
import hashlib
import itertools
import json
from pathlib import Path
import re
import sys
import tarfile

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT.parent / "zstd-pointer-reservoir-20261215"))
from replay import confidence, geomean, least_delayed_child, read_json, require, task_id, validate_report


def contents(archive, name):
    with archive.extractfile(name) as source:
        return source.read()


def verify_layout(archive, layout, plan):
    require(layout["symbol_layout_equal"], "symbol layout receipt")
    functions = []
    for name in ("prefetch", "nop"):
        disassembly = contents(archive, f"{name}.asm").decode()
        functions.append({int(address, 16): bytes.fromhex(raw) for address, raw in
                          re.findall(r"^\s*([a-f0-9]+):\s+((?:[a-f0-9]{2}\s+)+)", disassembly, re.M)})
        item = layout[name]
        require(item["sha256"] == plan["watch"][item["path"]], f"{name} executable fingerprint")
    original, control = functions
    address = int(layout["address"], 16)
    require(original[address] == bytes.fromhex(layout["instruction"]) and
            control[address] == bytes.fromhex(layout["same_length_nop"]), "prefetch and nop bytes")
    require(len(original[address]) == len(control[address]) and
            original.keys() == control.keys() and
            [ip for ip in original if original[ip] != control[ip]] == [address], "one equal-length instruction change")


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
        triples.append({"order": order, "selected": selected, "ratios": ratios})
    require(triples == report["triples"], "selected triples mismatch")
    delta = [b - a for a, b in zip(report["before"], report["after"], strict=True)]
    require(len(delta) == 8 and min(delta) >= 0 and sum(delta) > 0, "invalid SMT ticks")
    sibling_busy = sum(delta[:3] + delta[5:]) / sum(delta)
    ratios = {key: geomean(triple["ratios"][key] for triple in triples) for key in plan["contrasts"]}
    require(ratios == report["ratios"] and sibling_busy == report["sibling_busy"], "window result differs")
    return {"cpu": cpu, "sibling_busy": sibling_busy, "ratios": ratios}, strata


def main():
    with tarfile.open(ROOT / "raw.tar.xz", "r:xz") as archive:
        for stage in ("contracts", "probe-build", "public-api/check", "screen/run"):
            require(contents(archive, f"{stage}.exit").strip() == b"0", f"{stage} terminal state")
        plan = read_json(archive, "screen/plan.json")
        all_orders = set(itertools.permutations(plan["probes"]))
        require(len(plan["orders"]) == len(all_orders) == plan["sampling"]["outer_rounds"] and
                {tuple(order) for order in plan["orders"]} == all_orders, "order balance")
        frozen = contents(archive, "reproduction/native-frozen.json")
        require(hashlib.sha256(frozen).hexdigest() == plan["manifest_sha256"], "manifest hash")
        manifest = json.loads(frozen)
        verify_layout(archive, read_json(archive, "layout.json"), plan)
        tasks = {task_id(task): task for task in manifest["tasks"]}
        result = read_json(archive, "screen/result.json")
        require(result == json.loads((ROOT / "result.json").read_text()) and result["complete"], "summary and completion")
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
                raise ValueError(f"{name} lacks a qualified window")
        for key in plan["contrasts"]:
            ratios = {name: values[key] for name, values in results.items()}
            gm = geomean(ratios[name] for name in plan["targets"])
            low, high = confidence(target_strata[key], gate["resamples"])
            control = geomean(ratios[name] for name in plan["controls"])
            advance = (key.endswith("_over_current") and gm >= 1.03 and low > 1 and
                       min(ratios[name] for name in plan["targets"][:2]) >= 1.20 and min(ratios.values()) >= .98)
            expected = {"target_geomean": gm, "target_ci95": [low, high], "control_geomean": control,
                        "can_advance": advance}
            require(result["contrasts"][key] == expected, f"aggregate {key}")
        print(json.dumps({"windows": windows,
                          "children": windows * len(plan["orders"]) * len(plan["probes"]) * gate["children_per_side"],
                          "contrasts": result["contrasts"]}))


if __name__ == "__main__":
    main()
