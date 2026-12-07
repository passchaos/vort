"""Independent scalar checks for the retained source/build/default-process records."""
from datetime import datetime
from pathlib import Path
import tarfile
from package_data import digest, file_digest, need

EPOCH = "/tmp/vort-deflate-default-repair-ab-04z10n0j"
BASE_ROOT = "/tmp/vort-deflate-stream-after-clone-types._u2f_kn5"
SOURCE_ROOT = "/tmp/vort-deflate-default-repair-final-20261128"
GATE_ROOT = "/tmp/vort-deflate-default-admission-repair-validation-20261128/final-v1"
CANDIDATE = "a65b205ed9df26673fa3fad5ef9bed22db8623ed8981916dafa4ebbff114da69"
BASELINE = "1636c421524e522632fe051876ee42d1a19223c59d1f030102aff0252e4d51ef"
BASE_REV = "d5d9d8aab3d91d34003e25d3e2c6a3fda6b51388"
OPTIONS = "E.init(allocator) defaults; no block/lookahead/params/budget overrides"
TIMER = "All fresh default init/feed/finish/drain/deinit, caller output collection allocation/copy, owned wire mix/free; no SHA or profile inside timer"
SCHEDULE = "Hold offered chunk end until consumed; drain empty to need_input between chunks"


def command(row, binding, output, wire, iterations):
    return ["taskset", "-c", "2", binding["ELF"], "--input", row["path"], "--output", output,
            "--wire-output", wire, "--source-revision", binding["revision"], "--iterations", str(iterations),
            "--kind", row["kind"], "--encoder", row["encoder"], "--output-quantum", str(row["output_quantum"])]


def snapshot(value):
    need(value.get("all_frozen_and_live_equal") is True and value.get("baseline_manifest_sha256") == BASELINE
         and value.get("candidate_manifest_sha256") == CANDIDATE, "retained complete-source snapshot identity")


def process(value, row, binding, argv, wire, iterations):
    expected = {"schema": "vort.deflate.default-stream-control.process.v1", "source_revision": binding["revision"],
                "public_options": OPTIONS, "kind": row["kind"], "encoder": row["encoder"],
                "input_bytes": row["bytes"], "input_sha256": row["sha256"], "input_schedule": [1, 17, 4096],
                "input_schedule_scope": SCHEDULE, "output_quantum": row["output_quantum"],
                "allocator": "std.process.Init.gpa", "warmup_complete_init_feed_finish_drain_deinit_free_calls": 1,
                "iterations": iterations, "timing_scope": TIMER}
    need(all(value.get(key) == item for key, item in expected.items()), "default process/input/schedule/timer identity")
    need(type(value["input_bytes"]) is int and type(value["iterations"]) is int and type(value["warm_step_calls"]) is int
         and value["warm_step_calls"] > 0 and value["mix"] == iterations * len(wire)
         and value["total_timed_step_calls"] == iterations * value["warm_step_calls"], "complete process length mix/step count")
    need(value["warm_wire_bytes"] == len(wire) and value["warm_wire_sha256"] == digest(wire), "complete saved process wire SHA/length")
    ns = value["continuous_complete_owning_stream_ns"]
    need(ns is None if iterations == 0 else type(ns) is int and ns > 0, "warm must be untimed; diagnostic raw ns must be positive")
    for name, default in (("dictionary_sha256", None), ("dictionary_bytes", 0), ("dictionary_id", 0)):
        need(name not in value or value[name] == default, "non-default dictionary")
    provenance = value["provenance"]
    metadata = {"provenance_version": 1, "zig_version": "0.16.0", "optimize": "ReleaseFast",
                "target_arch": "x86_64", "target_os": "linux", "target_abi": "gnu", "target_cpu": "skylake+pku+sgx",
                "executable_sha256": binding["sha256"], "cpu_affinity": "2", "affinity_cpu_count": 1,
                "benchmark_threads": 1, "codec_thread_policy": "single", "command": " ".join(argv[3:])}
    need(all(provenance.get(key) == item for key, item in metadata.items()) and bool(provenance.get("cpu_model")),
         "actual recorded ELF/CPU/target/thread/argv identity")
    return {key: item for key, item in provenance.items() if key not in ("executable_sha256", "command")}


def sources_and_builds(package, originals=False):
    manifest = package.manifest
    need(manifest["original_epoch_root"] == EPOCH and manifest["baseline_evidence_root"] == BASE_ROOT
         and manifest["final_gate_root"] == GATE_ROOT and manifest["candidate_source_root"] == SOURCE_ROOT
         and manifest["candidate_source_manifest_sha256"] == CANDIDATE and manifest["baseline_source_manifest_sha256"] == BASELINE,
         "registered original roots or d5/a65 identities")
    bindings = package.json(EPOCH + "/execution-bindings.json")
    copy_bindings = package.json(EPOCH + "/copy-bindings.json")["files"]
    for name in ("harness/probe.zig", "harness/provenance.zig", "baseline-evidence/actual-build.json",
                 "baseline-evidence/source-manifest.json", "diagnostic-protocol-original.json"):
        item = copy_bindings[name]
        need(digest(package.data(EPOCH + "/" + name)) == item["sha256"]
             and package.data(EPOCH + "/" + name) == package.data(item["original"]), "original/copied evidence byte identity")
    source_maps = {}
    for variant, identity, count, revision in (("baseline", BASELINE, 2250, BASE_REV), ("candidate", CANDIDATE, 2262, CANDIDATE)):
        binding = bindings[variant]
        need(binding["source_manifest_sha256"] == identity and binding["registered_source_files"] == count
             and binding["revision"] == revision, "source registry/revision identity")
        payload = package.data(binding["source_manifest"])
        source_map = package.json(binding["source_manifest"])
        need(digest(payload) == identity and len(source_map) == count, "complete source manifest identity")
        source_maps[variant] = source_map
        receipt_path = binding["actual_build_receipt"]
        receipt = package.json(receipt_path)
        need(digest(package.data(receipt_path)) == binding["actual_build_receipt_sha256"] and receipt["actual_exit_code"] == 0
             and receipt["output"] == binding["ELF"] and receipt["output_sha256"] == binding["sha256"], "actual successful build/recorded ELF identity")
        source_key = variant + "_manifest_sha256"
        need(receipt["source_before"][source_key] == identity == receipt["source_after"][source_key], "actual build source before/after identity")
        for name in ("stdout", "stderr"):
            need(digest(package.data(receipt[name])) == receipt[name + "_sha256"], "actual build log SHA")
        root_probe = EPOCH + "/harness/probe.zig" if variant == "candidate" else BASE_ROOT + "/harness/probe-lengthcheck.zig"
        provenance = EPOCH + "/harness/provenance.zig" if variant == "candidate" else BASE_ROOT + "/harness/provenance.zig"
        options = ["-O", "ReleaseFast", "-target", "x86_64-linux-gnu", "-mcpu", "skylake+pku+sgx"]
        expected = ["taskset", "-c", "6,7" if variant == "candidate" else "1", "zig", "build-exe", "-lc"] + options + [
            "--dep", "vort_deflate", "--dep", "provenance", "-Mroot=" + root_probe] + options + [
            "-Mvort_deflate=" + binding["source_tree"] + "/src/deflate.zig"] + options + [
            "-Mprovenance=" + provenance, "-femit-bin=" + binding["ELF"]]
        need(receipt["argv"] == expected, "exact original actual build argv")
        if variant == "candidate":
            need(receipt["harness_sha256"] == digest(package.data(root_probe))
                 and receipt["provenance_sha256"] == digest(package.data(provenance))
                 and receipt["source_manifest_sha256"] == CANDIDATE and receipt["source_after_verified"] is True
                 and receipt["argv"] == package.json(EPOCH + "/build-plan.json")["candidate_argv"], "fresh candidate build/harness source identity")
        else:
            need(binding["not_a_new_build"] is True, "original diagnostic reuses the d5 baseline ELF")
    archive_receipt = package.json("/tmp/vort-deflate-default-admission-repair-validation-20261128/final-source-archive-v1-receipt.json")
    archive_path = package.root / "candidate-source.tar.gz"
    need(file_digest(archive_path) == archive_receipt["archive_sha256"] and archive_receipt["source_manifest_sha256"] == CANDIDATE,
         "existing complete a65 source archive identity")
    seen = set()
    with tarfile.open(archive_path, "r:gz") as archive:
        for member in archive:
            need(member.isfile() and member.name in source_maps["candidate"] and member.name not in seen, "candidate source member set")
            need(digest(archive.extractfile(member).read()) == source_maps["candidate"][member.name], "actual archived candidate source bytes")
            seen.add(member.name)
    need(seen == set(source_maps["candidate"]) and len(seen) == 2262, "complete archived candidate registered source bytes")
    if originals:
        for variant in ("baseline", "candidate"):
            tree = Path(bindings[variant]["source_tree"])
            actual = {"build.zig", "build.zig.zon"} | {str(p.relative_to(tree)) for d in ("src", "build") for p in (tree / d).rglob("*") if p.is_file()}
            need(actual == set(source_maps[variant]) and all(file_digest(tree / name) == value for name, value in source_maps[variant].items()),
                 "actual original complete frozen source bytes")
            need(file_digest(bindings[variant]["ELF"]) == bindings[variant]["sha256"], "actual original ELF bytes")
    return bindings


def source_gate(package):
    ready = package.json(EPOCH + "/SOURCE_READY.json")
    need(ready["candidate_source_manifest_sha256"] == CANDIDATE and ready["baseline_source_manifest_sha256"] == BASELINE
         and ready["full_function_source_gate_passed"] is True and ready["focused_actual_exit_code"] == ready["whole_actual_exit_code"] == 0,
         "retained actual function source gate")
    for scope in ("focused", "whole"):
        evidence = ready[scope + "_evidence"]
        for key, name in (("receipt", "receipt.json"), ("command", "command.json"), ("stdout", "stdout.log"),
                          ("stderr", "stderr.log"), ("source_before", "source-before.json"), ("source_after", "source-after.json")):
            need(evidence[key]["path"] == GATE_ROOT + "/" + name
                 and digest(package.data(evidence[key]["path"])) == evidence[key]["sha256"], "original actual function gate path/SHA")
        receipt = package.json(evidence["receipt"]["path"])
        command_record = package.json(evidence["command"]["path"])
        need(receipt["actual_exit_code"] == 0 and receipt["source_unchanged"] is True and receipt["source_files"] == 2262
             and receipt["source_manifest_sha256"] == CANDIDATE and receipt["argv"] == command_record["argv"]
             and receipt["cwd"] == command_record["cwd"] == SOURCE_ROOT and receipt["started_utc"] == command_record["started_utc"]
             and datetime.fromisoformat(receipt["finished_utc"]) > datetime.fromisoformat(receipt["started_utc"]), "actual source gate receipt/command/source identity")
        required = {"test", "check", "check-wasm", "test-deflate-stream-resources", "test-deflate-stream-resources-wasm",
                    "test-incremental-encode-borrows", "test-incremental-encode-borrows-wasm", "test-deflate-wide-encode", "test-deflate-wide-encode-wasm"}
        need(required.issubset(receipt["argv"]), "actual function gate declared coverage")
        for name in ("source_before", "source_after"):
            need(digest(package.data(evidence[name]["path"])) == CANDIDATE, "actual complete gate source before/after bytes")
