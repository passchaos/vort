#!/usr/bin/env python3
"""Replay archived CG facts without ELF files, builds, or decoder execution."""

import argparse
import hashlib
import io
import json
import pathlib
import re
import tarfile


PROBES = {
    "baseline": "f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c",
    "original": "4b809e8792851850398ef430fbcdc946f3d8fd2d937c7d822a22bbf03dcf52e0",
    "end": "26c3c926ab13890c6a8bfdc3de9340c790642f86b338f759c4a77e7ec5c4a6e6",
}
SOURCES = {
    "original": "56a557c0e7971b5cef54449fa965ef88279b913345e3b4a2acc8360d9d50cf85",
    "end": "8c9c7498cb6eb07c5e1c5aa68960a35680e7446f0d8a74d6b0eb00da5a90aa81",
}
TEST_SHA = "7e70ae31b8ad23717de27d0d768f74a029e9f012ff6bd03f7ae8c45c3924d6c9"
STACK = re.compile(r"\[(?:r|e)(?:sp|bp)[^]]*\]")
INS = re.compile(r"^\s*([0-9a-f]+):\s+(\S+)\s*(.*)$")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(blob):
    return hashlib.sha256(blob).hexdigest()


def document(blobs, name):
    return json.loads(blobs[name])


def instructions(blob):
    result = []
    for line in blob.decode().splitlines(keepends=True):
        match = INS.match(line)
        if match:
            result.append((int(match[1], 16), match[2], match[3].rstrip("\n"), line))
    return result


def counts(rows):
    return {
        "instructions": len(rows),
        "conditional_branches": sum(op.startswith("j") and op != "jmp" for _, op, _, _ in rows),
        "stack_references": sum(bool(STACK.search(args)) for _, _, args, _ in rows),
        "calls": sum(op == "call" for _, op, _, _ in rows),
        "table_entry_loads": sum(op == "movzx" and "WORD PTR [" in args for _, op, args, _ in rows),
        "symbol_stores": sum(op == "mov" and args.startswith("BYTE PTR [") for _, op, args, _ in rows),
    }


def normalized(rows, lo, hi):
    result = []
    for _, op, args, _ in rows:
        args = re.sub(r"\s+<[^>]*>", "", args)
        if op.startswith("j"):
            target = int(args.split()[0], 16)
            args = "range+" + hex(target - lo) if lo <= target < hi else "outside@" + hex(target)
        result.append(op + " " + args)
    return ("\n".join(result) + "\n").encode()


def block(text, start):
    opening = text.index("{", start)
    depth, cursor = 1, opening + 1
    while depth:
        depth += (text[cursor] == "{") - (text[cursor] == "}")
        cursor += 1
    return text[opening + 1:cursor - 1]


def implementation(text):
    start = text.index("inline fn decodeFourStreamHuffmanReservoirImpl(")
    return block(text, text.index(") void {", start))


def verify_sources(blobs, summary):
    baseline = blobs[summary["baseline_source"]["path"]].decode()
    original = blobs[summary["scopes"]["original"]["source"]].decode()
    end = blobs[summary["scopes"]["end"]["source"]].decode()
    base_impl, old_impl, end_impl = map(implementation, (baseline, original, end))
    base_body = block(base_impl, base_impl.index("reservoirs[3].canDecodeFive(width))"))
    old_body = block(old_impl, old_impl.index("while (batches != 0) : (batches -= 1)"))
    end_body = block(end_impl, end_impl.index("while (chunk_end - output_positions[3] >= 5)"))
    compact = lambda text: re.sub(r"\s+", "", text)
    require(compact(base_body) == compact(old_body) == compact(end_body), "five-body identity")
    require(old_body == end_body, "original/end five-body bytes")
    require(block(base_impl, base_impl.index("if (width <= 7)")) == block(old_impl, old_impl.index("if (width <= 7)")) == block(end_impl, end_impl.index("if (width <= 7)")), "eight-body bytes")
    require(block(old_impl, old_impl.index("reservoirs[3].canDecodeFive(width))")) == base_body, "old reference body")
    for name in ("decodeCompleteFourStreamHuffman", "finishCompleteHuffmanStream"):
        parts = [block(text, text.index("inline fn " + name + "(")) for text in (baseline, original, end)]
        require(parts[0] == parts[1] == parts[2], name + " body")
    native = "noinline fn decodeFourStreamHuffmanReservoirNative("
    headers = [text[text.index(native):text.index("{", text.index(native))] for text in (baseline, original, end)]
    require(headers[0] == headers[1] == headers[2], "native runtime ABI")
    expected = original.replace("            var batches = @min(", "            const batches = @min(", 1)
    expected = expected.replace("            while (batches != 0) : (batches -= 1) {", "            const chunk_end = output_positions[3] + 5 * batches;\n            while (chunk_end - output_positions[3] >= 5) {", 1)
    require(end == expected, "end control-only delta")
    require(blobs[summary["scopes"]["original"]["tests"]] == blobs[summary["scopes"]["end"]["tests"]], "test source bytes")


def verify(blobs):
    summary = document(blobs, "data/summary.json")
    require(set(summary["scopes"]) == {"original", "end"}, "two independent scopes")
    require(summary["initial_compiler_failures_scope"] == "original_only", "compiler failure scope")
    require(summary["baseline_probe_sha256"] == PROBES["baseline"], "baseline probe identity")
    require(sha(blobs[summary["baseline_source"]["path"]]) == summary["baseline_source"]["sha256"], "baseline source hash")
    verify_sources(blobs, summary)
    range_count, facts = 0, {}
    for scope, info in summary["scopes"].items():
        require(info["decision"] == "REJECT_NO_TIMING" and info["advance_to_timing"] is False, scope + " decision")
        require(info["probe_sha256"] == PROBES[scope], scope + " probe identity")
        require(info["source_sha256"] == SOURCES[scope] == sha(blobs[info["source"]]), scope + " source identity")
        require(info["test_sha256"] == TEST_SHA == sha(blobs[info["tests"]]), scope + " test identity")
        meta, cg = document(blobs, info["metadata"]), document(blobs, info["cg"])
        require(cg["decision"] == "REJECT_NO_TIMING" and cg["advance_to_timing"] is False, scope + " CG stop")
        require(cg.get("actual_identity", cg.get("actual_identities")) == meta, scope + " metadata binding")
        role_rows = {}
        for role, identity in meta.items():
            if not isinstance(identity, dict) or "entries" not in identity:
                continue
            expected_probe = PROBES["baseline"] if role == "baseline" else PROBES["original"] if role == "original" else PROBES[scope]
            require(identity["probe_sha256"] == expected_probe, scope + "/" + role + " recorded probe")
            entry = identity["entries"][0]
            prefix = scope + "/cg/"
            asm, code = blobs[prefix + entry["asm"]], blobs[prefix + entry["code"]]
            require(sha(asm) == entry["asm_sha256"] and sha(code) == entry["code_sha256"], "whole asm/code hash")
            require(len(code) == entry["bytes"], "whole code size")
            rows = instructions(asm)
            actual = counts(rows)
            for key in ("instructions", "conditional_branches", "stack_references"):
                require(actual[key] == entry[key], "whole " + key)
            require(actual["calls"] == len(entry["calls"]) == 0, "whole calls")
            role_rows[role] = rows
            pcs = {row[0] for row in rows}
            start = int(entry["address"], 16)
            for name, record in cg["ranges"][role].items():
                lo, hi = int(record["start_inclusive"], 16), int(record["end_exclusive"], 16)
                require(start <= lo < hi <= start + len(code), "range bounds")
                require(lo in pcs and (hi in pcs or hi == start + len(code)), "range PC boundaries")
                selected = [row for row in rows if lo <= row[0] < hi]
                exact = "".join(row[3] for row in selected).encode()
                require(blobs[prefix + record["asm"]] == exact and sha(exact) == record["asm_sha256"], "range asm")
                sliced = code[lo - start:hi - start]
                require(blobs[prefix + record["code"]] == sliced and sha(sliced) == record["code_sha256"], "range code")
                require(len(sliced) == record.get("bytes", record.get("machine_bytes")), "range byte count")
                computed = counts(selected)
                for key in computed:
                    require(computed[key] == record[key], scope + "/" + role + "/" + name + " " + key)
                normalized_name = record["asm"][:-4] + ".branch-normalized.asm"
                require(blobs[prefix + normalized_name] == normalized(selected, lo, hi), "branch normalization")
                range_count += 1
        inner = cg["ranges"]["candidate"]["five-inner"]
        eight = cg["ranges"]["candidate"]["eight-loop"]
        inner_rows = [row for row in role_rows["candidate"] if int(inner["start_inclusive"], 16) <= row[0] < int(inner["end_exclusive"], 16)]
        require(not any(op == "cmp" for _, op, _, _ in inner_rows), "input checks moved outer")
        require(inner["table_entry_loads"] == inner["symbol_stores"] == 20, "five operations")
        expected_eight = (302, 5, 37) if scope == "original" else (300, 5, 35)
        require(tuple(eight[key] for key in ("instructions", "conditional_branches", "stack_references")) == expected_eight, "eight control")
        require(tuple(inner[key] for key in ("instructions", "conditional_branches", "stack_references")) == (167, 1, 12), "five inner counts")
        by_pc = {pc: (op, args) for pc, op, args, _ in role_rows["candidate"]}
        witnesses = [(0x12B2CA3, "[rbp-0x70]"), (0x12B2CC1, "[rbp-0x90]"), (0x12B2CE1, "[rbp-0x60]"), (0x12B2CFE, "[rbp-0x30]")] if scope == "original" else [(0x12B2CC0, "[rbp-0x38]"), (0x12B2CDE, "[rbp-0x98]"), (0x12B2CFE, "[rbp-0x78]"), (0x12B2D1A, "[rbp-0x60]")]
        for pc, slot in witnesses:
            require(by_pc[pc][0] == "mov" and slot in by_pc[pc][1] and not by_pc[pc][1].startswith("QWORD"), "four output-base reload witnesses")
        if scope == "end":
            require(by_pc[0x12B2CB0] == ("mov", "QWORD PTR [rbp-0x30],r10"), "end control save")
            require(by_pc[0x12B2E78] == ("mov", "r10,QWORD PTR [rbp-0x30]"), "end control restore")
            require(by_pc[0x12B2F58] == ("add", "r10,0xfffffffffffffffb") and by_pc[0x12B2F5C][0] == "jb", "end lowered backedge")
        else:
            require(by_pc[0x12B2F47] == ("dec", "rdx") and by_pc[0x12B2F4A][0] == "jne", "original budget backedge")
        state = document(blobs, info["state"])
        require(state["terminal"] is True and state["phase"] == "complete", "terminal validation state")
        require(state["events"] == [{"stage":item["stage"], "exit":0} for item in info["validation"]], "stage exits")
        for stage in info["validation"]:
            require(blobs[stage["exit"]].strip() == b"0", "exit receipt")
            log = blobs[stage["log"]].decode()
            require("Build Summary: " + str(stage["steps"]) + "/" + str(stage["steps"]) + " steps succeeded" in log, "successful build summary")
            if stage["tests"] is not None:
                require(str(stage["tests"]) + "/" + str(stage["tests"]) + " tests passed" in log, "test pass count")
            require(isinstance(document(blobs, stage["command"]), list), "preserved command argv")
        facts[scope] = {"decision":info["decision"], "probe_sha256":info["probe_sha256"], "source_sha256":info["source_sha256"], "five":[167,1,12], "eight":list(expected_eight), "validation_tests":[15,12,13], "probe_build_steps":11}
    for name, marker in (("first-validation", "comptime-only type 'comptime_int'"), ("second-validation", "operator == not allowed")):
        prefix = "original/initial-compiler-failures/" + name + "/"
        state = document(blobs, prefix + "state.json")
        require(state["terminal"] and state["phase"] == "failed" and state["events"] == [{"stage":"contracts", "exit":1}], "initial compile failure state")
        require(blobs[prefix + "contracts.exit"].strip() == b"1" and marker in blobs[prefix + "contracts.log"].decode(), "initial compile failure evidence")
    first_sha = "b84511fe62dc02fb86178c0d91aabfe3e72f32887c7284585f32b817f2c4e324"
    second_sha = "e3dadee4b92db1fff0023a1056fa31fb57a2a60f8c5d2065600f1e81e70b5f0d"
    require(summary["compiler_failure_test_hashes"] == [first_sha, second_sha], "compiler failure test identities")
    require(sha(blobs["original/source-origin/snapshot/src/zstd/literals/huffman_chunk_tests.zig"]) == first_sha, "initial test snapshot")
    require(sha(blobs["original/fixes/type-fix/huffman_chunk_tests.zig"]) == second_sha, "type-fix snapshot")
    require(sha(blobs["original/fixes/optional-fix/huffman_chunk_tests.zig"]) == TEST_SHA, "optional-fix snapshot")
    require(sha(blobs["original/source-origin/snapshot/src/zstd.zig"]) == SOURCES["original"], "unchanged initial production source")
    require(not any(name.startswith("end/initial-compiler-failures/") for name in blobs), "failure scope separation")
    return {"complete":True, "ranges_verified":range_count, "scopes":facts, "timing_eligible":False}


def load(root):
    index = json.loads((root / "archive-index.json").read_bytes())
    raw = (root / "raw.tar.xz").read_bytes()
    require(sha(raw) == index["raw_sha256"] and len(raw) == index["raw_bytes"], "raw archive binding")
    blobs = {}
    with tarfile.open(fileobj=io.BytesIO(raw), mode="r:xz") as archive:
        for member in archive:
            name = pathlib.PurePosixPath(member.name)
            require(member.isfile() and not name.is_absolute() and ".." not in name.parts and member.name not in blobs, "archive member safety")
            blobs[member.name] = archive.extractfile(member).read()
    require(set(blobs) == set(index["files"]), "archive member inventory")
    for name, blob in blobs.items():
        record = index["files"][name]
        require(sha(blob) == record["sha256"] and len(blob) == record["bytes"], "member identity: " + name)
    return blobs


def negative_checks(blobs):
    summary = document(blobs, "data/summary.json")
    cases = []
    def json_case(name, path, mutate):
        altered = dict(blobs)
        value = document(blobs, path)
        mutate(value)
        altered[path] = json.dumps(value).encode()
        cases.append((name, lambda: verify(altered)))
    json_case("decision", "data/summary.json", lambda value: value["scopes"]["end"].update(decision="ADVANCE_TO_TIMING"))
    json_case("probe-swap", "data/summary.json", lambda value: value["scopes"]["end"].update(probe_sha256=PROBES["original"]))
    json_case("range-count", "original/cg/cg-screen.json", lambda value: value["ranges"]["candidate"]["five-inner"].update(stack_references=11))
    json_case("range-boundary", "end/cg/cg-screen.json", lambda value: value["ranges"]["candidate"]["five-inner"].update(end_exclusive="0x12b2f63"))
    json_case("failure-scope", "data/summary.json", lambda value: value.update(initial_compiler_failures_scope="both"))
    altered = dict(blobs)
    normalized_name = "end/cg/candidate-five-inner.branch-normalized.asm"
    altered[normalized_name] = altered[normalized_name].replace(b"range+0x0", b"range+0x1")
    cases.append(("branch-normalization", lambda: verify(altered)))
    changed_source = dict(blobs)
    source_name = summary["scopes"]["end"]["source"]
    source = changed_source[source_name]
    start = source.index(b"while (chunk_end - output_positions[3] >= 5)")
    position = source.index(b"consume(entry.bit_count);", start)
    changed_source[source_name] = source[:position] + source[position:].replace(b"consume(entry.bit_count);", b"consume(entry.bit_count + 1);", 1)
    cases.append(("source-body", lambda: verify_sources(changed_source, summary)))
    results = []
    for name, check in cases:
        try:
            check()
        except (ValueError, KeyError):
            results.append({"case":name, "rejected":True})
        else:
            raise ValueError("negative case escaped: " + name)
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=pathlib.Path, default=pathlib.Path(__file__).resolve().parent)
    parser.add_argument("--negative-tests", action="store_true")
    args = parser.parse_args()
    blobs = load(args.root)
    result = verify(blobs)
    if args.negative_tests:
        result["negative_checks"] = negative_checks(blobs)
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
