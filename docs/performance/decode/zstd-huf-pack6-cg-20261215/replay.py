#!/usr/bin/env python3
"""Verify frozen pack6 Huf layout evidence using Python only; never execute a probe.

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
STAGES = ("probe-build", "contracts", "reservoir-control", "real-control")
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
    SOURCE_LOOKUP: "e031b3dc17ab01f05db1b0bba1e309f49d34301bd3152f7d13b1f92d0a46f69c",
    SOURCE_TESTS: "797fe9435929738ba736115431206be84773faa27bfb6c8bfb647f67660f9175",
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
    "candidate": ("0ec1187f27828d46e3ae9643d04021a1ce59da7a1b983e2911ecc176857eddd8",
                  "a51feedc121c94c0748aed1cbdd611c786b49d2d427648faf8b112cf73e9ee4e"),
}
EXPECTED_COUNTS = {
    "baseline": (2919, 698, 21, 100),
    "old_count_low": (2606, 621, 21, 95),
    "candidate": (2683, 631, 22, 75),
}
EXPECTED_SYMBOLS = {
    "baseline": "zstd.decodeFourStreamHuffmanReservoirNative",
    "old_count_low": "zstd.literals.huffman_count_low.reservoir",
    "candidate": "zstd.decodeFourStreamHuffmanReservoirNative",
}
EXPECTED_ADDRESS = {"baseline": 0x12B2480, "old_count_low": 0x12B4B80, "candidate": 0x12B2380}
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
OLD_COMMENT = b"/// decoding. Keeping the bit count as a full byte lets the hot X1 loop consume\n/// it directly after one 16-bit load; incomplete tables keep using `Table` and\n/// its explicit validity tag.\n"
NEW_COMMENT = b"/// decoding. The low six bits hold the count so a native 64-bit shift can use\n/// it directly. Placing the symbol above those bits allows its extraction to\n/// use any byte register; incomplete tables keep using `Table` and its tag.\n"
OLD_ENTRY = b"        pub const CompleteEntry = packed struct(u16) {\n            symbol: u8,\n            bit_count: u8,\n        };\n"
NEW_ENTRY = b"        pub const CompleteEntry = packed struct(u16) {\n            bit_count: u6,\n            symbol: u8,\n            padding: u2 = 0,\n        };\n"
SOURCE_IDENTITY_SHA = "2045f3222d2aa65f5caa6fdbc618d381ba043b4872d9c32c77d14f43257ffe38"
PATCH_SHA = "7dab7db11f45b5540cf7b4a0403f982d99402a5eca28bc1371d8c9c1db001a09"
OLD_SCOPE = "actual simple complete-entry swap versus immutable f49 and frozen scoped count-low; no timing"
SCOPE = "actual pack6 complete-entry layout versus immutable f49 and frozen scoped count-low; no timing"
RANGES = {"five": (0x12B2A60, 0x12B2D56, 176, 5, 11, 20, 20),
          "eight": (0x12B25B0, 0x12B29EF, 244, 5, 17, 32, 0)}
BASE_LOADS = [{"address": "0x12b2aa5", "register": "rbx", "stack_slot": "rbp-0x58"},
              {"address": "0x12b2ac3", "register": "r13", "stack_slot": "rbp-0xa0"},
              {"address": "0x12b2ae4", "register": "r11", "stack_slot": "rbp-0xa8"}]
GATE = {"cg": "one table word load/symbol, no count SHR/AND or added call/branch; five direct high-byte stores=0, output base stack loads<=1 vs7, five total stackrefs<=24, eight<=22, whole<=95 with rsp<=0x18, whole instructions<=698; if fail stop timing",
        "timing": "whole144>=1.03 with CI excluding parity; SAO cold/prepared>=1.20; every row>=0.98. frozen f49 primary plus simple/old countlow incremental screen if CG passes. No threshold relaxation."}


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


def instructions(blob):
    return [(int(m[1], 16), m[2], m[3], line) for line in blob.decode().splitlines()
            if (m := INS.match(line))]


def verify_sources(blobs, registry):
    before = {name: blobs["source-before/" + name] for name in SOURCE_BEFORE}
    after = {name: blobs["source-after/" + name] for name in CHANGED}
    require({n.removeprefix("source-before/") for n in blobs if n.startswith("source-before/")} == set(before), "source preimage inventory")
    require({n.removeprefix("source-after/") for n in blobs if n.startswith("source-after/")} == set(after), "three changed source snapshots")
    require(apply_unified_patch(blobs["source.patch"], dict(before, **{SOURCE_TESTS: b""})) == after, "source patch reconstruction")
    expected = replace_once(before[SOURCE_LOOKUP], OLD_COMMENT, NEW_COMMENT, "pack6 explanatory comment")
    expected = replace_once(expected, OLD_ENTRY, NEW_ENTRY, "pack6 entry fields")
    require(after[SOURCE_LOOKUP] == expected, "production scope must be pack6 entry fields and comment only")
    anchor = b"const decodeFourStreamHuffmanReservoir = if (builtin.target.ofmt == .wasm)\n"
    require(after[SOURCE_ROOT] == replace_once(before[SOURCE_ROOT], anchor, ROOT_BINDINGS + anchor, "test support insertion"), "root scope must be test bindings and wrappers only")
    for name, digest in SOURCE_BEFORE.items():
        require(sha(before[name]) == digest, "immutable source preimage: " + name)
    for name, digest in SOURCE_AFTER.items():
        require(sha(after[name]) == digest, "frozen changed-source identity: " + name)
    require(sha(blobs["source.patch"]) == PATCH_SHA, "frozen patch identity")
    identities = document(blobs, "source-identity.json")
    require(isinstance(identities, dict) and len(identities) == registry["source_identity_count"] == 3315, "whole-source identity count")
    for name, digest in identities.items():
        safe_name(name)
        require(isinstance(digest, str) and HASH.fullmatch(digest), "source identity digest")
    require(sha(blobs["source-identity.json"]) == SOURCE_IDENTITY_SHA, "whole-source identity SHA256")
    require(set(registry["sources"]) == set(CHANGED), "registry changed-source scope")
    for name, digest in registry["sources"].items():
        require(identities.get(name) == digest == sha(after[name]), "registry/whole-source/snapshot identity: " + name)
    require(registry["base_revision"] == BASE_REVISION and registry["final_source_frozen"] is True, "frozen source revision")
    require(registry["representation"] == "packed u16 count:u6 symbol:u8 padding:u2=0; raw=count|(symbol<<6); count1..11", "pack6 representation receipt")
    return {"changed_files": list(CHANGED), "before_sha256": SOURCE_BEFORE, "after_sha256": SOURCE_AFTER,
            "patch_sha256": PATCH_SHA, "patch_reconstructed": True,
            "production_delta": "CompleteEntry count:u6, symbol:u8, zero padding:u2 and explanatory comment",
            "root_delta": "test support bindings and two test wrappers", "representation": registry["representation"],
            "whole_source_identity_count": len(identities), "whole_source_identity_sha256": SOURCE_IDENTITY_SHA}


def counts(rows):
    return {"instructions": len(rows),
            "conditional_branches": sum(bool(re.search(r"\s+j(?!mp)[a-z]+\s", line)) for _, _, _, line in rows),
            "stack_references": sum(bool(re.search(r"\[(?:r|e)(?:sp|bp)[^]]*\]", line)) for _, _, _, line in rows),
            "word_loads": sum(op == "movzx" and "WORD PTR [r8+" in args for _, op, args, _ in rows),
            "high_byte_stores": [line.strip() for _, op, args, line in rows if op == "mov" and re.fullmatch(r"BYTE PTR \[[^]]+\],(?:ah|bh|ch|dh)", args)],
            "symbol_shr6": sum(op == "shr" and args.endswith(",0x6") for _, op, args, _ in rows)}


def register(name):
    if re.fullmatch(r"r\d+[dwb]?", name):
        return name.rstrip("dwb")
    aliases = {"eax": "rax", "ax": "rax", "al": "rax", "ah": "rax", "ebx": "rbx", "bx": "rbx", "bl": "rbx", "bh": "rbx",
               "ecx": "rcx", "cx": "rcx", "cl": "rcx", "ch": "rcx", "edx": "rdx", "dx": "rdx", "dl": "rdx", "dh": "rdx",
               "esi": "rsi", "si": "rsi", "sil": "rsi", "edi": "rdi", "di": "rdi", "dil": "rdi"}
    return aliases.get(name, name)


def raw_entry_chains(rows, scalar):
    loads = [i for i, (_, op, args, _) in enumerate(rows) if op == "movzx" and "WORD PTR [r8+" in args]
    witnesses = []
    for index, begin in enumerate(loads):
        end = loads[index + 1] if index + 1 < len(loads) else len(rows)
        raw = register(rows[begin][2].split(",")[0])
        chain = rows[begin + 1:end]
        # The same physical register later holds lookup indices and refill
        # counts. Stop at its next assignment after the symbol extraction.
        for stop, (_, op, args, _) in enumerate(chain):
            destination = register(args.split(",")[0])
            extraction = scalar and op == "shr" and args.endswith(",0x6")
            if destination == raw and op not in {"cmp", "test", "push", "shlx"} and not extraction:
                chain = chain[:stop]
                break
        shlx = [i for i, (_, op, args, _) in enumerate(chain) if op == "shlx" and register(args.split(",")[-1]) == raw]
        require(len(shlx) == 1, "each raw table entry feeds one SHLX count")
        extracts = [i for i, (_, op, args, _) in enumerate(chain) if op == "shr"
                    and register(args.split(",")[0]) == raw and args.endswith(",0x6")]
        if scalar:
            require(len(extracts) == 1 and shlx[0] < extracts[0]
                    and chain[extracts[0]][2].endswith(",0x6"), "SHLX raw count precedes corresponding symbol SHR6")
            transforms = [(op, args) for _, op, args, _ in chain[:extracts[0] + 1]
                          if op in {"and", "shr", "sar", "shl", "mov", "movzx", "movsx", "lea", "xor", "or"}
                          and register(args.split(",")[0]) == raw]
            require(transforms == [("shr", chain[extracts[0]][2])], "no count AND/SHR or extra raw-entry transformation")
        else:
            transforms = [(op, args) for _, op, args, _ in chain[:shlx[0] + 1]
                          if op in {"and", "shr", "sar", "shl", "mov", "movzx", "movsx", "lea", "xor", "or"}
                          and register(args.split(",")[0]) == raw]
            require(not transforms, "eight raw count reaches SHLX without count AND/SHR")
        witnesses.append({"load": hex(rows[begin][0]), "shlx": hex(chain[shlx[0]][0]),
                          "symbol_shr6": hex(chain[extracts[0]][0]) if scalar else None})
    return witnesses


def output_base_loads(rows):
    result = []
    for index, (pc, op, args, _) in enumerate(rows):
        match = re.fullmatch(r"(r[a-z0-9]+),QWORD PTR \[(rbp-0x[0-9a-f]+)\]", args) if op == "mov" else None
        if match is None:
            continue
        base, slot = match.groups()
        for _, next_op, next_args, _ in rows[index + 1:]:
            if next_op == "mov" and re.match(r"BYTE PTR \[" + re.escape(base) + r"(?:\+|-|\])", next_args):
                result.append({"address": hex(pc), "register": base, "stack_slot": slot})
                break
            if next_op not in {"cmp", "test", "push"} and register(next_args.split(",")[0]) == base:
                break
    return result


def verify_codegen(blobs, registry):
    metadata, decision = document(blobs, "codegen.json"), document(blobs, "cg-decision.json")
    require(set(metadata) == {"scope", *ROLES} and metadata["scope"] == SCOPE, "three actual pack6 static codegen roles")
    facts, role_rows = {}, {}
    for role in ROLES:
        identity = metadata[role]
        require(isinstance(identity["probe_sha256"], str) and HASH.fullmatch(identity["probe_sha256"]), "recorded probe digest")
        if role in IMMUTABLE_PROBES:
            require(identity["probe_sha256"] == IMMUTABLE_PROBES[role], "immutable " + role + " probe identity")
        require(len(identity["entries"]) == 1, role + " symbol inventory")
        entry = identity["entries"][0]
        require(entry["symbol"] == EXPECTED_SYMBOLS[role] and entry["asm"] == role + "-0.asm" and entry["code"] == role + "-0.code", role + " artifact binding")
        asm, code = blobs[entry["asm"]], blobs[entry["code"]]
        require(sha(asm) == entry["asm_sha256"] and sha(code) == entry["code_sha256"], role + " asm/code SHA256")
        rows, start = instructions(asm), int(entry["address"], 16)
        require(start == EXPECTED_ADDRESS[role] and rows and rows[0][0] == start, role + " symbol start")
        require(all(start <= pc < start + len(code) for pc, _, _, _ in rows)
                and all(a[0] < b[0] for a, b in zip(rows, rows[1:])), role + " instruction/frame bounds")
        actual = counts(rows)
        totals = (len(code), actual["instructions"], actual["conditional_branches"], actual["stack_references"])
        require(totals == tuple(entry[k] for k in ("bytes", "instructions", "conditional_branches", "stack_references")) == EXPECTED_COUNTS[role], role + " extractor counts")
        calls = [line.strip() for _, _, _, line in rows if re.search(r"\s+call\s", line)]
        subtractions = [line.strip() for _, _, _, line in rows if re.search(r"\s+sub\s+rsp,", line)]
        require(calls == entry["calls"] == [] and subtractions == entry["rsp_subtractions"], role + " calls/frame subtraction receipt")
        if role == "candidate":
            require(subtractions == [], "pack6 has no RSP subtraction")
        else:
            frame = "0x38" if role == "baseline" else "0x18"
            require(len(subtractions) == 1 and rows[7][1:3] == ("sub", "rsp," + frame), role + " reference frame")
        role_rows[role] = rows
        facts[role] = {"recorded_probe_sha256": identity["probe_sha256"], "symbol": entry["symbol"], "address": entry["address"],
                       "bytes": len(code), "instructions": actual["instructions"], "conditional_branches": actual["conditional_branches"],
                       "stack_references": actual["stack_references"], "calls": 0, "rsp_subtractions": subtractions,
                       "asm_sha256": sha(asm), "code_sha256": sha(code)}
    require(decision["schema"] == "vort.zstd-huf-pack6-cg-decision.v1" and decision["decision"] == "REJECT_NO_TIMING"
            and decision["advance_to_timing"] is False and decision["adopted"] is False, "pack6 static reject decision")
    require(decision["whole"] == metadata["candidate"]["entries"][0], "decision binds actual whole candidate")
    require(registry["gate"] == decision["limits"] == GATE, "predeclared CG and timing gates unchanged")
    loop_facts = document(blobs, "loop-facts.json")
    require(set(loop_facts) == set(RANGES), "two declared loop ranges")
    whole = role_rows["candidate"]
    start, size = EXPECTED_ADDRESS["candidate"], facts["candidate"]["bytes"]
    pcs = {row[0] for row in whole}
    ranges, selected = {}, {}
    for name, (lo, hi, ins_count, branch_count, stack_count, word_count, shr_count) in RANGES.items():
        record = loop_facts[name]
        require(int(record["start"], 16) == lo and int(record["end_exclusive"], 16) == hi
                and start <= lo < hi <= start + size and lo in pcs and hi in pcs, name + " complete instruction range")
        rows = [row for row in whole if lo <= row[0] < hi]
        actual = counts(rows)
        require(actual == {"instructions": ins_count, "conditional_branches": branch_count, "stack_references": stack_count,
                           "word_loads": word_count, "high_byte_stores": [], "symbol_shr6": shr_count}, name + " exact range counts")
        require(actual == {key: record[key] for key in actual}, name + " loop-facts count receipts")
        chains = raw_entry_chains(rows, name == "five")
        require(len(chains) == word_count, name + " one raw count SHLX per table entry")
        if name == "five":
            require(sum(op == "mov" and args.startswith("BYTE PTR [") for _, op, args, _ in rows) == word_count, "five one symbol store per entry")
        else:
            require(sum(op == "vpsrlw" and args.endswith(",0x6") for _, op, args, _ in rows) == 4, "eight four vector symbol SHR6 operations")
        selected[name] = rows
        ranges[name] = {"start_inclusive": hex(lo), "end_exclusive": hex(hi), "machine_bytes": hi - lo,
                        "code_sha256": sha(blobs["candidate-0.code"][lo - start:hi - start]), **actual, "raw_entry_chains": chains}
    bases = output_base_loads(selected["five"])
    require(bases == BASE_LOADS == decision["five_output_base_loads"], "all three actual output-base stack loads")
    failed = {"five_output_base_loads": {"actual": len(bases), "maximum": 1},
              "whole_conditional_branches": {"actual": facts["candidate"]["conditional_branches"], "maximum": 21}}
    require(failed == decision["failed_cg_gates"] and all(v["actual"] > v["maximum"] for v in failed.values()), "two unchanged failing CG limits")
    require(ranges["five"]["stack_references"] <= 24 and ranges["eight"]["stack_references"] <= 22
            and facts["candidate"]["stack_references"] <= 95 and facts["candidate"]["instructions"] <= 698, "remaining stack/instruction controls")
    for role in ROLES:
        require((facts[role]["asm_sha256"], facts[role]["code_sha256"]) == FROZEN_ARTIFACTS[role], role + " frozen asm/code identity")
    original = document(blobs, "scope-label-correction/codegen.json")
    receipt = document(blobs, "scope-label-correction/receipt.json")
    require(original["scope"] == receipt["old_scope"] == OLD_SCOPE
            and metadata["scope"] == receipt["new_scope"] == SCOPE and receipt["exit"] == 0,
            "scope label correction receipt")
    require({k: v for k, v in original.items() if k != "scope"}
            == {k: v for k, v in metadata.items() if k != "scope"}, "scope correction preserves all codegen facts")
    original_tool = blobs["scope-label-correction/codegen.py"]
    require(original_tool.count(OLD_SCOPE.encode()) == 1
            and blobs["codegen.py"] == original_tool.replace(OLD_SCOPE.encode(), SCOPE.encode(), 1),
            "scope correction changes extractor label only")
    return {"roles": facts, "ranges": ranges, "five_output_base_loads": bases, "failed_cg_gates": failed,
            "cg_gate_passed": False, "predeclared_limits": GATE, "stack_improvement_overrides_failed_gates": False,
            "scope_label_correction": {"old_scope": OLD_SCOPE, "new_scope": SCOPE, "only_scope_changed": True}}


def verify_validation(blobs, registry):
    require(registry["stages"] == [{"stage": stage, "exit": 0} for stage in STAGES], "four ordered successful stage receipts")
    state = document(blobs, "state.json")
    require(state == {"stage": "real-control", "terminal": True, "exit": 0}, "terminal real-control state")
    filters = {"contracts": "Zstandard complete Huffman entry layout", "reservoir-control": "persistent Huffman reservoir", "real-control": "zstd native decoder accepts"}
    facts, verification = {}, document(blobs, "final-verification.json")
    require(verification["schema"] == "vort.zstd-huf-pack6-verification.v1" and verification["decision"] == "REJECT_NO_TIMING"
            and verification["adopted"] is False and verification["timing_windows"] == 0, "final static verification scope")
    require(set(verification["stages"]) == set(STAGES), "final verification stage inventory")
    for stage in STAGES:
        require(blobs.get(stage + ".exit", b"").strip() == b"0", "validation exit receipt: " + stage)
        argv = document(blobs, stage + ".command.json")
        require(isinstance(argv, list) and all(isinstance(arg, str) for arg in argv)
                and argv[:5] == ["taskset", "-c", "6", "zig", "build"], "preserved validation command: " + stage)
        require("-Dtarget=x86_64-linux-gnu" in argv and "-Dcpu=skylake+pku+sgx" in argv and "-j1" in argv
                and "--summary" in argv and argv[argv.index("--summary") + 1] == "all", "matched validation build options: " + stage)
        target, mode = ("build-decode-compare", "ReleaseFast") if stage == "probe-build" else ("test-zstd", "ReleaseSafe")
        require(argv[-1] == target and "-Doptimize=" + mode in argv, "validation target/mode: " + stage)
        if stage in filters:
            require([x for x in argv if x.startswith("-Dzstd-test-filter=")] == ["-Dzstd-test-filter=" + filters[stage]], "validation test filter: " + stage)
        log = blobs[stage + ".log"].decode()
        summaries = re.findall(r"^Build Summary: (\d+)/(\d+) steps succeeded(?:; (\d+)/(\d+) tests passed)?\s*$", log, re.M)
        require(len(summaries) == 1 and len(re.findall(r"^Build Summary:", log, re.M)) == 1, "one successful terminal summary: " + stage)
        steps, total, passed, test_total = summaries[0]
        expected = ("11", "") if stage == "probe-build" else ("5", str({"contracts": 14, "reservoir-control": 12, "real-control": 39}[stage]))
        require((steps, passed) == expected and steps == total and passed == test_total, "complete validation summary: " + stage)
        require(re.search(r"^" + re.escape(target) + r" success$", log, re.M) is not None, "validation root success: " + stage)
        receipt = {"exit": 0, "successful_steps": int(steps), "total_steps": int(total),
                   "tests_passed": int(passed) if passed else None, "tests_total": int(test_total) if test_total else None}
        require(verification["stages"][stage] == receipt, "final verification/log binding: " + stage)
        facts[stage] = {**receipt, "command_sha256": sha(blobs[stage + ".command.json"]), "log_sha256": sha(blobs[stage + ".log"])}
    return facts


def verify(blobs):
    members = check_inventory(blobs)
    require(members == 36 and len(blobs) == 37, "pack6 final raw member count")
    for name in blobs:
        if name.endswith(".json"):
            reject_claims(document(blobs, name))
    registry = document(blobs, "registry.json")
    sources = verify_sources(blobs, registry)
    codegen = verify_codegen(blobs, registry)
    validation = verify_validation(blobs, registry)
    return {"schema": "vort.zstd-huf-pack6-cg-replay.v1", "complete_replay": True, "raw_members_verified": members,
            "sources": sources, "codegen": codegen, "validation": validation, "decision": "REJECT_NO_TIMING",
            "advance_to_timing": False, "timing_started": False, "adopted": False, "current_full144_completed": False,
            "full_gate_completed": False, "performance_claim": "none", "source_or_probe_executions": 0,
            "build_executions": 0, "decode_executions": 0, "perf_executions": 0, "timing_executions": 0}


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
    """Reseal member and metadata hashes before testing semantic mutations."""
    cases = []

    def json_case(label, name, mutate):
        altered = dict(blobs)
        change_json(altered, name, mutate)
        reseal(altered)
        cases.append((label, lambda: verify(altered)))

    def bytes_case(label, name, mutate, artifact=None):
        altered = dict(blobs)
        altered[name] = mutate(altered[name])
        if artifact:
            change_json(altered, "codegen.json", lambda v: v["candidate"]["entries"][0].update({artifact + "_sha256": sha(altered[name])}))
            change_json(altered, "cg-decision.json", lambda v: v["whole"].update({artifact + "_sha256": sha(altered[name])}))
        reseal(altered)
        cases.append((label, lambda: verify(altered)))

    def source_case(label, name, mutate):
        altered = dict(blobs)
        altered["source-after/" + name] = mutate(altered["source-after/" + name])
        rebuild_patch(altered)
        reseal(altered)
        cases.append((label, lambda: verify(altered)))

    source_case("count-field-width", SOURCE_LOOKUP, lambda b: b.replace(b"bit_count: u6,", b"bit_count: u8,", 1))
    source_case("nonzero-padding", SOURCE_LOOKUP, lambda b: b.replace(b"padding: u2 = 0,", b"padding: u2 = 1,", 1))
    source_case("root-production-change", SOURCE_ROOT, lambda b: b.replace(b"const decodeFourStreamHuffmanReservoir = if", b"const decodeFourStreamHuffmanReservoir = switch", 1))
    bytes_case("patch-range", "source.patch", lambda b: b.replace(b"@@ -130,16 +130,17 @@", b"@@ -131,16 +130,17 @@", 1))
    json_case("whole-source-identity", "source-identity.json", lambda v: v.update({"build.zig": "0" * 64}))
    bytes_case("missing-exit-receipt", "real-control.exit", lambda b: b"")
    bytes_case("failed-test-summary", "contracts.log", lambda b: b.replace(b"14/14 tests passed", b"13/14 tests passed"))
    json_case("stage-order", "registry.json", lambda v: v.update(stages=list(reversed(v["stages"]))))
    json_case("range-boundary", "loop-facts.json", lambda v: v["five"].update(end_exclusive="0x12b2d55"))
    json_case("range-stack-count", "loop-facts.json", lambda v: v["eight"].update(stack_references=16))
    bytes_case("actual-base-load-register", "candidate-0.asm", lambda b: b.replace(b"mov    rbx,QWORD PTR [rbp-0x58]", b"mov    r12,QWORD PTR [rbp-0x58]", 1), "asm")
    bytes_case("raw-count-before-shlx", "candidate-0.asm", lambda b: b.replace(b"shlx   r14,r13,r9", b"shlx   r14,r13,r8", 1), "asm")
    bytes_case("symbol-shift-width", "candidate-0.asm", lambda b: b.replace(b"shr    r9d,0x6", b"shr    r9d,0x5", 1), "asm")
    bytes_case("high-byte-symbol-store", "candidate-0.asm", lambda b: b.replace(b"BYTE PTR [rbx+rdx*1-0x4],r9b", b"BYTE PTR [rbx+rdx*1-0x4],bh", 1), "asm")
    bytes_case("machine-code-byte", "candidate-0.code", lambda b: bytes([b[0] ^ 1]) + b[1:], "code")
    json_case("relaxed-output-base-limit", "cg-decision.json", lambda v: v["failed_cg_gates"]["five_output_base_loads"].update(maximum=3))
    json_case("relaxed-whole-branch-limit", "cg-decision.json", lambda v: v["failed_cg_gates"]["whole_conditional_branches"].update(maximum=22))
    json_case("predeclared-gate-change", "registry.json", lambda v: v["gate"].update(cg=v["gate"]["cg"].replace("loads<=1", "loads<=3")))
    json_case("timing-despite-failed-cg", "cg-decision.json", lambda v: v.update(advance_to_timing=True))
    json_case("adoption-claim", "cg-decision.json", lambda v: v.update(adopted=True))
    json_case("full144-claim", "registry.json", lambda v: v.update(current_full144_completed=True))
    published = copy.deepcopy(result)
    published["codegen"]["cg_gate_passed"] = True
    cases.append(("published-cg-pass-claim", lambda: check_result(result, published)))
    rejected = []
    for label, run in cases:
        try:
            run()
        except (ValueError, KeyError, TypeError, IndexError) as error:
            rejected.append({"case": label, "rejected": True, "reason": str(error)})
        else:
            raise ValueError("negative semantic mutation accepted: " + label)
    require(len(rejected) >= 10, "negative semantic mutation count")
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
