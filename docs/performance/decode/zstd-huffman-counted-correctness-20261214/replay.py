"""Replay all frozen correctness rows without loading the historical libraries."""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import sys
import tarfile
import tempfile
from urllib.parse import quote_from_bytes


def read(path):
    return json.loads(path.read_bytes())


def replay(root):
    sys.path.insert(0, str(root / "validators"))
    from evidence import validate_report
    from fixtures import sha256
    from matrix import arguments, task_id
    from resident_matrix import frozen_fixtures, validate_probe, verify_source

    result = read(root / "correctness/summary.json")
    assert result["complete"] and result["cpu"] == 0
    assert result["purpose"] == "plaintext, guards, progress and provenance; no throughput claim"
    verify_source(result["source"])
    assert sha256(root / "source.patch") == result["patch_sha256"]
    for name in ("evidence.py", "fixtures.py", "matrix.py", "pmu_evidence.py"):
        assert sha256(root / "validators" / name) == result["source"]["sha256"]["tools/decode/" + name]
    native = read(root / "native-frozen.json")
    source = read(root / "frozen.json")
    fixtures, reference = frozen_fixtures(source)
    assert reference == result["reference"] and reference["version"] == "1.6.0"
    assert native["references"]["zstd"] == reference
    cfg = native["config"] | {"cpu": 0, "rounds": 2, "warmup": 0}
    epoch = native | {"probe_sha256": result["probes"]["native"]["sha256"], "config": cfg}
    expected_files = set()

    def row(name, argv):
        expected_files.add(name + ".stdout.json")
        assert read(root / "correctness" / (name + ".command.json")) == argv
        report = read(root / "correctness" / (name + ".stdout.json"))
        command = " ".join(quote_from_bytes(os.fsencode(arg), safe="-._/:=").replace("~", "%7E")
                           for arg in argv)
        assert report["provenance"]["command"] == command
        return report

    native_rows = 0
    for original in native["tasks"]:
        if original["fixture"]["codec"] != "zstd":
            continue
        task = original | {"iterations": 1}
        argv = arguments(result["probes"]["native"]["path"], task, native["references"], cfg)
        report = row("native-" + task_id(task), argv)
        validate_report(report, task, epoch, verify_files=False)
        native_rows += 1
    assert native_rows == result["native_rows"] == 144

    epoch = source | {"probe": result["probes"]["source"]["path"],
                      "probe_sha256": result["probes"]["source"]["sha256"],
                      "config": source["config"] | {"cpu": 0, "max_io": 65536,
                          "rounds": 2, "warmup": 0,
                          "iterations": {"65536": 1, "1048576": 1, "full": 1}}}
    modes = {"ordinary-staged": ["--history-extra-blocks", "0"],
             "ordinary-history": ["--history-extra-blocks", "2"],
             "buffered-staged": ["--history-extra-blocks", "0", "--block-input", "1"],
             "buffered-history": ["--history-extra-blocks", "2", "--block-input", "1"],
             "resident-history": ["--history-extra-blocks", "2", "--resident-input", "1"]}
    assert set(result["source_rows"]) == set(modes)
    for mode, options in modes.items():
        count = 0
        for fixture in fixtures:
            argv = [epoch["probe"], "--input", fixture["input_path"],
                    "--encoded-input", fixture["encoded_input_path"], "--libzstd", reference["path"],
                    "--read-size", "65536", "--write-size", "65536", "--iterations", "1",
                    "--rounds", "2", "--warmup", "0", *options]
            report = row(mode + "-" + fixture["key"].replace("/", "_"), argv)
            validate_probe(report, fixture, reference, epoch, argv)
            assert report["block_input"] == mode.startswith("buffered")
            assert report["resident_input"] == (mode == "resident-history")
            assert report["history_extra_blocks"] == (0 if mode.endswith("staged") else 2)
            count += 1
        assert count == result["source_rows"][mode] == 72
    assert {p.name for p in (root / "correctness").glob("*.stdout.json")} == expected_files
    assert len(expected_files) == 504
    for phase, total in (("reservoir", 12), ("whole-block", 13), ("source", 126)):
        assert (root / (phase + ".exit")).read_text().strip() == "0"
        assert f"{total}/{total} tests passed" in (root / (phase + ".log")).read_text()
    for phase in ("build", "correctness"):
        assert (root / (phase + ".exit")).read_text().strip() == "0"
    supplement = read(root / "contracts-provenance.json")
    verify_source(supplement["source"])
    assert supplement["candidate_patch_sha256"] == result["patch_sha256"]
    assert sha256(root / "contracts.patch") == supplement["test_patch_sha256"]
    assert sha256(root / "contracts-source.patch") == supplement["combined_patch_sha256"]
    assert supplement["source"]["revision"] == result["source"]["revision"]
    for phase, total, filter_name in (
        ("contracts-reservoir", 12, "persistent Huffman reservoir bounds complete four-stream rounds"),
        ("contracts-whole-block", 19, "zstd literal-only writer emits large four-stream Huffman literals"),
    ):
        assert (root / (phase + ".exit")).read_text().strip() == "0"
        assert f"{total}/{total} tests passed" in (root / (phase + ".log")).read_text()
        command = read(root / (phase + ".command.json"))
        assert command[:4] == ["taskset", "-c", "6", "zig"]
        assert "-Doptimize=ReleaseSafe" in command and command[-1] == "test-zstd"
        assert "-Dzstd-test-filter=" + filter_name in command
    audit = read(root / "audit/summary.json")
    for label, binary in audit["binaries"].items():
        code = root / "audit" / (label + ".code.bin")
        assert code.stat().st_size == binary["function_bytes"]
        assert sha256(code) == binary["function_sha256"]
        if label != "baseline":
            assert binary["sha256"] == result["probes"][label]["sha256"]
        if label not in audit["counts"]:
            continue
        assembly = (root / "audit" / (label + ".asm")).read_text()
        instructions = [(int(m[1], 16), m[2]) for line in assembly.splitlines()
                        if (m := re.match(r"^\s*([0-9a-f]+):\s+(.+)$", line))]
        for name, expected in audit["counts"][label].items():
            rows = instructions
            if name != "whole_function":
                start, end = int(expected["start"], 16), int(expected["end"], 16)
                rows = [(address, text) for address, text in rows if start <= address <= end]
                assert rows[0][0] == start and rows[-1][0] == end
            counts = {"instructions": len(rows),
                      "conditional_branches": sum(bool(re.match(r"j(?!mp)[a-z]+\s", text)) for _, text in rows),
                      "stack_references": sum("[rbp" in text or "[rsp" in text for _, text in rows),
                      "mulx": sum(text.startswith("mulx ") for _, text in rows),
                      "calls": sum(text.startswith("call ") for _, text in rows)}
            assert all(expected[key] == value for key, value in counts.items())
    assert audit["binaries"]["source"]["function_sha256"] == audit["binaries"]["native"]["function_sha256"]
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--check", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="vort-counted-replay-") as temporary:
        root = Path(temporary)
        with tarfile.open(args.archive) as archive:
            for member in archive:
                name = PurePosixPath(member.name)
                assert not name.is_absolute() and ".." not in name.parts
                assert member.isfile(), member.name
                target = root.joinpath(*name.parts)
                assert not target.exists(), member.name
                target.parent.mkdir(parents=True, exist_ok=True)
                with archive.extractfile(member) as content:
                    target.write_bytes(content.read())
        result = replay(root)
    if args.check:
        assert result == read(args.check)
    print(json.dumps({"complete": True, "native_rows": result["native_rows"],
                      "source_rows": result["source_rows"], "supplemental_tests": 31,
                      "throughput_claim": False}, indent=2))


if __name__ == "__main__":
    main()
