#!/usr/bin/env python3
"""Replay archived retained-model evidence without rebuilding or remeasuring."""
import argparse
import copy
import datetime as dt
import hashlib
import json
import lzma
from pathlib import Path
import runpy
import subprocess
from types import SimpleNamespace
from urllib.parse import quote

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[3]
PRIOR = HERE.parent / "prepared-joint-literal-20261210"
RUN = runpy.run_path(str(PRIOR / "run.py"))
LEDGER = runpy.run_path(str(PRIOR / "verify.py"))["ledger"]
need, digest = RUN["require"], RUN["digest"]
ARCHIVES = ("campaigns.raw.json.xz", "resources.raw.json.xz", "sources.raw.json.xz")
ROLES = ("baseline", "variant-a", "variant-b")


def hashed(data, identity):
    return len(data) == identity["bytes"] and hashlib.sha256(data).hexdigest() == identity["sha256"]


def formal_replay(manifest, pooled, reports):
    labels = sorted(label for label, entry in manifest["campaigns"].items()
                    if entry["variant"] == "variant-b" and label.split("/", 1)[1].startswith(("full-", "repeat-")))
    result = dict(scope="variant-b completed full-* and repeat-* only; pilots retained separately",
                  campaign_ids=labels, available=any(label.startswith("variant-b/full-") for label in labels), exclusions=[])
    if not result["available"]:
        return result
    rows = []
    for key in sorted(pooled):
        row = pooled[key]
        selected = [(p, ratio) for p, ratio in zip(row["pairs"], row["paired_speed_ratios"])
                    if p["artifacts"]["baseline"].split("/raw/", 1)[0] in labels]
        if selected:
            rows.append({**{k: row[k] for k in ("name", "size", "quality", "fixture")},
                         "pairs": [p for p, _ in selected], "paired_speed_ratios": [r for _, r in selected]})
    actual = [p["artifacts"][role] for row in rows for p in row["pairs"] for role in ("baseline", "candidate")]
    expected = {name for label in labels for name in manifest["campaigns"][label]["samples"]}
    need(len(actual) == len(set(actual)) == sum(reports[label]["pairs"] * 2 for label in labels) and set(actual) == expected,
         "formal confirmation pair coverage; hidden exclusion or pilot contamination")
    result.update(RUN["summarize"](rows))
    result.update(row_count=len(rows), pair_count=len(actual) // 2, minimum_speed_ratio=min(r["median_speed_ratio"] for r in rows))
    def metrics(selected):
        stats = RUN["summarize"](copy.deepcopy(selected))
        return dict(row_count=len(selected), pair_count=sum(len(r["pairs"]) for r in selected),
                    geomean_speed_ratio=stats["geomean_speed_ratio"], geomean_bootstrap95=stats["geomean_bootstrap95"],
                    minimum_speed_ratio=min(r["median_speed_ratio"] for r in selected), rows_below_control_floor=stats["rows_below_control_floor"])
    result["per_quality"] = {str(q): metrics([r for r in rows if r["quality"] == q]) for q in sorted({r["quality"] for r in rows})}
    result["target"] = {"definition": "quality in {10,11} and size in {16384,65536}",
                        **metrics([r for r in rows if r["quality"] in (10, 11) and r["size"] in (16384, 65536)])}
    return result


def resource_replay(files, fixtures):
    contracts = "roundtrip_verified ordinary_profile_ledgers_equal uncapped_exact_ledgers_equal exact_peak_succeeded peak_minus_one_failed profile_live_after_budget_end_zero caller_free_live_zero".split()
    reports, shared, wires = {}, None, {}
    for role in ROLES:
        data = json.loads(files[f"{role}/memory.json"])
        need(data["schema"] == "vort.brotli.q11-candidate-memory.v1" and data["measurement"] == "non_timed_independent_requested_heap", "resource schema")
        need((data["quality"], data["mode"], data["window_bits"], data["zig_version"], data["optimize"]) == (11, "generic", 16, "0.16.0", "ReleaseFast") and data["force_moving_growth"] is True, "resource policy")
        identities = [(r["path"], r["input_bytes"], r["input_sha256"]) for r in data["rows"]]
        need(len(identities) == len(set(identities)) == 4 and (shared is None or identities == shared), "resource row coverage")
        shared, reports[role] = identities, []
        for row in data["rows"]:
            fixture = fixtures[row["path"]]
            need((row["input_bytes"], row["input_sha256"]) == (fixture["bytes"], fixture["sha256"]), "resource fixture")
            need(all(row[k] is True for k in contracts) and len(row["passes"]) == 6, "resource contracts")
            passes = row["passes"]
            first = passes[0]["summary"]
            peak, wire = first["peak_requested_bytes"], (first["wire_bytes"], first["wire_sha256"])
            need(wires.setdefault(row["input_sha256"], wire) == wire, "cross-variant resource wire identity")
            for index, record in enumerate(passes):
                LEDGER(record)
                s = record["summary"]
                need((s["kind"], s["limit"]) == ("profile" if index % 2 else "ordinary", (None, peak, peak - 1)[index // 2]), "resource pass policy")
                need(s["error_name"] == ("WorkingMemoryLimitExceeded" if index >= 4 else None), "exact/minus-one cap outcome")
                actual = tuple(s[k] for k in ("wire_bytes", "wire_sha256", "wire_equal", "live_after_return"))
                need(actual == ((None, None, None, 0) if index >= 4 else (*wire, True, wire[0])), "resource wire/live contract")
                if index % 2:
                    need(record["ledger"] == passes[index - 1]["ledger"], "ordinary/profile ledger mismatch")
                    profile = record["candidate_profile"]
                    need(profile["event_count"] == profile["events_total"] and profile["events_truncated"] is False and profile["wire_attempt_coverage_complete"] is True and profile["returned_wire_bytes"] == s["wire_bytes"], "profile coverage")
                    need(record["linked_emission_count"] == len(record["linked_emissions"]) and all(e["wire_bytes"] == e["evaluated_wire_bytes"] for e in record["linked_emissions"]), "linked emission wire")
            need(passes[0]["ledger"] == passes[2]["ledger"], "uncapped/exact ledger mismatch")
            reports[role].append(dict(path=row["path"], input_sha256=row["input_sha256"], input_bytes=row["input_bytes"],
                                      summary=first, profile=passes[1]["candidate_profile"], contracts={k: row[k] for k in contracts}))
    return dict(schema="vort.br.joint_model_reuse.resources.v1", quality=11, window_bits=16,
                measurement="non_timed_independent_requested_heap", command_state_override_requested=None,
                policy="Default q11 command-state policy; timing campaigns explicitly override it to 8 KiB.",
                ledgers=72, roles=reports)


def replay(manifest, bundles, check_current=False):
    need(manifest["schema"] == "vort.br.joint_model_reuse.package.v1" and manifest["acceptance"] == "informational_only", "package schema")
    need(manifest["exclusions"] == [] and set(manifest["binaries"]) == set(ROLES), "unexpected exclusion or role")
    need(tuple(manifest["archives"]) == ARCHIVES and set(bundles) == set(ARCHIVES), "archive coverage")
    all_files = {}
    for archive, files in bundles.items():
        for name, text in files.items():
            need(name not in all_files and manifest["members"][name]["archive"] == archive, "member association")
            need(hashed(text.encode(), manifest["members"][name]), "member hash " + name)
            all_files[name] = text
    need(set(all_files) == set(manifest["members"]), "missing archived member")
    load = lambda name: json.loads(all_files[name])
    host = load("host-measurement.json") if "host-measurement.json" in all_files else None
    need(manifest["host_measurement"] == host, "host measurement provenance")
    if host is not None:
        need(dt.datetime.fromisoformat(host["paused_at"]) < dt.datetime.fromisoformat(host["resumed_at"]), "host pause interval")
    initial, binding, prior, prior_campaign = [load("baseline/" + name + ".json") for name in ("initial", "binding", "prior-manifest", "prior-campaign")]
    need(binding["base_revision"] == manifest["base_revision"] and binding["base_revision"].startswith(initial["base"]), "baseline source revision")
    need(binding["prior_candidate_revision"] == prior["candidate_revision"] and binding["docs_only_paths"] and all(p.startswith("docs/") for p in binding["docs_only_paths"]), "docs-only baseline binding")
    need(initial["baseline_binary_sha256"] == manifest["binaries"]["baseline"]["sha256"] and prior_campaign["binaries"]["candidate"] == manifest["binaries"]["baseline"], "historical baseline binary binding")
    need(initial["build_flags"] == manifest["build_flags"] == "-Doptimize=ReleaseFast -Dcpu=skylake+pku+sgx", "build flags")
    benchmark = binding["benchmark_source"]
    need(hashed(all_files["benchmark/source.zig"].encode(), benchmark), "benchmark source hash")
    implementation = load("variant-b/implementation-binding.json")
    need(implementation["revision"] == manifest["candidate_implementation_revision"] and
         implementation["source_manifest_sha256"] == manifest["members"]["variant-b/source.json"]["sha256"], "implementation revision binding")
    for variant in ROLES[1:]:
        source = load(variant + "/source.json")
        need(source["base_revision"] == initial["base"] and source["executable_sha256"] == manifest["binaries"][variant]["sha256"], "variant source/binary binding")
        need(source["files"] and all_files[variant + "/source.patch"].startswith("diff --git "), "source patch missing")
        if check_current and variant == "variant-b":
            for name, sha in source["files"].items():
                need(digest(REPO / name) == sha, "current B source hash " + name)
                if implementation["revision"] is not None:
                    blob = subprocess.check_output(["git", "show", implementation["revision"] + ":" + name], cwd=REPO)
                    need(hashlib.sha256(blob).hexdigest() == sha, "committed B source hash " + name)
    if check_current:
        need(digest(REPO / "tools/br/planned_encode_bench.zig") == benchmark["sha256"], "current benchmark source hash")
    producers = load("resources/producers.json")
    need(manifest["resource_binding"] == producers["association"], "resource association wording")
    producer_roles = dict(baseline="baseline", retained="variant-a", pruned="variant-b")
    need(set(producers["producer"]) == set(producer_roles), "resource producer coverage")
    for label, role in producer_roles.items():
        producer = producers["producer"][label]
        need(producer["data"]["sha256"] == manifest["members"][role + "/memory.json"]["sha256"], "resource data association")
        need(producer["probe_source"]["sha256"] == manifest["members"]["resources/probe.zig"]["sha256"], "resource probe source association")
        if role != "baseline":
            need(producer["source_binding"]["sha256"] == manifest["members"][role + "/source.json"]["sha256"], "resource variant source association")

    pooled, campaign_reports, fixtures, wires, seen = {v: {} for v in ROLES[1:]}, {}, {}, {}, set()
    identity, common_settings, reference_identity = None, {}, None
    provenance_keys = "optimize zig_version target_arch target_os target_abi target_cpu cpu_model cpu_affinity benchmark_threads codec_thread_policy".split()
    for label, entry in sorted(manifest["campaigns"].items()):
        variant = entry["variant"]
        need(variant in pooled and label.startswith(variant + "/"), "campaign variant")
        campaign, original = load(entry["manifest"]), load(entry["summary"])
        settings = campaign["settings"]
        need(campaign["status"] == "complete_informational_only" and campaign["argv"] == entry["argv"], "incomplete campaign or argv")
        need(settings["output"] == entry["original_directory"] and all(settings[r] == campaign["binaries"][r]["path"] for r in ("baseline", "candidate")), "campaign settings paths")
        need(campaign["script"]["sha256"] == digest(PRIOR / "run.py"), "statistics runner changed")
        need(campaign["binaries"]["baseline"] == manifest["binaries"]["baseline"] and campaign["binaries"]["candidate"]["sha256"] == manifest["binaries"][variant]["sha256"], "campaign binary identity")
        reference = (campaign["libraries"], campaign["references"], campaign["references_file"])
        need(reference_identity is None or reference == reference_identity, "cross-campaign reference identity")
        reference_identity = reference
        need(campaign["references"]["version"] == "1.2.0" and campaign["references"]["source_revision"] == "558fc647cdaf391228d614ca85f711e02e4e583b", "reference revision")
        need(len(original["rows"]) == len(campaign["matrix"]) > 0, "matrix coverage")
        need(len({(r["name"], r["size"], r["quality"]) for r in original["rows"]}) == len(original["rows"]), "duplicate matrix row")
        if label.split("/", 1)[1].startswith("full"):
            matrix_key = lambda r: (r["name"], r["size"], r["quality"], r["fixture"]["sha256"])
            need({matrix_key(r) for r in campaign["matrix"]} == {matrix_key(r) for r in prior_campaign["matrix"]}, "full matrix differs from declared baseline corpus")
        processes = {(p["row"], p["round"], p["role"]): p for p in campaign["processes"]}
        if host is not None and variant == "variant-b" and label.split("/", 1)[1].startswith(("full-", "repeat-")):
            need(all(dt.datetime.fromisoformat(host["paused_at"]) <= dt.datetime.fromisoformat(p["started"]) <=
                     dt.datetime.fromisoformat(p["finished"]) <= dt.datetime.fromisoformat(host["resumed_at"])
                     for p in processes.values()), "formal process outside recorded host pause interval")
        expected = len(original["rows"]) * settings["rounds"] * 2
        need(len(processes) == len(campaign["processes"]) == expected and len(entry["samples"]) == expected, "process coverage")
        local_seen = set()
        for index, row in enumerate(original["rows"]):
            matrix = campaign["matrix"][index]
            need({k: row[k] for k in matrix} == matrix and row["size"] == row["fixture"]["bytes"], "row identity")
            fixture, quality = row["fixture"], row["quality"]
            need(fixtures.get(fixture["path"], fixture) == fixture, "fixture identity changed")
            fixtures[fixture["path"]] = fixture
            need(len(row["pairs"]) == len(row["paired_speed_ratios"]) == settings["rounds"], "pair coverage")
            row_key = (row["name"], row["size"], quality)
            target = pooled[variant].setdefault(row_key, {**matrix, "pairs": [], "paired_speed_ratios": []})
            need(target["fixture"] == fixture, "pooled fixture identity")
            for outer, pair in enumerate(row["pairs"]):
                order = ["baseline", "candidate"] if (index + outer) % 2 == 0 else ["candidate", "baseline"]
                need(pair["round"] == outer and pair["order"] == order, "outer pair order")
                samples, packed = {}, copy.deepcopy(pair)
                for role in ("baseline", "candidate"):
                    relative = f"raw/row{index:04d}.r{outer:03d}.{role}.json"
                    name = label + "/" + relative
                    need(pair["artifacts"][role] == relative and name not in seen, "sample association")
                    seen.add(name); local_seen.add(name)
                    data, process = load(name), processes[index, outer, role]
                    need(process["returncode"] == 0 and process["argv"][1:3] == ["-c", str(settings["cpu"])], "process result/affinity")
                    expected_argv = [campaign["binaries"][role]["path"], "--planned-quality", str(quality), "--quality", str(quality),
                                     "--iterations", str(settings["iterations"]), "--limit", str(row["size"]), "--path", fixture["path"],
                                     "--samples-json", str(Path(settings["output"]) / relative), "--csv", str((Path(settings["output"]) / relative).with_suffix(".csv"))]
                    if quality >= 10:
                        expected_argv.append("--command-state-max-input-kib=8")
                    for library_role, library in campaign["libraries"].items():
                        expected_argv.extend(["--libbrotli-" + library_role, library["path"]])
                    need(process["argv"][3:] == expected_argv, "process settings argv")
                    need(process["argv"][3] == campaign["binaries"][role]["path"] and data["provenance"]["command"] == " ".join(quote(a, safe="-._/:=") for a in process["argv"][3:]), "process argv identity")
                    RUN["load_sample"](SimpleNamespace(read_text=lambda d=data: json.dumps(d)), campaign["binaries"][role], fixture, quality, SimpleNamespace(**settings), campaign["libraries"])
                    identity_now = ({k: data["provenance"][k] for k in provenance_keys}, data["timing"], data["references"])
                    need(identity is None or identity == identity_now, "cross-sample build/timing/reference identity")
                    identity = identity_now
                    need(tuple(data["provenance"][k] for k in provenance_keys[:6]) == ("ReleaseFast", "0.16.0", "x86_64", "linux", "gnu", "skylake+pku+sgx"), "benchmark build target")
                    sample_row = data["rows"][0]
                    for reference in data["references"]:
                        lib_role = reference["role"].removeprefix("brotli_")
                        need(reference["file_bytes"] == campaign["libraries"][lib_role]["bytes"] and reference["version"] == (None if lib_role == "common" else 16785408), "reference size/version")
                    for prefix in ("vort", "reference"):
                        need(sample_row["summary"][prefix + "_min_ns"] == min(r[prefix + "_ns"] for r in sample_row["rounds"]), "raw minimum differs")
                    need(common_settings.setdefault(quality, sample_row["settings"]) == sample_row["settings"], "quality settings identity")
                    wire = (sample_row["wires"]["vort_bytes"], sample_row["wires"]["vort_sha256"])
                    need(wires.setdefault((fixture["sha256"], quality), wire) == wire, "cross-campaign wire identity")
                    samples[role], packed["artifacts"][role] = data, name
                ratio = RUN["pair_ratio"](samples["baseline"], samples["candidate"])
                need(ratio == row["paired_speed_ratios"][outer], "raw paired ratio differs")
                target["pairs"].append(packed); target["paired_speed_ratios"].append(ratio)
        need(local_seen == set(entry["samples"]), "dropped or extra campaign sample")
        need(RUN["summarize"](copy.deepcopy(original["rows"])) == original, "original statistics differ")
        campaign_reports[label] = dict(rows=len(original["rows"]), pairs=expected // 2, argv=campaign["argv"],
                                       geomean_speed_ratio=original["geomean_speed_ratio"],
                                       geomean_bootstrap95=original["geomean_bootstrap95"],
                                       rows_below_control_floor=original["rows_below_control_floor"])
    need(seen == {name for name in bundles[ARCHIVES[0]] if "/raw/" in name}, "unreferenced raw sample")
    need(all(pooled.values()), "both variants require completed evidence")
    full = [label for label in campaign_reports if label.split("/", 1)[1].startswith("full")]
    scope = "completed_full_and_screening_campaigns" if full else "pilots_and_repeats_only_no_full_matrix"
    counts = dict(campaigns=len(campaign_reports), physical_process_pairs=len(seen) // 2, processes=len(seen),
                  retained_process_pairs=len(seen) // 2, unique_rows={v: len(rows) for v, rows in pooled.items()})
    summary = dict(schema="vort.br.joint_model_reuse.summary.v1", acceptance="informational_only", scope=scope,
                   exclusions=[], counts=counts, campaigns=campaign_reports, full_campaigns=full,
                   formal_confirmation=formal_replay(manifest, pooled["variant-b"], campaign_reports),
                   variants={v: RUN["summarize"]([rows[k] for k in sorted(rows)]) for v, rows in pooled.items()},
                   pooling="All completed pairs retained by variant and fixture/quality; repetitions add samples, not corpus rows.",
                   benchmark_contract=dict(provenance=identity[0], timing=identity[1], references=identity[2],
                                           settings={str(k): v for k, v in common_settings.items()}))
    return summary, resource_replay(bundles[ARCHIVES[1]], fixtures)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", type=Path, default=HERE)
    parser.add_argument("--skip-current-source", action="store_true")
    args = parser.parse_args()
    directory = args.directory.resolve()
    manifest = json.loads((directory / "manifest.json").read_text())
    need(set(manifest["files"]) == {*ARCHIVES, "summary.json", "resources.json"}, "package file coverage")
    for name, identity in manifest["files"].items():
        need(hashed((directory / name).read_bytes(), identity), "artifact hash " + name)
    expected_tools = {str(p.relative_to(REPO)) for p in (HERE / "package.py", HERE / "verify.py", PRIOR / "run.py", PRIOR / "verify.py")}
    need(set(manifest["tooling"]) == expected_tools, "tooling coverage")
    for name, identity in manifest["tooling"].items():
        need(hashed((REPO / name).read_bytes(), identity), "tooling hash " + name)
    bundles = {name: json.loads(lzma.decompress((directory / name).read_bytes())) for name in ARCHIVES}
    summary, resources = replay(manifest, bundles, check_current=not args.skip_current_source)
    reported = json.loads((directory / "summary.json").read_text())
    need(summary["formal_confirmation"] == reported["formal_confirmation"], "formal confirmation differs: pair coverage, scope or statistics")
    need(manifest["formal_confirmation"] == {k: summary["formal_confirmation"][k] for k in ("scope", "campaign_ids", "available", "exclusions")}, "manifest formal confirmation selection")
    need(summary == reported, "pooled statistics or campaign summary differs")
    need(resources == json.loads((directory / "resources.json").read_text()), "resource summary differs")
    need((manifest["scope"], manifest["counts"]) == (summary["scope"], summary["counts"]), "manifest scope/counts")
    formal = summary["formal_confirmation"]
    formal_status = f"{formal['row_count']} rows / {formal['pair_count']} pairs, zero exclusions" if formal["available"] else "unavailable without a completed full campaign"
    print("PASS: " + json.dumps(summary["counts"], sort_keys=True) + "; formal " + formal_status +
          "; source " + ("skipped" if args.skip_current_source else "verified"))


if __name__ == "__main__":
    main()
