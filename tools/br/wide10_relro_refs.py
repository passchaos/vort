#!/usr/bin/env python3
"""Narrow sized 32-byte internal-function vtable proof inside complete GNU_RELRO.

No mutable .data, one-past CPU objects, unknown tables, TLS pointer arithmetic,
whole-global/debug proof, or performance authorization. Raw pointer and code bytes
are retained. Unproved data/callee closures never produce a normalization permit.
"""
import sys
sys.dont_write_bytecode = True
import argparse
from dataclasses import asdict, dataclass
import json
from pathlib import Path
import re
import struct
import subprocess
from wide10_membership_elf import ELF, ProofError, digest, need

SLOTS = ("Io.File.Writer.drain", "Io.File.Writer.sendFile", "Io.Writer.defaultFlush", "Io.Writer.defaultRebase")
ROOT = Path("/tmp/vort-br-wide10-matched-harness-20261201")
EXPECTED = {"scalar": "b4cd873d8abf343ceff71d4e6294c0ae73f6e2f49c7704682f1337cebe877dc2",
            "object": "729b669bf6d3cd2671cf4b1214b63be230411d63632d4443b6905ea659200247"}
PT_LOAD, PT_TLS, PT_GNU_RELRO, SHF_TLS = 1, 7, 0x6474E552, 0x400


@dataclass(frozen=True)
class Segment:
    index: int
    kind: int
    flags: int
    offset: int
    address: int
    physical: int
    file_size: int
    memory_size: int
    alignment: int


@dataclass(frozen=True)
class Instruction:
    address: int
    data: bytes
    mnemonic: str
    operands: str
    raw: str = ""


def instructions(text):
    result = []
    pattern = re.compile(r"^\s*([0-9a-fA-F]+):\s+((?:[0-9a-fA-F]{2}\s+)+)(.*?)\s*$")
    for line in text.splitlines():
        match = pattern.match(line)
        if match and match[3].strip():
            assembly = match[3].partition("#")[0].strip().split(None, 1)
            result.append(Instruction(int(match[1], 16), bytes.fromhex(match[2]), assembly[0], assembly[1] if len(assembly) > 1 else "", line))
    return result


class Image:
    def __init__(self, payload, path=None, observer=None):
        self.elf = ELF(payload)
        need(self.elf.kind == 2, "only frozen ET_EXEC ordinary-pointer images are supported")
        self.path, self.observer, self.cache = Path(path) if path else None, observer, {}
        header = struct.unpack_from("<16sHHIQQQIHHHHHH", payload)
        phoff, phsize, phnum = header[5], header[9], header[10]
        need(phnum > 0 and phsize == 56 and phoff + phnum * 56 <= len(payload), "invalid program header table")
        self.segments = []
        for index in range(phnum):
            row = struct.unpack_from("<IIQQQQQQ", payload, phoff + index * 56)
            item = Segment(index, *row)
            need(item.file_size <= item.memory_size and item.offset + item.file_size <= len(payload), "invalid program segment extent")
            need(item.address + item.memory_size < 1 << 64, "segment address overflow")
            self.segments.append(item)

    def normal_extent(self, address, size, executable=False, readonly=False):
        need(size > 0, "normal pointer extent must be nonempty")
        sections = [section for section in self.elf.sections.values() if section.flags & 2 and not section.flags & SHF_TLS
                    and section.kind != 8 and section.address <= address and address + size <= section.address + section.size]
        need(len(sections) == 1, "ordinary non-TLS section extent missing/ambiguous")
        section = sections[0]
        need(not executable or section.flags & 4 and not section.flags & 1, "function code is not nonwritable executable data")
        need(not readonly or not section.flags & (1 | 4), "readonly byte record is mutable/executable")
        segments = [segment for segment in self.segments if segment.kind == PT_LOAD
                    and segment.address <= address and address + size <= segment.address + segment.file_size]
        need(len(segments) == 1, "ordinary pointer lacks one complete file-backed PT_LOAD")
        segment = segments[0]
        need(segment.flags & 4, "ordinary pointer PT_LOAD is not readable")
        need(not executable or segment.flags & 1 and not segment.flags & 2, "function code PT_LOAD is not executable/read-only")
        offset = section.offset + address - section.address
        need(offset == segment.offset + address - segment.address, "section/PT_LOAD file mapping disagrees")
        return section, self.elf.payload[offset:offset + size], segment

    def function(self, address, required_name=None):
        candidates = [symbol for symbol in self.elf.symbols if symbol.kind == 2 and symbol.size > 0 and symbol.value == address
                      and symbol.section in self.elf.sections and not self.elf.sections[symbol.section].flags & SHF_TLS]
        if required_name:
            need(any(symbol.name == required_name for symbol in candidates), "slot does not point to its precise expected FUNC start")
        extents = {(symbol.section, symbol.value, symbol.size) for symbol in candidates}
        need(len(extents) == 1, "precise FUNC start/extent is missing or ambiguous")
        symbol = candidates[0]
        section, payload, _ = self.normal_extent(address, symbol.size, executable=True)
        need(section.index == symbol.section, "FUNC symbol/ordinary section mapping differs")
        return {"address": address, "size": symbol.size, "section": section.index,
                "names": sorted({symbol.name for symbol in candidates}), "bytes": payload.hex(), "sha256": digest(payload)}

    def named_function(self, name):
        candidates = [symbol for symbol in self.elf.symbols if symbol.name == name and symbol.kind == 2
                      and symbol.section in self.elf.sections and symbol.size > 0]
        extents = {(symbol.section, symbol.value, symbol.size) for symbol in candidates}
        need(len(extents) == 1, "named caller FUNC is missing or ambiguous")
        return self.function(candidates[0].value, name)

    def code(self, function):
        key = (function["address"], function["size"])
        if key in self.cache:
            return self.cache[key]
        if self.observer:
            rows = self.observer(function)
        else:
            need(self.path is not None, "actual disassembly observer required")
            argv = ["objdump", "-d", "-z", "-w", "-M", "intel", "--start-address=" + hex(key[0]),
                    "--stop-address=" + hex(key[0] + key[1]), str(self.path)]
            output = subprocess.run(argv, capture_output=True, text=True)
            need(output.returncode == 0, "read-only disassembly failed")
            rows = instructions(output.stdout)
        expected = key[0]
        payload = bytes.fromhex(function["bytes"])
        for row in rows:
            need(row.address == expected and row.data == payload[row.address - key[0]:row.address - key[0] + len(row.data)],
                 "disassembly is not a byte-exact contiguous FUNC observation")
            expected += len(row.data)
        need(expected == key[0] + key[1], "complete FUNC code extent is not observed")
        self.cache[key] = rows
        return rows


def relocation_width(image, relocation):
    known = {0: 0, 1: 8, 2: 4, 4: 4, 6: 8, 7: 8, 8: 8, 10: 4, 11: 4, 16: 8, 17: 8, 18: 8, 36: 16, 37: 8}
    if relocation.kind == 5:
        size = image.elf.symbol_for(relocation).size
        need(size > 0, "COPY dynamic relocation width unknown")
        return size
    need(relocation.kind in known, "unrecognized dynamic relocation width prevents overlap proof")
    return known[relocation.kind]


def inspect_reference(image, caller_name="decode.compare.main", instruction_offset=388, slot_names=SLOTS):
    caller = image.named_function(caller_name)
    rows = image.code(caller)
    address = caller["address"] + instruction_offset
    row = next((row for row in rows if row.address == address), None)
    need(row is not None, "reference is not at an observed instruction boundary")
    data = row.data
    need(row.mnemonic == "lea" and len(data) == 7 and 0x48 <= data[0] <= 0x4F and data[1] == 0x8D
         and data[2] & 0xC7 == 5, "only an encoded RIP LEA64 reference is supported")
    register_index = (data[2] >> 3 & 7) + (8 if data[0] & 4 else 0)
    registers = ("rax", "rcx", "rdx", "rbx", "rsp", "rbp", "rsi", "rdi") + tuple(f"r{i}" for i in range(8, 16))
    destination = registers[register_index]
    need(re.fullmatch(re.escape(destination) + r",\[rip(?:[+-]0x[0-9a-fA-F]+)?\]", row.operands),
         "decoded RIP register/addressing text disagrees with encoding")
    encoded_displacement = int.from_bytes(data[3:], "little", signed=True)
    textual = re.search(r"\[rip(?:([+-])0x([0-9a-fA-F]+))?\]", row.operands)
    value = int(textual[2], 16) if textual[2] else 0
    if textual[1] == "-":
        value = -value
    elif value >= 1 << 63:
        value -= 1 << 64
    need(value == encoded_displacement, "RIP displacement text disagrees with encoded target")
    pointer = address + 7 + encoded_displacement
    candidates = [symbol for symbol in image.elf.symbols if symbol.kind == 1 and symbol.size > 0
                  and symbol.section in image.elf.sections and not image.elf.sections[symbol.section].flags & SHF_TLS
                  and symbol.value <= pointer < symbol.value + symbol.size]
    extents = {(symbol.section, symbol.value, symbol.size) for symbol in candidates}
    need(len(extents) == 1, "sized ordinary OBJECT extent missing/ambiguous; one-past is excluded")
    symbol = candidates[0]
    need(symbol.value == pointer and symbol.size == len(slot_names) * 8 == 32, "only a complete four-qword OBJECT vtable start is supported")
    section, payload, load = image.normal_extent(pointer, symbol.size)
    need(section.index == symbol.section and section.name == ".data.rel.ro" and section.kind == 1
         and section.flags & 3 == 3 and not section.flags & (4 | SHF_TLS), "OBJECT is not the narrow normal .data.rel.ro class")
    covers = [segment for segment in image.segments if segment.kind == PT_GNU_RELRO
              and segment.address <= pointer and pointer + symbol.size <= segment.address + segment.memory_size]
    need(len(covers) == 1, "one complete PT_GNU_RELRO must cover the entire OBJECT")
    overlaps = []
    for relocation in image.elf.relocations:
        width = relocation_width(image, relocation)
        if width and relocation.offset < pointer + symbol.size and pointer < relocation.offset + width:
            overlaps.append(asdict(relocation))
    need(not overlaps, "dynamic relocation overlaps the vtable pointer bytes")
    slots = []
    for index, name in enumerate(slot_names):
        raw = payload[index * 8:index * 8 + 8]
        target = int.from_bytes(raw, "little")
        function = image.function(target, name)
        target_rows = image.code(function)
        function["code_observations"] = [asdict(row) | {"data": row.data.hex()} for row in target_rows]
        function["direct_callee_observations"] = []
        function["address_like_immediate_observations"] = []
        for instruction in target_rows:
            for literal in re.findall(r"(?:^|,)\s*(0x[0-9a-fA-F]+)(?=\s*$|,)", instruction.operands):
                try:
                    mapped, _, _ = image.normal_extent(int(literal, 16), 1)
                except ProofError:
                    continue
                function["address_like_immediate_observations"].append({"instruction_offset": instruction.address - function["address"],
                    "literal": literal, "mapped_section": mapped.name, "normalization_permit": False})
            if len(instruction.data) == 5 and instruction.data[0] in (0xE8, 0xE9):
                callee_address = instruction.address + 5 + int.from_bytes(instruction.data[1:], "little", signed=True)
                if not function["address"] <= callee_address < function["address"] + function["size"]:
                    try:
                        callee = image.function(callee_address)
                        evidence = {"exact_FUNC_start": True, **callee}
                    except ProofError as error:
                        evidence = {"exact_FUNC_start": False, "unknown_reason": str(error)}
                    function["direct_callee_observations"].append({"instruction_offset": instruction.address - function["address"],
                        "address": callee_address, "callee_identity": evidence, "full_callee_closure_proved": False})
        slots.append({"index": index, "offset": index * 8, "width": 8, "required_name": name, "raw_pointer_bytes": raw.hex(),
                      "pointer": target, "function": function})
    return {"reference_shape_proved": True, "caller_name": caller_name, "caller_address": caller["address"],
            "instruction_offset": instruction_offset, "instruction_address": address, "instruction_bytes": data.hex(),
            "instruction_mnemonic": row.mnemonic, "instruction_operands": row.operands, "destination_register": destination,
            "OBJECT": {"address": pointer, "size": symbol.size, "section": section.name, "section_flags": section.flags,
                       "aliases": [asdict(symbol) for symbol in candidates], "raw_bytes": payload.hex(), "raw_sha256": digest(payload)},
            "normal_PT_LOAD": asdict(load), "whole_PT_GNU_RELRO": asdict(covers[0]),
            "dynamic_relocation_overlaps": overlaps, "slots": slots, "performance_authorized": False}


def rip_span(data):
    """Prove only the actual mod=00/rm=101 disp32 location, including trailing immediates."""
    index = 0
    while index < len(data) and (data[index] in (0x66, 0xF0, 0xF2, 0xF3, 0x2E, 0x36, 0x3E, 0x26, 0x64, 0x65)
                                or 0x40 <= data[index] <= 0x4F):
        index += 1
    if index >= len(data) or data[index] == 0x67:
        return None
    if data[index] == 0xC5:
        index += 3
    elif data[index] == 0xC4:
        index += 4
    elif data[index] == 0x62:
        index += 5
    else:
        if data[index] == 0x0F:
            index += 1
            if index >= len(data):
                return None
            if data[index] in (0x38, 0x3A):
                index += 1
        index += 1
    return (index + 1, 4) if index < len(data) and data[index] & 0xC7 == 5 and index + 5 <= len(data) else None


def code_comparison(left, right):
    """Known instruction changes fail; unresolved RIP/callee closures stay unknown.

    Unresolved bytes are retained in both observations. Their spans are only
    classified for difference diagnosis; they never become an equality proof.
    """
    need(left["required_name"] == right["required_name"], "vtable slot order/identity changed")
    a, b = left["function"], right["function"]
    if a["size"] != b["size"]:
        return {"decision": "reject", "known_change": "same named FUNC extent differs", "closure_proved": False}
    ar, br = a["code_observations"], b["code_observations"]
    am = {row["address"] - a["address"]: row for row in ar}
    bm = {row["address"] - b["address"]: row for row in br}
    if set(am) != set(bm):
        return {"decision": "reject", "known_change": "same named FUNC instruction boundaries differ", "closure_proved": False}
    unknown, changed = [], []
    for side, function in (("scalar", a), ("object", b)):
        unknown.extend({"side": side, "reason": "address-like immediate data/pointer semantics unproved", **item}
                       for item in function.get("address_like_immediate_observations", []))
    callee_pairs = []
    ac = {row["instruction_offset"]: row for row in a.get("direct_callee_observations", [])}
    bc = {row["instruction_offset"]: row for row in b.get("direct_callee_observations", [])}
    for offset in sorted(set(ac) | set(bc)):
        x, y = ac.get(offset), bc.get(offset)
        if not x or not y or not x["callee_identity"].get("exact_FUNC_start") or not y["callee_identity"].get("exact_FUNC_start"):
            unknown.append({"offset": offset, "reason": "direct callee exact FUNC identity is unproved"})
            continue
        ca, cb = x["callee_identity"], y["callee_identity"]
        names = [tuple(sorted(re.sub(r"__anon_\d+", "__anon_#", name) for name in row["names"])) for row in (ca, cb)]
        if names[0] != names[1] or ca["size"] != cb["size"]:
            changed.append({"offset": offset, "reason": "direct callee precise name/extent changed", "names": names})
        callee_pairs.append({"offset": offset, "names": names, "exact_FUNC_start": True,
                             "raw_code_sha256": [ca["sha256"], cb["sha256"]], "full_closure_proved": False})
    for offset in sorted(am):
        x, y = am[offset], bm[offset]
        xb, yb = bytes.fromhex(x["data"]), bytes.fromhex(y["data"])
        allowed = set()
        if x["mnemonic"] != y["mnemonic"] or len(xb) != len(yb):
            changed.append({"offset": offset, "reason": "opcode/instruction shape changed"})
            continue
        # Only direct relative branch/call encodings identify an address field.
        direct = len(xb) == 5 and xb[0] in (0xE8, 0xE9) and yb[0] == xb[0]
        if direct:
            ax = x["address"] + 5 + int.from_bytes(xb[1:], "little", signed=True)
            by = y["address"] + 5 + int.from_bytes(yb[1:], "little", signed=True)
            inside_a = a["address"] <= ax < a["address"] + a["size"]
            inside_b = b["address"] <= by < b["address"] + b["size"]
            if inside_a and inside_b:
                if ax - a["address"] != by - b["address"]:
                    changed.append({"offset": offset, "reason": "local branch/call target offset changed"})
            else:
                # Named direct call target text is observable but its full code
                # dependency is intentionally not proven by this narrow class.
                labels = [re.search(r"<(.*)>", row["operands"]) for row in (x, y)]
                names = [re.sub(r"__anon_\d+", "__anon_#", m.group(1)) if m else None for m in labels]
                if None in names:
                    unknown.append({"offset": offset, "reason": "direct callee identity lacks an exact label"})
                elif names[0] != names[1]:
                    changed.append({"offset": offset, "reason": "direct callee identity changed", "names": names})
                unknown.append({"offset": offset, "reason": "direct callee closure not independently proven", "names": names})
                allowed.update(range(1, 5))
        if "[rip" in x["operands"] or "[rip" in y["operands"]:
            # The target functions' unknown tables/globals remain raw. Do not
            # use this observation to normalize their pointer displacement.
            unknown.append({"offset": offset, "reason": "pointee code contains an unproved RIP data reference"})
            # Known-change diagnosis may compare the opcode/regs around a real
            # trailing disp32. This is not a normalization signature or permit.
            sx, sy = rip_span(xb), rip_span(yb)
            if sx is not None and sx == sy:
                allowed.update(range(sx[0], sx[0] + sx[1]))
            else:
                unknown.append({"offset": offset, "reason": "RIP displacement encoding is not independently located"})
                continue  # retain raw bytes; this instruction supplies no equality proof
        if x["mnemonic"].startswith(("call", "jmp")) and not direct:
            unknown.append({"offset": offset, "reason": "indirect target closure not proven"})
        differences = [i for i, pair in enumerate(zip(xb, yb)) if pair[0] != pair[1] and i not in allowed]
        if differences:
            changed.append({"offset": offset, "reason": "instruction/register/immediate bytes changed", "byte_offsets": differences})
    return {"decision": "reject" if changed else "unknown" if unknown else "proved_leaf_code_identity",
            "known_changes": changed, "unproved_closure": unknown, "closure_proved": not changed and not unknown,
            "same_named_target": left["required_name"], "direct_callee_identity_pairs": callee_pairs, "raw_code_sha256": [a["sha256"], b["sha256"]]}


def compare_references(left, right):
    need(len(left["slots"]) == len(right["slots"]) == 4, "complete four-slot proof required")
    comparisons = [code_comparison(a, b) for a, b in zip(left["slots"], right["slots"])]
    reject = any(row["decision"] == "reject" for row in comparisons)
    complete = len(comparisons) == 4 and all(row["closure_proved"] for row in comparisons)
    return {"reference_decision": "reject" if reject else "proved_leaf_vtable_reference" if complete else "unknown",
            "reference_shape_and_slot_FUNC_starts_proved": True, "target_code_comparisons": comparisons,
            "target_closure_proved": complete, "normalization_permit": complete,
            "isolation_proved": False, "performance_authorized": False}


def audit_pair(summary_path, records_path):
    summary_path, records_path = Path(summary_path), Path(records_path)
    initial_audits = {str(path): digest(path.read_bytes()) for path in (summary_path, records_path)}
    summary, errors = json.loads(summary_path.read_text()), json.loads(records_path.read_text())
    facts, negatives, strings = {}, {}, {}
    for role in ("scalar", "object"):
        path = ROOT / (role + ".elf")
        payload = path.read_bytes()
        need(digest(payload) == EXPECTED[role] == summary["images"][role]["sha256"], "frozen oldpair ELF identity differs")
        view = Image(payload, path)
        fact = inspect_reference(view)
        original = summary["images"][role]["references"]["decode.compare.main"]
        need(fact["instruction_address"] == original["instruction_address"] and fact["OBJECT"]["address"] == original["reference_address"]
             and fact["OBJECT"]["raw_bytes"] == original["containing_OBJECTs"][0]["raw_bytes"], "independent vtable observation differs from audit record")
        facts[role] = fact
        negatives[role] = {}
        for name in ("decode.compare.measureChecked", "start.main"):
            offset = summary["images"][role]["references"][name]["instruction_offset"]
            try:
                inspect_reference(view, name, offset)
            except ProofError as error:
                negatives[role][name] = {"normalization_permit": False, "reason": str(error)}
            else:
                raise ProofError("out-of-scope CPU/mutable reference unexpectedly accepted")
        values = []
        for index, record in enumerate(errors[role]):
            need(record["index"] == index, "error-name index/order differs")
            pointer, length = record["pointer"], record["length"]
            if pointer == length == 0:
                values.append(None)
                continue
            _, actual, _ = view.normal_extent(pointer, length, readonly=True)
            text = actual.decode("utf-8")
            need(text == record["string"], "error-name record differs from actual string bytes")
            values.append(text)
        strings[role] = values
        need(path.read_bytes() == payload, "frozen ELF changed during audit")
    need(strings["scalar"] == strings["object"], "per-index error-name strings differ")
    need(all(digest(Path(path).read_bytes()) == identity for path, identity in initial_audits.items()), "input audit artifact changed")
    return {"schema": "vort.br.wide10.relro-vtable-reference.v1", **compare_references(facts["scalar"], facts["object"]),
            "input_audits": initial_audits, "tool_files": {str(Path(__file__).resolve()): digest(Path(__file__).read_bytes()),
                str(Path(__file__).with_name("wide10_membership_elf.py").resolve()): digest(Path(__file__).with_name("wide10_membership_elf.py").read_bytes())},
            "ELF_identities": EXPECTED, "reference_facts": facts, "out_of_scope_negative_references": negatives,
            "error_name_records_independently_checked": len(strings["scalar"]), "error_name_table_normalization_permit": False,
            "scope": "one sized complete internal-function-pointer GNU_RELRO vtable, target local code plus explicit closure gaps",
            "unproved_scope": ["target indirect/callee and unknown data-table closures", "debug/full-global/runtime mutable-state equivalence"],
            "codec_or_compile_or_benchmark_executed": False}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--summary", type=Path, default=Path("/tmp/vort-br-harness-ref-audit-20261201/summary.json"))
    parser.add_argument("--error-records", type=Path, default=Path("/tmp/vort-br-harness-ref-audit-20261201/error-name-records.json"))
    parser.add_argument("--output", type=Path, default=Path("/tmp/vort-br-relro-vtable-20261201/report.json"))
    args = parser.parse_args()
    report = audit_pair(args.summary, args.error_records)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    print(json.dumps({"status": report["reference_decision"], "reference_shape_proved": report["reference_shape_and_slot_FUNC_starts_proved"],
                      "target_closure_proved": report["target_closure_proved"], "normalization_permit": report["normalization_permit"],
                      "report": str(args.output), "sha256": digest(args.output.read_bytes()), "performance_authorized": False}, indent=2))
