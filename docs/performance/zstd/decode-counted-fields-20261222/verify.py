"""Recompute the qualified throughput results and check the retained heap traces."""
import hashlib
import json
import math
import statistics
import tarfile
from pathlib import Path

root = Path(__file__).resolve().parent


def verify_stage(archive, stage):
    def data(path):
        return archive.extractfile(f"{stage}/{path}").read()

    def reports(path):
        return [json.loads(line) for line in data(path).splitlines()]

    plan = json.loads(data("guarded/plan.json"))
    summary = json.loads(data("guarded/summary.json"))
    pilot = json.loads(data("campaign/plan.json"))
    assert plan["hashes"] == pilot["identities"]
    for key, path in (("measure_script", "measure.py"), ("patch", "candidate.patch"),
                      ("fixtures", "fixtures/fixtures.json")):
        assert hashlib.sha256(data(path)).hexdigest() == plan["hashes"][key]
    assert hashlib.sha256(data("guarded.py")).hexdigest() == plan["script_sha256"]
    assert len(plan["rows"]) == 12 and len(plan["target_rows"]) == 4
    assert summary["complete"] and not summary["controls_below_0_98"]
    assert len(reports("campaign/raw.jsonl")) == 192

    accepted = {row: [] for row in plan["rows"]}
    guarded = reports("guarded/raw.jsonl")
    for index, child in enumerate(guarded):
        assert child["exit_code"] == 0 and child["child"] == index
        samples = child["samples"]
        assert len(samples) == plan["rounds"] + plan["warmup"]
        for i, batch in enumerate(samples):
            assert batch["first"] == ("vort", "reference")[i % 2]
            assert batch["warmup"] == (i < plan["warmup"])
            assert min(batch["vort_ns"], batch["ref_ns"]) > 0
        timed = samples[plan["warmup"]:]
        spread = max(max(s[key] for s in timed) / min(s[key] for s in timed)
                     for key in ("vort_ns", "ref_ns"))
        ticks = child["cpu_ticks"][f"cpu{plan['sibling']}"]
        busy = 1 - (ticks[3] + ticks[4]) / sum(ticks) if sum(ticks) else None
        good = (busy is not None and busy <= plan["max_sibling_busy"]
                and child["child_cpu_fraction"] >= plan["min_child_cpu_fraction"]
                and spread <= plan["max_each_side_timed_batch_ratio"])
        assert good == child["qualified"]
        if good:
            accepted[child["row"]].append((child["side"], statistics.median(s["vort_ns"] for s in timed)))
    target = []
    for row, children in accepted.items():
        assert "".join(side for side, _ in children) == "".join(plan["visits"])
        ratios = []
        for i in range(0, len(children), 2):
            pair = dict(children[i:i + 2])
            ratios.append(pair["B"] / pair["C"])
        speedup = statistics.geometric_mean(ratios)
        assert math.isclose(speedup, summary["rows"][row]["direct"]["geomean"])
        if row in plan["target_rows"]:
            target.extend(ratios)
        else:
            assert speedup >= 0.98
    gm = statistics.geometric_mean(target)
    assert math.isclose(gm, summary["target"]["direct"]["geomean"])

    memory = reports("memory/raw.jsonl")
    assert len(memory) == 24
    for row in plan["rows"]:
        both = {r["side"]: r["samples"] for r in memory if r["row"] == row and r["code"] == 0}
        assert both["B"] == both["C"] and all(s["end_live_bytes"] == 0 for s in both["C"])
    print(f"{stage}  {gm:.5f}x over baseline, 12 qualified rows, {len(guarded)} attempts")


with tarfile.open(root / "measurements.tar.xz", "r:xz") as archive:
    for stage in ("pilot", "main"):
        verify_stage(archive, stage)
    oracle = json.load(archive.extractfile("main/oracle.json"))
    assert len({(r["member"], r["size"], r["level"], r["shape"]) for r in oracle}) == 144
    assert {r["shape"] for r in oracle} == {"frozen", "no-fcs"}
    print("144 full-output and input-identity observations")
