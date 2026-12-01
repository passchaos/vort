#!/usr/bin/env python3
"""Exercise file-backed inputs for the Zstd decode shape profiler."""

import csv
import hashlib
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile

from decode_profile_gate import COLUMNS, SPLIT_PATHS

SHAPE_SCHEMA = "vort.zstd.decode-shape.v1"


def run(executable: Path, *args: str, check: bool = True) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [str(executable), *args],
        check=check,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )


def check_shape(
    executable: Path,
    source: Path,
    frame: Path,
    name: str,
    *,
    raw_bytes: int,
    rle_bytes: int,
    raw_blocks: int,
    rle_blocks: int,
) -> None:
    result = run(
        executable,
        "--shape-only",
        "--input",
        str(source),
        "--encoded-input",
        str(frame),
        "--name",
        name,
    )
    shape = json.loads(result.stdout)
    plain = source.read_bytes()
    wire = frame.read_bytes()
    assert shape["schema"] == SHAPE_SCHEMA, shape
    assert shape["name"] == name, shape
    assert shape["timed"] is False, shape
    assert shape["plain_bytes"] == len(plain), shape
    assert shape["wire_bytes"] == len(wire), shape
    assert shape["plain_sha256"] == hashlib.sha256(plain).hexdigest(), shape
    assert shape["wire_sha256"] == hashlib.sha256(wire).hexdigest(), shape
    assert set(shape["validated"]) == {
        "one_shot", "reference", "reusable", "reusable_repeat", "guards",
    }, shape
    assert all(value is True for value in shape["validated"].values()), shape
    assert shape["reference_version"], shape
    assert shape["counter_scope"] == {
        "copies": "compressed blocks, including trailing literals",
        "split_paths": "diagnostic policy classification, not executor observations",
        "table_reuse": "within-frame normalized-count hashes, not production cache hits",
    }, shape
    assert shape["split_path_order"].split(";") == SPLIT_PATHS, shape
    assert shape["blocks"] == {
        "block_count": raw_blocks + rle_blocks,
        "raw_block_count": raw_blocks,
        "rle_block_count": rle_blocks,
        "compressed_block_count": 0,
        "payload_bytes": len(plain),
    }, shape
    coverage = shape["byte_coverage"]
    assert coverage == {
        "raw_block_bytes": raw_bytes,
        "rle_block_bytes": rle_bytes,
        "compressed_literal_bytes": 0,
        "match_bytes": 0,
        "total_decoded_bytes": len(plain),
    }, shape
    assert sum(coverage[key] for key in (
        "raw_block_bytes", "rle_block_bytes", "compressed_literal_bytes", "match_bytes",
    )) == coverage["total_decoded_bytes"] == len(plain), shape
    # Copy and table counters describe compressed blocks, even when raw/RLE
    # blocks account for every decoded byte in the whole-frame coverage.
    for key in (
        "sequence_count", "literal_bytes", "match_bytes", "sequence_block_count",
        "raw_literal_blocks", "rle_literal_blocks", "compressed_literal_blocks",
        "treeless_literal_blocks", "compressed_table_modes", "repeat_table_modes",
        "rle_table_modes", "predefined_table_modes",
    ):
        assert shape["copies"][key] == 0, (key, shape)
    assert shape["copies"]["split_paths"] == {
        key: [0] * len(SPLIT_PATHS)
        for key in ("blocks", "sequences", "literal_bytes", "match_bytes")
    }, shape
    assert shape["copies"]["far_batch8"] == {
        "window_count": 0,
        "all_far_window_count": 0,
        "all_far_common_window_count": 0,
        "all_far_same_offset_window_count": 0,
    }, shape
    assert shape["table_reuse"] == {
        "compressed_tables": 0, "unique_signatures": 0, "content_hits": 0,
    }, shape


def expect_failure(executable: Path, *args: str) -> None:
    failed = run(executable, *args, check=False)
    assert failed.returncode != 0, (args, failed.stdout, failed.stderr)
    assert SHAPE_SCHEMA not in failed.stdout, (args, failed.stdout, failed.stderr)


def main() -> int:
    if len(sys.argv) != 2:
        raise SystemExit("usage: decode_profile_path_smoke.py <profiler>")
    executable = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory(prefix="vort-zstd-profile-path-") as directory:
        root = Path(directory)
        source = root / "source data.txt"
        empty = root / "empty.txt"
        source.write_bytes(b"source-like payload with repeated words 0123456789\n" * 32)
        empty.write_bytes(b"")
        payload = source.read_bytes()
        assert 256 <= len(payload) <= 65535 + 256
        frame = root / "source data.zst"
        frame_header = bytes.fromhex("28b52ffd") + bytes([0x60]) + (len(payload) - 256).to_bytes(2, "little")
        block_header = ((len(payload) << 3) | 1).to_bytes(3, "little")
        frame.write_bytes(frame_header + block_header + payload)

        # Independent Zstd wire fixture: a raw prefix, an RLE block, and a raw
        # suffix. The RLE block header declares decoded size; its wire payload
        # contains only the repeated byte.
        prefix = b"\x00raw block prefix\xff\n" * 7
        suffix = bytes(range(64))
        repeated_byte = b"\x9d"
        repeated_size = 513
        mixed_payload = prefix + repeated_byte * repeated_size + suffix
        mixed_source = root / "mixed raw rle.bin"
        mixed_frame = root / "mixed raw rle.zst"
        mixed_source.write_bytes(mixed_payload)
        mixed_header = bytes.fromhex("28b52ffd") + bytes([0x60]) + (len(mixed_payload) - 256).to_bytes(2, "little")
        mixed_frame.write_bytes(
            mixed_header
            + (len(prefix) << 3).to_bytes(3, "little") + prefix
            + ((repeated_size << 3) | 2).to_bytes(3, "little") + repeated_byte
            + ((len(suffix) << 3) | 1).to_bytes(3, "little") + suffix
        )
        check_shape(
            executable, source, frame, "raw_shape",
            raw_bytes=len(payload), rle_bytes=0, raw_blocks=1, rle_blocks=0,
        )
        check_shape(
            executable, mixed_source, mixed_frame, "mixed_shape",
            raw_bytes=len(prefix) + len(suffix), rle_bytes=repeated_size,
            raw_blocks=2, rle_blocks=1,
        )

        mismatched = root / "mismatched source.txt"
        mismatched.write_bytes(bytes([payload[0] ^ 1]) + payload[1:])
        truncated = root / "truncated mixed.zst"
        truncated.write_bytes(mixed_frame.read_bytes()[:-1])
        forbidden_csv = root / "shape output.csv"
        shape_invalid_args = (
            ("--input", str(mismatched), "--encoded-input", str(frame)),
            ("--input", str(mixed_source), "--encoded-input", str(truncated)),
            ("--input", str(source)),
            ("--encoded-input", str(frame)),
            ("--input", str(empty), "--encoded-input", str(frame)),
            ("--input", str(source), "--encoded-input", str(empty)),
            ("--input", str(source), "--encoded-input", str(frame), "--csv", str(forbidden_csv)),
            ("--input", str(source), "--encoded-input", str(frame), "--case", "ascii64k"),
            ("--input", str(source), "--encoded-input", str(frame), "--reusable"),
        )
        for invalid_args in shape_invalid_args:
            expect_failure(executable, "--shape-only", *invalid_args)
        assert not forbidden_csv.exists(), forbidden_csv

        result = run(
            executable,
            "--input",
            str(source),
            "--name",
            "external_source",
            "--level",
            "3",
            "--iterations",
            "1",
        )
        reader = csv.DictReader(io.StringIO(result.stdout))
        assert reader.fieldnames == COLUMNS, reader.fieldnames
        rows = list(reader)
        assert len(rows) == 1, rows
        row = rows[0]
        assert row["case"] == "external_source", row
        assert row["api_mode"] == "one-shot", row
        assert int(row["reusable_sequence_table_hits"]) == 0, row
        assert int(row["reusable_huffman_tree_hits"]) == 0, row
        assert int(row["input_bytes"]) == source.stat().st_size, row
        assert row["input_sha256"] == hashlib.sha256(source.read_bytes()).hexdigest(), row
        assert int(row["encoded_bytes"]) > 0, row
        assert int(row["literal_bytes"]) + int(row["match_bytes"]) == int(row["input_bytes"]), row
        assert sum(int(row[key]) for key in ("compressed_table_modes", "repeat_table_modes", "rle_table_modes", "predefined_table_modes")) == int(row["sequence_blocks"]) * 3, row
        assert int(row["no_low_probability_tables"]) + int(row["low_probability_tables"]) == int(row["compressed_table_modes"]), row
        assert sum(int(row[key]) for key in ("raw_literal_blocks", "rle_literal_blocks", "compressed_literal_blocks", "treeless_literal_blocks")) == int(row["compressed_blocks"]), row
        assert sum(int(value) for value in row["split_path_blocks"].split(";")) == int(row["sequence_blocks"]), row
        assert sum(int(value) for value in row["split_path_sequences"].split(";")) == int(row["total_sequences"]), row
        assert sum(int(value) for value in row["split_path_match_bytes"].split(";")) == int(row["match_bytes"]), row
        assert int(row["far_batch8_all_far_common"]) <= int(row["far_batch8_all_far"]) <= int(row["far_batch8_windows"]), row
        assert int(row["far_batch8_all_far_same_offset"]) <= int(row["far_batch8_all_far"]), row
        assert "/source%20data.txt" in row["command"], row

        reusable = run(
            executable,
            "--input",
            str(source),
            "--name",
            "reusable_source",
            "--level",
            "3",
            "--iterations",
            "2",
            "--reusable",
        )
        reusable_rows = list(csv.DictReader(io.StringIO(reusable.stdout)))
        assert len(reusable_rows) == 1, reusable_rows
        reusable_row = reusable_rows[0]
        assert reusable_row["api_mode"] == "reusable", reusable_row
        assert int(reusable_row["reusable_sequence_table_hits"]) >= 0, reusable_row
        assert int(reusable_row["reusable_huffman_tree_hits"]) >= 0, reusable_row
        assert reusable_row["input_sha256"] == row["input_sha256"], reusable_row

        prepared = run(
            executable,
            "--input",
            str(source),
            "--encoded-input",
            str(frame),
            "--name",
            "prepared_source",
            "--iterations",
            "1",
        )
        prepared_rows = list(csv.DictReader(io.StringIO(prepared.stdout)))
        assert len(prepared_rows) == 1, prepared_rows
        prepared_row = prepared_rows[0]
        assert prepared_row["case"] == "prepared_source", prepared_row
        assert prepared_row["api_mode"] == "one-shot", prepared_row
        assert int(prepared_row["input_bytes"]) == len(payload), prepared_row
        assert int(prepared_row["encoded_bytes"]) == frame.stat().st_size, prepared_row
        assert prepared_row["input_sha256"] == hashlib.sha256(payload).hexdigest(), prepared_row
        assert "/source%20data.zst" in prepared_row["command"], prepared_row

        for invalid_args in (
            ("--input", str(empty)),
            ("--input", str(source), "--encoded-input", str(empty)),
            ("--encoded-input", str(frame)),
            ("--input", str(source), "--name", "bad,name"),
            ("--name", "orphan"),
            ("--level", "3"),
            ("--input", str(source), "--case", "ascii64k"),
        ):
            expect_failure(executable, *invalid_args)

    print("zstd_decode_profile_path_smoke=ok rows=3 invalid=7 api_modes=2 shapes=2 shape_invalid=9")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
