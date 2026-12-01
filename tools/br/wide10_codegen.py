#!/usr/bin/env python3
"""Read-only x86-64 ELF codegen comparison. Never build, execute codecs, or authorize timing.

The declared proof is intentionally partial: all non-target br.* symbol instances
and their complete *direct* caller ancestry are inspected. DWARF inline instances,
indirect targets, mutable data and ambiguous address immediates are not proven.
A full isolation decision therefore remains unknown even if every inspected body
matches. Raw instructions, bytes, object references, ELF hashes and tool-output
hashes are retained in the JSON report. No generic number/register stripping.
"""
import sys
sys.dont_write_bytecode = True
import argparse
from bisect import bisect_right
from collections import Counter, defaultdict
from dataclasses import dataclass, field
import hashlib
import json
import os
from pathlib import Path
import re
import struct
import subprocess
from wide10_codegen_refs import resolve_relative_jump_table
from wide10_retired_route import identify as identify_retired_route
from wide10_prefix_refs import resolve_prefix_jump_table

DEFAULT_SEEDS = (r"readMinimalDistance", r"distancePrefixForDecode")
DEFAULT_TARGETS = (r"^br\.decoder\.wide10_(?:object|kernel|distance|block)\.", r"^vort_br_decode_wide10(?:_layout)?$")


def sha(data):
    return hashlib.sha256(data).hexdigest()


def family(name):
    # Only symbol names use this rule. Operand numbers and registers never do.
    return re.sub(r"__anon_\d+", "__anon_#", name)


@dataclass
class Section:
    index: int
    name: str
    address: int
    offset: int
    size: int
    flags: str
    alignment: int
    kind: str = "PROGBITS"


@dataclass
class Symbol:
    address: int
    size: int
    kind: str
    section: int
    name: str
    raw: str = ""


@dataclass
class Instruction:
    address: int
    data: bytes
    mnemonic: str
    operands: str
    comment: str = ""
    raw: str = ""


@dataclass
class Function:
    address: int
    size: int
    section: int
    names: list
    symbol_rows: list = field(default_factory=list)
    instructions: list = field(default_factory=list)
    canonical: list = field(default_factory=list)
    calls: list = field(default_factory=list)
    references: list = field(default_factory=list)
    unresolved: list = field(default_factory=list)
    resolved_control_transfers: list = field(default_factory=list)
    base_hash: str = ""

    @property
    def key(self):
        return (self.section, self.address, self.size)

    @property
    def families(self):
        return tuple(sorted({family(name) for name in self.names}))


def parse_sections(text):
    result = {}
    pattern = re.compile(r"^\s*\[\s*(\d+)\]\s+(\S+)\s+(\S+)\s+([0-9a-fA-F]+)\s+([0-9a-fA-F]+)\s+([0-9a-fA-F]+)\s+\S+\s*([A-Z]*)\s+\d+\s+\d+\s+(\d+)\s*$")
    for line in text.splitlines():
        match = pattern.match(line)
        if match:
            index, name, kind, address, offset, size, flags, alignment = match.groups()
            result[int(index)] = Section(int(index), name, int(address, 16), int(offset, 16), int(size, 16), flags, int(alignment), kind)
    return result


def parse_symbols(text):
    result, seen = [], set()
    pattern = re.compile(r"^\s*\d+:\s+([0-9a-fA-F]+)\s+(0[xX][0-9a-fA-F]+|\d+)\s+(\S+)\s+\S+\s+\S+\s+(\S+)\s+(.*)$")
    for line in text.splitlines():
        match = pattern.match(line)
        if match:
            address, size, kind, section, name = match.groups()
            if section.isdigit():
                symbol = Symbol(int(address, 16), int(size, 16) if size.lower().startswith("0x") else int(size), kind, int(section), name.strip(), line)
                key = (symbol.address, symbol.size, symbol.kind, symbol.section, symbol.name)
                if key not in seen:
                    seen.add(key)
                    result.append(symbol)
    return result


def parse_instructions(text):
    result = []
    pattern = re.compile(r"^\s*([0-9a-fA-F]+):\s+((?:[0-9a-fA-F]{2}(?:\s+|$))+)(.*?)\s*$")
    for line in text.splitlines():
        match = pattern.match(line)
        if not match:
            continue
        address, raw_bytes, assembly = match.groups()
        if not assembly.strip():
            continue
        main, _, comment = assembly.partition("#")
        parts = main.strip().split(None, 1)
        result.append(Instruction(int(address, 16), bytes.fromhex(raw_bytes), parts[0], parts[1] if len(parts) > 1 else "", comment.strip(), line))
    return result


def parse_relocations(text):
    result = {}
    pattern = re.compile(r"^([0-9a-fA-F]{8,})\s+[0-9a-fA-F]+\s+(R_\S+)\s+[0-9a-fA-F]+\s+(\S+)\s*([+-])?\s*([0-9a-fA-F]+)?")
    for line in text.splitlines():
        match = pattern.match(line.strip())
        if match:
            address, kind, name, sign, addend = match.groups()
            result[int(address, 16)] = {"kind": kind, "symbol": name, "addend": (int(addend, 16) if addend else 0) * (-1 if sign == "-" else 1), "raw": line}
    return result


class Image:
    def __init__(self, payload, sections, symbols, instructions, relocations=None):
        self.payload = payload
        self.elf_sha256 = sha(payload)
        self.sections = sections
        self.symbols = symbols
        self.relocations = relocations or {}
        grouped = {}
        for symbol in symbols:
            section = sections.get(symbol.section)
            if symbol.kind == "FUNC" and symbol.size and section and "X" in section.flags:
                key = (symbol.section, symbol.address, symbol.size)
                item = grouped.setdefault(key, Function(symbol.address, symbol.size, symbol.section, []))
                item.names.append(symbol.name)
                item.symbol_rows.append(symbol.raw)
        self.functions = sorted(grouped.values(), key=lambda item: (item.address, item.size))
        self.by_key = {item.key: item for item in self.functions}
        self.starts = [item.address for item in self.functions]
        self.instructions = instructions
        self.orphan_transfers = []
        self.direct_entries = defaultdict(list)
        for instruction in instructions:
            direct = direct_target(instruction)
            if direct:
                self.direct_entries[direct[0]].append(instruction.raw or str(instruction.address))
            owner = self.function_at(instruction.address)
            if owner:
                owner.instructions.append(instruction)
            elif instruction.mnemonic.startswith(("call", "j")):
                self.orphan_transfers.append(instruction.raw)

    def function_at(self, address):
        index = bisect_right(self.starts, address) - 1
        if index >= 0:
            item = self.functions[index]
            if address < item.address + item.size:
                return item
        return None

    def section_at(self, address):
        return next((section for section in self.sections.values() if section.address <= address < section.address + section.size and "A" in section.flags), None)

    def bytes_at(self, address, size):
        section = self.section_at(address)
        if not section or section.kind == "NOBITS" or address + size > section.address + section.size:
            return None
        offset = section.offset + address - section.address
        value = self.payload[offset:offset + size]
        return value if len(value) == size else None

    def reference(self, address, width, pointer=False):
        section = self.section_at(address)
        if not section or "W" in section.flags or "X" in section.flags:
            return None, "reference is unmapped, writable, or executable"
        objects = [symbol for symbol in self.symbols if symbol.kind == "OBJECT" and symbol.size
                   and symbol.section == section.index and symbol.address <= address < symbol.address + symbol.size]
        if pointer:
            spans = {(symbol.address, symbol.size) for symbol in objects}
            if len(spans) != 1:
                return None, "address-producing LEA needs one complete OBJECT extent"
            start, size = next(iter(spans))
            payload = self.bytes_at(start, size)
            offset = address - start
        else:
            if width is None:
                return None, "memory access width unresolved"
            start, size, offset = address, width, 0
            payload = self.bytes_at(start, size)
        if payload is None:
            return None, "reference extent exceeds file-backed section"
        names = sorted({family(symbol.name) for symbol in objects})
        result = {"section": section.name, "object_families": names, "object_offset": offset,
                  "bytes": payload.hex(), "sha256": sha(payload), "byte_count": size, "address": address,
                  "scope": "complete OBJECT" if pointer else "exact instruction load width",
                  "object_symbol_extent_original_rows": [symbol.raw for symbol in objects],
                  "object_start": start}
        # An embedded link-time pointer is not an inert byte constant. We preserve
        # the bytes but do not claim relocation semantics or pointee coverage.
        if pointer or width == 8:
            if any(self.section_at(int.from_bytes(payload[i:i + 8], "little")) for i in range(0, len(payload) - 7, 8)):
                return result, "rodata contains possible linked pointers; pointees/relocations unresolved"
        return result, None


def direct_target(instruction):
    if not instruction.mnemonic.startswith(("call", "j", "loop")):
        return None
    match = re.fullmatch(r"([0-9a-fA-F]+)\s*(?:<(.*)>)?", instruction.operands.strip())
    return (int(match.group(1), 16), match.group(2) or "") if match else None


def branch_displacement(data):
    if len(data) == 5 and data[0] in (0xE8, 0xE9):
        return 1, 4
    if len(data) == 2 and (data[0] == 0xEB or 0x70 <= data[0] <= 0x7F or 0xE0 <= data[0] <= 0xE3):
        return 1, 1
    if len(data) == 6 and data[:1] == b"\x0f" and 0x80 <= data[1] <= 0x8F:
        return 2, 4
    return None


def rip_displacement(data):
    """Locate a disp32 only after proving mod=00,rm=101; leave opcode/ModRM intact."""
    index = 0
    legacy = {0x66, 0xF0, 0xF2, 0xF3, 0x2E, 0x36, 0x3E, 0x26, 0x64, 0x65}
    while index < len(data) and (data[index] in legacy or 0x40 <= data[index] <= 0x4F):
        index += 1
    if index >= len(data) or data[index] == 0x67:
        return None
    if data[index] == 0xC5:
        index += 3  # two VEX bytes and opcode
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
    if index < len(data) and data[index] & 0xC7 == 0x05 and index + 5 <= len(data):
        return index + 1, 4
    return None


def masked_bytes(data, span):
    result = [f"{byte:02x}" for byte in data]
    if span:
        start, size = span
        result[start:start + size] = ["LINK"] * size
    return " ".join(result)


def normalize_function(image, item):
    item.canonical, item.calls, item.references, item.unresolved = [], [], [], []
    covered = sum(len(instruction.data) for instruction in item.instructions)
    if covered != item.size or not item.instructions or item.instructions[0].address != item.address:
        item.unresolved.append({"reason": "symbol extent/disassembly coverage incomplete", "decoded_bytes": covered, "symbol_size": item.size})
    expected_address = item.address
    reference_instances = {}
    bounded_jumps = {}
    item.resolved_control_transfers = []
    widths = {"BYTE": 1, "WORD": 2, "DWORD": 4, "QWORD": 8, "XMMWORD": 16, "YMMWORD": 32, "ZMMWORD": 64}
    for instruction_index, instruction in enumerate(item.instructions):
        offset = instruction.address - item.address
        if instruction.address != expected_address:
            item.unresolved.append({"offset": offset, "reason": "instruction coverage gap/overlap"})
        expected_address = instruction.address + len(instruction.data)
        operand, span, target = instruction.operands, None, direct_target(instruction)
        if target:
            address, label = target
            transfer_span = branch_displacement(instruction.data)
            if transfer_span:
                start, size = transfer_span
                encoded = instruction.address + len(instruction.data) + int.from_bytes(instruction.data[start:start + size], "little", signed=True)
                if encoded != address:
                    item.unresolved.append({"offset": offset, "reason": "encoded branch target disagrees with disassembly", "encoded": encoded, "printed": address})
                    item.canonical.append([offset, masked_bytes(instruction.data, None), instruction.mnemonic, operand])
                    continue
            owner = image.function_at(address)
            if item.address <= address < item.address + item.size:
                operand = "LOCAL+" + hex(address - item.address)
                # Keep local displacement bytes, opcode, and relative target.
            elif owner:
                span = branch_displacement(instruction.data)
                if span:
                    operand = "DIRECT " + repr(owner.families) + "+" + hex(address - owner.address)
                    item.calls.append({"offset": offset, "target": owner.key, "target_offset": address - owner.address,
                                       "kind": instruction.mnemonic, "raw_target": label, "target_address": address})
                else:
                    item.unresolved.append({"offset": offset, "reason": "direct transfer encoding unsupported"})
            elif label.endswith("@plt"):
                span = branch_displacement(instruction.data)
                operand = "EXTERNAL " + label if span else operand
                if not span:
                    item.unresolved.append({"offset": offset, "reason": "PLT transfer encoding unsupported"})
            else:
                item.unresolved.append({"offset": offset, "reason": "direct target lacks function extent or stable PLT identity", "target": address, "label": label})
        elif offset in bounded_jumps and instruction.mnemonic == "jmp":
            operand += ";LOCAL_TABLE_TARGETS=" + repr(bounded_jumps[offset])
        elif instruction.mnemonic.startswith(("call", "j", "loop")):
            item.unresolved.append({"offset": offset, "reason": "indirect control target unresolved", "raw": instruction.raw})
        rip = re.search(r"\[rip(?:[+-]0x[0-9a-fA-F]+)?\]", operand)
        if rip:
            address_match = re.match(r"([0-9a-fA-F]+)(?:\s|$)", instruction.comment)
            decoded_span = rip_displacement(instruction.data)
            if not address_match or not decoded_span:
                item.unresolved.append({"offset": offset, "reason": "RIP address/disp32 encoding unresolved", "raw": instruction.raw})
            else:
                address = int(address_match.group(1), 16)
                displacement = int.from_bytes(instruction.data[decoded_span[0]:decoded_span[0] + 4], "little", signed=True)
                if instruction.address + len(instruction.data) + displacement != address:
                    item.unresolved.append({"offset": offset, "reason": "objdump RIP comment disagrees with encoded target"})
                else:
                    width_match = re.search(r"\b(\w+) PTR", operand)
                    width = widths.get(width_match.group(1)) if width_match else None
                    ref, unresolved = image.reference(address, width, instruction.mnemonic == "lea")
                    if instruction.mnemonic == "lea":
                        table_ref, _ = resolve_relative_jump_table(image, item, instruction_index, address)
                        if not table_ref:
                            table_ref, _ = resolve_prefix_jump_table(image, item, instruction_index, address)
                        if table_ref:
                            ref, unresolved = table_ref, None
                            jump_offset = ref["dispatch_offsets"]["jump"]
                            bounded_jumps[jump_offset] = ref["entry_target_offsets"]
                            item.resolved_control_transfers.append({"kind": ref["kind"], "jump_offset": jump_offset,
                                "lea_offset": offset, "entry_target_offsets": ref["entry_target_offsets"]})
                    if ref:
                        item.references.append({"instruction_offset": offset, **ref})
                        invariant = ref.get("normalization_invariant") or {key: value for key, value in ref.items() if key not in ("address", "object_start", "object_symbol_extent_original_rows")}
                        if instruction.mnemonic == "lea" and "normalization_invariant" not in ref:
                            reference_key = (ref["object_start"], ref["byte_count"])
                            invariant["object_instance_in_body"] = reference_instances.setdefault(reference_key, len(reference_instances))
                        # Content + extent/offset are the reference semantics; anon
                        # numbering and whole-ELF link positions are not.
                        operand = operand[:rip.start()] + "[rip+RODATA:" + json.dumps(invariant, sort_keys=True) + "]" + operand[rip.end():]
                        span = decoded_span
                    if unresolved:
                        item.unresolved.append({"offset": offset, "reason": unresolved, "address": address})
        # Bare immediates that happen to be mapped addresses are ambiguous in a
        # linked ELF without text relocations. Preserve them and mark unknown.
        if not target:
            for immediate in re.findall(r"(?:^|,)\s*(0x[0-9a-fA-F]+)(?=\s*$|,)", operand):
                if image.section_at(int(immediate, 16)):
                    item.unresolved.append({"offset": offset, "reason": "address-like immediate lacks relocation proof", "immediate": immediate})
        item.canonical.append([offset, masked_bytes(instruction.data, span), instruction.mnemonic, operand])
    item.base_hash = sha(json.dumps(item.canonical, sort_keys=True).encode())
    return item


def compare_body(left, right):
    different = left.canonical != right.canonical
    unknown = bool(left.unresolved or right.unresolved)
    return {"decision": "unknown" if unknown else "reject" if different else "equivalent",
            "invariant_body_differs": different, "unresolved_left": left.unresolved, "unresolved_right": right.unresolved}


def equivalent_relation(left, right):
    """Family+body candidate relation, refined by corresponding callee instances.

    Cyclic direct call graphs use a greatest fixed point. A callee family name
    alone is never sufficient; its body and all direct successors must match.
    Unresolved bodies cannot enter the relation or become a proof dependency.
    """
    left_index, right_index = defaultdict(list), defaultdict(list)
    for image, index in ((left, left_index), (right, right_index)):
        for item in image.functions:
            if not item.unresolved:
                index[(item.families, item.base_hash)].append(item)
    relation = {(a.key, b.key) for label, group in left_index.items() for a in group for b in right_index.get(label, [])}
    while True:
        kept = set()
        for a_key, b_key in relation:
            a, b = left.by_key[a_key], right.by_key[b_key]
            if len(a.calls) != len(b.calls):
                continue
            if all((x["offset"], x["target_offset"], x["kind"]) == (y["offset"], y["target_offset"], y["kind"])
                   and (x["target"], y["target"]) in relation for x, y in zip(a.calls, b.calls)):
                kept.add((a_key, b_key))
        if kept == relation:
            return relation
        relation = kept


def direct_callers(image):
    result = defaultdict(list)
    for source in image.functions:
        for call in source.calls:
            result[call["target"]].append({"caller": source.key, **call})
    return result


EXPECTED_RETIRED_ROUTE = "br.processWideExternalLiteralLookupCompressedPayloadNative__anon_38320"
EXPECTED_SCALAR_SHA = "d0ccbbb298d08c2e420970b5fdd9610ceb6d918282c3fe8d61d934d159d6bdd1"


def is_declared_target(image, item, targets):
    return any(re.search(pattern, name) for pattern in targets for name in item.names) or (
        image.elf_sha256 == EXPECTED_SCALAR_SHA and EXPECTED_RETIRED_ROUTE in item.names) or (
        item.key in getattr(image, "verified_retired_routes", {})) or (
        item.key in getattr(image, "verified_object_instances", {}))


def scope(image, seeds, targets):
    seed_keys = {item.key for item in image.functions if any(re.search(pattern, name) for pattern in seeds for name in item.names)}
    selected = {item.key for item in image.functions if any(name.startswith("br.") for name in item.names)
                and not is_declared_target(image, item, targets)} | seed_keys
    callers = direct_callers(image)
    pending = list(selected)
    while pending:
        for entry in callers.get(pending.pop(), []):
            key = entry["caller"]
            if key not in selected and not is_declared_target(image, image.by_key[key], targets):
                selected.add(key)
                pending.append(key)
    return seed_keys, selected, callers


def function_report(image, item, callers):
    section = image.sections[item.section]
    return {"names": sorted(item.names), "family": item.families, "address": item.address, "size": item.size,
            "section": section.name, "section_alignment": section.alignment,
            "observed_address_alignment_power2": item.address & -item.address,
            "relative_text_placement": item.address - section.address,
            "address_mod_16_32_64": [item.address % width for width in (16, 32, 64)],
            "symbol_table_original_rows": item.symbol_rows, "raw_machine_bytes": image.bytes_at(item.address, item.size).hex(),
            "raw_disassembly": [instruction.raw for instruction in item.instructions],
            "normalized_instructions": item.canonical, "comparison_body_sha256": item.base_hash, "complete_local_normalization": not item.unresolved,
            "rodata_references": item.references, "unresolved": item.unresolved,
            "resolved_indirect_control_transfers": item.resolved_control_transfers,
            "direct_callers": [{**entry, "caller_names": image.by_key[entry["caller"]].names,
                                "caller_family": image.by_key[entry["caller"]].families,
                                "caller_body_sha256": image.by_key[entry["caller"]].base_hash} for entry in callers.get(item.key, [])],
            "direct_callees": [{**entry, "target_names": image.by_key[entry["target"]].names,
                                "target_family": image.by_key[entry["target"]].families,
                                "target_body_sha256": image.by_key[entry["target"]].base_hash} for entry in item.calls]}


def tool_observe(path, program, arguments):
    argv = [program, *arguments, str(path)]
    env = dict(os.environ, LC_ALL="C")
    result = subprocess.run(argv, capture_output=True, text=True, env=env)
    if result.returncode:
        raise ValueError(f"read-only tool failed ({result.returncode}): {argv!r}: {result.stderr}")
    return result.stdout, {"argv": argv, "actual_exit_code": result.returncode,
                           "stdout_sha256": sha(result.stdout.encode()), "stdout_bytes": len(result.stdout.encode()),
                           "stderr": result.stderr}


def load_image(path):
    path = Path(path).resolve()
    payload = path.read_bytes()
    if payload[:6] != b"\x7fELF\x02\x01" or struct.unpack_from("<H", payload, 18)[0] != 62:
        raise ValueError("Only little-endian x86_64 ELF64 is currently supported")
    outputs, observations = {}, {}
    for name, program, args in (("symbols", "readelf", ["-Ws"]), ("sections", "readelf", ["-SW"]),
                                ("relocations", "readelf", ["-rW"]), ("disassembly", "objdump", ["-d", "-w", "-M", "intel"])):
        outputs[name], observations[name] = tool_observe(path, program, args)
    image = Image(payload, parse_sections(outputs["sections"]), parse_symbols(outputs["symbols"]),
                  parse_instructions(outputs["disassembly"]), parse_relocations(outputs["relocations"]))
    for item in image.functions:
        normalize_function(image, item)
    if path.read_bytes() != payload:
        raise ValueError("ELF changed during read-only observation")
    identity = {"path": str(path), "sha256_before": sha(payload), "sha256_after": sha(payload), "bytes": len(payload),
                "tools": observations, "section_table_original": outputs["sections"], "relocation_table_original": outputs["relocations"],
                "parsed_function_instances": len(image.functions), "orphan_control_transfer_observations": image.orphan_transfers,
                "original_rodata_sections": [{"name": section.name, "address": section.address, "file_offset": section.offset,
                    "size": section.size, "bytes": payload[section.offset:section.offset + section.size].hex(),
                    "sha256": sha(payload[section.offset:section.offset + section.size])}
                    for section in image.sections.values() if section.name == ".rodata"]}
    return image, identity


def compare_images(left, right, seeds=DEFAULT_SEEDS, targets=DEFAULT_TARGETS):
    relation = equivalent_relation(left, right)
    left_seeds, left_scope, left_callers = scope(left, seeds, targets)
    right_seeds, right_scope, right_callers = scope(right, seeds, targets)
    grouped = []
    all_families = sorted({image.by_key[key].families for image, selected in ((left, left_scope), (right, right_scope)) for key in selected})
    mismatches, insufficient = 0, 0
    for label in all_families:
        a = [left.by_key[key] for key in left_scope if left.by_key[key].families == label]
        b = [right.by_key[key] for key in right_scope if right.by_key[key].families == label]
        a.sort(key=lambda item: (item.base_hash, item.address))
        b.sort(key=lambda item: (item.base_hash, item.address))
        body_multiset_equal = Counter(item.base_hash for item in a) == Counter(item.base_hash for item in b)
        # A multiset consumes instances, preserving multiplicities. It never zips
        # anonymous numeric IDs or chooses only the first similarly named symbol.
        unmatched = list(b)
        mapping = []
        caller_mapping_complete = True
        for item in a:
            candidate = next((other for other in unmatched if (item.key, other.key) in relation), None)
            if candidate:
                unmatched.remove(candidate)
                all_a_sites = list(left_callers.get(item.key, []))
                all_b_sites = list(right_callers.get(candidate.key, []))
                a_sites = [site for site in all_a_sites if not is_declared_target(left, left.by_key[site["caller"]], targets)]
                b_sites = [site for site in all_b_sites if not is_declared_target(right, right.by_key[site["caller"]], targets)]
                site_mapping = []
                missing_a = []
                for x in a_sites:
                    y = next((entry for entry in b_sites if (x["caller"], entry["caller"]) in relation
                              and (x["offset"], x["kind"], x["target_offset"]) ==
                              (entry["offset"], entry["kind"], entry["target_offset"])), None)
                    if y:
                        b_sites.remove(y)
                        site_mapping.append({"scalar_caller": x["caller"], "object_caller": y["caller"], "offset": x["offset"], "kind": x["kind"]})
                    else:
                        missing_a.append(x)
                callers_match = not missing_a and not b_sites
                caller_mapping_complete &= callers_match
                mapping.append({"scalar": item.key, "object": candidate.key,
                                "direct_caller_mapping_complete": callers_match, "caller_site_mapping": site_mapping,
                                "unmatched_scalar_caller_sites": missing_a, "unmatched_object_caller_sites": b_sites,
                                "expected_target_caller_sites_excluded_from_non_target_proof": {"scalar": [site for site in all_a_sites if is_declared_target(left, left.by_key[site["caller"]], targets)],
                                    "object": [site for site in all_b_sites if is_declared_target(right, right.by_key[site["caller"]], targets)]}})
        proved = len(mapping) == len(a) == len(b) and bool(a)
        unresolved = any(item.unresolved for item in a + b)
        declared_target = any(is_declared_target(left, item, targets) for item in a) or any(is_declared_target(right, item, targets) for item in b)
        state = "declared_target_observation" if declared_target else "equivalent_direct_symbol_graph" if proved and caller_mapping_complete else "unknown" if unresolved or body_multiset_equal or len(a) != len(b) or not a or not b else "reject"
        mismatches += not body_multiset_equal and not declared_target
        insufficient += not (proved and caller_mapping_complete) and not declared_target
        grouped.append({"family": label, "decision": state, "declared_target": declared_target, "scalar_instances": len(a), "object_instances": len(b),
                        "body_multiset_equal": body_multiset_equal, "outgoing_direct_symbol_graph_equivalent": proved,
                        "incoming_caller_mapping_complete": proved and caller_mapping_complete, "caller_callee_instance_mapping": mapping,
                        "scalar": [function_report(left, item, left_callers) for item in a],
                        "object": [function_report(right, item, right_callers) for item in b]})
    return {"schema": "vort.br.wide10.offline-codegen-isolation.v1", "isolation_decision": "unknown",
            "isolation_proved": False, "performance_authorized": False, "automatic_release_allowed": False,
            "codec_or_build_or_benchmark_executed": False,
            "scope": "all non-target br.* instances plus complete parsed direct caller ancestry; declared target callers are observations only",
            "seed_patterns": list(seeds), "declared_target_patterns": list(targets),
            "expected_retired_target_route": {"scalar_elf_sha256": EXPECTED_SCALAR_SHA, "symbol": EXPECTED_RETIRED_ROUTE,
                "reason": "root-declared false,false wide10 native route replaced by target object route; retained as caller observation, not non-target absence"},
            "seed_instance_counts": [len(left_seeds), len(right_seeds)], "scope_instance_counts": [len(left_scope), len(right_scope)],
            "families": grouped, "observed_body_multiset_mismatch_families": mismatches,
            "unproved_family_count": insufficient, "normalization": ["only explicit branch displacement bytes after encoding check",
                "local branch target offsets and raw local displacements retained", "only proven RIP disp32; all other bytes retained",
                "register/opcode/immediate/addressing bytes retained", "rodata load bytes or full address-producing OBJECT bytes retained",
                "anonymous symbol suffix only; family+body multiplicities and direct callee fixed-point relation"],
            "remaining_proof_gaps": ["DWARF inline instances and erased specialization boundaries are not enumerated",
                "indirect targets outside verified AND32 relative tables and function pointers remain unresolved",
                "address-like immediates have no text-relocation provenance; preserved and marked unknown",
                "mutable data and rodata embedded pointer/pointee semantics are not proven",
                "size-zero/orphan code is not a complete caller proof", "text placement/alignment are reported, not assumed equivalent",
                "symbol-graph equivalence is a partial observation and cannot authorize performance sampling"]}


def focused_reference_followup(report):
    requested = (("br.decodeLargeStreamPrefixInto", 0x13d), ("br.processDecodedCompressedPayload", 0x4de),
                 ("br.readContextMap", 0x1518), ("br.minimalStaticDictionaryWordAtAddress", 0x85))
    results = []
    for name, offset in requested:
        item = next((value for value in report["families"] if name in value["family"]), None)
        references = {}
        for side in ("scalar", "object"):
            bodies = item[side] if item else []
            if len(bodies) == 1:
                references[side] = next((ref for ref in bodies[0]["rodata_references"] if ref["instruction_offset"] == offset), None)
        left, right = references.get("scalar"), references.get("object")
        state, equivalent = "unknown", False
        if left and right and left.get("normalization_invariant") and right.get("normalization_invariant"):
            equivalent = left["normalization_invariant"] == right["normalization_invariant"]
            state = "bounded_relative_reference_equivalent" if equivalent else "bounded_relative_reference_differs"
        elif left and right and left.get("scope") == right.get("scope") == "complete OBJECT":
            equivalent = left["bytes"] == right["bytes"] and left["byte_count"] == right["byte_count"] and left["object_offset"] == right["object_offset"]
            state = "complete_OBJECT_bytes_equivalent" if equivalent else "complete_OBJECT_bytes_differ"
        row = {"family": name, "instruction_offset": offset, "reference_decision": state, "reference_equivalent": equivalent}
        for side, ref in (("scalar", left), ("object", right)):
            if ref:
                row[side] = {key: value for key, value in ref.items() if key != "bytes"}
                if ref.get("scope") == "complete OBJECT":
                    row[side]["terminal_object_byte"] = ref["bytes"][-2:]
                else:
                    row[side]["original_table_bytes"] = ref["bytes"]
        results.append(row)
    return results


def compare_paths(scalar, object_path, seeds=DEFAULT_SEEDS, targets=DEFAULT_TARGETS, basis_report=None, retired_native_route=None, object_input=None):
    basis = json.loads(Path(basis_report).read_text()) if basis_report else None
    if basis:
        for role, path in (("scalar", scalar), ("object", object_path)):
            identity = basis["original_ELF_observations"][role]
            if str(Path(path).resolve()) != identity["path"] or sha(Path(path).read_bytes()) != identity["sha256_after"]:
                raise ValueError("Current ELF differs from sealed basis report: " + role)
    left, left_identity = load_image(scalar)
    right, right_identity = load_image(object_path)
    membership = None
    if object_input:
        from wide10_object_membership import inspect_paths
        membership = inspect_paths(object_input, object_path, expected_linked_sha=right.elf_sha256)
        if membership.get("component_code_data_membership") != "proved":
            raise ValueError("Object contribution is not proved: " + "; ".join(membership.get("unknown_reasons", ["unknown"])))
        owned = {}
        for item in membership["exact_object_owned_function_instances"]:
            matches = [function for function in right.functions if function.address == item["linked_address"] and function.size == item["size"]]
            if len(matches) != 1 or sha(right.bytes_at(item["linked_address"], item["size"])) != item["linked_body_sha256"]:
                raise ValueError("Proved object instance does not match the exact linked function")
            owned[matches[0].key] = item
        right.verified_object_instances = owned
    retired_proof = None
    if retired_native_route:
        matches = [item for item in left.functions if retired_native_route in item.names]
        if len(matches) != 1:
            raise ValueError("Requested retired specialization is not one complete symbol instance")
        retired = matches[0]
        dwarf, observation = tool_observe(scalar, "readelf", ["--debug-dump=info", "-W"])
        retired_proof, reason = identify_retired_route(dwarf, retired_native_route, retired.address, retired.size)
        if retired_proof is None:
            raise ValueError("Retired specialization is unproved: " + reason)
        callers = direct_callers(left).get(retired.key, [])
        if len(callers) != 1:
            raise ValueError("Retired specialization does not have exactly one observed direct caller")
        caller = left.by_key[callers[0]["caller"]]
        if not any(re.fullmatch(r"br\.processWideExternalLiteralLookupMetaBlock__anon_[0-9]+", name) for name in caller.names):
            raise ValueError("Retired specialization caller is outside the intended wide10 setup")
        retired_proof.update({"elf_sha256": left.elf_sha256,
                              "raw_body_sha256": sha(left.bytes_at(retired.address, retired.size)),
                              "dwarf_observation": observation,
                              "observed_caller": {**callers[0], "names": caller.names,
                                                  "raw_body_sha256": sha(left.bytes_at(caller.address, caller.size))}})
        left.verified_retired_routes = {retired.key: retired_proof}
    report = compare_images(left, right, seeds, targets)
    for path, identity in ((scalar, left_identity), (object_path, right_identity)):
        final_hash = sha(Path(path).read_bytes())
        if final_hash != identity["sha256_before"]:
            raise ValueError("ELF changed before comparison completed")
        identity["sha256_after"] = final_hash
    report["original_ELF_observations"] = {"scalar": left_identity, "object": right_identity}
    helper = Path(__file__).with_name("wide10_codegen_refs.py")
    report["comparison_tool"] = {"path": str(Path(__file__).resolve()), "sha256": sha(Path(__file__).read_bytes()),
        "focused_helper": {"path": str(helper.resolve()), "sha256": sha(helper.read_bytes())}}
    prefix_helper = Path(__file__).with_name("wide10_prefix_refs.py")
    report["comparison_tool"]["prefix_helper"] = {"path": str(prefix_helper.resolve()), "sha256": sha(prefix_helper.read_bytes())}
    if membership:
        report["verified_object_contribution"] = membership
    if retired_proof:
        retired_helper = Path(__file__).with_name("wide10_retired_route.py")
        report["verified_retired_native_route"] = retired_proof
        report["comparison_tool"]["retired_route_helper"] = {"path": str(retired_helper.resolve()), "sha256": sha(retired_helper.read_bytes())}
    if basis_report:
        report["sealed_basis_report"] = {"path": str(Path(basis_report).resolve()), "sha256": sha(Path(basis_report).read_bytes())}
    report["first_five_non_target_actual_instruction_differences"] = review_report(report)["first_five_non_target_actual_instruction_differences"]
    report["focused_reference_followup"] = focused_reference_followup(report)
    return report




def review_report(report):
    """Bounded partial report. Full rodata payloads remain in default output.

    This review explicitly omits payload bytes and cannot establish their proof.
    It preserves actual machine instructions for changed sites and both seeds.
    """
    result = {key: value for key, value in report.items() if key != "families"}
    result["review_is_partial"] = True
    result["full_rodata_payloads_in_review"] = False
    result["full_observation_output"] = "default CLI stdout retains all instruction and rodata bytes; redirect it to a root-owned report file"
    result["family_summary"] = [{key: value for key, value in item.items() if key not in ("scalar", "object", "caller_callee_instance_mapping")}
                                for item in report["families"]]
    seeds = []
    for item in report["families"]:
        if any(re.search(pattern, name) for pattern in report["seed_patterns"] for name in item["family"]):
            record = {key: value for key, value in item.items() if key not in ("scalar", "object")}
            for side in ("scalar", "object"):
                record[side] = []
                for body in item[side]:
                    part = {key: value for key, value in body.items() if key not in ("normalized_instructions", "rodata_references")}
                    part["rodata_reference_metadata_only"] = [{key: value for key, value in ref.items() if key != "bytes"} for ref in body["rodata_references"]]
                    record[side].append(part)
            seeds.append(record)
    result["seed_machine_observations"] = seeds
    priorities = ("br.decodeLargeStreamPrefixInto", "br.decodeStreamInto", "br.processDecodedCompressedPayload",
                  "br.minimalStaticDictionaryWordAtAddress", "br.readContextMap")
    changes = []
    for name in priorities:
        item = next((value for value in report["families"] if name in value["family"]), None)
        if not item or len(item["scalar"]) != 1 or len(item["object"]) != 1:
            continue
        left, right = item["scalar"][0], item["object"][0]
        left_map = {row[0]: row for row in left["normalized_instructions"]}
        right_map = {row[0]: row for row in right["normalized_instructions"]}
        offsets = sorted(set(left_map) | set(right_map))
        first = next((offset for offset in offsets if left_map.get(offset) != right_map.get(offset)), None)
        if first is None:
            continue
        def context(body):
            rows = []
            for line in body["raw_disassembly"]:
                match = re.match(r"\s*([0-9a-fA-F]+):", line)
                if match and first - 16 <= int(match.group(1), 16) - body["address"] <= first + 24:
                    rows.append(line)
            return rows
        # Instruction texts are exact objdump observations, not hash-only claims.
        changes.append({"family": name, "decision": item["decision"], "first_different_instruction_offset": first,
                        "scalar_names": left["names"], "object_names": right["names"],
                        "scalar_actual_instructions": context(left), "object_actual_instructions": context(right),
                        "scalar_unresolved_near_site": [x for x in left["unresolved"] if x.get("offset") == first],
                        "object_unresolved_near_site": [x for x in right["unresolved"] if x.get("offset") == first],
                        "semantic_vs_linkage_difference": "unknown where address/rodata provenance remains unresolved"})
    result["first_five_non_target_actual_instruction_differences"] = changes
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--scalar", type=Path, default=Path("zig-out/bin/vort-decode-compare"))
    parser.add_argument("--object", dest="object_path", type=Path, default=Path("zig-out/bin/vort-br-wide10-decode-compare"))
    parser.add_argument("--seed", action="append", help="additional seed regex (default seeds are retained)")
    parser.add_argument("--target", action="append", help="declared target regex; defaults retained and reported")
    parser.add_argument("--basis-report", type=Path, help="require exact ELF paths/hashes from an immutable preceding report")
    parser.add_argument("--retired-native-route", help="one exact native symbol; require DWARF false/false, standard types and one wide10 setup caller")
    parser.add_argument("--object-input", type=Path, help="prove the actual linked code/data contribution and tag exact owned function instances")
    parser.add_argument("--review", action="store_true", help="bounded partial report with actual changed instructions; explicitly omits full rodata payloads")
    args = parser.parse_args()
    report = compare_paths(args.scalar, args.object_path, DEFAULT_SEEDS + tuple(args.seed or ()), DEFAULT_TARGETS + tuple(args.target or ()), args.basis_report, args.retired_native_route, args.object_input)
    output = review_report(report) if args.review else report
    print(json.dumps(output, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
