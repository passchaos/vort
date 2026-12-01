#!/usr/bin/env python3
"""Offline a65 original54 screen recomputation; standard library, no producer/codec/timing."""
import sys
sys.dont_write_bytecode = True
import argparse
import json
import math
from pathlib import Path
from package_data import Package, digest, need
from contracts import BASELINE, BASE_REV, CANDIDATE, EPOCH, command, process, snapshot, source_gate, sources_and_builds


def artifacts(package, item, stem, seen):
    for key, suffix in (("output", ".json"), ("wire", ".wire"), ("stdout", ".stdout"), ("stderr", ".stderr")):
        path = stem + suffix
        need(item[key] == path and path not in seen, "unique exact original child artifact path")
        need(digest(package.data(path)) == item[key + "_sha256"], "retained actual child artifact SHA")
        seen.add(path)


def verify(package, originals=False):
    bindings = sources_and_builds(package, originals)
    source_gate(package)
    protocol = package.json(EPOCH + "/protocol.json")
    original = package.json(EPOCH + "/diagnostic-protocol-original.json")
    raw = package.json(EPOCH + "/diagnostic/run-manifest.json")
    summary = package.json(EPOCH + "/diagnostic/summary.json")
    pf = package.json(EPOCH + "/preflight.json")
    warm = package.json(EPOCH + "/preflight-results.json")
    expected_design = {"rows_count": 54, "diagnostic_rounds": 2, "pairs": 108, "processes": 216, "CI": None,
                       "every_applicable_row_point_floor": .98, "codec_CPU": 2, "codec_threads": 1,
                       "continuous_complete_stream_calls_per_process": 100, "timed_complete_stream_calls": 21600,
                       "candidate_source_manifest_sha256": CANDIDATE, "baseline_git": BASE_REV}
    need(all(protocol.get(key) == value for key, value in expected_design.items()), "original54 declared screen design")
    rows = protocol["rows"]
    need(len(rows) == len({row["case"] for row in rows}) == 54 and rows == original["rows"], "unchanged complete original54 rows/order")
    need(digest(package.data(EPOCH + "/diagnostic-protocol-original.json")) == protocol["original_protocol_sha256"], "original protocol identity")
    for row in rows:
        payload = package.data(row["path"])
        need(row["iterations"] == 100 and len(payload) == row["bytes"] and digest(payload) == row["sha256"], "original input path/bytes/SHA/iterations")
    order = [row["case"] for row in rows]
    need(warm["completed"] is True and warm["passed"] is True and warm["processes"] == 108
         and warm["timed_samples"] == 0 and warm["timing_released"] is False
         and warm["all_initial_external_decode_passed"] is True and warm["baseline_candidate_exact_wire_equal"] is True
         and pf["passed"] is True and pf["all_initial_external_decode_passed"] is True
         and pf["baseline_candidate_exact_wire_equal"] is True
         and warm["candidate_source_manifest_sha256"] == pf["candidate_source_manifest_sha256"] == CANDIDATE
         and warm["execution_bindings_sha256"] == digest(package.data(EPOCH + "/execution-bindings.json")), "complete original108 warm receipt")
    warm_release = package.json(EPOCH + "/warm-release-20261201.json")
    diagnostic_release = package.json(EPOCH + "/diagnostic-release-20261201.json")
    need(digest(package.data(EPOCH + "/warm-release-20261201.json")) == warm["release_sha256"], "actual warm release SHA")
    for release, stage, iterations in ((warm_release, "warm", 0), (diagnostic_release, "diagnostic", 100)):
        need(release["issued_by"] == "/root" and release["epoch_root"] == EPOCH and release["allowed_stages"] == [stage]
             and release["released"] is True and release["iterations"] == iterations
             and release["timing_released"] == (stage == "diagnostic")
             and release["candidate_source_manifest_sha256"] == CANDIDATE and release["baseline_source_manifest_sha256"] == BASELINE,
             "actual scoped original release identity")
        for key, name in (("protocol_sha256", "protocol.json"), ("execution_bindings_sha256", "execution-bindings.json"),
                          ("source_gate_sha256", "SOURCE_READY.json"), ("preparation_closure_sha256", "preparation-closure.json")):
            need(release[key] == digest(package.data(EPOCH + "/" + name)), "retained release artifact binding")
    for key, name in (("preflight_sha256", "preflight.json"), ("preflight_results_sha256", "preflight-results.json")):
        need(diagnostic_release[key] == digest(package.data(EPOCH + "/" + name)), "diagnostic release binds fresh108 warm")
    need(len(warm["attempts"]) == len(warm["rows"]) == 108 and len(raw["fresh_warm_proofs"]) == 108,
         "all108 initial actual outputs and proofs required")
    need([(item["case"], item["variant"]) for item in warm["attempts"]] ==
         [(case, variant) for case in order for variant in ("baseline", "candidate")], "original warm order/count")
    warm_attempts, warm_rows, proofs = iter(warm["attempts"]), iter(warm["rows"]), iter(raw["fresh_warm_proofs"])
    warm_paths, wires = set(), {}
    environment = None
    for row in rows:
        peers = []
        for variant in ("baseline", "candidate"):
            item, saved, proof = next(warm_attempts), next(warm_rows), next(proofs)
            stem = EPOCH + "/preflight/controls/" + row["case"] + "-" + variant
            artifacts(package, item, stem, warm_paths)
            argv = command(row, bindings[variant], item["output"], item["wire"], 0)
            need(item["actual_exit_code"] == 0 and item["argv"] == argv, "actual warm0 argv/exit")
            snapshot(item["source_before"])
            snapshot(item["source_after"])
            value, wire = package.json(item["output"]), package.data(item["wire"])
            current = process(value, row, bindings[variant], argv, wire, 0)
            need(environment is None or environment == current, "warm native environments differ")
            environment = current
            need(saved["case"] == row["case"] and saved["variant"] == variant and saved["group"] == "controls"
                 and saved["input"] == row and saved["actual_output"] == value
                 and saved["wire_path"] == item["wire"] and saved["sha256"] == digest(wire) and saved["bytes"] == len(wire),
                 "saved actual warm output/row/wire identity")
            need(saved["external_decode_passed"] is True and saved["eof"] is True
                 and type(saved["trailing_bytes"]) is int and saved["trailing_bytes"] == 0
                 and saved["decoded_sha256"] == row["sha256"] and bool(saved["decoder_runtime"]),
                 "retained external-decode complete EOF record")
            expected_proof = {"case": row["case"], "variant": variant, "actual_exit_code": 0,
                              "input_sha256": row["sha256"], "ELF_sha256": bindings[variant]["sha256"],
                              "output_path": item["output"], "output_sha256": digest(package.data(item["output"])),
                              "wire_path": item["wire"], "wire_sha256": digest(wire), "wire_bytes": len(wire),
                              "retained_external_decode_passed": True}
            need(proof == expected_proof and pf["wires"][row["case"]][variant] == {"sha256": digest(wire), "bytes": len(wire)},
                 "original fresh warm proof/declared wire identity")
            peers.append(wire)
            wires[(row["case"], variant)] = wire
        need(peers[0] == peers[1], "all original108 warm peer wires must be byte equal")
    need({path for path in package.manifest["artifacts"] if path.startswith(EPOCH + "/preflight/controls/")} == warm_paths,
         "no missing or extra original warm raw artifact")
    need(raw["completed"] is True and raw["terminal"] is True and "failure" not in raw
         and raw["adoption_allowed"] is False and len(raw["pairs"]) == 108 and len(raw["attempts"]) == 216
         and raw["protocol_sha256"] == digest(package.data(EPOCH + "/protocol.json"))
         and raw["release_sha256"] == digest(package.data(EPOCH + "/diagnostic-release-20261201.json")), "complete first original54x2 diagnostic")
    need([(pair["round"], pair["case"]) for pair in raw["pairs"]] == [(r, case) for r in range(2) for case in order],
         "no missing/reordered/retried original pair")
    definitions = {row["case"]: row for row in rows}
    ratios, raw_ns = {case: [] for case in order}, {case: [] for case in order}
    attempts, timed_paths = iter(raw["attempts"]), set()
    for pair in raw["pairs"]:
        variants = ["baseline", "candidate"] if pair["round"] == 0 else ["candidate", "baseline"]
        need(pair["order"] == variants and set(pair["processes"]) == {"baseline", "candidate"}, "original alternating AB/BA")
        row, times = definitions[pair["case"]], {}
        for variant in variants:
            item = next(attempts)
            need((item["round"], item["case"], item["variant"], item["actual_exit_code"]) ==
                 (pair["round"], row["case"], variant, 0), "actual timed child exit/order")
            stem = EPOCH + "/diagnostic/runs/" + f"{pair['round']:02d}-{row['case']}-{variant}"
            artifacts(package, item, stem, timed_paths)
            argv = command(row, bindings[variant], item["output"], item["wire"], 100)
            need(item["argv"] == argv, "actual timed100 original argv")
            snapshot(item["source_before"])
            snapshot(item["source_after"])
            value, wire = package.json(item["output"]), package.data(item["wire"])
            need(process(value, row, bindings[variant], argv, wire, 100) == environment, "timed/warm native environment identity")
            need(wire == wires[(row["case"], variant)], "timed child initial complete wire differs from fresh warm")
            ns = value["continuous_complete_owning_stream_ns"]
            need(pair["processes"][variant] == {"iterations": 100, "ns": ns, "path": item["output"]}, "pair/raw ns mismatch")
            times[variant] = ns
        ratios[row["case"]].append(times["baseline"] / times["candidate"])
        raw_ns[row["case"]].append({"round": pair["round"], "baseline_ns": times["baseline"], "candidate_ns": times["candidate"]})
    need({path for path in package.manifest["artifacts"] if path.startswith(EPOCH + "/diagnostic/runs/")} == timed_paths,
         "no missing or extra original timed raw artifact")
    # Preserve the original two-round row estimator exactly. No CI/bootstrap.
    points = {case: math.exp(sum(math.log(value) for value in values) / len(values)) for case, values in ratios.items()}
    failed = {case: value for case, value in points.items() if value < .98}
    need(summary["completed"] is True and summary["pairs"] == 108 and summary["processes"] == 216
         and summary["row_GMs"] == points and summary["raw_pair_speedups"] == ratios
         and summary["every_applicable_row_point_floor"] == .98 and summary["CI"] is None
         and summary["all_row_point_floors_pass"] is False and summary["adoption_allowed"] is False
         and summary["full_gate_passed"] is False and len(failed) == 22, "retained original point estimates/rejection")
    overall = math.exp(math.fsum(math.log(value) for value in points.values()) / len(points))
    independent = package.json(EPOCH + "/independent-diagnostic-result-20261201.json")
    need(independent["raw_manifest_sha256"] == digest(package.data(EPOCH + "/diagnostic/run-manifest.json"))
         and independent["failed_rows"] == failed and independent["formal_authorized"] is False
         and independent["performance_accepted"] is False and independent["CI"] is None
         and math.isclose(overall, independent["throughput_geomean"], rel_tol=0, abs_tol=1e-15)
         and math.isclose(overall, .9754539168309233, rel_tol=0, abs_tol=1e-15), "independent retained failed-screen identity")
    original_count = package.original_files() if originals else 0
    return {"schema": "vort.deflate.default-repair-screen.offline-verification.v1", "verified": True,
            "rows": 54, "pairs": 108, "timed_children": 216, "complete_owning_streams": 21600,
            "warm_children": 108, "warm_peer_pairs_byte_equal": 54, "retained_external_decode_pass_records": 108,
            "point_floor": .98, "failed_rows_count": len(failed), "throughput_geomean": overall,
            "retained_throughput_geomean": independent["throughput_geomean"], "CI": None, "decision": "reject",
            "formal_authorized": False, "performance_accepted": False, "adoption_allowed": False,
            "candidate_registered_source_bytes_verified": 2262, "baseline_source_bytes_in_package": False,
            "ELF_bytes_in_package": False, "original_files_compared": original_count,
            "actual_original_baseline_source_and_ELF_bytes_verified": originals,
            "source_input_ELF_argv_identities_cross_checked": True, "external_decode_reexecuted": False,
            "producer_imported": False, "codec_or_build_or_timing_executed": False, "bootstrap_executed": False,
            "rows_data": {case: {"paired_GM": points[case], "raw_pair_speedups": ratios[case], "raw_ns": raw_ns[case],
                                 "point_floor_pass": points[case] >= .98} for case in order}}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parent)
    parser.add_argument("--originals", action="store_true", help="also read fixed original artifacts, complete source trees and ELF bytes")
    args = parser.parse_args()
    print(json.dumps(verify(Package(args.root), args.originals), indent=2, sort_keys=True))
