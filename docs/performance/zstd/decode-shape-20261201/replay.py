#!/usr/bin/env python3
"""Validate untimed whole-frame shape reports on pinned dictionary-free wires."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def require(condition, message):
    if not condition:
        raise ValueError(message)


def validate(report, fixture, executable_hash, version):
    require(report["schema"] == "vort.zstd.decode-shape.v1", "schema")
    require(report["timed"] is False, "timed report")
    require(report["plain_bytes"] == fixture["input_bytes"], "plain bytes")
    require(report["wire_bytes"] == fixture["encoded_bytes"], "wire bytes")
    require(report["plain_sha256"] == fixture["input_sha256"], "plain hash")
    require(report["wire_sha256"] == fixture["encoded_sha256"], "wire hash")
    require(report["reference_version"] == version, "reference version")
    require(report["provenance"]["executable_sha256"] == executable_hash, "executable hash")
    require(all(report["validated"].get(k) is True for k in
                ("one_shot", "reference", "reusable", "reusable_repeat", "guards")), "validation")
    coverage = report["byte_coverage"]
    require(sum(coverage[k] for k in ("raw_block_bytes", "rle_block_bytes",
                "compressed_literal_bytes", "match_bytes")) == fixture["input_bytes"], "coverage sum")
    require(coverage["total_decoded_bytes"] == fixture["input_bytes"], "coverage total")
    blocks = report["blocks"]
    require(sum(blocks[k] for k in ("raw_block_count", "rle_block_count",
                "compressed_block_count")) == blocks["block_count"], "block counts")
    copies = report["copies"]
    require(copies["literal_bytes"] == coverage["compressed_literal_bytes"], "literal coverage")
    require(copies["match_bytes"] == coverage["match_bytes"], "match coverage")
    require(copies["overlapping_matches"] + copies["non_overlapping_matches"] ==
            copies["sequence_count"], "match counts")
    require(copies["overlapping_match_bytes"] + copies["non_overlapping_match_bytes"] ==
            copies["match_bytes"], "match byte counts")
    require(sum(copies["match_length_histogram"]) == copies["sequence_count"], "length histogram")
    require(sum(copies["offset_histogram"]) == copies["sequence_count"], "offset histogram")
    require(sum(copies["split_paths"]["sequences"]) == copies["sequence_count"], "path sequences")
    require(sum(copies["split_paths"]["match_bytes"]) == copies["match_bytes"], "path matches")
    require(set(copies["far_batch8"]) == {"window_count", "all_far_window_count",
            "all_far_common_window_count", "all_far_same_offset_window_count"}, "observation ring exposed")
    tables = report["table_reuse"]
    require(tables["compressed_tables"] == copies["compressed_table_modes"], "table descriptions")
    require(tables["unique_signatures"] + tables["content_hits"] == tables["compressed_tables"], "table signatures")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", required=True, type=Path)
    parser.add_argument("--executable", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    manifest = json.loads(args.manifest.read_text())
    reference = manifest["references"]["zstd"]
    for path, expected in reference["file_sha256"].items():
        require(sha256(path) == expected, "reference changed: " + path)
    executable = args.executable.resolve()
    executable_hash = sha256(executable)
    args.output.mkdir(parents=True, exist_ok=True)
    rows = []
    for fixture in (f for f in manifest["fixtures"] if f["codec"] == "zstd"):
        require(sha256(fixture["input_path"]) == fixture["input_sha256"], "plain fixture changed")
        require(sha256(fixture["encoded_input_path"]) == fixture["encoded_sha256"], "wire fixture changed")
        name = fixture["key"].replace("/", "_")
        command = [str(executable), "--shape-only", "--input", fixture["input_path"],
                   "--encoded-input", fixture["encoded_input_path"], "--name", name,
                   "--libzstd", reference["path"]]
        stdout_path = args.output / (name + ".json")
        stderr_path = args.output / (name + ".log")
        with stdout_path.open("wb") as stdout, stderr_path.open("wb") as stderr:
            result = subprocess.run(command, stdout=stdout, stderr=stderr, timeout=120)
        require(result.returncode == 0, f"{name}: exit {result.returncode}; see {stderr_path}")
        report = json.loads(stdout_path.read_text())
        validate(report, fixture, executable_hash, reference["version"])
        rows.append({"key": fixture["key"], "command": command, "exit_code": result.returncode,
                     "report_sha256": sha256(stdout_path), "stderr_sha256": sha256(stderr_path),
                     "blocks": report["blocks"], "byte_coverage": report["byte_coverage"],
                     "sequence_count": report["copies"]["sequence_count"],
                     "table_reuse": report["table_reuse"]})
    require(rows, "no Zstd fixtures")
    require(sha256(executable) == executable_hash, "executable changed during replay")
    for path, expected in reference["file_sha256"].items():
        require(sha256(path) == expected, "reference changed during replay")
    receipt = {"schema": "vort.zstd.decode-shape-replay.v1", "timed": False,
               "manifest_sha256": sha256(args.manifest), "executable_sha256": executable_hash,
               "reference": reference, "validated_frames": len(rows),
               "validated_decode_calls": 4 * len(rows), "rows": rows}
    (args.output / "receipt.json").write_text(json.dumps(receipt, indent=2) + "\n")
    print(f"zstd_shape_replay=ok frames={len(rows)} decode_calls={4 * len(rows)} timed=false")


if __name__ == "__main__":
    main()
