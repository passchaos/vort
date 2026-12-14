#!/usr/bin/env python3
"""Verify frozen Huf layout evidence using Python only; never execute a probe.

Print the deterministic result to stdout. --check compares that whole result
with a published JSON file. --negative-tests also runs resealed semantic
mutations in memory; no files, builds, decodes, perf counters, or timings occur.
"""

import argparse
import copy
import difflib
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import re
import struct
import sys
import tarfile


ROOT = Path(__file__).resolve().parent
MANIFEST = "internal-SHA256SUMS.json"
ROLES = ("baseline", "old_count_low", "candidate")
STAGES = ("contracts", "reservoir-control", "real-control", "probe-build")
SOURCE_ROOT = "src/zstd.zig"
SOURCE_LOOKUP = "src/zstd/literals/huffman_lookup.zig"
SOURCE_TESTS = "src/zstd/literals/huffman_entry_layout_tests.zig"
CHANGED = (SOURCE_ROOT, SOURCE_LOOKUP, SOURCE_TESTS)
BASE_REVISION = "331f1b6c652e22f151ce53323ca69dd56752ea12"
SOURCE_BEFORE = {
    SOURCE_ROOT: "24faaefd3924aeca44e4a470db404ba385fc4a72fcefb2ccfcedc10b11b7e311",
    SOURCE_LOOKUP: "2f3382b2b018e493f06f9081337536ce0b342e7bfb1a00f6776919dd9acb478d",
}
SOURCE_AFTER = {
    SOURCE_ROOT: "f57463ca1b8937a286296d8cd307c12efb07f36772ccdd971a5faa0bf620ad14",
    SOURCE_LOOKUP: "60b3efe7025086a65d57a3d705f1a1f65b687d3653a93faace5ddbd404f66ef6",
    SOURCE_TESTS: "6b61faee2dabf50eb656101f9221ab820965a69d5e79ffc077d922b9156fa233",
}
IMMUTABLE_PROBES = {
    "baseline": "f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c",
    "old_count_low": "3a940e0745557f88c7dd0f6b1c1f9e1b9a54fbd0a6ddf8767562dd25922bbb73",
}
FROZEN_ARTIFACTS = {
    "baseline": ("52b33929ed3518020b08f25b6bd6362dfdd78ebb7846f1a7cdfa3217f4fa5652",
                 "cd6e39fa8e6961ea5e61576d174513b3c870176a8ddbb0203015e316e85622c5"),
    "old_count_low": ("826260ad03bc12dd1c48ab34a413a1a771fb274d86b2352b4c2221dc58ef3264",
                      "58b72ef2905e5b6d11320bf1dd881cc04830577c3bbeae856babd1b3b64512ac"),
    "candidate": ("55c0fdea4b6e539027bacd776e4c988a146809a6ccad17dca41faeaca7136c19",
                  "396add90018c3e7caa0222617546d1fb9e667a52a0a733285e5d05417b84c32b"),
}
EXPECTED_COUNTS = {
    "baseline": (2919, 698, 21, 100),
    "old_count_low": (2606, 621, 21, 95),
    "candidate": (2606, 621, 21, 95),
}
EXPECTED_SYMBOLS = {
    "baseline": "zstd.decodeFourStreamHuffmanReservoirNative",
    "old_count_low": "zstd.literals.huffman_count_low.reservoir",
    "candidate": "zstd.decodeFourStreamHuffmanReservoirNative",
}
EXPECTED_ADDRESS = {"baseline": 0x12B2480, "old_count_low": 0x12B4B80, "candidate": 0x12B2480}
CONSTANT_ADDRESS = {"old_count_low": 0x11790D0, "candidate": 0x1179090}
CONSTANT = bytes.fromhex("01030507090b0d0f")
HASH = re.compile(r"[0-9a-f]{64}\Z")
INS = re.compile(r"^\s*([0-9a-f]+):\s+(\S+)\s*(.*)$")
HUNK = re.compile(rb"@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@[^\n]*\n\Z")
CLAIMS = {"adopted", "advance_to_timing", "timing_started", "timing_completed", "timing_eligible",
          "full144_completed", "current_full144_completed", "full_gate_completed", "performance_leadership"}

ROOT_BINDINGS = b'''const HuffmanEntryLayoutTestSupport = struct {
    pub const Tree = StdZstdHuffmanTree;
    pub const Reader = ReverseBitReader;
    pub const bulk = decodeFourStreamHuffmanReservoir;
    pub const finish = finishCompleteHuffmanStream;
    pub const decode = decodeCompleteFourStreamHuffman;
};

test "Zstandard complete Huffman entry layout preserves table contracts" {
    try @import("zstd/literals/huffman_entry_layout_tests.zig").tables();
}

test "Zstandard complete Huffman entry layout preserves four-stream contracts" {
    try @import("zstd/literals/huffman_entry_layout_tests.zig").fourStreams(HuffmanEntryLayoutTestSupport);
}

'''
OLD_COMMENT = b'''/// it directly after one 16-bit load; incomplete tables keep using `Table` and
/// its explicit validity tag.
'''
NEW_COMMENT = b'''/// it from the low byte after one 16-bit load. This keeps symbol extraction off
/// the dependent lookup/consume chain; incomplete tables keep using `Table`
/// and its explicit validity tag.
'''
OLD_ENTRY = b'''        pub const CompleteEntry = packed struct(u16) {
            symbol: u8,
            bit_count: u8,
        };
'''
NEW_ENTRY = b'''        pub const CompleteEntry = packed struct(u16) {
            bit_count: u8,
            symbol: u8,
        };
'''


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


def verify_sources(blobs, registry):
    before = {name: blobs["source-before/" + name] for name in SOURCE_BEFORE}
    after = {name: blobs["source-after/" + name] for name in CHANGED}
    require({n.removeprefix("source-before/") for n in blobs if n.startswith("source-before/")}
            == set(before), "source preimage inventory")
    require({n.removeprefix("source-after/") for n in blobs if n.startswith("source-after/")}
            == set(after), "three changed source snapshots")
    originals = dict(before, **{SOURCE_TESTS: b""})
    patched = apply_unified_patch(blobs["source.patch"], originals)
    require(patched == after, "source patch reconstruction")
    expected = replace_once(before[SOURCE_LOOKUP], OLD_COMMENT, NEW_COMMENT, "complete entry comment")
    expected = replace_once(expected, OLD_ENTRY, NEW_ENTRY, "complete entry field swap")
    require(after[SOURCE_LOOKUP] == expected, "production scope must be field swap and comment only")
    anchor = b"const decodeFourStreamHuffmanReservoir = if (builtin.target.ofmt == .wasm)\n"
    expected = replace_once(before[SOURCE_ROOT], anchor, ROOT_BINDINGS + anchor, "test support insertion")
    require(after[SOURCE_ROOT] == expected, "root scope must be test bindings and wrappers only")
    for name, digest in SOURCE_BEFORE.items():
        require(sha(before[name]) == digest, "immutable source preimage: " + name)
    for name, digest in SOURCE_AFTER.items():
        require(sha(after[name]) == digest, "frozen changed-source identity: " + name)
    identities = document(blobs, "source-identity.json")
    require(isinstance(identities, dict), "whole-source identity map")
    for name, digest in identities.items():
        safe_name(name)
        require(isinstance(digest, str) and HASH.fullmatch(digest), "source identity digest")
    require(registry["source_identity_count"] == len(identities)
            and registry["source_identity_sha256"] == sha(blobs["source-identity.json"]), "whole-source identity receipt")
    require(set(registry["sources"]) == set(CHANGED) | {"build.zig", "build.zig.zon"}, "registry source scope")
    for name, digest in registry["sources"].items():
        require(identities.get(name) == digest, "registry/whole-source identity: " + name)
        if name in after:
            require(sha(after[name]) == digest, "registry/snapshot identity: " + name)
    initial = document(blobs, "initial-probe-build/registry.json")
    require(initial["base_revision"] == registry["base_revision"] == BASE_REVISION, "base revision")
    require(initial["sources"][SOURCE_ROOT] == SOURCE_BEFORE[SOURCE_ROOT]
            and initial["sources"][SOURCE_LOOKUP] == SOURCE_AFTER[SOURCE_LOOKUP]
            and SOURCE_TESTS not in initial["sources"], "initial build source epoch")
    initial_patch = apply_unified_patch(blobs["initial-probe-build/source.patch"], {SOURCE_LOOKUP: before[SOURCE_LOOKUP]})
    require(initial_patch == {SOURCE_LOOKUP: after[SOURCE_LOOKUP]}, "initial production-only patch")
    require(blobs["initial-probe-build/probe-build.exit"].strip() == b"0", "initial build exit receipt")
    require(initial["stages"] == [{"stage": "probe-build", "exit": 0}], "initial ordered stage receipt")
    initial_log = blobs["initial-probe-build/probe-build.log"].decode()
    require(re.findall(r"^Build Summary:.*$", initial_log, re.M) == ["Build Summary: 11/11 steps succeeded"]
            and re.search(r"^build-decode-compare success$", initial_log, re.M) is not None,
            "initial successful build summary")
    initial_command = document(blobs, "initial-probe-build/probe-build.command.json")
    require(isinstance(initial_command, list) and initial_command[:5] == ["taskset", "-c", "6", "zig", "build"]
            and initial_command[-1] == "build-decode-compare" and "-Doptimize=ReleaseFast" in initial_command,
            "initial build command scope")
    return {"changed_files": list(CHANGED), "before_sha256": SOURCE_BEFORE, "after_sha256": SOURCE_AFTER,
            "patch_sha256": sha(blobs["source.patch"]), "patch_reconstructed": True,
            "production_delta": "CompleteEntry byte field order and explanatory comment",
            "root_delta": "test support bindings and two test wrappers",
            "whole_source_identity_count": len(identities),
            "whole_source_identity_sha256": sha(blobs["source-identity.json"]),
            "initial_probe_scope": "production field swap before final test bindings",
            "initial_probe_build": {"exit": 0, "build_steps": 11,
                                    "command_sha256": sha(blobs["initial-probe-build/probe-build.command.json"]),
                                    "log_sha256": sha(blobs["initial-probe-build/probe-build.log"])}}


def instructions(blob):
    return [(int(m[1], 16), m[2], m[3], line) for line in blob.decode().splitlines()
            if (m := INS.match(line))]


def normalized(rows, start, size, constant=False):
    result = []
    pcs = {pc for pc, _, _, _ in rows}
    for pc, op, args, _ in rows:
        if op.startswith("j"):
            target = re.fullmatch(r"([0-9a-f]+)(?:\s+<[^>]+>)?", args)
            require(target is not None, "direct branch operands")
            address = int(target[1], 16)
            require(start <= address < start + size and address in pcs, "local branch instruction boundary")
            args = hex(address - start)
        elif "[rip" in args:
            require(constant and pc - start == 541 and op == "vmovq", "only verified RIP relocation may normalize")
            args = "xmm0,QWORD PTR [verified-identical-8-byte-constant]"
        result.append((pc - start, op, args))
    return result


def verify_codegen(blobs):
    metadata = document(blobs, "codegen.json")
    require(set(metadata) == {"scope", *ROLES} and "no timing" in metadata["scope"], "three codegen roles and static scope")
    rows_by_role, code_by_role, facts = {}, {}, {}
    for role in ROLES:
        identity = metadata[role]
        require(isinstance(identity["probe_sha256"], str) and HASH.fullmatch(identity["probe_sha256"]), "recorded probe digest")
        if role in IMMUTABLE_PROBES:
            require(identity["probe_sha256"] == IMMUTABLE_PROBES[role], "immutable " + role + " probe identity")
        require(len(identity["entries"]) == 1, role + " symbol inventory")
        entry = identity["entries"][0]
        require(entry["symbol"] == EXPECTED_SYMBOLS[role], role + " symbol")
        require(entry["asm"] == role + "-0.asm" and entry["code"] == role + "-0.code", role + " artifact paths")
        asm, code = blobs[entry["asm"]], blobs[entry["code"]]
        require(sha(asm) == entry["asm_sha256"] and sha(code) == entry["code_sha256"], role + " asm/code SHA256")
        rows = instructions(asm)
        start = int(entry["address"], 16)
        require(start == EXPECTED_ADDRESS[role] and rows and rows[0][0] == start, role + " symbol start")
        require(all(start <= pc < start + len(code) for pc, _, _, _ in rows)
                and all(a[0] < b[0] for a, b in zip(rows, rows[1:])), role + " instruction/frame range")
        counts = (len(code), len(rows),
                  sum(bool(re.search(r"\s+j(?!mp)[a-z]+\s", line)) for _, _, _, line in rows),
                  sum(bool(re.search(r"\[(?:r|e)(?:sp|bp)[^]]*\]", line)) for _, _, _, line in rows))
        require(counts == tuple(entry[key] for key in ("bytes", "instructions", "conditional_branches", "stack_references"))
                == EXPECTED_COUNTS[role], role + " extractor counts")
        calls = [line.strip() for _, _, _, line in rows if re.search(r"\s+call\s", line)]
        subtractions = [line.strip() for _, _, _, line in rows if re.search(r"\s+sub\s+rsp,", line)]
        require(calls == entry["calls"] == [], role + " call inventory")
        frame = "0x38" if role == "baseline" else "0x18"
        require(subtractions == entry["rsp_subtractions"] and len(subtractions) == 1
                and rows[7][1:3] == ("sub", "rsp," + frame)
                and rows[7][0] == start + 13, role + " stack frame subtraction")
        rows_by_role[role], code_by_role[role] = rows, code
        facts[role] = {"recorded_probe_sha256": identity["probe_sha256"], "symbol": entry["symbol"],
                       "address": entry["address"], "code_sha256": sha(code), "asm_sha256": sha(asm),
                       "bytes": counts[0], "instructions": counts[1], "conditional_branches": counts[2],
                       "stack_references": counts[3], "calls": 0, "rsp_subtraction_bytes": int(frame, 16)}
    decision = document(blobs, "cg-decision.json")
    require(decision["schema"] == "vort.zstd-huf-entry-layout-cg-decision.v1", "CG decision schema")
    require(decision["decision"] == "REJECT_NO_TIMING" and decision["advance_to_timing"] is False
            and decision["adopted"] is False, "static rejection decision")
    require(decision["instructions_equal_after_local_branches_and_verified_constant_relocation"] is True
            and decision["raw_code_sha_equal"] is False, "declared code comparison")
    require(len(decision["constant_references"]) == 2, "two constant receipts")
    receipts = {r["role"]: r for r in decision["constant_references"]}
    require(set(receipts) == {"old_count_low", "candidate"}, "constant role receipts")
    for role in ("old_count_low", "candidate"):
        code, rows, start = code_by_role[role], rows_by_role[role], EXPECTED_ADDRESS[role]
        receipt = receipts[role]
        constant = blobs[role + ".constant.bin"]
        require(constant == CONSTANT and len(constant) == 8, role + " actual constant bytes")
        require(receipt["value_hex"] == constant.hex() and receipt["sha256"] == sha(constant)
                and int(receipt["address"], 16) == CONSTANT_ADDRESS[role], role + " constant identity receipt")
        rip = [(pc, op, args) for pc, op, args, _ in rows if "[rip" in args]
        require(len(rip) == 1 and rip[0][:2] == (start + 541, "vmovq"), role + " single RIP instruction")
        match = re.fullmatch(r"xmm0,QWORD PTR \[rip\+0x([0-9a-f]+)\]\s+# ([0-9a-f]+) <[^>]+>", rip[0][2])
        require(match is not None, role + " RIP operand format")
        displacement = struct.unpack_from("<i", code, 545)[0]
        require(code[541:545] == bytes.fromhex("c5fa7e05")
                and start + 549 + displacement == CONSTANT_ADDRESS[role]
                and int(match[2], 16) == CONSTANT_ADDRESS[role]
                and int(match[1], 16) == displacement % (1 << 64), role + " verified 4-byte RIP displacement")
    old, candidate = code_by_role["old_count_low"], code_by_role["candidate"]
    differences = [i for i, (a, b) in enumerate(zip(old, candidate)) if a != b]
    require(len(old) == len(candidate) and differences == [545, 546], "exact machine-code differing byte offsets")
    masked_old, masked_candidate = bytearray(old), bytearray(candidate)
    masked_old[545:549] = masked_candidate[545:549] = b"\x00" * 4
    require(masked_old == masked_candidate, "all code bytes equal after one verified displacement mask")
    a = normalized(rows_by_role["old_count_low"], EXPECTED_ADDRESS["old_count_low"], len(old), True)
    b = normalized(rows_by_role["candidate"], EXPECTED_ADDRESS["candidate"], len(candidate), True)
    require(a == b, "all instructions equal after local branches and verified constant relocation")
    for role in ROLES:
        require((facts[role]["asm_sha256"], facts[role]["code_sha256"]) == FROZEN_ARTIFACTS[role],
                role + " frozen asm/code identity")
    return {"roles": facts, "instructions_compared": len(a), "normalized_instructions_equal": True,
            "raw_code_equal": False, "differing_code_byte_offsets": differences,
            "verified_rip_displacement_offset": 545, "verified_rip_displacement_bytes": 4,
            "masked_code_sha256": sha(masked_old), "masked_code_equal": True,
            "constant_bytes": 8, "constant_hex": CONSTANT.hex(), "constant_sha256": sha(CONSTANT)}


def reject_claims(value):
    if isinstance(value, dict):
        for key, item in value.items():
            if key in CLAIMS:
                require(item is False, "unsubstantiated timing/adoption/full-gate claim: " + key)
            if key in {"performance_claim", "timing_claim"}:
                require(item == "none", "unsubstantiated performance claim")
            reject_claims(item)
    elif isinstance(value, list):
        for item in value:
            reject_claims(item)


def verify_validation(blobs, registry):
    require(registry["final_source_frozen"] is True, "final source is frozen")
    stages = registry["stages"]
    initial_stages = document(blobs, "initial-probe-build/registry.json")["stages"]
    final_stages = [{"stage": stage, "exit": 0} for stage in STAGES]
    require(isinstance(stages, list) and len(stages) == 5 and initial_stages
            and stages[:1] == initial_stages[-1:] and stages[1:] == final_stages,
            "initial receipt followed by four ordered successful final stages")
    state = document(blobs, "state.json")
    require(state.get("terminal") is True and state.get("stage") == "probe-build"
            and state.get("exit") == 0, "terminal final probe-build state")
    facts = {}
    filters = {"contracts": "Zstandard complete Huffman entry layout",
               "reservoir-control": "persistent Huffman reservoir", "real-control": "zstd native decoder accepts"}
    for stage in STAGES:
        require(blobs.get(stage + ".exit", b"").strip() == b"0", "final validation exit receipt: " + stage)
        argv = document(blobs, stage + ".command.json")
        require(isinstance(argv, list) and all(isinstance(arg, str) for arg in argv)
                and argv[:5] == ["taskset", "-c", "6", "zig", "build"], "preserved validation command: " + stage)
        require("-Dtarget=x86_64-linux-gnu" in argv and "-Dcpu=skylake+pku+sgx" in argv
                and "-j1" in argv and "--summary" in argv and argv[argv.index("--summary") + 1] == "all",
                "matched validation build options: " + stage)
        target = "build-decode-compare" if stage == "probe-build" else "test-zstd"
        mode = "ReleaseFast" if stage == "probe-build" else "ReleaseSafe"
        require(argv[-1] == target and "-Doptimize=" + mode in argv, "validation target/mode: " + stage)
        if stage in filters:
            require([x for x in argv if x.startswith("-Dzstd-test-filter=")]
                    == ["-Dzstd-test-filter=" + filters[stage]], "validation test filter: " + stage)
        log = blobs[stage + ".log"].decode()
        summaries = re.findall(r"^Build Summary: (\d+)/(\d+) steps succeeded(?:; (\d+)/(\d+) tests passed)?\s*$", log, re.M)
        require(len(summaries) == 1 and len(re.findall(r"^Build Summary:", log, re.M)) == 1,
                "successful terminal Build Summary: " + stage)
        steps, total, passed, test_total = summaries[0]
        require(steps == total and int(steps) > 0 and (not passed or passed == test_total), "complete validation summary: " + stage)
        require(re.search(r"^" + re.escape(target) + r" success$", log, re.M) is not None, "validation root success: " + stage)
        if stage == "contracts":
            require((steps, passed) == ("5", "14"), "focused contract verification scope")
        elif stage == "probe-build":
            require((steps, passed) == ("11", ""), "final probe build scope")
        else:
            require((steps, passed) == ("5", "12" if stage == "reservoir-control" else "39"),
                    "control tests passed: " + stage)
        facts[stage] = {"exit": 0, "build_steps": int(steps), "tests_passed": int(passed) if passed else None,
                        "command_sha256": sha(blobs[stage + ".command.json"]), "log_sha256": sha(blobs[stage + ".log"])}
    return facts


def verify(blobs):
    members = check_inventory(blobs)
    for name in blobs:
        if name.endswith(".json"):
            reject_claims(document(blobs, name))
    registry = document(blobs, "registry.json")
    sources = verify_sources(blobs, registry)
    codegen = verify_codegen(blobs)
    validation = verify_validation(blobs, registry)
    return {"schema": "vort.zstd-huf-entry-layout-cg-replay.v1", "complete_replay": True,
            "raw_members_verified": members, "sources": sources, "codegen": codegen, "validation": validation,
            "decision": "REJECT_NO_TIMING", "advance_to_timing": False, "timing_started": False,
            "adopted": False, "current_full144_completed": False, "full_gate_completed": False,
            "performance_claim": "none", "historical_full144_is_current_candidate_evidence": False,
            "source_or_probe_executions": 0, "build_executions": 0, "decode_executions": 0,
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


def rebuild_patch(blobs):
    """Keep mutated source snapshots and hunks coherent for semantic tests."""
    blocks = []
    for name in CHANGED:
        old = blobs.get("source-before/" + name, b"").decode().splitlines(keepends=True)
        new = blobs["source-after/" + name].decode().splitlines(keepends=True)
        diff = list(difflib.unified_diff(old, new, fromfile="a/" + name if old else "/dev/null", tofile="b/" + name))
        if diff:
            blocks.append(("diff --git a/" + name + " b/" + name + "\n" + "".join(diff)).encode())
    blobs["source.patch"] = b"".join(blocks)


def negative_tests(blobs, result):
    """Reseal archive hashes so mutations must also face semantic checks."""
    cases = []

    def json_case(label, name, mutate):
        altered = dict(blobs)
        change_json(altered, name, mutate)
        reseal(altered)
        cases.append((label, lambda: verify(altered)))

    def bytes_case(label, name, mutate, role=None, kind=None):
        altered = dict(blobs)
        altered[name] = mutate(altered[name])
        if role:
            change_json(altered, "codegen.json", lambda v: v[role]["entries"][0].update({kind + "_sha256": sha(altered[name])}))
        reseal(altered)
        cases.append((label, lambda: verify(altered)))

    def source_case(label, name, mutate):
        altered = dict(blobs)
        altered["source-after/" + name] = mutate(altered["source-after/" + name])
        rebuild_patch(altered)
        reseal(altered)
        cases.append((label, lambda: verify(altered)))

    source_case("production-field-layout", SOURCE_LOOKUP, lambda b: b.replace(NEW_ENTRY, OLD_ENTRY))
    source_case("root-production-change", SOURCE_ROOT, lambda b: b.replace(b"const decodeFourStreamHuffmanReservoir = if", b"const decodeFourStreamHuffmanReservoir = switch", 1))
    bytes_case("patch-hunk-range", "source.patch", lambda b: b.replace(b"@@ -131,15 +131,16 @@", b"@@ -132,15 +131,16 @@", 1))
    altered = dict(blobs)
    del altered["real-control.exit"]
    reseal(altered)
    cases.append(("missing-final-validation-exit", lambda: verify(altered)))
    bytes_case("nonzero-final-validation-exit", "reservoir-control.exit", lambda b: b"1\n")
    bytes_case("failed-final-validation-summary", "contracts.log", lambda b: b.replace(b"14/14 tests passed", b"13/14 tests passed"))
    json_case("omitted-final-stage", "registry.json", lambda v: v.update(stages=[s for s in v["stages"] if s["stage"] != "probe-build"]))
    bytes_case("actual-constant-content", "candidate.constant.bin", lambda b: bytes([b[0] ^ 1]) + b[1:])
    bytes_case("code-outside-relocation", "candidate-0.code", lambda b: b[:100] + bytes([b[100] ^ 1]) + b[101:], "candidate", "code")
    bytes_case("code-invalid-rip-target", "candidate-0.code", lambda b: b[:545] + bytes([b[545] ^ 1]) + b[546:], "candidate", "code")
    bytes_case("asm-instruction-semantic", "candidate-0.asm", lambda b: b.replace(b"xor    ebx,ebx", b"xor    eax,eax", 1), "candidate", "asm")
    bytes_case("asm-local-branch-boundary", "candidate-0.asm", lambda b: b.replace(b"jb     12b24fb", b"jb     12b24fc", 1), "candidate", "asm")
    json_case("asm-frame-byte-range", "codegen.json", lambda v: v["candidate"]["entries"][0].update(bytes=2605))
    json_case("asm-stack-frame-subtraction", "codegen.json", lambda v: v["candidate"]["entries"][0].update(rsp_subtractions=["12b248d:\tsub    rsp,0x38"]))
    json_case("adoption-claim", "cg-decision.json", lambda v: v.update(adopted=True))
    json_case("timing-claim", "cg-decision.json", lambda v: v.update(advance_to_timing=True))
    json_case("current-full144-claim", "registry.json", lambda v: v.update(current_full144_completed=True))
    json_case("unfrozen-final-source", "registry.json", lambda v: v.update(final_source_frozen=False))
    published = copy.deepcopy(result)
    published["full_gate_completed"] = True
    cases.append(("published-full-gate-claim", lambda: check_result(result, published)))
    rejected = []
    for label, run in cases:
        try:
            run()
        except (ValueError, KeyError, TypeError, IndexError) as error:
            rejected.append({"case": label, "rejected": True, "reason": str(error)})
        else:
            raise ValueError("negative semantic mutation accepted: " + label)
    require(len(rejected) >= 8, "negative semantic mutation count")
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
