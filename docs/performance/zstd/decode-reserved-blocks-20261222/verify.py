#!/usr/bin/env python3
"""Verify recorded observations from observations.tar.xz or a raw results directory."""
import argparse
import hashlib
import json
import math
import random
import re
import statistics as stats
import tarfile
from collections import defaultdict
from itertools import product
from pathlib import Path


FILES = {
    "paired/plan.json", "paired/raw.jsonl", "paired/summary.json",
    "memory/raw.jsonl", "holdout/memory/raw.jsonl", "small/memory/raw.jsonl",
    "stack-watermarks.json", "holdout/stack-watermarks.json", "small/stack-watermarks.json",
    "members.json", "contracts/results.json",
}
RESUME_PLAN = "paired/resume-plan.json"
ROLES = ("B", "C", "ref")
BIG_ROWS = {f"{kind}-{size}-L{level}" for kind, size, level in product(
    ("single", "concat", "no-fcs"), (65536, 1048576), (3, 19))}
SMALL_ROWS = {f"{kind}-{size}-L3" for kind, size in product(
    ("single", "concat", "no-fcs"), (256, 4096))}


def check(condition, context):
    if not condition:
        raise ValueError(f"invalid evidence: {context}")


def read_files(source):
    if source.is_dir():
        raw = {name: (source / name).read_bytes() for name in FILES}
        if (source / RESUME_PLAN).exists():
            raw[RESUME_PLAN] = (source / RESUME_PLAN).read_bytes()
    else:
        raw = {}
        with tarfile.open(source, "r|*") as archive:
            for entry in archive:
                name = Path(entry.name).as_posix()
                if name in FILES or name == RESUME_PLAN:
                    check(name not in raw and entry.isfile(), name)
                    raw[name] = archive.extractfile(entry).read()
        check(FILES <= raw.keys(), f"missing {FILES - raw.keys()}")
    if RESUME_PLAN in raw:
        resume = json.loads(raw[RESUME_PLAN])
        if "original_plan_sha256" in resume:
            check(hashlib.sha256(raw["paired/plan.json"]).hexdigest() == resume["original_plan_sha256"],
                  "original sampling plan hash")
        lines = raw["paired/raw.jsonl"].splitlines(keepends=True)
        original = resume["original_records"]
        check(type(original) is int and 0 < original < len(lines), "invalid completion boundary")
        digest = hashlib.sha256(b"".join(lines[:original])).hexdigest()
        check(digest == resume["original_raw_sha256"],
              "completion log must extend the recorded original byte prefix")
    return {name: list(map(json.loads, data.splitlines())) if name.endswith(".jsonl")
            else json.loads(data) for name, data in raw.items()}


def distribution(values):
    rng = random.Random(20261222)
    bootstrap = sorted(stats.geometric_mean(rng.choices(values, k=len(values))) for _ in range(4000))
    return {"ratios": values, "gm": stats.geometric_mean(values), "ci95": [bootstrap[100], bootstrap[3899]]}


def compare_metrics(name, expected, saved):
    check(expected.keys() == saved.keys(), name)
    for field, result in expected.items():
        recorded = saved[field]
        if not isinstance(result, list):
            result, recorded = [result], [recorded]
        check(len(result) == len(recorded) and all(math.isclose(a, b, rel_tol=1e-12)
              for a, b in zip(result, recorded)), f"{name} {field}")


def verify_timing(plan, raw, summary, resume=None):
    rows = plan["rows"]
    keys = {f"{dataset}/{row}" for dataset, row in product(("primary", "held-out"), BIG_ROWS)}
    keys.update(f"small/{row}" for row in SMALL_ROWS)
    check(rows.keys() == keys == summary["rows"].keys(), "30 performance rows")
    limits = {"maximum_sibling_busy": .01, "child_cpu_wall": .95, "maximum_batch_spread": 1.20}
    check(plan["physical_filter"] == limits, "physical filter")
    cores = plan["cores"]
    check(isinstance(cores, list) and len(cores) == 2 and
          all(type(c) is int and c >= 0 for c in cores) and cores[0] != cores[1], "sampling CPU pair")
    cpu, sibling = cores
    if "sibling_cpu" in plan:
        check(type(plan["sibling_cpu"]) is int and plan["sibling_cpu"] == sibling, "plan sibling CPU")
    labeled = "sibling_cpu" in plan or any("sibling_cpu" in r for r in raw)
    check((plan["rounds"], plan["attempts_per_slot"], plan["controls_min"], plan["targets_min"])
          == (8, 64, .98, 1.2), "plan thresholds")
    check(not summary["incomplete"] and not summary["control_below_floor"], "incomplete rows or control failures")
    for name, meta in rows.items():
        dataset, row = name.split("/")
        size = int(row.split("-")[-2]) * (1 if row.startswith("single-") else 2)
        group = ("sized-concat" if dataset != "small" and row.startswith("concat-") else
                 "unknown-large" if dataset != "small" and row.startswith("no-fcs-1048576-") else "control")
        n = min(8192, (4 << 20) // size)
        check(meta["group"] == group and meta["iters"] == n and meta["mix"] % n == 0 and
              size <= meta["mix"] // n <= size + 510, name)
        check(all(re.fullmatch(r"[0-9a-f]{64}", meta[k]) for k in ("plain_sha256", "wire_sha256")), name)

    attempts = defaultdict(int)
    accepted = {}
    row_indices = {row: i for i, row in enumerate(rows)}
    all_slots = set(product(rows, range(8)))
    extensions = {}
    if resume is not None:
        for entry in resume["slots"]:
            slot = entry["row"], entry["round"]
            previous, additional = entry["previous_attempts"], entry["additional_limit"]
            check(type(entry["round"]) is int and slot in all_slots and slot not in extensions and
                  type(previous) is int and 0 <= previous <= plan["attempts_per_slot"] and
                  type(additional) is int and additional > 0, (slot, "completion plan"))
            extensions[slot] = (previous, previous + additional)
        check(extensions, "empty completion plan")
    for index, record in enumerate(raw):
        key, round_no = slot = record["row"], record["round"]
        meta = rows[key]
        limit = plan["attempts_per_slot"]
        if resume is not None and index >= resume["original_records"]:
            if index == resume["original_records"]:
                check(all_slots - accepted.keys() == extensions.keys(), "unexpected open slots at completion boundary")
                for pending, (previous, _) in extensions.items():
                    check(attempts[pending] == previous, (pending, "original attempts"))
            check(slot in extensions and record.get("phase") == "completion", (slot, "completion phase"))
            limit = extensions[slot][1]
        else:
            check("phase" not in record, (slot, "unexpected phase"))
        attempts[slot] += 1
        check(0 <= round_no < 8 and slot not in accepted and
              record["attempt"] == attempts[slot] <= limit, slot)
        variant = (round_no + row_indices[key]) % 12
        cmd = record["command"]
        check(record["load_order"] == variant and cmd[:3] == ["taskset", "-c", str(cpu)] and
              [Path(p).name for p in cmd[3:7]] == ["triplet", "base.so", "candidate.so", "libzstd.so.1.6.0"]
              and cmd[7:] == [meta["plain"], meta["wire"], str(meta["iters"]), str(variant)], slot)
        if labeled:
            check(type(record.get("sibling_cpu")) is int and record["sibling_cpu"] == sibling, (slot, "sibling CPU"))
        samples = record["samples"]
        check(len(samples) == 8, slot)
        for i, s in enumerate(samples):
            check(s["batch"] == i and s["warmup"] is (i < 2) and s["order"] == (variant + i) % 6 and
                  s["mix"] == meta["mix"] and all(s[role] > 0 for role in ROLES), (slot, i))
        measured = samples[2:]
        spread = max(max(s[r] for s in measured) / min(s[r] for s in measured) for r in ROLES)
        ticks = record["sibling_ticks"]
        check(len(ticks) == 8 and all(t >= 0 for t in ticks) and record["elapsed_ns"] > 0, slot)
        total = sum(ticks)
        busy = 1 - (ticks[3] + ticks[4]) / total if total else None
        check(busy == record["sibling_busy"] and math.isclose(spread, record["spread"]), slot)
        good = busy is not None and busy <= .01 and record["cpu_fraction"] >= .95 and spread <= 1.20
        check(good is record["accepted"], (slot, "admission"))
        if good:
            window = {r: stats.median(s[r] / meta["iters"] for s in measured) for r in ROLES}
            window["ratio"] = stats.median(s["B"] / s["C"] for s in measured)
            window["over_ref"] = stats.median(s["ref"] / s["C"] for s in measured)
            accepted[slot] = window
    check(accepted.keys() == all_slots, "240 complete paired windows")
    for key, meta in rows.items():
        windows = [accepted[key, i] for i in range(8)]
        result = distribution([w["ratio"] for w in windows])
        result.update({r: stats.median(w[r] for w in windows) for r in (*ROLES, "over_ref")})
        compare_metrics(key, result, summary["rows"][key])
        check(result["gm"] >= (.98 if meta["group"] == "control" else 1.20), key)
    groups = {"sized-concat", "unknown-large", "control"}
    check(groups == summary["groups"].keys(), "group coverage")
    print(f"{len(rows)} rows, {len(accepted)} accepted / {len(raw)} attempted child windows")
    for group in sorted(groups):
        members = [r for r in rows if rows[r]["group"] == group]
        result = distribution([stats.geometric_mean(accepted[r, i]["ratio"] for r in members) for i in range(8)])
        compare_metrics(group, result, summary["groups"][group])
        if group != "control":
            check(result["ci95"][0] > 1, group)
        low, high = result["ci95"]
        print(f"{group}: {len(members)} rows, {result['gm']:.6f}x, 95% CI [{low:.6f}, {high:.6f}]")


def verify_memory(records):
    stack_growth = []
    for prefix, rows in (("", BIG_ROWS), ("holdout/", BIG_ROWS), ("small/", SMALL_ROWS)):
        filename = prefix + "memory/raw.jsonl"
        observations = {}
        for r in records[filename]:
            key = r["row"], r["side"]
            check(key not in observations and r["code"] == 0 and not r["stderr"], (filename, key))
            samples = r["samples"]
            check([s["side"] for s in samples] == ["vort", "reference"], key)
            for s in samples:
                check(s["end_live_bytes"] == 0 and s["peak_usable_bytes"] > 0 and
                      s["malloc_calloc"] == s["free"] > 0 and s["realloc"] >= 0, key)
            observations[key] = samples
        check(observations.keys() == set(product(rows, ("B", "C"))), filename)
        for row in rows:
            check(observations[row, "B"] == observations[row, "C"], (filename, row))

        filename = prefix + "stack-watermarks.json"
        peaks = {}
        for r in records[filename]:
            key = r["row"], r["role"]
            samples = r["raw"]
            check(key not in peaks and len(samples) == 4 and {(s["decode"], s["paint"]) for s in samples} ==
                  set(product((0, 1), (0xa5, 0x5a))), (filename, key))
            for decode, field in ((0, "thread_baseline"), (1, "high_bytes")):
                check(max(s["high_bytes"] for s in samples if s["decode"] == decode) == r[field], (filename, key))
            check(0 < r["thread_baseline"] <= r["high_bytes"] < 4 << 20, (filename, key))
            peaks[key] = r["high_bytes"]
        check(peaks.keys() == set(product(rows, ("base", "candidate"))), filename)
        for row in sorted(rows):
            baseline, candidate = peaks[row, "base"], peaks[row, "candidate"]
            if candidate > baseline:
                stack_growth.append(f"{prefix or 'primary/'}{row} {baseline} -> {candidate} bytes")
    check(not stack_growth, f"stack growth: {', '.join(stack_growth)}")


def verify_members(rows):
    members = "dickens mozilla mr nci ooffice osdb reymont samba sao webster x-ray xml".split()
    shapes = "single-known single-unknown concat-known concat-unknown known-unknown unknown-known".split()
    indexed = {(r["member"], r["size"], r["level"], r["shape"]): r for r in rows}
    check(len(rows) == 432 and indexed.keys() == set(product(members, ("65536", "1048576", "full"),
          ("3", "19"), shapes)), "member/size/level/shape coverage")
    for (member, size, level, shape), r in indexed.items():
        single = indexed[member, size, level, "single-known"]
        count = 1 if shape.startswith("single") else 2
        check((size == "full" or single["plain_bytes"] == int(size)) and r["plain_bytes"] ==
              count * single["plain_bytes"] and r["wire_bytes"] > 0, (member, shape))
        same_plain = indexed[member, size, "3", "single-known" if count == 1 else "concat-known"]
        check(r["plain_sha256"] == same_plain["plain_sha256"] and
              all(re.fullmatch(r"[0-9a-f]{64}", r[f]) for f in ("plain_sha256", "wire_sha256")), (member, shape))
        if count == 2:
            parts = shape.split("-")
            if parts[0] == "concat":
                parts = [parts[1]] * 2
            encoded = sum(indexed[member, size, level, "single-" + part]["wire_bytes"] for part in parts)
            check(r["wire_bytes"] == encoded + 11, (member, shape, "skippable separator"))
    check(len({r["wire_sha256"] for r in rows}) == 432, "distinct member wires")


def verify_contracts(rows):
    maximum = 2**64 - 1
    tags = {"valid": "success", "trailing-partial-magic": "TruncatedFrame", "trailing-short-skippable": "TruncatedFrame",
            "trailing-unknown-magic": "InvalidMagic", "incomplete-member-header": "TruncatedFrame",
            "incomplete-payload": "TruncatedFrame"}
    sized_tags = {"declared-size-+1": "SizeMismatch", "declared-size--1": "SizeMismatch",
                  "partial-checksum": "TruncatedFrame", "unequal-checksum": "ChecksumMismatch"}
    cases = {(row, case): tag for row in BIG_ROWS for case, tag in tags.items()}
    for row in BIG_ROWS:
        if not row.startswith("no-fcs"):
            cases.update({(row, case): tag for case, tag in sized_tags.items()})
            if "-65536-" in row:
                cases[row, "declared-size--1"] = "CorruptFrame"
    frontiers = defaultdict(dict)
    digests = defaultdict(set)
    for r in rows:
        case = r["fixture"], r["case"]
        out = r["outcome"]
        frontier = frontiers[case, r["fail_resize"]]
        check(r["fail_at"] not in frontier and out["allocations"] == out["deallocations"] and
              out["allocated_bytes"] == out["freed_bytes"], case)
        digests[case].add(r["wire_sha256"])
        frontier[r["fail_at"]] = out
    check(len(rows) == 1168 and frontiers.keys() == set(product(cases, (maximum, 0, 1))), "failure coverage")
    for (case, resize), frontier in frontiers.items():
        natural = frontier[maximum]
        n = natural["allocations"]
        check(natural["tag"] == cases[case] and frontier.keys() == {maximum, *range(n + 1)}, (case, resize))
        check(len(digests[case]) == 1 and re.fullmatch(r"[0-9a-f]{64}", next(iter(digests[case]))), case)
        for failed_at, out in frontier.items():
            if failed_at < n:
                check(out["tag"] == "OutOfMemory" and out["failed"] == 1 and
                      out["allocations"] == failed_at, (case, failed_at))
            else:
                check(out == natural and out["failed"] == 0, (case, failed_at))
            if out["tag"] == "success":
                size = int(case[0].split("-")[-2]) * (1 if case[0].startswith("single-") else 2)
                check(out["length"] == size and out["xxh64"] == frontiers[case, maximum][maximum]["xxh64"], case)
            else:
                check(out["length"] == out["xxh64"] == 0, case)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, nargs="?", default=Path(__file__).with_name("observations.tar.xz"))
    data = read_files(parser.parse_args().source)
    verify_timing(data["paired/plan.json"], data["paired/raw.jsonl"], data["paired/summary.json"], data.get(RESUME_PLAN))
    verify_memory(data)
    verify_members(data["members.json"])
    verify_contracts(data["contracts/results.json"])
    print("Verified identical heaps and non-increasing stack peaks for all 30 rows, "
          "432 member cases and 1168 allocation observations.")
