#!/usr/bin/env python3
"""Replay archived exact-small-copy sources and paired evidence without running a codec.

stdout is deterministic. --negative-tests emits {result, negative_tests};
--check compares the actual chosen output. Only hash-pinned pure functions are
loaded from preserved tool-source ASTs. No script top level, build, decode,
perf operation, or timing measurement is executed.
"""
import argparse
import ast
import copy
from functools import lru_cache
import hashlib
import io
import json
import math
import os
from pathlib import Path, PurePosixPath
import random
import re
import statistics
import sys
import tarfile

ROOT = Path(__file__).resolve().parent
MANIFEST = "internal-SHA256SUMS.json"
HASH = re.compile(r"[0-9a-f]{64}\Z")
HUNK = re.compile(rb"@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@[^\n]*\n\Z")
BASE_REVISION = "854f66b75841f650f56201447054f314db6e0c61"
ROOT_SOURCE = "src/zstd.zig"
COPY = "src/zstd/sequence/match_copy.zig"
STAGES = ("contracts", "ring-control", "source-control", "real-control", "inplace-control", "probe-build")
EARLY = ("initial-route-assumption-failure", "initial-inplace-assumption-failure", "diagnostic-route-failure")
CANDIDATES = {
    "nonoverlap": ("/dev/shm/vort-zstd-exact-small-4p6zhjtx/install/bin/vort-decode-compare",
                   "8a879b72975aa3f66388f4a750d78c6f111a40ce8c535d1357f52fe77a487ed2"),
    "overlap": ("/dev/shm/vort-zstd-exact-small-overlap-cache-uqgzuk7c/install/bin/vort-decode-compare",
                "6c4d9b2f4712c7c1a0a61bdd1215b585740044f8f41cc73a8228a5f52dc40924"),
}
CONFIG = json.loads(r'''{
  "candidate_path": "/dev/shm/vort-zstd-exact-small-4p6zhjtx/install/bin/vort-decode-compare",
  "candidate_sha256": "8a879b72975aa3f66388f4a750d78c6f111a40ce8c535d1357f52fe77a487ed2",
  "early": {
    "diagnostic-route-failure": {
      "after": {
        "src/zstd.zig": "6c2a3a962b36c7237c82c41c23517317bfe7f0915778458a95d2e30c7d423c76",
        "src/zstd/sequence/exact_small_fixtures/wide-unknown.frame.hex": "7ce4b02b5647be057c8ba4115910cecd6a8ad8168a2cf8515e69881ec84ff801",
        "src/zstd/sequence/exact_small_fixtures/wide.frame.hex": "00bd38cd4b1b40de94cdd18f8a8140b24c57b708581ffd5cb76ad79cbc369834",
        "src/zstd/sequence/exact_small_fixtures/wide.manifest.json": "f3fcadb81eca783089648b7366ea0bf9204498ae129a1136c2a7f3d519c8bf92",
        "src/zstd/sequence/exact_small_route_tests.zig": "f6e65f55d1f81141348e51b702da10e9c196e5f23c9a72e6156826e6d318cbc2",
        "src/zstd/sequence/exact_small_wide_tests.zig": "0e96d0cd72c9e934a62104059f1f3ea706676198a9b32c1ae94c41615188b8f5",
        "src/zstd/sequence/match_copy.zig": "ee7e07848aaa834d6899a3a5c64f28fa09badb17c005c4a0640e14120071ceea",
        "src/zstd/source/compressed_block/execute.zig": "9041d1b26be05dbd3f415c1119c74692a37d9856cef8b80822670f039681475b",
        "src/zstd/source/compressed_block/fused_wrap.zig": "976d9a4fcd90806abed77217d7afa806725b6241f8d1214b75942103167d8dc6",
        "src/zstd/source/compressed_block/staged_match.zig": "c92adc783291a2620c571b8ff6f1a6cd3f03748b478650a9fe3faf91f4d5a421",
        "src/zstd/source/output_history.zig": "281a4d3fdbfa2cc0e1ece7671e057bf6b8d5a19cd7fc5566b0e6e801e710ef87"
      },
      "identity_sha256": "70bb1bd43b20f75f4101fa2a4fd5627aab39f5c0e23e3e8bd563b42d9e79490e",
      "patch_sha256": "136483d0701af44099a7d46892261687b7888d50003ee2072b34800749fe48a2"
    },
    "initial-inplace-assumption-failure": {
      "after": {
        "src/zstd.zig": "6c2a3a962b36c7237c82c41c23517317bfe7f0915778458a95d2e30c7d423c76",
        "src/zstd/sequence/exact_small_fixtures/wide-unknown.frame.hex": "7ce4b02b5647be057c8ba4115910cecd6a8ad8168a2cf8515e69881ec84ff801",
        "src/zstd/sequence/exact_small_fixtures/wide.frame.hex": "00bd38cd4b1b40de94cdd18f8a8140b24c57b708581ffd5cb76ad79cbc369834",
        "src/zstd/sequence/exact_small_fixtures/wide.manifest.json": "f3fcadb81eca783089648b7366ea0bf9204498ae129a1136c2a7f3d519c8bf92",
        "src/zstd/sequence/exact_small_route_tests.zig": "f6e65f55d1f81141348e51b702da10e9c196e5f23c9a72e6156826e6d318cbc2",
        "src/zstd/sequence/exact_small_wide_tests.zig": "59ad62bad9f01fc20d27641e584d060ce73176238baca03275c43eab6ac4d37c",
        "src/zstd/sequence/match_copy.zig": "ee7e07848aaa834d6899a3a5c64f28fa09badb17c005c4a0640e14120071ceea",
        "src/zstd/source/compressed_block/execute.zig": "9041d1b26be05dbd3f415c1119c74692a37d9856cef8b80822670f039681475b",
        "src/zstd/source/compressed_block/fused_wrap.zig": "976d9a4fcd90806abed77217d7afa806725b6241f8d1214b75942103167d8dc6",
        "src/zstd/source/compressed_block/staged_match.zig": "c92adc783291a2620c571b8ff6f1a6cd3f03748b478650a9fe3faf91f4d5a421",
        "src/zstd/source/output_history.zig": "281a4d3fdbfa2cc0e1ece7671e057bf6b8d5a19cd7fc5566b0e6e801e710ef87"
      },
      "identity_sha256": "9221ff5392c247e79a5704a37dc82d6d289c9b66634c9e9c822b0bc1761301a9",
      "patch_sha256": "9bc02d0d725abf49a581fd3ff013ea8d6206dfad96cd458b8d71eb1b71861ccf"
    },
    "initial-route-assumption-failure": {
      "after": {
        "src/zstd.zig": "930dd24c02ec511b736d7285df0d418e31e3f62987449ce741a9094d00f69ff4",
        "src/zstd/sequence/exact_small_fixtures/wide-unknown.frame.hex": "7ce4b02b5647be057c8ba4115910cecd6a8ad8168a2cf8515e69881ec84ff801",
        "src/zstd/sequence/exact_small_fixtures/wide.frame.hex": "00bd38cd4b1b40de94cdd18f8a8140b24c57b708581ffd5cb76ad79cbc369834",
        "src/zstd/sequence/exact_small_fixtures/wide.manifest.json": "f3fcadb81eca783089648b7366ea0bf9204498ae129a1136c2a7f3d519c8bf92",
        "src/zstd/sequence/exact_small_route_tests.zig": "f6e65f55d1f81141348e51b702da10e9c196e5f23c9a72e6156826e6d318cbc2",
        "src/zstd/sequence/exact_small_wide_tests.zig": "483ab0162166d4df19c7f1fa9fbe266cf557100c4bbe2e1bf09f9a7ba9fd1a4d",
        "src/zstd/sequence/match_copy.zig": "b1b7472eb70ac1cbb23cafc2fa6cb3e2b91475126dbd747aac60c2094f09490f",
        "src/zstd/source/compressed_block/execute.zig": "9041d1b26be05dbd3f415c1119c74692a37d9856cef8b80822670f039681475b",
        "src/zstd/source/compressed_block/fused_wrap.zig": "976d9a4fcd90806abed77217d7afa806725b6241f8d1214b75942103167d8dc6",
        "src/zstd/source/compressed_block/staged_match.zig": "c92adc783291a2620c571b8ff6f1a6cd3f03748b478650a9fe3faf91f4d5a421",
        "src/zstd/source/output_history.zig": "281a4d3fdbfa2cc0e1ece7671e057bf6b8d5a19cd7fc5566b0e6e801e710ef87"
      },
      "identity_sha256": "510c7f414b50ec998006e0be41f14d460878b8baf452306bb70dd76a9d054fd3",
      "patch_sha256": "d00ab737e4a24b9742707c31ff7fe4fcc608b045efec1bf4d1335f5e75a5bc71"
    }
  },
  "gate": {
    "children_per_side": 3,
    "cpu_choices": [
      11,
      2,
      13,
      4,
      6
    ],
    "every_control_min": 0.98,
    "every_row_min": 0.98,
    "full_ci_excludes_parity": true,
    "full_geomean_min": 1.03,
    "full_rows": 144,
    "measured": 6,
    "no_performance_selected_retries": true,
    "outer_rounds": 8,
    "pilot_controls": [
      "nci-64k-cold",
      "x-ray-64k-prepared",
      "xml-64k-cold"
    ],
    "pilot_targets": [
      "sao-full-cold",
      "sao-full-prepared",
      "dickens-1m-prepared",
      "mozilla-full-prepared"
    ],
    "resamples": 2000,
    "sao_cold_and_prepared_min": 1.2,
    "sibling_busy_max": 0.01,
    "target_geomean_min": 1.03,
    "target_time_ci_high_max": 1.0,
    "warmup": 2
  },
  "nonoverlap": {
    "after": {
      "src/zstd.zig": "6c2a3a962b36c7237c82c41c23517317bfe7f0915778458a95d2e30c7d423c76",
      "src/zstd/sequence/exact_small_fixtures/wide-unknown.frame.hex": "7ce4b02b5647be057c8ba4115910cecd6a8ad8168a2cf8515e69881ec84ff801",
      "src/zstd/sequence/exact_small_fixtures/wide.frame.hex": "00bd38cd4b1b40de94cdd18f8a8140b24c57b708581ffd5cb76ad79cbc369834",
      "src/zstd/sequence/exact_small_fixtures/wide.manifest.json": "f3fcadb81eca783089648b7366ea0bf9204498ae129a1136c2a7f3d519c8bf92",
      "src/zstd/sequence/exact_small_route_tests.zig": "f6e65f55d1f81141348e51b702da10e9c196e5f23c9a72e6156826e6d318cbc2",
      "src/zstd/sequence/exact_small_wide_tests.zig": "25429c85462b9151c5e2d1de32338b8b99a8e762669fb35229a65a2615778264",
      "src/zstd/sequence/match_copy.zig": "ee7e07848aaa834d6899a3a5c64f28fa09badb17c005c4a0640e14120071ceea",
      "src/zstd/source/compressed_block/execute.zig": "9041d1b26be05dbd3f415c1119c74692a37d9856cef8b80822670f039681475b",
      "src/zstd/source/compressed_block/fused_wrap.zig": "976d9a4fcd90806abed77217d7afa806725b6241f8d1214b75942103167d8dc6",
      "src/zstd/source/compressed_block/staged_match.zig": "c92adc783291a2620c571b8ff6f1a6cd3f03748b478650a9fe3faf91f4d5a421",
      "src/zstd/source/output_history.zig": "281a4d3fdbfa2cc0e1ece7671e057bf6b8d5a19cd7fc5566b0e6e801e710ef87"
    },
    "before": {
      "src/zstd.zig": "24faaefd3924aeca44e4a470db404ba385fc4a72fcefb2ccfcedc10b11b7e311",
      "src/zstd/sequence/match_copy.zig": "3cb60b5e816da1258e6cf0bde49d2c2c15ddf11de9cb0abf1c2d0250bc240209",
      "src/zstd/source/compressed_block/execute.zig": "ba3677c713fc2a4cd3f7e1608eeb80170d88e32c419f22085969dff5ac677814",
      "src/zstd/source/compressed_block/fused_wrap.zig": "2d394a6733d4998c874349c06aed113e97423a8c1d5bd7144af0b59398beb2f4",
      "src/zstd/source/compressed_block/staged_match.zig": "0ff9ec2b0ec68151e69ff90a0e13949f51c06f89c5754aec04158700d6028eac",
      "src/zstd/source/output_history.zig": "e1dbdb60d4b164173102387dcc13f9bc164e572c5cb5ec6f50e4523268121d7f"
    },
    "identity_sha256": "3704e3871e6296c8857c8eb88a714b3eefd8ef0d95e579d32b691d6af22e17ef",
    "patch_sha256": "f8c7099d7f963d137739048bbe6e35951d799b9ff71ce7483db161f9b62a2c9a"
  },
  "overlap": {
    "after": {
      "src/zstd.zig": "6c2a3a962b36c7237c82c41c23517317bfe7f0915778458a95d2e30c7d423c76",
      "src/zstd/sequence/exact_small_fixtures/wide-unknown.frame.hex": "7ce4b02b5647be057c8ba4115910cecd6a8ad8168a2cf8515e69881ec84ff801",
      "src/zstd/sequence/exact_small_fixtures/wide.frame.hex": "00bd38cd4b1b40de94cdd18f8a8140b24c57b708581ffd5cb76ad79cbc369834",
      "src/zstd/sequence/exact_small_fixtures/wide.manifest.json": "f3fcadb81eca783089648b7366ea0bf9204498ae129a1136c2a7f3d519c8bf92",
      "src/zstd/sequence/exact_small_route_tests.zig": "f6e65f55d1f81141348e51b702da10e9c196e5f23c9a72e6156826e6d318cbc2",
      "src/zstd/sequence/exact_small_wide_tests.zig": "25429c85462b9151c5e2d1de32338b8b99a8e762669fb35229a65a2615778264",
      "src/zstd/sequence/match_copy.zig": "67e9faa52faa65eaada6538908e5a57db036b9faa5ef6c4b84d12db48423b9b1",
      "src/zstd/source/compressed_block/execute.zig": "9041d1b26be05dbd3f415c1119c74692a37d9856cef8b80822670f039681475b",
      "src/zstd/source/compressed_block/fused_wrap.zig": "976d9a4fcd90806abed77217d7afa806725b6241f8d1214b75942103167d8dc6",
      "src/zstd/source/compressed_block/staged_match.zig": "c92adc783291a2620c571b8ff6f1a6cd3f03748b478650a9fe3faf91f4d5a421",
      "src/zstd/source/output_history.zig": "281a4d3fdbfa2cc0e1ece7671e057bf6b8d5a19cd7fc5566b0e6e801e710ef87"
    },
    "before": {
      "src/zstd.zig": "24faaefd3924aeca44e4a470db404ba385fc4a72fcefb2ccfcedc10b11b7e311",
      "src/zstd/sequence/match_copy.zig": "3cb60b5e816da1258e6cf0bde49d2c2c15ddf11de9cb0abf1c2d0250bc240209",
      "src/zstd/source/compressed_block/execute.zig": "ba3677c713fc2a4cd3f7e1608eeb80170d88e32c419f22085969dff5ac677814",
      "src/zstd/source/compressed_block/fused_wrap.zig": "2d394a6733d4998c874349c06aed113e97423a8c1d5bd7144af0b59398beb2f4",
      "src/zstd/source/compressed_block/staged_match.zig": "0ff9ec2b0ec68151e69ff90a0e13949f51c06f89c5754aec04158700d6028eac",
      "src/zstd/source/output_history.zig": "e1dbdb60d4b164173102387dcc13f9bc164e572c5cb5ec6f50e4523268121d7f"
    },
    "identity_sha256": "418df03c1cf95ac192650d3135c7ea7b3c79973b3e72832804c7a2a185cc69ca",
    "patch_sha256": "39efc9e9a7336c0fc2c91d2a06d6f73195422353bca0fd1575bdb87e0e7f7002"
  },
  "overlap_insertion": "/// Replay exactly 3--7 bytes whose positive distance is smaller than the match.\n/// The caller admits writable capacity through written + match_len and proves\n/// repeat_start < written, with the complete seed in current initialized output.\n/// One- and two-byte periods are captured before writing. Larger periods load\n/// the last word after the first store so every newly generated byte is ready.\n/// No read needs padding, and all writes stay within the logical match extent.\npub inline fn appendOverlapping3To7(\n    output: []u8,\n    written: *usize,\n    repeat_start: usize,\n    match_len: usize,\n) void {\n    const destination_start = written.*;\n    const distance = destination_start - repeat_start;\n    std.debug.assert(distance > 0);\n    std.debug.assert(distance < match_len);\n    std.debug.assert(match_len >= 3 and match_len <= 7);\n    if (match_len == 3) {\n        if (distance == 1) {\n            output[destination_start..][0..3].* = @splat(output[repeat_start]);\n        } else {\n            const seed = output[repeat_start..][0..2].*;\n            output[destination_start..][0..2].* = seed;\n            output[destination_start + 2] = seed[0];\n        }\n        written.* += 3;\n        return;\n    }\n    switch (distance) {\n        1 => {\n            const repeated: [4]u8 = @splat(output[repeat_start]);\n            output[destination_start..][0..4].* = repeated;\n            output[destination_start + match_len - 4 ..][0..4].* = repeated;\n        },\n        2 => {\n            const seed = output[repeat_start..][0..2].*;\n            const first = [4]u8{ seed[0], seed[1], seed[0], seed[1] };\n            const last: [4]u8 = if (((match_len - 4) & 1) == 0)\n                first\n            else\n                .{ seed[1], seed[0], seed[1], seed[0] };\n            output[destination_start..][0..4].* = first;\n            output[destination_start + match_len - 4 ..][0..4].* = last;\n        },\n        else => {\n            if (distance == 3) {\n                var seed_written = destination_start;\n                appendNonOverlapping3(output, &seed_written, repeat_start);\n            }\n            const first = output[repeat_start..][0..4].*;\n            output[destination_start..][0..4].* = first;\n            const last = output[repeat_start + match_len - 4 ..][0..4].*;\n            output[destination_start + match_len - 4 ..][0..4].* = last;\n        },\n    }\n    written.* += match_len;\n}\n\n",
  "tools": {
    "measure-original.py": "eec5c1924b8d5a2085268c0ccd9cf64b8996a7402425735314812bdb4b127600",
    "measure.py": "36f0a1743a21566fdb94364ed6b03ff604d04a9b7558d7dd5b3b7ed37eb27b6a",
    "native-frozen.json": "637badafeff53f983b3acdf6337ac43321f28127a1ff2f4db3b511f4e57a2263",
    "pilot.py": "f5d6cedfb900dd4e1e692ab39a4661e2890105faa7f1bbd1880500d928ff7226",
    "tool-source/evidence.py": "99964c4902808177fc9bd8346aa98fc94767d3efb2fdc6aa9b5f8663b15e5458",
    "tool-source/fixtures.py": "a05d1bdec9ef3c17bfe81c4dcad0c2b1a127b392ccbbf5fc50f39104a0d6e0b4",
    "tool-source/matrix.py": "6fe4d34d115f5dc38e98e8b72fd528d76e9da38c98552de89cdc0a99fab21ae9"
  }
}''')


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(blob):
    return hashlib.sha256(blob).hexdigest()


def object_pairs(pairs):
    value = {}
    for key, item in pairs:
        require(key not in value, "duplicate JSON key: " + key)
        value[key] = item
    return value


def parse_json(blob):
    def invalid_constant(value):
        raise ValueError("non-finite JSON number: " + value)
    return json.loads(blob, object_pairs_hook=object_pairs, parse_constant=invalid_constant)


def document(blobs, name):
    require(name in blobs, "missing evidence: " + name)
    return parse_json(blobs[name])


def safe_name(name):
    require(isinstance(name, str) and name and "\\" not in name and "\x00" not in name,
            "invalid member name")
    path = PurePosixPath(name)
    require(not path.is_absolute() and all(p not in ("", ".", "..") for p in name.split("/"))
            and str(path) == name, "unsafe member path: " + name)
    return name


def check_inventory(blobs):
    index = document(blobs, MANIFEST)
    require(isinstance(index, dict) and set(index) == set(blobs) - {MANIFEST}, "raw member inventory")
    for name, digest in index.items():
        safe_name(name)
        require(isinstance(digest, str) and HASH.fullmatch(digest) and sha(blobs[name]) == digest,
                "raw member SHA256: " + name)
    return len(index)


def read_archive(raw):
    require(len(raw) <= 128 * 1024 * 1024, "compressed archive bound")
    blobs, seen, total = {}, set(), 0
    with tarfile.open(fileobj=io.BytesIO(raw), mode="r:xz") as archive:
        for member in archive:
            name = safe_name(member.name.rstrip("/") if member.isdir() else member.name)
            require(name not in seen, "duplicate archive member: " + name)
            seen.add(name)
            require(member.isdir() or member.isfile(), "archive links or special members: " + name)
            if member.isdir():
                continue
            total += member.size
            require(0 <= member.size <= 16 * 1024 * 1024 and total <= 256 * 1024 * 1024
                    and len(blobs) < 10000, "unpacked archive bound")
            stream = archive.extractfile(member)
            require(stream is not None, "unreadable archive member")
            blob = stream.read()
            require(len(blob) == member.size, "truncated archive member")
            blobs[name] = blob
    check_inventory(blobs)
    return blobs


def load(root):
    raw = (root / "raw.tar.xz").read_bytes()
    receipts = []
    for line in (root / "SHA256SUMS").read_text().splitlines():
        match = re.fullmatch(r"([0-9a-f]{64}) [ *](.+)", line)
        require(match is not None, "invalid package SHA256SUMS record")
        safe_name(match[2])
        if match[2] == "raw.tar.xz":
            receipts.append(match[1])
    require(len(receipts) == 1 and receipts[0] == sha(raw), "raw archive SHA256 binding")
    return read_archive(raw)


def apply_unified_patch(patch, originals):
    """Apply exact Git unified hunks, checking both offsets and every preimage."""
    outputs = {}
    blocks = re.split(rb"(?=^diff --git )", patch, flags=re.M)
    require(blocks[0] == b"", "unexpected patch prefix")
    for block in blocks[1:]:
        lines = block.splitlines(keepends=True)
        header = re.fullmatch(rb"diff --git a/(\S+) b/(\S+)\n", lines[0])
        require(header is not None and header[1] == header[2], "patch path identity")
        name = safe_name(header[1].decode())
        require(name in originals and name not in outputs, "patch changed-file set")
        source, output, cursor, i, hunks = originals[name].splitlines(keepends=True), [], 0, 1, 0
        expected_old = b"--- /dev/null\n" if not source else b"--- a/" + header[1] + b"\n"
        require(expected_old in lines and b"+++ b/" + header[1] + b"\n" in lines, "patch file headers")
        while i < len(lines):
            match = HUNK.fullmatch(lines[i])
            if match is None:
                require(lines[i].startswith((b"index ", b"new file mode ", b"--- ", b"+++ ")),
                        "unsupported patch header")
                i += 1
                continue
            old_count, new_count = int(match[2] or b"1"), int(match[4] or b"1")
            start = int(match[1]) - (1 if old_count else 0)
            new_start = int(match[3]) - (1 if new_count else 0)
            require(cursor <= start <= len(source), "patch old hunk range")
            output.extend(source[cursor:start])
            require(len(output) == new_start, "patch new hunk range")
            cursor, old, new = start, 0, 0
            i += 1
            while i < len(lines) and not lines[i].startswith(b"@@ "):
                line = lines[i]
                require(line[:1] in (b" ", b"+", b"-"), "unsupported patch hunk record")
                if line[:1] in (b" ", b"-"):
                    require(cursor < len(source) and source[cursor] == line[1:], "patch preimage")
                    cursor += 1
                    old += 1
                if line[:1] in (b" ", b"+"):
                    output.append(line[1:])
                    new += 1
                i += 1
            require((old, new) == (old_count, new_count), "patch hunk counts")
            hunks += 1
        require(hunks > 0, "patch lacks hunks")
        output.extend(source[cursor:])
        outputs[name] = b"".join(output)
    return outputs


def replace_once(blob, old, new, label):
    require(blob.count(old) == 1, label + " unique source anchor")
    return blob.replace(old, new, 1)


def block(text, anchor):
    """Locate braces after masking Zig strings and comments."""
    require(text.count(anchor) == 1, "unique source boundary: " + anchor)
    start = text.index(anchor)
    mask = re.sub(r'//[^\n]*|/\*[\s\S]*?\*/|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'',
                  lambda m: " " * len(m[0]), text)
    opening = mask.index("{", start)
    depth, cursor = 1, opening + 1
    while depth and cursor < len(mask):
        depth += (mask[cursor] == "{") - (mask[cursor] == "}")
        cursor += 1
    require(depth == 0, "closed source boundary")
    return text[start:opening], text[opening + 1:cursor - 1]


def subset(blobs, prefix):
    return {name[len(prefix):]: blob for name, blob in blobs.items() if name.startswith(prefix)}


def gm(values):
    return math.exp(statistics.mean(math.log(x) for x in values))


def pure_tools(files):
    for path, digest in CONFIG["tools"].items():
        require(sha(files[path]) == digest, "preserved tool identity: " + path)
    require(document(files, "tool-identity.json") == CONFIG["tools"], "tool identity inventory")
    original = files["measure-original.py"].decode()
    expected = original.replace("from matrix import arguments, least_delayed_child, task_id\n", "from matrix import arguments, least_delayed_child, task_id, environment\n", 1)
    expected = expected.replace("def activity(index):", "activity_samples = []\n\ndef activity(index):", 1)
    expected = expected.replace("    return sum(ticks[:3]+ticks[5:]),sum(ticks)", "    activity_samples.append({\"cpu\":index,\"ticks\":ticks})\n    return sum(ticks[:3]+ticks[5:]),sum(ticks)", 1)
    expected = expected.replace("cpu=int(sys.argv[1])\n", "cpu=int(sys.argv[1])\nhost_before=environment(cpu)\n", 1)
    anchor = '(directory/"summary.json").write_text'
    recording = 'host_after=environment(cpu)\nassert host_before == host_after, "Host environment changed during window"\nresult["host_before"] = host_before\nresult["host_after"] = host_after\nresult["sibling_activity_samples"] = activity_samples\n'
    expected = expected.replace(anchor, recording + anchor, 1)
    require(files["measure.py"].decode() == expected, "measure delta records raw ticks and host only")
    return load_functions(files["tool-source/evidence.py"], files["tool-source/matrix.py"])


class ArchivePath(PurePosixPath):
    def resolve(self, *args, **kwargs):
        require(self.is_absolute() and ".." not in self.parts, "absolute archived provenance path")
        return self


def no_pmu(report, config):
    require(config.get("perf_group") is None and report["sampling_mode"] == "paired-wall-time"
            and report["pmu"] is None, "paired wall-time report must contain no PMU samples")


@lru_cache(maxsize=4)
def load_functions(evidence, matrix):
    namespace = {"math": math, "random": random, "statistics": statistics, "Path": ArchivePath, "validate_pmu": no_pmu}
    for source, names in ((evidence, {"require", "positive_integer", "median", "reference_files", "validate_report", "bootstrap_log_mean"}),
                          (matrix, {"child_total_ns", "least_delayed_child", "arguments"})):
        tree = ast.parse(source)
        nodes = [n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name in names]
        require({n.name for n in nodes} == names, "preserved pure tool function inventory")
        # No imports or other top-level statements are compiled or executed.
        exec(compile(ast.Module(body=nodes, type_ignores=[]), "<hash-pinned-pure-tool-functions>", "exec"), namespace)
    return namespace


@lru_cache(maxsize=128)
def cached_bootstrap(serialized):
    tools = load_functions(bytes.fromhex(_TOOL_EVIDENCE_HEX), bytes.fromhex(_TOOL_MATRIX_HEX))
    return tools["bootstrap_log_mean"](json.loads(serialized), seed=0x20261214, resamples=2000)


def bootstrap(rows):
    return cached_bootstrap(json.dumps(rows, separators=(",", ":")))


def source_boundaries(before, after):
    old, new = before[COPY].decode(), after[COPY].decode()
    for name in re.findall(r"\bfn ([A-Za-z0-9_]+)\(", old):
        require(block(old, "fn " + name + "(") == block(new, "fn " + name + "("), "original append and existing kernels unchanged: " + name)
    require(block(before[ROOT_SOURCE].decode(), "fn copyMatchFromHistory(")
            == block(after[ROOT_SOURCE].decode(), "fn copyMatchFromHistory("), "Native dictionary/error/current-frame admission unchanged")
    root = after[ROOT_SOURCE].decode()
    require(block(root, "fn appendRepeatedMatch(")[1].strip()
            == "sequence_match_copy.appendExactSmallOrGeneric(output, written, repeat_start, match_len);", "Native current-output route")
    counts = {"src/zstd/source/compressed_block/execute.zig": (3, b"self.staging, written, 0, len - seed"),
              "src/zstd/source/compressed_block/fused_wrap.zig": (1, None),
              "src/zstd/source/compressed_block/staged_match.zig": (1, b"self.bytes, written, 0, len - seed"),
              "src/zstd/source/output_history.zig": (1, b"self.bytes, &cursor, 0, len - seed")}
    for name, (count, seed) in counts.items():
        expected = before[name].replace(b"match_copy.append(", b"match_copy.appendExactSmallOrGeneric(")
        if seed:
            call = b"match_copy.appendExactSmallOrGeneric(" + seed + b")"
            require(expected.count(call) == 1, "unique excluded ring seed continuation")
            expected = expected.replace(call, b"match_copy.append(" + seed + b")", 1)
        require(after[name] == expected and after[name].count(b"match_copy.appendExactSmallOrGeneric(") == count,
                "six current-output calls only; three ring seed continuations stay generic")
    helper = block(new, "fn appendExactSmallOrGeneric(")[1]
    require("match_len -% 3 <= 4" in helper and "appendNonOverlapping3(output, written, repeat_start)" in helper
            and "appendNonOverlapping4To7(output, written, repeat_start, match_len, false)" in helper
            and "append(output, written, repeat_start, match_len);" in helper, "exact small helper forbids wildcopy and retains append fallback")
    return {"source_current_output_calls": 6, "native_current_output_call": 1, "original_append_unchanged": True,
            "existing_kernel_bodies_unchanged": True, "dictionary_ring_seed_admission_unchanged": True, "exact_small_allows_wildcopy": False}


def verify_epoch(files, expected, before):
    after = subset(files, "source-after/")
    require(set(after) == set(expected["after"]) and len(after) == 11, "eleven changed source snapshots")
    require(apply_unified_patch(files["source.patch"], {n: before.get(n, b"") for n in after}) == after, "source patch reconstruction")
    identities, registry = document(files, "source-identity.json"), document(files, "registry.json")
    require(isinstance(identities, dict) and len(identities) == registry["source_identity_count"] == 3319, "whole source identity count")
    for name, digest in identities.items():
        safe_name(name)
        require(isinstance(digest, str) and HASH.fullmatch(digest), "source identity digest")
    require(sha(files["source-identity.json"]) == registry["source_identity_sha256"] == expected["identity_sha256"], "whole source identity SHA256")
    require(registry["sources"] == expected["after"], "registry changed-source identities")
    for name, blob in after.items():
        require(sha(blob) == expected["after"][name] == identities.get(name), "changed source SHA256: " + name)
    require(sha(files["source.patch"]) == expected["patch_sha256"] and registry["base_revision"] == BASE_REVISION
            and registry["final_source_frozen"] is True and registry["gate"] == CONFIG["gate"], "frozen patch/revision and unchanged global gates")
    return after


def overlap_extent_proof():
    """Check symbolic initialized access and logical extent for the 20 admitted geometries."""
    cases = 0
    for length in range(3, 8):
        for distance in range(1, length):
            destination, storage = 16, list(range(16)) + [None] * 16
            seed = storage[:destination]
            def read(start, count):
                require(0 <= start and start + count <= len(storage) and all(x is not None for x in storage[start:start + count]), "overlap reads initialized current output only")
                return storage[start:start + count]
            def write(start, values):
                require(destination <= start and start + len(values) <= destination + length, "overlap writes logical match extent only")
                storage[start:start + len(values)] = values
            repeat = destination - distance
            if length == 3:
                if distance == 1:
                    write(destination, read(repeat, 1) * 3)
                else:
                    small = read(repeat, 2)
                    write(destination, small)
                    write(destination + 2, small[:1])
            elif distance == 1:
                word = read(repeat, 1) * 4
                write(destination, word)
                write(destination + length - 4, word)
            elif distance == 2:
                small = read(repeat, 2)
                first = small * 2
                last = first if (length - 4) % 2 == 0 else [small[1], small[0]] * 2
                write(destination, first)
                write(destination + length - 4, last)
            else:
                if distance == 3:
                    write(destination, read(repeat, 3))
                first = read(repeat, 4)
                write(destination, first)
                last = read(repeat + length - 4, 4)
                write(destination + length - 4, last)
            expected = seed[:]
            for i in range(length):
                expected.append(expected[destination + i - distance])
            require(storage[:destination + length] == expected and all(x is None for x in storage[destination + length:]), "overlap symbolic output and untouched suffix")
            cases += 1
    return cases


def compare_variants(a, b):
    require(set(a) == set(b) and all(a[n] == b[n] for n in a if n != COPY), "overlap changes match_copy only; root/Source/tests/fixtures equal")
    expected = a[COPY].decode().replace("already validated. Only non-overlapping 3--7-byte matches use exact kernels;", "already validated. All 3--7-byte matches use exact kernels, including overlap;", 1)
    expected = expected.replace("if (match_len -% 3 <= 4 and written.* - repeat_start >= match_len)", "if (match_len -% 3 <= 4)", 1)
    expected = expected.replace("        if (match_len == 3)\n", "        if (written.* - repeat_start < match_len)\n            return appendOverlapping3To7(output, written, repeat_start, match_len);\n        if (match_len == 3)\n", 1)
    expected = expected.replace("pub inline fn preferErmsDoubling", CONFIG["overlap_insertion"] + "pub inline fn preferErmsDoubling", 1)
    require(b[COPY].decode() == expected, "overlap increment adds exact helper and dispatch only")
    require("written.* - repeat_start >= match_len" in block(a[COPY].decode(), "fn appendExactSmallOrGeneric(")[1], "nonoverlap distance admission")
    require("const last = output[repeat_start + match_len - 4 ..][0..4].*;\n            output[destination_start + match_len - 4 ..][0..4].* = last;" in b[COPY].decode(), "overlap tail loads after initialized first store")
    return {"only_production_file_changed": COPY, "symbolic_extent_cases": overlap_extent_proof(), "initialized_reads_only": True, "logical_write_extent_only": True}


def verify_builds(files, variant):
    registry = document(files, "registry.json")
    history = ([{"stage": "contracts", "exit": 1}] * 3 if variant == "nonoverlap" else []) + [{"stage": x, "exit": 0} for x in STAGES]
    require(registry["stages"] == history, "complete early/final stage history")
    expected_tests = {"contracts": 14, "ring-control": 12, "source-control": 97, "real-control": 39, "inplace-control": 13}
    filters = {"contracts": "Zstd exact small match routes", "ring-control": "Zstd source ring matches", "source-control": "Zstd source", "real-control": "zstd native decoder accepts", "inplace-control": "in-place and disjoint"}
    facts = {}
    for stage in STAGES:
        require(files.get(stage + ".exit", b"").strip() == b"0", "final build exit receipt: " + stage)
        argv = document(files, stage + ".command.json")
        target = "build-decode-compare" if stage == "probe-build" else "test-zstd"
        mode = "ReleaseFast" if stage == "probe-build" else "ReleaseSafe"
        require(argv[:5] == ["taskset", "-c", "6", "zig", "build"] and argv[-1] == target and "-Doptimize=" + mode in argv
                and "-Dtarget=x86_64-linux-gnu" in argv and "-Dcpu=skylake+pku+sgx" in argv and "-j1" in argv, "matched build target and CPU")
        if stage != "probe-build":
            require([x for x in argv if x.startswith("-Dzstd-test-filter=")] == ["-Dzstd-test-filter=" + filters[stage]], "exact validation filter")
        log = files[stage + ".log"].decode()
        summaries = re.findall(r"^Build Summary: (\d+)/(\d+) steps succeeded(?:; (\d+)/(\d+) tests passed)?\s*$", log, re.M)
        require(len(summaries) == 1 and len(re.findall(r"^Build Summary:", log, re.M)) == 1, "one successful final summary")
        steps, total, passed, test_total = summaries[0]
        require(steps == total and passed == test_total and (steps, passed)
                == (("11", "") if stage == "probe-build" else ("5", str(expected_tests[stage]))), "complete validation steps and test counts")
        require(re.search(r"^" + re.escape(target) + r" success$", log, re.M), "validation root success")
        facts[stage] = {"exit": 0, "steps": int(steps), "tests": int(passed) if passed else None}
    if "final-verification.json" in files:
        final = document(files, "final-verification.json")
        require(final["schema"] == "vort.zstd-exact-small-validation.v1" and final["variant"] == variant
                and final["stages"] == facts and final["adopted"] is False, "final verification binds actual build receipts")
        if variant == "nonoverlap":
            require(final["timing_complete"] is True, "complete nonoverlap timing receipt")
        elif "timing_complete" in final:
            require(final["timing_complete"] is ("aggregate.json" in files), "overlap timing receipt matches archived scope")
    return facts


def verify_early(files, before):
    facts = {}
    for i, name in enumerate(EARLY, 1):
        early = subset(files, name + "/")
        verify_epoch(early, CONFIG["early"][name], before)
        require(early["contracts.exit"].strip() == b"1" and document(early, "state.json")
                == {"stage": "contracts", "terminal": True, "exit": 1}, "preserved early failed exit/state")
        require(document(early, "registry.json")["stages"] == [{"stage": "contracts", "exit": 1}] * i, "preserved early failure history")
        require("Build Summary: 3/5 steps succeeded (1 failed); 13/14 tests passed (1 failed)" in early["contracts.log"].decode(), "original runtime route assumption failure")
        if "direct.exit" in early:
            require(early["direct.exit"].strip() == b"1" and "1 failed" in early["direct.log"].decode(), "original direct failed route receipt")
        facts[name] = {"exit": 1, "source_identity_sha256": CONFIG["early"][name]["identity_sha256"], "patch_sha256": CONFIG["early"][name]["patch_sha256"]}
    return facts


def task_for(manifest, workload):
    names = {"sao-full-cold": ("sao", "full", 3, "cold"), "sao-full-prepared": ("sao", "full", 3, "prepared"),
             "dickens-1m-prepared": ("dickens", "1048576", 3, "prepared"), "mozilla-full-prepared": ("mozilla", "full", 3, "prepared"),
             "nci-64k-cold": ("nci", "65536", 19, "cold"), "x-ray-64k-prepared": ("x-ray", "65536", 3, "prepared"), "xml-64k-cold": ("xml", "65536", 19, "cold")}
    name, size, level, lifecycle = names[workload]
    tasks = [t for t in manifest["tasks"] if t["fixture"]["key"] == f"zstd/{name}/{size}/{level}" and t["lifecycle"] == lifecycle]
    require(len(tasks) == 1, "one exact frozen lifecycle task")
    return tasks[0]


def verify_window(files, label, manifest, tools, candidate):
    summary = document(files, label + "/summary.json")
    match = re.fullmatch(r"(.+)-(\d+)-throughput", label)
    require(match is not None, "throughput window label")
    workload, cpu = match[1], int(match[2])
    require(cpu in CONFIG["gate"]["cpu_choices"] and summary["cpu"] == cpu, "fixed CPU choice and window affinity")
    task, cfg = task_for(manifest, workload), manifest["config"] | {"cpu": cpu}
    require(summary["fixture"] == task["fixture"]["key"], "window fixture")
    expected_probes = {"base": {"path": manifest["probe"], "sha256": manifest["probe_sha256"]},
                       "trial": {"path": candidate["executable"], "sha256": candidate["executable_sha256"]}}
    require(summary["probes"] == expected_probes, "window probe identities")
    require(summary["host_before"] == summary["host_after"] == manifest["environment"] | {"logical_cpu": cpu}, "host policy remained unchanged across window")
    sibling = (cpu + 8) % 16
    ticks = summary["sibling_activity_samples"]
    require(summary["sibling"] == sibling and len(ticks) == 2 and all(x["cpu"] == sibling for x in ticks), "two original sibling tick samples")
    before, after = (x["ticks"] for x in ticks)
    require(len(before) == len(after) == 8 and all(type(x) is int and x >= 0 for x in before + after)
            and all(a >= b for a, b in zip(after, before)), "eight raw monotonic CPU tick fields")
    busy = lambda x: sum(x[:3] + x[5:])
    rate = (busy(after) - busy(before)) / max(1, sum(after) - sum(before))
    require(rate == summary["sibling_busy"], "SMT busy fraction recomputed from raw ticks")
    require(files[label + ".exit"].strip() == b"0", "window subprocess exit receipt")
    argv = document(files, label + ".command.json")
    require(len(argv) == 6 and argv[1] == "-B" and PurePosixPath(argv[2]).name == "measure.py"
            and argv[-3:] == [str(cpu), workload, "throughput"], "window command scope")
    require(len(summary["paired"]) == 8, "eight outer AB/BA rounds")
    expected_names = {f"pair{i}-{role}-{child}.json" for i in range(8) for role in ("base", "trial") for child in range(3)}
    actual_names = {n[len(label) + 1:] for n in files if n.startswith(label + "/") and n != label + "/summary.json"}
    require(actual_names == expected_names, "all 48 child reports retained")
    strata, reconstructed = [], []
    for i, outer in enumerate(summary["paired"]):
        order = ["base", "trial"] if i % 2 == 0 else ["trial", "base"]
        require(outer["order"] == order and set(outer["child_times"]) == {"base", "trial"}, "outer AB/BA order")
        selected = {}
        for role in order:
            reports = []
            for child in range(3):
                raw = document(files, f"{label}/pair{i}-{role}-{child}.json")
                require(set(raw) == {"argv", "stderr", "probe"} and isinstance(raw["stderr"], str), "raw child receipt fields")
                expected_argv = ["taskset", "-c", str(cpu)] + tools["arguments"](expected_probes[role]["path"], task, manifest["references"], cfg)
                require(raw["argv"] == expected_argv, "raw child argv matches frozen lifecycle")
                tools["validate_report"](raw["probe"], task, manifest | {"config": cfg, "probe_sha256": expected_probes[role]["sha256"]}, verify_files=False)
                reports.append(raw["probe"])
            index = tools["least_delayed_child"](reports)
            record = {"selected": index, "vort_median_ns": [r["summary"]["vort_median_ns"] for r in reports]}
            require(outer["child_times"][role] == record, "least-delayed child uses combined Vort+reference time")
            selected[role] = reports[index]
        base, trial = selected["base"], selected["trial"]
        require([p["first"] for p in base["pairs"]] == [p["first"] for p in trial["pairs"]], "selected child inner order match")
        row = {"pairs": [{"first": b["first"], "vort_ns": t["vort_ns"], "reference_ns": b["vort_ns"]}
                         for b, t in zip(base["pairs"], trial["pairs"], strict=True)]}
        strata.append(row)
        ratio = base["summary"]["vort_median_ns"] / trial["summary"]["vort_median_ns"]
        reference = base["summary"]["reference_median_ns"] / trial["summary"]["reference_median_ns"]
        require(outer["candidate_over_baseline"] == ratio and outer["co_timed_libzstd"] == reference, "outer ratios from selected complete medians")
        reconstructed.append((ratio, reference))
    stat = bootstrap(strata)
    require(summary["bootstrap"] == stat and summary["geomean_median_ratio"] == gm(x[0] for x in reconstructed)
            and summary["reference_ratio"] == gm(x[1] for x in reconstructed), "window median GM and paired bootstrap replay")
    return summary, strata


def verify_pilot(files, variant="nonoverlap", expected_windows=9):
    global _TOOL_EVIDENCE_HEX, _TOOL_MATRIX_HEX
    tools = pure_tools(files)
    _TOOL_EVIDENCE_HEX, _TOOL_MATRIX_HEX = files["tool-source/evidence.py"].hex(), files["tool-source/matrix.py"].hex()
    manifest, candidate = document(files, "native-frozen.json"), document(files, "candidate.json")
    require(manifest["schema"] == "vort.decode-matrix.v1" and manifest["probe_sha256"] == document(files, "registry.json")["primary_sha256"]
            == "f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c", "primary f49 probe identity")
    reference = manifest["references"]["zstd"]
    require(reference["version"] == "1.6.0" and reference["file_sha256"][reference["path"]]
            == "ff67de9643e7cc0ce88265af3a6f4503c09ef107c094186980484751914ac9c8", "pinned reference library identity")
    require(manifest["config"]["rounds"] == 6 and manifest["config"]["warmup"] == 2
            and manifest["config"]["children"] == 3
            and (candidate["executable"], candidate["executable_sha256"]) == CANDIDATES[variant]
            and candidate["source_patch_sha256"] == CONFIG[variant]["patch_sha256"], "candidate and matched sampling schedule")
    require(candidate["source"]["revision"] == BASE_REVISION and candidate["source"]["sha256"] == document(files, "source-identity.json"), "candidate binds complete frozen source state")
    ready = document(files, "ready.json")
    require(ready == {"validation_terminal": True, "source_identity_sha256": CONFIG[variant]["identity_sha256"],
                      "candidate_sha256": candidate["executable_sha256"], "timing_started": False}, "pre-pilot ready receipt")
    selection = document(files, "selection.json")
    gate = CONFIG["gate"]
    workloads = gate["pilot_targets"] + gate["pilot_controls"]
    require(set(selection) == set(workloads), "fixed seven-row selection inventory")
    window_names = {n[:-len("/summary.json")] for n in files if n.endswith("-throughput/summary.json")}
    require(len(window_names) == expected_windows, "retained window count including SMT rejects")
    windows = {label: verify_window(files, label, manifest, tools, candidate) for label in sorted(window_names)}
    rows, strata, rejected, attempted = {}, [], [], set()
    for workload in workloads:
        item = selection[workload]
        require(1 <= len(item["attempts"]) <= len(gate["cpu_choices"]), "bounded attempt count")
        for index, attempt in enumerate(item["attempts"]):
            label = workload + "-" + str(gate["cpu_choices"][index]) + "-throughput"
            require(attempt["window"] == label and label in windows and label not in attempted, "fixed CPU retry order without replacement")
            attempted.add(label)
            qualified = windows[label][0]["sibling_busy"] <= gate["sibling_busy_max"]
            require(attempt["qualified"] is qualified, "SMT qualification comes only from raw ticks")
            if index + 1 < len(item["attempts"]):
                require(not qualified, "no performance-selected retry after qualification")
            if not qualified:
                rejected.append(label)
        label = item["selected"]
        require(label == item["attempts"][-1]["window"] and item["attempts"][-1]["qualified"] is True, "first qualified window selected")
        summary, target_strata = windows[label]
        low, high = summary["bootstrap"]["ci95"]
        rows[workload] = {"qualified": True, "window": label, "candidate_over_baseline": summary["geomean_median_ratio"],
                          "throughput_ci95": [1 / high, 1 / low], "cpu": summary["cpu"], "sibling_busy": summary["sibling_busy"]}
        if workload in gate["pilot_targets"]:
            strata.extend(target_strata)
    require(attempted == window_names and len(rejected) == expected_windows - len(workloads) and len(strata) == 32, "all rejects retained and exactly 32 target strata")
    target = [rows[n]["candidate_over_baseline"] for n in gate["pilot_targets"]]
    control = [rows[n]["candidate_over_baseline"] for n in gate["pilot_controls"]]
    stat = bootstrap(strata)
    low, high = stat["ci95"]
    advances = (gm(target) >= gate["target_geomean_min"] and high < gate["target_time_ci_high_max"]
                and rows["sao-full-cold"]["candidate_over_baseline"] >= gate["sao_cold_and_prepared_min"]
                and rows["sao-full-prepared"]["candidate_over_baseline"] >= gate["sao_cold_and_prepared_min"]
                and min(control) >= gate["every_control_min"] and min(target + control) >= gate["every_row_min"])
    aggregate = {"complete": True, "adopted": False, "full144_completed": False, "rows": rows,
                 "target_geomean": gm(target), "control_geomean": gm(control), "target_throughput_ci95": [1 / high, 1 / low],
                 "screen_can_advance": advances, "target_time_bootstrap": stat}
    require(document(files, "aggregate.json") == aggregate and advances is False, "aggregate replay preserves all unchanged performance gates")
    if variant == "nonoverlap" or "decision.json" in files:
        decision = document(files, "decision.json")
        require(decision["schema"] == "vort.zstd-exact-small-pilot-decision.v1" and decision["adopted"] is False
                and decision["screen_can_advance"] is False and decision["full144_run"] is False
                and decision["target_geomean"] == aggregate["target_geomean"] and decision["target_ci95"] == aggregate["target_throughput_ci95"]
                and decision["controls_geomean"] == aggregate["control_geomean"], "declared complete pilot rejects advance/full144/adoption")
    require(files["pilot.exit"].strip() == b"0" and document(files, "state.json") == {"phase": "complete", "terminal": True, "exit": 0}, "complete pilot terminal receipts")
    return {"windows_verified": expected_windows, "qualified_windows": 7, "SMT_rejected_windows": rejected, "child_reports_verified": 48 * expected_windows,
            "target_bootstrap_strata": 32, "aggregate": aggregate, "archived_timing_complete": True,
            "measurement_scope": manifest["environment"]["host_policy"], "decision": "REJECT_PILOT"}


def verify(blobs):
    members = check_inventory(blobs)
    require({n.split("/", 1)[0] for n in blobs if n != MANIFEST}
            == {"nonoverlap", "overlap", "source-audit", "overlap-source-audit"},
            "two variant and two passive source-audit prefixes")
    sources, builds, after_all, before_all = {}, {}, {}, {}
    for variant in ("nonoverlap", "overlap"):
        files = subset(blobs, variant + "/")
        before = subset(files, "source-before/")
        require(set(before) == set(CONFIG[variant]["before"]), "source preimage inventory")
        for n, digest in CONFIG[variant]["before"].items():
            require(sha(before[n]) == digest, "source preimage identity")
        boundaries = source_boundaries(before, subset(files, "source-after/"))
        after = verify_epoch(files, CONFIG[variant], before)
        sources[variant] = {"changed_files": sorted(after), "source_identity_count": 3319,
                            "source_identity_sha256": CONFIG[variant]["identity_sha256"], "patch_sha256": CONFIG[variant]["patch_sha256"],
                            "patch_reconstructed": True, "boundaries": boundaries}
        builds[variant] = verify_builds(files, variant)
        before_all[variant], after_all[variant] = before, after
    a, b = subset(blobs, "nonoverlap/"), subset(blobs, "overlap/")
    overlap = compare_variants(after_all["nonoverlap"], after_all["overlap"])
    require(a["wide.frame.hex"] == after_all["nonoverlap"]["src/zstd/sequence/exact_small_fixtures/wide.frame.hex"]
            and a["wide-unknown.frame.hex"] == after_all["nonoverlap"]["src/zstd/sequence/exact_small_fixtures/wide-unknown.frame.hex"], "four preserved same-frame wire copies")
    overlap_pilot = verify_pilot(b, "overlap")
    return {"schema": "vort.zstd-exact-small-copy-replay.v1", "complete_replay": True, "raw_members_verified": members,
            "sources": sources, "validation": builds, "early_nonoverlap_failures": verify_early(a, before_all["nonoverlap"]),
            "nonoverlap": verify_pilot(a), "overlap": {"scope": "complete-paired-screen", **overlap_pilot, **overlap},
            "predeclared_gate": CONFIG["gate"], "adopted": False, "advance_to_full144": False,
            "full144_completed": False, "source_or_probe_executions": 0, "build_executions": 0, "decode_executions": 0,
            "perf_executions": 0, "timing_executions": 0}


def check_result(result, published):
    require(result == published, "published replay result differs")


def reseal(blobs):
    blobs[MANIFEST] = json.dumps({name: sha(blob) for name, blob in sorted(blobs.items())
                                 if name != MANIFEST}, sort_keys=True).encode()


def change_json(blobs, name, mutate):
    value = document(blobs, name)
    mutate(value)
    blobs[name] = json.dumps(value, sort_keys=True).encode()


def negative_tests(blobs, result):
    cases = []
    def json_case(label, path, mutate):
        altered = dict(blobs)
        change_json(altered, path, mutate)
        reseal(altered)
        cases.append((label, lambda: verify(altered)))
    def byte_case(label, path, mutate):
        altered = dict(blobs); altered[path] = mutate(altered[path]); reseal(altered)
        cases.append((label, lambda: verify(altered)))
    raw = "nonoverlap/sao-full-cold-2-throughput/pair0-base-0.json"
    window = "nonoverlap/sao-full-cold-2-throughput/summary.json"
    byte_case("wildcopy-permission", "nonoverlap/source-after/" + COPY, lambda b: b.replace(b"repeat_start, match_len, false", b"repeat_start, match_len, true", 1))
    byte_case("overlap-read-before-first-store", "overlap/source-after/" + COPY, lambda b: b.replace(b"const last = output[repeat_start + match_len - 4", b"const last = output[repeat_start + match_len - 3", 1))
    byte_case("Source-ring-admission", "nonoverlap/source-after/src/zstd/source/output_history.zig", lambda b: b.replace(b"if (distance <= cursor)", b"if (distance <= cursor + 1)", 1))
    byte_case("missing-final-validation", "overlap/contracts.exit", lambda b: b"")
    byte_case("early-failure-forged-success", "nonoverlap/diagnostic-route-failure/contracts.exit", lambda b: b"0\n")
    json_case("report-warmup-dropped", raw, lambda v: v["probe"].update(warmup_pairs=v["probe"]["warmup_pairs"][1:]))
    json_case("report-validation-disabled", raw, lambda v: v["probe"]["validation"].update(guards_per_batch=False))
    json_case("report-reference-library-mixed", raw, lambda v: v["probe"]["loaded_shared_library_paths"].append("/tmp/libzstd.so.bad"))
    json_case("report-median-excludes-sample", raw, lambda v: v["probe"]["summary"].update(vort_median_ns=v["probe"]["summary"]["vort_median_ns"] + 1))
    json_case("least-delayed-selected-child", window, lambda v: v["paired"][0]["child_times"]["base"].update(selected=1))
    json_case("outer-AB-BA-order", window, lambda v: v["paired"][0].update(order=["trial", "base"]))
    json_case("raw-SMT-tick-field", window, lambda v: v["sibling_activity_samples"][1]["ticks"].__setitem__(0, v["sibling_activity_samples"][1]["ticks"][0] + 1))
    json_case("host-after-policy-change", window, lambda v: v["host_after"].update(governor="performance"))
    json_case("SMT-rejected-window-selected", "nonoverlap/selection.json", lambda v: v["sao-full-cold"].update(selected="sao-full-cold-11-throughput"))
    json_case("bootstrap-CI-mutation", window, lambda v: v["bootstrap"].update(ci95=[0.9, 0.99]))
    json_case("relaxed-global-gate", "nonoverlap/registry.json", lambda v: v["gate"].update(target_geomean_min=0.98))
    json_case("advance-despite-negative-pilot", "nonoverlap/aggregate.json", lambda v: v.update(screen_can_advance=True))
    json_case("full144-claim", "nonoverlap/decision.json", lambda v: v.update(full144_run=True))
    published = copy.deepcopy(result); published["overlap"]["aggregate"]["target_geomean"] = 1.2
    cases.append(("published-overlap-stats-invented", lambda: check_result(result, published)))
    rejected = []
    for label, run in cases:
        try:
            run()
        except (ValueError, KeyError, TypeError, IndexError) as error:
            rejected.append({"case": label, "rejected": True, "reason": str(error)})
        else:
            raise ValueError("negative semantic mutation accepted: " + label)
    require(len(rejected) >= 12, "semantic negative count")
    return {"all_rejected": True, "semantic_mutations": len(rejected), "cases": rejected}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT, help="directory containing raw.tar.xz and SHA256SUMS")
    parser.add_argument("--check", type=Path, help="compare the complete deterministic result with this JSON file")
    parser.add_argument("--negative-tests", action="store_true", help="also reject resealed semantic mutations in memory")
    args = parser.parse_args()
    os.sched_setaffinity(0, {0})
    blobs = load(args.root)
    result = verify(blobs)
    output = {"result": result, "negative_tests": negative_tests(blobs, result)} if args.negative_tests else result
    if args.check:
        check_result(output, parse_json(args.check.read_bytes()))
    print(json.dumps(output, indent=2, sort_keys=True))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, TypeError, IndexError, OSError, tarfile.TarError) as error:
        print("replay rejected: " + str(error), file=sys.stderr)
        sys.exit(1)
