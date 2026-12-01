#!/usr/bin/env python3
"""Exact offline .o code/data contribution proof. Never exclude whole families or authorize performance."""
import sys
sys.dont_write_bytecode = True
import argparse
from dataclasses import asdict
import json
from pathlib import Path
import subprocess
from wide10_membership_elf import ELF, ProofError, digest, need
from wide10_codegen import parse_instructions, rip_displacement

DEFAULT_OBJECT = Path("/tmp/vort-br-wide10-boundary-20261201/.zig-cache/o/0a2718a89aca449ecf2ec4f168cf7486/vort-br-wide10-object-x86_64.o")
DEFAULT_LINKED = Path("/tmp/vort-br-wide10-stack-20261201/object-adapter-final.elf")
DEFAULT_LINKED_SHA = "74b95f8758695b4e48b23ba992780df8cd0eefe65c65750beab06cfee2e1f76a"
CURRENT_LINKED_SHA = "729b669bf6d3cd2671cf4b1214b63be230411d63632d4443b6905ea659200247"
ENTRY = "vort_br_decode_wide10"
LAYOUT = "vort_br_decode_wide10_layout"
LOCAL_LAYOUT = "br.decoder.wide10_abi.local_layout"
WIDTH = {1: 8, 2: 4, 4: 4, 10: 4, 11: 4}
RELOC_NAMES = {1: "R_X86_64_64", 2: "R_X86_64_PC32", 4: "R_X86_64_PLT32", 10: "R_X86_64_32", 11: "R_X86_64_32S"}
RUNTIME = {"memcpy": ("compiler_rt.memcpy.memcpyFast",), "memset": ("compiler_rt.memset",)}
CONTRACT = {"section_count": 26, "text_size": 0x3e92, "rodata_size": 0x237c0, "entry_offset": 0,
            "entry_size": 2231, "layout_offset": 0x8c0, "layout_data_offset": 0x23728, "layout_data_size": 152,
            "function_count": 15, "text_reloc_count": 60, "rodata_reloc_count": 4}


def encode(kind, value):
    width = WIDTH[kind]
    if kind in (2, 4, 11):
        need(-(1 << 31) <= value < (1 << 31), "signed32 relocation overflow")
    else:
        need(0 <= value < 1 << (width * 8), "unsigned relocation overflow")
    return (value & ((1 << (width * 8)) - 1)).to_bytes(width, "little")


def unique_symbol(elf, name, function=True):
    choices = [symbol for symbol in elf.symbols if symbol.name == name and symbol.section in elf.sections
               and (symbol.kind == 2 if function else symbol.kind == 1) and symbol.size > 0]
    extents = {(symbol.section, symbol.value, symbol.size) for symbol in choices}
    need(len(extents) == 1, "missing or duplicate distinct anchor: " + name)
    return choices[0]


def function_extents(elf, section):
    grouped = {}
    for symbol in elf.symbols:
        if symbol.kind != 2 or symbol.section != section.index:
            continue
        need(symbol.size > 0, "zero-size function has no complete extent")
        offset = symbol.value if elf.kind == 1 else symbol.value - section.address
        need(offset >= 0 and offset + symbol.size <= section.size, "function extent exceeds its section")
        grouped.setdefault((offset, symbol.size), []).append(symbol.name)
    intervals = sorted(grouped)
    need(all(a + size <= b for (a, size), (b, _) in zip(intervals, intervals[1:])), "overlapping distinct object function extents")
    return [{"offset": offset, "size": size, "object_names": sorted(set(grouped[(offset, size)]))} for offset, size in intervals]


def contains_call(instruction):
    """Identify direct/indirect CALL opcodes even when objdump prints a prefix."""
    data, index = instruction.data, 0
    while index < len(data) and (data[index] in (0x66, 0x67, 0xF0, 0xF2, 0xF3, 0x2E, 0x36, 0x3E, 0x26, 0x64, 0x65)
                                or 0x40 <= data[index] <= 0x4F):
        index += 1
    return index < len(data) and (data[index] == 0xE8 or data[index] == 0xFF and index + 1 < len(data)
                                  and (data[index + 1] >> 3) & 7 in (2, 3))


def field_location(instruction, relocation):
    """Permit only verified address fields, never opcode/ModRM bytes."""
    relative = relocation.offset - instruction.address
    data, kind = instruction.data, relocation.kind
    need(0 <= relative and relative + WIDTH[kind] <= len(data), "relocation crosses instruction boundary")
    if kind == 4:
        need(instruction.mnemonic in ("call", "jmp") and len(data) == 5 and data[0] == (0xE8 if instruction.mnemonic == "call" else 0xE9) and relative == 1,
             "PLT32 is not the rel32 field of a direct CALL/tail JMP")
        return 4
    if kind == 2:
        span = rip_displacement(data)
        need(span == (relative, 4), "PC32 is not a proven RIP disp32 field")
        return len(data) - relative
    i = 0
    while i < len(data) and data[i] in (0x66, 0xF0, 0xF2, 0xF3, 0x2E, 0x36, 0x3E, 0x26, 0x64, 0x65):
        i += 1
    need(i < len(data) and data[i] != 0x67, "unsupported address-size prefix")
    rex = data[i] if 0x40 <= data[i] <= 0x4F else 0
    if rex:
        i += 1
    need(i < len(data), "missing address instruction opcode")
    opcode = data[i]
    if 0xB8 <= opcode <= 0xBF:
        immediate_width = 8 if rex & 8 else 4
        need(relative == i + 1 and WIDTH[kind] == immediate_width and len(data) == relative + immediate_width,
             "absolute relocation does not cover the MOV immediate")
        return 0
    if opcode == 0xC5:
        modrm = i + 3
    elif opcode == 0xC4:
        modrm = i + 4
    elif opcode == 0x62:
        modrm = i + 5
    else:
        modrm = i + 1
        if opcode == 0x0F:
            need(modrm < len(data), "short extended opcode")
            modrm += 2 if data[modrm] in (0x38, 0x3A) else 1
    need(modrm < len(data), "missing ModRM address field")
    value, disp, disp_size = data[modrm], None, 0
    mode, rm = value >> 6, value & 7
    if mode != 3:
        cursor = modrm + 1
        sib = data[cursor] if rm == 4 and cursor < len(data) else None
        if rm == 4:
            need(sib is not None, "missing SIB")
            cursor += 1
        if mode == 0 and ((rm == 4 and sib & 7 == 5) or rm == 5):
            disp, disp_size = cursor, 4
            need(rm != 5, "absolute relocation cannot be a RIP-relative disp32")
        elif mode == 1:
            disp, disp_size = cursor, 1
        elif mode == 2:
            disp, disp_size = cursor, 4
    if disp == relative and disp_size == WIDTH[kind] == 4:
        return 0
    if opcode == 0xC7 and value >> 3 & 7 == 0 and relative + 4 == len(data) and WIDTH[kind] == 4:
        end_address = modrm + 1 + (1 if rm == 4 and mode != 3 else 0) + disp_size
        need(relative == end_address, "C7 relocation is not its immediate field")
        return 0
    raise ProofError("absolute relocation is not a verified address operand field")


class Contribution:
    def __init__(self, obj, linked, instructions, contract=None):
        self.obj, self.linked, self.instructions = obj, linked, instructions
        self.contract = CONTRACT if contract is None else contract
        self.text, self.rodata = obj.section_named(".text"), obj.section_named(".rodata")
        self.merge = [section for section in obj.sections.values() if section.flags & 16 and section.flags & 2]
        self.extents = function_extents(obj, self.text)
        self.fields, self.merge_entries, self.relocation_proofs = {}, {}, []

    def instruction_for(self, relocation):
        choices = [item for item in self.instructions if item.address <= relocation.offset
                   and relocation.offset + WIDTH[relocation.kind] <= item.address + len(item.data)]
        need(len(choices) == 1, "relocation is not inside one decoded object .text instruction")
        return choices[0]

    def validate(self):
        need(self.obj.kind == 1 and self.linked.kind in (2, 3), "input roles must be REL and linked EXEC/DYN")
        need(self.text.kind == self.rodata.kind == 1 and self.text.flags & 4 and self.text.flags & 2,
             "object .text must be allocated executable PROGBITS")
        need(self.rodata.flags & 2 and not self.rodata.flags & (1 | 4 | 16), "object .rodata must be nonmerge read-only")
        executable = [section for section in self.obj.sections.values() if section.flags & 4 and section.flags & 2 and section.size]
        need(executable == [self.text], "multiple executable section contributions unsupported")
        for key, actual in (("section_count", len(self.obj.sections)), ("text_size", self.text.size),
                            ("rodata_size", self.rodata.size), ("function_count", len(self.extents))):
            expected = self.contract.get(key)
            need(expected is None or expected == actual, "object contract differs: " + key)
        undefined = {symbol.name for symbol in self.obj.symbols if symbol.section == 0 and symbol.name}
        need(undefined <= set(RUNTIME), "unexpected external callback/undefined symbol")
        need(set(section.name for section in self.merge) == {".rodata.cst4", ".rodata.cst16", ".rodata.cst32"},
             "unexpected merge section set")
        for section in self.merge:
            width = {".rodata.cst4": 4, ".rodata.cst16": 16, ".rodata.cst32": 32}[section.name]
            need(section.kind == 1 and section.entry_size == width and section.size % width == 0
                 and not section.flags & (1 | 4 | 32), "unsupported merge entry flags/size")
            for symbol in self.obj.symbols:
                if symbol.kind == 1 and symbol.section == section.index:
                    need(symbol.size > 0 and symbol.value >= 0 and symbol.value + symbol.size <= section.size
                         and symbol.value // width == (symbol.value + symbol.size - 1) // width,
                         "merge OBJECT symbol crosses or lacks one exact entry extent")
        relevant = {self.text.index, self.rodata.index} | {section.index for section in self.merge}
        self.relocations = [relocation for relocation in self.obj.relocations if relocation.target_section in relevant]
        by_section = {}
        for relocation in self.relocations:
            need(relocation.kind in WIDTH, "unsupported requested relocation type")
            section = self.obj.sections[relocation.target_section]
            need(relocation.offset + WIDTH[relocation.kind] <= section.size, "relocation exceeds section boundary")
            interval = (relocation.offset, relocation.offset + WIDTH[relocation.kind])
            previous = by_section.setdefault(section.index, [])
            need(all(interval[1] <= a or b <= interval[0] for a, b in previous), "overlapping or duplicate relocations")
            previous.append(interval)
            if section.index == self.text.index:
                self.fields[(section.index, relocation.offset)] = field_location(self.instruction_for(relocation), relocation)
            elif section.index == self.rodata.index:
                symbol = self.obj.symbol_for(relocation)
                need(relocation.kind == 1 and symbol.section == self.text.index, "rodata relocation is not an absolute64 local text pointer")
            else:
                raise ProofError("relocations inside merge entries unsupported")
        for key, index in (("text_reloc_count", self.text.index), ("rodata_reloc_count", self.rodata.index)):
            expected = self.contract.get(key)
            need(expected is None or expected == sum(relocation.target_section == index for relocation in self.relocations),
                 "relocation count differs: " + key)

    def anchors(self):
        obj_entry, obj_layout = unique_symbol(self.obj, ENTRY), unique_symbol(self.obj, LAYOUT)
        need(obj_entry.section == obj_layout.section == self.text.index
             and obj_entry.value == self.contract["entry_offset"] == 0
             and obj_layout.value == self.contract["layout_offset"] and obj_entry.size == self.contract["entry_size"],
             "object export layout contract differs")
        entry, layout = unique_symbol(self.linked, ENTRY), unique_symbol(self.linked, LAYOUT)
        need(entry.size == obj_entry.size and layout.size == obj_layout.size == 11, "linked anchor extent differs")
        self.text_base = entry.value - obj_entry.value
        need(layout.value - obj_layout.value == self.text_base, "C entry/layout anchors disagree on entire text contribution")
        self.linked.virtual_slice(self.text_base, self.text.size, executable=True)
        need(self.text_base % self.text.alignment == 0, "text contribution alignment differs")
        local = unique_symbol(self.obj, LOCAL_LAYOUT, function=False)
        need(local.section == self.rodata.index and local.value == self.contract["layout_data_offset"]
             and local.size == self.contract["layout_data_size"], "local_layout OBJECT extent differs")
        layout_bytes = self.obj.section_slice(self.text.index, obj_layout.value, 11)
        need(layout_bytes[:5] == bytes.fromhex("55 48 89 e5 b8") and layout_bytes[9:] == bytes.fromhex("5d c3"),
             "layout export is not the supported R32 pointer return")
        candidates = [relocation for relocation in self.relocations if relocation.target_section == self.text.index
                      and relocation.offset == obj_layout.value + 5]
        need(len(candidates) == 1 and candidates[0].kind == 10, "layout pointer lacks one R32 relocation")
        relocation = candidates[0]
        symbol = self.obj.symbol_for(relocation)
        need(symbol.section == self.rodata.index and symbol.value + relocation.addend == local.value,
             "layout pointer does not target the complete local_layout OBJECT")
        pointer = int.from_bytes(self.linked.virtual_slice(self.text_base + relocation.offset, 4), "little")
        self.rodata_base = pointer - local.value
        self.linked.virtual_slice(self.rodata_base, self.rodata.size, readonly=True)
        need(self.rodata_base % self.rodata.alignment == 0, "rodata contribution alignment differs")
        self.anchor_proof = {"entry": asdict(entry), "layout": asdict(layout), "object_entry": asdict(obj_entry),
                             "object_layout": asdict(obj_layout), "layout_pointer": pointer,
                             "local_layout_object": asdict(local), "text_base": self.text_base, "rodata_base": self.rodata_base}

    def owner(self, offset):
        choices = [item for item in self.extents if item["offset"] <= offset < item["offset"] + item["size"]]
        need(len(choices) == 1 and offset in {instruction.address for instruction in self.instructions},
             "local code target lacks a complete function/instruction boundary")
        return choices[0]

    def runtime(self, symbol):
        need(symbol.section == 0 and symbol.name in RUNTIME, "external callback is not allowed")
        candidates = [item for item in self.linked.defined_functions() if item.name in RUNTIME[symbol.name]]
        extents = {(item.section, item.value, item.size) for item in candidates}
        need(len(extents) == 1, "allowed runtime binding is missing or ambiguous")
        selected = candidates[0]
        return selected.value, {"runtime_role": symbol.name, "allowed_names": RUNTIME[symbol.name],
                                "linked_symbol": asdict(selected), "body_sha256": digest(self.linked.virtual_slice(selected.value, selected.size, executable=True))}

    def source_base(self, section_index):
        if section_index == self.text.index:
            return self.text_base
        if section_index == self.rodata.index:
            return self.rodata_base
        raise ProofError("source section has no verified contiguous contribution")

    def prove_relocation(self, relocation):
        section = self.obj.sections[relocation.target_section]
        place = self.source_base(section.index) + relocation.offset
        actual = self.linked.virtual_slice(place, WIDTH[relocation.kind])
        signed = relocation.kind in (2, 4, 11)
        stored = int.from_bytes(actual, "little", signed=signed)
        symbol = self.obj.symbol_for(relocation)
        need(relocation.kind != 4 or symbol.section == 0 and symbol.name in RUNTIME,
             "PLT32 CALL/tail JMP target is not an allowed undefined runtime")
        bias = self.fields.get((section.index, relocation.offset), 0)
        metadata = {}
        if symbol.section == 0:
            need(relocation.kind == 4 and relocation.addend == -bias, "external runtime relocation is not a direct function-start CALL")
            source, metadata = self.runtime(symbol)
            value = source + relocation.addend - place
            effective = source
        elif symbol.section in {merge.index for merge in self.merge}:
            merge = self.obj.sections[symbol.section]
            offset = symbol.value + relocation.addend + bias
            need(0 <= offset < merge.size, "merge relocation effective target outside input section")
            entry_offset = offset // merge.entry_size * merge.entry_size
            intra = offset - entry_offset
            effective = stored + place + bias if relocation.kind in (2, 4) else stored
            entry_address = effective - intra
            key = (merge.index, entry_offset)
            previous = self.merge_entries.get(key)
            need(previous is None or previous["linked_address"] == entry_address, "merge entry references disagree on mapping")
            payload = self.obj.section_slice(merge.index, entry_offset, merge.entry_size)
            observed = self.linked.virtual_slice(entry_address, merge.entry_size, readonly=True)
            need(payload == observed, "merge entry bytes differ")
            need(entry_address % max(1, merge.alignment) == 0, "merge entry alignment differs")
            symbols = [item for item in self.obj.symbols if item.kind == 1 and item.section == merge.index
                       and entry_offset <= item.value and item.value + item.size <= entry_offset + merge.entry_size]
            if symbol.kind == 1:
                need(symbol.value <= offset < symbol.value + symbol.size, "merge target leaves its named OBJECT extent")
            aliases = [asdict(item) for item in self.linked.symbols if item.kind == 1 and item.section in self.linked.sections
                       and item.value <= entry_address and entry_address + merge.entry_size <= item.value + item.size]
            proof = {"object_section": merge.name, "entry_offset": entry_offset, "entry_size": merge.entry_size,
                     "linked_address": entry_address, "bytes": payload.hex(), "sha256": digest(payload),
                     "object_symbols": [asdict(item) for item in symbols], "linked_covering_OBJECT_aliases": aliases,
                     "shared_or_aliased_data_allowed": True, "whole_section_contiguity_assumed": False}
            self.merge_entries[key] = proof
            metadata = {"merged_entry": key, "effective_entry_intra_offset": intra}
            value = effective - place - bias if relocation.kind in (2, 4) else effective
        else:
            need(symbol.section in (self.text.index, self.rodata.index), "relocation target section is not proved")
            source = self.source_base(symbol.section) + symbol.value
            value = source + relocation.addend - place if relocation.kind in (2, 4) else source + relocation.addend
            offset = symbol.value + relocation.addend + bias
            effective = self.source_base(symbol.section) + offset
            need(0 <= offset < self.obj.sections[symbol.section].size, "effective target outside contribution")
            if symbol.kind == 1:
                need(symbol.value <= offset < symbol.value + symbol.size, "target leaves its OBJECT extent")
            if symbol.section == self.text.index:
                owner = self.owner(offset)
                metadata = {"target_function_offset": owner["offset"], "target_function_size": owner["size"],
                            "target_instruction_offset_in_function": offset - owner["offset"]}
        expected = encode(relocation.kind, value)
        need(actual == expected, "actual linked relocation fill differs from ELF expression")
        self.relocation_proofs.append({**asdict(relocation), "type_name": RELOC_NAMES[relocation.kind],
            "symbol": asdict(symbol), "place": place, "effective_target": effective, "instruction_bias": bias,
            "linked_bytes": actual.hex(), "expected_bytes": expected.hex(), "expression_value": value, **metadata})

    def compare_contribution(self, section, base):
        original = self.obj.section_bytes(section.index)
        linked = self.linked.virtual_slice(base, section.size, executable=section.index == self.text.index, readonly=section.index == self.rodata.index)
        excluded = set()
        for relocation in self.relocations:
            if relocation.target_section == section.index:
                excluded.update(range(relocation.offset, relocation.offset + WIDTH[relocation.kind]))
        differences = [i for i, (a, b) in enumerate(zip(original, linked)) if i not in excluded and a != b]
        need(not differences, "non-relocated contribution bytes differ at " + section.name + "+" + hex(differences[0]) if differences else "")
        return {"object_section": section.name, "base": base, "size": section.size,
                "non_relocation_bytes_verified": section.size - len(excluded), "relocation_bytes_separately_verified": len(excluded),
                "object_original_bytes": original.hex(), "linked_bytes": linked.hex(), "linked_sha256": digest(linked)}

    def prove(self):
        self.validate()
        self.anchors()
        for relocation in self.relocations:
            self.prove_relocation(relocation)
        for section in self.merge:
            need(all((section.index, offset) in self.merge_entries for offset in range(0, section.size, section.entry_size)),
                 "unreferenced/unproved merge entry; no section-contiguity inference")
        text = self.compare_contribution(self.text, self.text_base)
        rodata = self.compare_contribution(self.rodata, self.rodata_base)
        functions = []
        linked_functions = self.linked.defined_functions()
        for item in self.extents:
            address = self.text_base + item["offset"]
            aliases = [symbol.name for symbol in linked_functions if symbol.value == address and symbol.size == item["size"]]
            need(bool(aliases), "linked function lacks the complete object extent")
            functions.append({**item, "linked_address": address, "linked_names": sorted(set(aliases)),
                "membership_proved_by_whole_contribution_and_relocations": True,
                "linked_body_sha256": digest(self.linked.virtual_slice(address, item["size"], executable=True)),
                "exclude_exact_instance_only": True, "do_not_exclude_entire_family": True})
        for instruction in self.instructions:
            if not contains_call(instruction):
                continue
            related = [relocation for relocation in self.relocations if relocation.target_section == self.text.index
                       and instruction.address <= relocation.offset < instruction.address + len(instruction.data)]
            if related:
                need(len(related) == 1 and related[0].kind == 4, "unexpected relocated callback kind")
                continue
            need(len(instruction.data) == 5 and instruction.data[0] == 0xE8, "unexpected indirect callback in object code")
            target = instruction.address + 5 + int.from_bytes(instruction.data[1:], "little", signed=True)
            need(any(item["offset"] == target for item in self.extents), "internal CALL target is not a complete owned function start")
        return {"component_code_data_membership": "proved", "anchors": self.anchor_proof,
            "whole_text_contribution": text, "whole_nonmerge_rodata_contribution": rodata,
            "relocation_proofs": self.relocation_proofs, "merged_entries": list(self.merge_entries.values()),
            "exact_object_owned_function_instances": functions,
            "scope": "entire single .text, all nonmerge .rodata, per-entry const4/16/32 and direct CALL dependencies",
            "unproved_scope": ["debug and CFI/unwind contribution ownership", "whole-library isolation and non-target caller behavior"],
            "isolation_proved": False, "performance_authorized": False, "automatic_release_allowed": False}


def proof_contract(expected_linked_sha):
    # Only the explicitly frozen post-window profile changes the independently
    # known C entry extent. All section/relocation/merge/callback rules stay fixed.
    return {**CONTRACT, "entry_size": 2233} if expected_linked_sha == CURRENT_LINKED_SHA else dict(CONTRACT)


def disassembly_coverage(text, instructions):
    """No inferred decoding: require actual contiguous instruction bytes."""
    expected, total = 0, 0
    gaps, overlaps, mismatches = [], [], []
    for instruction in instructions:
        start, end = instruction.address, instruction.address + len(instruction.data)
        if start > expected:
            missing = text[expected:start]
            gaps.append({"start": expected, "end": start, "byte_count": start - expected,
                         "all_zero": bool(missing) and not any(missing), "bytes_sha256": digest(missing)})
        elif start < expected:
            overlaps.append({"start": start, "previous_end": expected})
        if start < 0 or end > len(text) or text[start:end] != instruction.data:
            mismatches.append({"start": start, "end": end})
        total += len(instruction.data)
        expected = max(expected, end)
    if expected < len(text):
        missing = text[expected:]
        gaps.append({"start": expected, "end": len(text), "byte_count": len(missing),
                     "all_zero": bool(missing) and not any(missing), "bytes_sha256": digest(missing)})
    return {"complete": not gaps and not overlaps and not mismatches and total == len(text),
            "section_bytes": len(text), "decoded_bytes": total, "gaps": gaps, "overlaps": overlaps,
            "byte_mismatches": mismatches, "zero_bytes_never_inferred_as_instructions": True}


def inspect_paths(object_path, linked_path, expected_linked_sha=DEFAULT_LINKED_SHA):
    before = {"object": Path(object_path).read_bytes(), "linked": Path(linked_path).read_bytes()}
    identity = {role: {"path": str(Path(path).resolve()), "bytes": len(before[role]), "sha256_before": digest(before[role])}
                for role, path in (("object", object_path), ("linked", linked_path))}
    tool_files = [Path(__file__).resolve()] + [Path(__file__).with_name(name).resolve() for name in (
        "wide10_membership_elf.py", "wide10_codegen.py", "wide10_codegen_refs.py")]
    result = {"schema": "vort.br.wide10.object-membership.v1", "input_identities": identity,
              "tool_files": {str(path): digest(path.read_bytes()) for path in tool_files},
              "isolation_proved": False, "performance_authorized": False, "automatic_release_allowed": False,
              "codec_or_compile_or_benchmark_executed": False}
    try:
        need(expected_linked_sha is None or identity["linked"]["sha256_before"] == expected_linked_sha, "frozen linked ELF SHA differs")
        obj, linked = ELF(before["object"]), ELF(before["linked"])
        command = ["objdump", "-d", "-z", "-w", "-M", "intel", "-j", ".text", str(Path(object_path).resolve())]
        process = subprocess.run(command, capture_output=True, text=True)
        need(process.returncode == 0, "read-only object disassembly failed")
        instructions = parse_instructions(process.stdout)
        text = obj.section_bytes(obj.section_named(".text").index)
        coverage = disassembly_coverage(text, instructions)
        result["object_disassembly_observation"] = {"argv": command, "actual_exit_code": process.returncode,
            "stdout_sha256": digest(process.stdout.encode()), "stderr": process.stderr, "original_text": process.stdout}
        result["object_text_original_bytes"] = text.hex()
        result["object_disassembly_coverage"] = coverage
        result["object_section_table"] = [asdict(section) for section in obj.sections.values()]
        selected_contract = proof_contract(expected_linked_sha)
        result["geometry_contract"] = selected_contract
        need(coverage["complete"], "complete object text instruction coverage unresolved")
        result.update(Contribution(obj, linked, instructions, selected_contract).prove())
    except (ProofError, ValueError, UnicodeError) as error:
        result.update({"component_code_data_membership": "unknown", "unknown_reasons": [str(error)],
                       "exact_object_owned_function_instances": []})
    for role, path in (("object", object_path), ("linked", linked_path)):
        after = Path(path).read_bytes()
        need(before[role] == after, "input changed during offline membership observation")
        identity[role]["sha256_after"] = digest(after)
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--object", type=Path, default=DEFAULT_OBJECT)
    parser.add_argument("--linked", type=Path, default=DEFAULT_LINKED)
    parser.add_argument("--output", type=Path, default=Path("/tmp/vort-br-wide10-membership-20261201/report.json"))
    parser.add_argument("--expected-linked-sha", default=DEFAULT_LINKED_SHA)
    args = parser.parse_args()
    report = inspect_paths(args.object, args.linked, args.expected_linked_sha)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    print(json.dumps({"status": report["component_code_data_membership"], "report_path": str(args.output.resolve()),
                      "report_sha256": digest(args.output.read_bytes()),
                      "owned_function_instances": len(report["exact_object_owned_function_instances"]),
                      "unknown_reasons": report.get("unknown_reasons", []), "isolation_proved": False,
                      "performance_authorized": False}, indent=2, sort_keys=True))
