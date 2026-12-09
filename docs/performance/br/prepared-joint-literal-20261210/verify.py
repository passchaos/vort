#!/usr/bin/env python3
"""Verify the retained campaign without rebuilding binaries or rerunning timings."""
import argparse, copy, json, lzma, math, runpy, statistics
from pathlib import Path
from types import SimpleNamespace
from urllib.parse import quote

HERE = Path(__file__).resolve().parent
RUN = runpy.run_path(str(HERE / "run.py"))
need, digest = RUN["require"], RUN["digest"]
key = lambda row: (row["name"], row["size"], row["quality"])
pair_key = lambda pair: tuple(pair["artifacts"][role] for role in ("baseline", "candidate"))


def ledger(record):
    summary, events = record["summary"], record["ledger"]
    live = peak = allocated = freed = 0
    counts = {operation: 0 for operation in ("allocate", "resize", "remap", "free")}
    for event in events:
        op, previous, requested = event["operation"], event["previous_bytes"], event["requested_bytes"]
        need(op in counts and min(previous, requested) >= 0 and event["live_before"] == live, "ledger chain")
        need((op != "allocate" or previous == 0) and (op != "free" or requested == 0 and event["succeeded"]), "ledger operation")
        counts[op] += 1
        delta = requested - previous if event["succeeded"] else 0
        allocated += max(delta, 0)
        freed += max(-delta, 0)
        live += delta
        if live > peak:
            peak_event = (op, event["live_before"], requested)
        peak = max(peak, live)
        need(live >= 0 and (event["live_after"], event["peak_after"]) == (live, peak), "ledger totals")
    need(live == summary["live_after_caller_free"] == 0 and peak == summary["peak_requested_bytes"], "heap cleanup/peak")
    need((allocated, freed) == (summary["allocated_bytes"], summary["freed_bytes"]) and allocated == freed, "heap accounting")
    need(peak_event == tuple(summary[k] for k in ("peak_operation", "peak_before", "peak_request")), "peak event")
    for op, field in zip(counts, ("alloc_attempts", "resize_attempts", "remap_attempts", "free_calls")):
        need(counts[op] == summary[field], "ledger operation count")
    for op in ("resize", "remap"):
        need(sum(e["operation"] == op and e["succeeded"] for e in events) == summary["successful_" + op + "s"], "growth count")
    need(summary["memory_profile"] == dict(available=True, peak_requested_bytes=peak, live_requested_bytes=0,
                                          limit=summary["limit"]), "memory profile totals")
    need(summary["limit"] is None or peak <= summary["limit"], "heap cap exceeded")


def resources(raw, reported, fixtures):
    need(set(raw) == {"baseline", "candidate"} and len(reported["rows"]) == 4, "resource coverage")
    contracts = set("roundtrip_verified ordinary_profile_ledgers_equal uncapped_exact_ledgers_equal exact_peak_succeeded peak_minus_one_failed profile_live_after_budget_end_zero caller_free_live_zero".split())
    for role, data in raw.items():
        need(data["quality"] == reported["quality"] == 11 and data["window_bits"] == reported["window_bits"] == 16
             and data["force_moving_growth"] and data["mode"] == "generic", "resource policy")
        need(len(data["rows"]) == 4 and [r["path"] for r in data["rows"]] == [r["path"] for r in reported["rows"]], "resource rows")
        for row, report in zip(data["rows"], reported["rows"]):
            need(row["input_sha256"] == report["input_sha256"] == fixtures[row["path"]]["sha256"]
                 and row["input_bytes"] == fixtures[row["path"]]["bytes"], "resource input")
            passes, fields = row["passes"], report[role]
            need(len(passes) == 6 and set(fields["contracts"]) == contracts and all(row[k] is v is True for k, v in fields["contracts"].items()), "resource contracts")
            peak = passes[0]["summary"]["peak_requested_bytes"]
            for index, record in enumerate(passes):
                ledger(record)
                s = record["summary"]
                need(s["kind"] == ("profile" if index % 2 else "ordinary") and s["limit"] == (None, peak, peak - 1)[index // 2], "pass policy")
                need(s["error_name"] == ("WorkingMemoryLimitExceeded" if index >= 4 else None), "exact/minus-one contract")
                need((s["wire_bytes"], s["wire_sha256"], s["wire_equal"], s["live_after_return"]) ==
                     ((None, None, None, 0) if index >= 4 else (report["wire_bytes"], report["wire_sha256"], True, report["wire_bytes"])), "resource wire")
                if index % 2:
                    need(record["ledger"] == passes[index - 1]["ledger"], "ordinary/profile ledger")
                    profile = record["candidate_profile"]
                    need(profile["event_count"] == profile["events_total"] and not profile["events_truncated"]
                         and profile["wire_attempt_coverage_complete"] and profile["returned_wire_bytes"] == s["wire_bytes"], "profile coverage")
                    need(record["linked_emission_count"] == len(record["linked_emissions"]) and
                         all(e["wire_bytes"] == e["evaluated_wire_bytes"] for e in record["linked_emissions"]), "linked wires")
            need(passes[0]["ledger"] == passes[2]["ledger"], "uncapped/exact ledger")
            for field, value in fields.items():
                if field != "contracts":
                    need(value == (passes[1]["candidate_profile"] if field.endswith("attempts") and field != "alloc_attempts"
                                   else passes[0]["summary"])[field], "resource summary " + field)


def verify_summary(summary):
    rebuilt = RUN["summarize"](copy.deepcopy(summary["rows"]))
    need(all(summary[k] == value for k, value in rebuilt.items()), "recomputed paired statistics differ")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--skip-current-source", action="store_true")
    args = parser.parse_args()
    manifest, summary, resource_summary = [json.loads((HERE / name).read_text()) for name in ("manifest.json", "summary.json", "resources.json")]
    for filename, identity in manifest["files"].items():
        need((HERE / filename).stat().st_size == identity["bytes"] and digest(HERE / filename) == identity["sha256"], "artifact hash " + filename)
    if not args.skip_current_source:
        for filename, sha in manifest["candidate_source"]["files"].items():
            need(digest(HERE.parents[3] / filename) == sha, "current source hash " + filename)
    raw, resource_raw = [json.loads(lzma.decompress((HERE / name).read_bytes())) for name in ("samples.raw.json.xz", "resources.raw.json.xz")]
    labels = {"full-ab-v2": (108, 3, 3), "repeat-nci": (1, 7, 9), "repeat-xml": (1, 7, 9), "replace-dickens": (1, 1, 3)}
    need(set(raw["campaigns"]) == set(raw["original_summaries"]) == set(summary["campaigns"]) == set(labels), "campaign coverage")
    need(summary["exclusions"] == manifest["timing_exclusions"] and summary["exclusions"]["pairs"] == [[8, 0]], "exclusion declaration")
    catalog, seen, fixtures = {}, set(), {}
    for label, campaign in raw["campaigns"].items():
        original, settings = raw["original_summaries"][label], campaign["settings"]
        need(campaign["script"]["sha256"] == digest(HERE / "run.py") and all(campaign[k] == raw["campaigns"]["full-ab-v2"][k] for k in ("binaries", "libraries", "cpu")), "cross-campaign identity")
        need((len(campaign["matrix"]), settings["rounds"], settings["iterations"]) == labels[label], "campaign matrix")
        need(len(original["rows"]) == len(campaign["matrix"]) and campaign["status"] == "complete_informational_only", "campaign incomplete")
        processes = {(p["row"], p["round"], p["role"]): p for p in campaign["processes"]}
        need(len(processes) == len(campaign["processes"]) == labels[label][0] * labels[label][1] * 2, "process coverage")
        for index, row in enumerate(original["rows"]):
            need({k: row[k] for k in campaign["matrix"][index]} == campaign["matrix"][index], "original row identity")
            fixtures[row["fixture"]["path"]] = row["fixture"]
            need(len(row["pairs"]) == settings["rounds"] and len(row["paired_speed_ratios"]) == settings["rounds"], "original pair count")
            for outer, pair in enumerate(row["pairs"]):
                need(pair["round"] == outer and pair["order"] == (["baseline", "candidate"] if (index + outer) % 2 == 0 else ["candidate", "baseline"]), "pair ordering")
                packed = copy.deepcopy(pair)
                for role in ("baseline", "candidate"):
                    name = f"{label}/raw/row{index:04d}.r{outer:03d}.{role}.json"
                    need(pair["artifacts"][role] == name[len(label) + 1:] and name not in seen, "sample association")
                    seen.add(name)
                    data, process = raw["samples"][name], processes[index, outer, role]
                    need(process["returncode"] == 0 and data["provenance"]["command"] == " ".join(quote(a, safe="-._/:=") for a in process["argv"][3:]), "process command")
                    RUN["load_sample"](SimpleNamespace(read_text=lambda d=data: json.dumps(d)), campaign["binaries"][role], row["fixture"], row["quality"], SimpleNamespace(**settings), campaign["libraries"])
                    packed["artifacts"][role] = name
                ratio = RUN["pair_ratio"](*(raw["samples"][name] for name in pair_key(packed)))
                need(ratio == row["paired_speed_ratios"][outer], "original paired ratio")
                catalog[pair_key(packed)] = (key(row), row["fixture"], packed, ratio)
        verify_summary(original)
    need(seen == set(raw["samples"]) and len(seen) == 678 and len(catalog) == 339, "physical sample coverage")
    excluded = tuple(f"full-ab-v2/raw/row0008.r000.{role}.json" for role in ("baseline", "candidate"))
    retained = []
    for row in summary["rows"]:
        ratios = []
        for pair in row["pairs"]:
            identity = pair_key(pair)
            original_key, fixture, original_pair, ratio = catalog[identity]
            need(original_key == key(row) and fixture == row["fixture"] and original_pair == pair, "retained pair identity")
            retained.append(identity)
            ratios.append(ratio)
        need(ratios == row["paired_speed_ratios"], "retained ratios")
    need(len(summary["rows"]) == len({key(r) for r in summary["rows"]}) == 108 and len(retained) == len(set(retained)) == 338
         and set(retained) == set(catalog) - {excluded}, "undeclared exclusion, duplicate or dropped follow-up")
    need(manifest["raw_counts"] == dict(public_rows=108, physical_process_pairs=339, retained_process_pairs=338, processes=678), "manifest counts")
    verify_summary(summary)
    need(set(summary["per_quality"]) == {"8", "10", "11"}, "quality summary coverage")
    for quality, values in summary["per_quality"].items():
        need(math.exp(statistics.mean(math.log(r["median_speed_ratio"]) for r in summary["rows"] if r["quality"] == int(quality))) == values["geomean_speed_ratio"], "quality geomean")
    resources(resource_raw, resource_summary, fixtures)
    print("PASS: 108 rows, 339 physical / 338 retained pairs, 678 samples, 48 resource ledgers; source " + ("skipped" if args.skip_current_source else "verified"))


if __name__ == "__main__":
    main()
