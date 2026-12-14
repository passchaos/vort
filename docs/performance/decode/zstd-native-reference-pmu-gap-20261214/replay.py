"""Replay separate opening-thread Vort and C-reference PMU diagnostics."""
import argparse
import copy
import hashlib
import json
from pathlib import PurePosixPath
import statistics
import struct
import tarfile

LIB_SHA = "ff67de9643e7cc0ce88265af3a6f4503c09ef107c094186980484751914ac9c8"
PROBE_SHA = "f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c"
HEADER_SHA = "17d279cd45a6881e87eb1801e08d2d29be200ff47811a1ff3168947cad2029bd"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def unsigned(value, positive=False):
    return type(value) is int and (0 < value if positive else 0 <= value) and value < 2**64


def counters(c, previous, expected_ids=None, raw_bytes=False):
    words, ids = c["raw_words"], c["event_ids"]
    require(type(words) is list and len(words) == 9 and all(unsigned(w) for w in words), "raw words")
    require(words[0] == 3, "event count")
    require(type(ids) is list and len(ids) == 3 and all(unsigned(i, True) for i in ids) and len(set(ids)) == 3, "expected IDs")
    require(expected_ids is None or expected_ids == ids, "IDs changed")
    require(len(set(words[4::2])) == 3 and set(words[4::2]) == set(ids), "observed IDs")
    observed = dict(zip(words[4::2], words[3::2]))
    for field, event_id in zip(("cycles", "instructions", "third_event"), ids):
        require(unsigned(c[field], field != "third_event") and c[field] == observed[event_id], "semantic counter")
    require(unsigned(c["time_enabled"], True) and c["time_enabled"] == words[1], "enabled count")
    require(unsigned(c["time_running"], True) and c["time_running"] == words[2], "running count")
    require(words[1] == words[2] and words[1] > previous, "full cumulative time")
    if raw_bytes:
        require(c["valid"] is True and c["read_bytes"] == 72, "C read status")
        require(bytes.fromhex(c["raw_bytes_hex"]) == struct.pack("<9Q", *words), "C raw bytes")
    return words[1], ids


def archive_files(path):
    data = {}
    with tarfile.open(path, "r:xz") as archive:
        for member in archive:
            name = member.name
            require(member.isfile() and name not in data and str(PurePosixPath(name)) == name and not name.startswith("/") and ".." not in PurePosixPath(name).parts, "archive member")
            data[name] = archive.extractfile(member).read()
    inventory = data.pop("SHA256SUMS.internal").decode().splitlines()
    expected = {}
    for line in inventory:
        digest, name = line.split("  ", 1)
        require(name not in expected and len(digest) == 64, "inventory entry")
        expected[name] = digest
    require(set(expected) == set(data), "inventory membership")
    for name, digest in expected.items():
        require(hashlib.sha256(data[name]).hexdigest() == digest, "inventory hash: " + name)
    return data


def native(data, draw, fixture):
    r = json.loads(data[draw["report"]])
    require(data[draw["exit"]].strip() == b"0", "native terminal exit")
    require(r["codec"] == "zstd" and r["lifecycle"] == draw["lifecycle"], "native API")
    require(r["input_sha256"] == fixture["input_sha256"] and r["encoded_sha256"] == fixture["encoded_sha256"] and r["input_bytes"] == fixture["input_bytes"] and r["encoded_bytes"] == fixture["encoded_bytes"], "native fixture")
    require(r["iterations"] == 20 and r["warmup"] == 2 and r["rounds"] == 6 and len(r["warmup_pairs"]) == 2 and len(r["pairs"]) == 6, "native batches")
    require(r["provenance"]["executable_sha256"] == PROBE_SHA and r["provenance"]["cpu_affinity"] == "11" and r["provenance"]["benchmark_threads"] == 1, "native provenance")
    require([r["provenance"][k] for k in ("optimize", "zig_version", "target_arch", "target_os", "target_abi", "target_cpu")] == ["ReleaseFast", "0.16.0", "x86_64", "linux", "gnu", "skylake+pku+sgx"], "native build")
    require(r["reference_version"] == "1.6.0", "native reference")
    require(all(r["alignment"][k] == 0 for k in ("input_mod64", "encoded_mod64", "vort_output_mod64", "reference_output_mod64")) and r["alignment"]["guard_bytes"] == 64, "native alignment")
    argv = json.loads(data[draw["command"]])
    require(argv[:3] == ["taskset", "-c", "11"] and argv[3] == r["provenance"]["command"].split()[0], "native command")
    require(argv[3:] == r["provenance"]["command"].split(), "native command binding")
    require(all(r["validation"][k] is True for k in ("every_iteration_count", "full_output_per_batch", "guards_per_batch", "input_unchanged_per_batch")), "native validation")
    require(r["exact_consumption"] == {"vort": False, "reference": False}, "native consumption scope")
    group = draw["group"]
    module = {}
    exec(compile(data["native/pmu_evidence.py"], "archived pmu_evidence.py", "exec"), module)
    module["validate_pmu"](r, {"perf_group": group})
    previous, ids = 0, None
    for i, b in enumerate(r["warmup_pairs"] + r["pairs"]):
        require(b["pair_id"] == i and b["first"] == ("vort" if i % 2 == 0 else "reference"), "native order")
        expected_mix = 20 * (fixture["input_bytes"] + fixture["input_first_byte"])
        require(b["vort_mix"] == expected_mix and b["reference_mix"] == expected_mix, "native mix")
        previous, ids = counters(b["vort_counters"], previous, ids)
    return [b["vort_counters"] for b in r["pairs"]]


def reference(data, draw, fixture):
    rows = [json.loads(line) for line in data[draw["report"]].splitlines() if line]
    require(data[draw["exit"]].strip() == b"0" and len(rows) == 10, "reference terminal")
    p, done = rows[0], rows[-1]
    argv = json.loads(data[draw["command"]])
    require(argv[:3] == ["taskset", "-c", "0"] and argv[4:] == ["11", draw["lifecycle"], draw["group"], fixture["input_path"], fixture["encoded_input_path"], fixture["input_sha256"], fixture["encoded_sha256"]], "reference command binding")
    require(p["event"] == "provenance" and p["lifecycle"] == draw["lifecycle"] and p["group"] == draw["group"], "reference API")
    require(p["input_sha256"] == fixture["input_sha256"] and p["wire_sha256"] == fixture["encoded_sha256"] and p["input_bytes"] == fixture["input_bytes"] and p["wire_bytes"] == fixture["encoded_bytes"], "reference fixture")
    require(p["library_sha256"] == LIB_SHA and p["library_version"] == "1.6.0" and p["header_version"] == 10600 and p["header_sha256"] == HEADER_SHA, "reference identity")
    require(p["harness_source_sha256"] == hashlib.sha256(data["reference/reference_pmu.c"]).hexdigest(), "C source identity")
    require(p["iterations"] == 20 and p["warmup_batches"] == 2 and p["measured_batches"] == 6 and p["guard_bytes"] == 64 and p["input_mod64"] == p["wire_mod64"] == p["output_mod64"] == 0, "reference shape")
    require(p["codec_cpu"] == p["perf_open_cpu"] == 11 and p["validation_cpu"] == 0 and p["threads"] == 1 and p["pid"] == p["tid"], "reference thread")
    require(p["read_format"] == 15 and p["attr_size"] == 64 and p["pid_argument"] == 0 and p["cpu_argument"] == -1 and p["hardware_configs"] == [0, 1, 4 if draw["group"] == "branches" else 5], "reference PMU config")
    require(all(p[k] is False for k in ("inherit", "scaled", "acceptance")) and all(p[k] is True for k in ("reference_counted", "exclude_kernel", "exclude_hv", "disabled_at_open", "strict_enabled_equals_running")), "reference PMU policy")
    require(p["prepared_primed_outside_pmu"] is (draw["lifecycle"] == "prepared"), "reference priming")
    require(done["event"] == "complete" and done["counted_decode_invocations"] == 160 and done["measured_decode_invocations"] == 120 and done["warmup_decode_invocations"] == 40 and done["scaled"] is False and done["acceptance"] is False, "reference completion")
    previous, ids = 0, None
    for i, b in enumerate(rows[1:-1]):
        require(b["event"] == "batch" and b["batch_id"] == i and b["warmup"] is (i < 2), "reference order")
        require(b["decode_count"] == 20 and b["produced_bytes"] == 20 * fixture["input_bytes"] and b["mix"] == 20 * (fixture["input_bytes"] + fixture["input_first_byte"]), "reference counts")
        require(b["codec_cpu_begin"] == b["codec_cpu_end"] == 11 and b["validation_cpu"] == 0, "reference batch affinity")
        require(b["output_sha256"] == fixture["input_sha256"] and all(b[k] is True for k in ("full_output_equal", "guards_equal", "input_unchanged", "wire_unchanged")), "reference full validation")
        previous, ids = counters(b["counters"], previous, ids, raw_bytes=True)
    return [b["counters"] for b in rows[3:-1]]


def medians(rows, byte_count):
    return {
        "measured_batches": len(rows),
        "cycles_per_byte": statistics.median(c["cycles"] / byte_count for c in rows),
        "instructions_per_byte": statistics.median(c["instructions"] / byte_count for c in rows),
        "third_event_per_byte": statistics.median(c["third_event"] / byte_count for c in rows),
        "ipc": statistics.median(c["instructions"] / c["cycles"] for c in rows),
    }


def replay(data):
    m = json.loads(data["capture.json"])
    require(m["source_equivalence_exit"] == 0 and m["reference_sha256"] == LIB_SHA and m["native_probe_sha256"] == PROBE_SHA, "capture identity")
    require(len(m["native_draws"]) == len(m["reference_draws"]) == 12, "draw count")
    require(hashlib.sha256(data["reference/pinned/zstd.h"]).hexdigest() == HEADER_SHA, "pinned header bytes")
    require(data["reference/compile.exit"].strip() == data["reference/self-test.exit"].strip() == b"0", "reference compile and self test")
    require(json.loads(data["native/state.json"])["phase"] == json.loads(data["reference/state.json"])["phase"] == "complete", "completed sampler states")
    result = {"schema": "vort.zstd-native-reference-pmu-gap.v1", "complete": True, "adopted": False, "scope": "Separate PMU draws with matched wire and API lifecycle; different validation CPU and C/Zig wrappers; diagnostic ratios only", "native_children": 12, "reference_children": 12, "tasks": {}}
    for key, fixture in m["fixtures"].items():
        task = {}
        for group in ("branches", "branch-misses"):
            sets = []
            for implementation, validate in (("native", native), ("reference", reference)):
                draws = [d for d in m[implementation + "_draws"] if d["key"] == key and d["group"] == group]
                require(len(draws) == 3 and sorted(d["child"] for d in draws) == [0, 1, 2], "independent draws")
                values = [c for d in draws for c in validate(data, d, fixture)]
                require(len(values) == 18, "measured batch count")
                sets.append(medians(values, 20 * fixture["input_bytes"]))
            v, c = sets
            task[group] = {"vort": v, "libzstd": c, "vort_over_libzstd": {k: v[k] / c[k] for k in ("cycles_per_byte", "instructions_per_byte", "third_event_per_byte", "ipc")}}
        result["tasks"][key] = task
    return result


def self_test():
    base = {"raw_words": [3, 100, 100, 123, 11, 456, 12, 0, 13], "event_ids": [11, 12, 13], "cycles": 123, "instructions": 456, "third_event": 0, "time_enabled": 100, "time_running": 100}
    counters(base, 0)
    cases = []
    for index, value in ((0, 2), (2, 99), (2, 101), (8, 11), (8, 99), (5, 0), (1, True)):
        bad = copy.deepcopy(base)
        bad["raw_words"][index] = value
        cases.append(bad)
    for field, value in (("cycles", 1), ("instructions", True), ("time_running", 99), ("event_ids", [11, 11, 13])):
        bad = copy.deepcopy(base)
        bad[field] = value
        cases.append(bad)
    rejected = 0
    for bad in cases:
        try:
            counters(bad, 0)
        except (ValueError, KeyError):
            rejected += 1
        else:
            raise ValueError("counter mutation accepted")
    try:
        counters(base, 100)
    except ValueError:
        rejected += 1
    else:
        raise ValueError("cumulative time mutation accepted")
    return rejected


def evidence_mutations(data):
    capture = json.loads(data["capture.json"])
    native_name = capture["native_draws"][0]["report"]
    reference_name = capture["reference_draws"][0]["report"]
    cases = []
    for target, field, value in (("native", "guards_per_batch", False), ("native", "reference_counted", True), ("reference", "guards_equal", False), ("reference", "scaled", True), ("reference", "time_running", 0)):
        changed = dict(data)
        if target == "native":
            record = json.loads(changed[native_name])
            record["validation" if field == "guards_per_batch" else "pmu"][field] = value
            changed[native_name] = json.dumps(record).encode()
        else:
            records = [json.loads(line) for line in changed[reference_name].splitlines()]
            if field == "scaled":
                records[0][field] = value
            elif field == "time_running":
                records[1]["counters"][field] = value
            else:
                records[1][field] = value
            changed[reference_name] = ("\n".join(json.dumps(r) for r in records) + "\n").encode()
        cases.append(changed)
    changed = dict(data)
    del changed[native_name]
    cases.append(changed)
    changed = dict(data)
    m = copy.deepcopy(capture)
    m["source_equivalence_exit"] = 1
    changed["capture.json"] = json.dumps(m).encode()
    cases.append(changed)
    for changed in cases:
        try:
            replay(changed)
        except (ValueError, KeyError):
            pass
        else:
            raise ValueError("evidence mutation accepted")
    return len(cases)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", nargs="?")
    parser.add_argument("--check")
    parser.add_argument("--output")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        result = {"counter_mutations_rejected": self_test()}
        if args.archive:
            data = archive_files(args.archive)
            replay(data)
            result["evidence_mutations_rejected"] = evidence_mutations(data)
        print(json.dumps(result))
    else:
        require(args.archive is not None, "archive required")
        summary = replay(archive_files(args.archive))
        if args.check:
            with open(args.check) as source:
                require(summary == json.load(source), "summary mismatch")
        rendered = json.dumps(summary, indent=2, sort_keys=True) + "\n"
        if args.output:
            with open(args.output, "w") as destination:
                destination.write(rendered)
        else:
            print(rendered, end="")
