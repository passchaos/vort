#!/usr/bin/env python3
"""In-memory ELF/relocation proof tests; no compiler, subprocess, codec or benchmark."""
import sys
sys.dont_write_bytecode = True
from dataclasses import replace
import struct
import unittest
import wide10_object_membership as m
from wide10_membership_elf import ELF, ProofError
from wide10_codegen import Instruction


def elf_bytes(kind, sections, symbols, relocations=()):
    """Construct a small real ELF64 byte image entirely in memory."""
    specs = [{"name": "", "kind": 0, "flags": 0, "address": 0, "data": b"", "alignment": 0}] + [dict(x) for x in sections]
    specs += [{"name": ".symtab", "kind": 2, "data": b"", "entry_size": 24, "alignment": 8},
              {"name": ".strtab", "kind": 3, "data": b"", "alignment": 1}]
    for target in sorted({row[0] for row in relocations}, key=lambda name: name != ".text"):
        specs.append({"name": ".rela" + target, "kind": 4, "data": b"", "entry_size": 24, "alignment": 8, "target": target})
    specs.append({"name": ".shstrtab", "kind": 3, "data": b"", "alignment": 1})
    indices = {row["name"]: i for i, row in enumerate(specs)}
    strings, offsets = bytearray(b"\0"), {"": 0}
    defs = [{"name": "", "kind": 0, "section": 0}] + list(symbols)
    for symbol in defs:
        name = symbol["name"]
        if name not in offsets:
            offsets[name] = len(strings)
            strings += name.encode() + b"\0"
    symnames = {symbol["name"]: i for i, symbol in enumerate(defs)}
    symdata = b"".join(struct.pack("<IBBHQQ", offsets[symbol["name"]], symbol.get("binding", 0) << 4 | symbol["kind"], 0,
                                   indices[symbol["section"]] if isinstance(symbol["section"], str) else symbol["section"],
                                   symbol.get("value", 0), symbol.get("size", 0)) for symbol in defs)
    specs[indices[".symtab"]].update({"data": symdata, "link": indices[".strtab"]})
    specs[indices[".strtab"]]["data"] = bytes(strings)
    for spec in specs:
        if spec["kind"] == 4:
            spec.update({"link": indices[".symtab"], "info": indices[spec["target"]],
                         "data": b"".join(struct.pack("<QQq", offset, symnames[name] << 32 | rkind, addend)
                                           for target, offset, rkind, name, addend in relocations if target == spec["target"])})
    shnames, shoffset = bytearray(b"\0"), {"": 0}
    for spec in specs:
        if spec["name"] not in shoffset:
            shoffset[spec["name"]] = len(shnames)
            shnames += spec["name"].encode() + b"\0"
    specs[indices[".shstrtab"]]["data"] = bytes(shnames)
    payload = bytearray(b"\0" * 64)
    for spec in specs:
        alignment = max(1, spec.get("alignment", 1))
        payload += b"\0" * ((-len(payload)) % alignment)
        spec["offset"] = len(payload)
        payload += spec["data"]
    payload += b"\0" * ((-len(payload)) % 8)
    shoff = len(payload)
    for spec in specs:
        payload += struct.pack("<IIQQQQIIQQ", shoffset[spec["name"]], spec["kind"], spec.get("flags", 0), spec.get("address", 0),
                               spec["offset"], len(spec["data"]), spec.get("link", 0), spec.get("info", 0),
                               spec.get("alignment", 1), spec.get("entry_size", 0))
    ident = b"\x7fELF\x02\x01\x01" + b"\0" * 9
    payload[:64] = struct.pack("<16sHHIQQQIHHHHHH", ident, kind, 62, 1, 0, 0, shoff, 0, 64, 0, 0, 64, len(specs), indices[".shstrtab"])
    return bytes(payload)


def fixture(merged_alias=False, function_alias=False):
    text = bytearray(b"\x90" * 0x60)
    rows = []
    def emit(offset, data, mnemonic, operands=""):
        text[offset:offset + len(data)] = data
        rows.append(Instruction(offset, data, mnemonic, operands))
    # Instruction is the existing comparator's public data type, no producer.
    emit(4, b"\xe8" + (0x40 - 9).to_bytes(4, "little", signed=True), "call", "40 <helper>")
    emit(0x10, b"\xe8\0\0\0\0", "call", "15")
    emit(0x20, b"\x55", "push", "rbp")
    emit(0x21, bytes.fromhex("48 89 e5"), "mov", "rbp,rsp")
    emit(0x24, b"\xb8\0\0\0\0", "mov", "eax,0x0")
    emit(0x29, b"\x5d", "pop", "rbp")
    emit(0x2a, b"\xc3", "ret")
    for offset, op, reg in ((0x40, 0xB8, "eax"), (0x45, 0xB9, "ecx"), (0x4a, 0xBA, "edx"), (0x4f, 0xBB, "ebx")):
        emit(offset, bytes((op,)) + b"\0" * 4, "mov", reg + ",0x0")
    emit(0x54, bytes.fromhex("c5 fc 10 05 00 00 00 00"), "vmovups", "ymm0,YMMWORD PTR [rip+0x0]")
    emit(0x5c, b"\xc3", "ret")
    occupied = {row.address + i for row in rows for i in range(len(row.data))}
    rows += [Instruction(i, b"\x90", "nop", "") for i in range(len(text)) if i not in occupied]
    rows.sort(key=lambda row: row.address)
    c16 = b"\0" * 16 if merged_alias else bytes(range(16))
    c4 = b"\0" * 8 if merged_alias else bytes(range(1, 9))
    c32 = b"\0" * 32 if merged_alias else bytes(range(32))
    sections = [{"name": ".text", "kind": 1, "flags": 6, "data": bytes(text), "alignment": 16},
                {"name": ".rodata", "kind": 1, "flags": 2, "data": b"\0" * 32 + b"L" * 16, "alignment": 8},
                {"name": ".rodata.cst16", "kind": 1, "flags": 18, "data": c16, "alignment": 8, "entry_size": 16},
                {"name": ".rodata.cst4", "kind": 1, "flags": 18, "data": c4, "alignment": 2, "entry_size": 4},
                {"name": ".rodata.cst32", "kind": 1, "flags": 18, "data": c32, "alignment": 8, "entry_size": 32}]
    symbols = [{"name": m.ENTRY, "kind": 2, "binding": 1, "section": ".text", "value": 0, "size": 32},
               {"name": m.LAYOUT, "kind": 2, "binding": 1, "section": ".text", "value": 32, "size": 11},
               {"name": "helper", "kind": 2, "section": ".text", "value": 64, "size": 32},
               {"name": m.LOCAL_LAYOUT, "kind": 1, "section": ".rodata", "value": 32, "size": 16},
               {"name": ".text", "kind": 3, "section": ".text"}, {"name": ".rodata", "kind": 3, "section": ".rodata"},
               {"name": ".rodata.cst16", "kind": 3, "section": ".rodata.cst16"},
               {"name": ".rodata.cst4", "kind": 3, "section": ".rodata.cst4"},
               {"name": "const16", "kind": 1, "section": ".rodata.cst16", "size": 16},
               {"name": "const4a", "kind": 1, "section": ".rodata.cst4", "size": 4},
               {"name": "const4b", "kind": 1, "section": ".rodata.cst4", "value": 4, "size": 4},
               {"name": "const32", "kind": 1, "section": ".rodata.cst32", "size": 32},
               {"name": "memcpy", "kind": 0, "binding": 1, "section": 0}]
    if function_alias:
        symbols.append({"name": "entry_alias", "kind": 2, "section": ".text", "value": 0, "size": 32})
    relocations = [(".text", 0x11, 4, "memcpy", -4), (".text", 0x25, 10, ".rodata", 32),
                   (".text", 0x41, 10, ".rodata.cst16", 0), (".text", 0x46, 10, "const16", 8),
                   (".text", 0x4b, 10, ".rodata.cst4", 0), (".text", 0x50, 10, ".rodata.cst4", 4),
                   (".text", 0x58, 2, "const32", -4)]
    relocations += [(".rodata", offset, 1, ".text", target) for offset, target in zip((0, 8, 16, 24), (0, 9, 32, 64))]
    obj = ELF(elf_bytes(1, sections, symbols, relocations))
    linked_text, linked_data = bytearray(b"\x90" * 0x400), bytearray(b"\0" * 0x200)
    linked_text[:len(text)] = text
    linked_text[0x300:0x304] = bytes.fromhex("31 c0 c3 90")
    const_map = {"16": 0x2050, "4a": 0x2050 if merged_alias else 0x2080,
                 "4b": 0x2050 if merged_alias else 0x2070, "32": 0x2050 if merged_alias else 0x20b0}
    fills = {0x11: (4, 0x1300 - 4 - 0x1011), 0x25: (10, 0x2020), 0x41: (10, const_map["16"]),
             0x46: (10, const_map["16"] + 8), 0x4b: (10, const_map["4a"]), 0x50: (10, const_map["4b"]),
             0x58: (2, const_map["32"] - 4 - 0x1058)}
    for offset, (rkind, value) in fills.items():
        linked_text[offset:offset + 4] = m.encode(rkind, value)
    linked_data[:48] = b"\0" * 32 + b"L" * 16
    for offset, target in zip((0, 8, 16, 24), (0, 9, 32, 64)):
        linked_data[offset:offset + 8] = (0x1000 + target).to_bytes(8, "little")
    for address, payload in ((const_map["16"], c16), (const_map["4a"], c4[:4]), (const_map["4b"], c4[4:]), (const_map["32"], c32)):
        linked_data[address - 0x2000:address - 0x2000 + len(payload)] = payload
    linked_symbols = [{"name": m.ENTRY, "kind": 2, "binding": 1, "section": ".text", "value": 0x1000, "size": 32},
                      {"name": m.LAYOUT, "kind": 2, "binding": 1, "section": ".text", "value": 0x1020, "size": 11},
                      {"name": "linked_helper__anon_999", "kind": 2, "section": ".text", "value": 0x1040, "size": 32},
                      {"name": m.LOCAL_LAYOUT, "kind": 1, "section": ".rodata", "value": 0x2020, "size": 16},
                      {"name": "compiler_rt.memcpy.memcpyFast", "kind": 2, "section": ".text", "value": 0x1300, "size": 4},
                      {"name": "other_callback", "kind": 2, "section": ".text", "value": 0x1310, "size": 4},
                      {"name": "shared_const16", "kind": 1, "section": ".rodata", "value": const_map["16"], "size": 16}]
    if function_alias:
        linked_symbols.append({"name": "linked_alias", "kind": 2, "section": ".text", "value": 0x1000, "size": 32})
    linked = ELF(elf_bytes(2, [{"name": ".text", "kind": 1, "flags": 6, "address": 0x1000, "data": bytes(linked_text), "alignment": 16},
                               {"name": ".rodata", "kind": 1, "flags": 2, "address": 0x2000, "data": bytes(linked_data), "alignment": 8}], linked_symbols))
    contract = {"section_count": len(obj.sections), "text_size": 96, "rodata_size": 48, "entry_offset": 0, "entry_size": 32,
                "layout_offset": 32, "layout_data_offset": 32, "layout_data_size": 16, "function_count": 3,
                "text_reloc_count": 7, "rodata_reloc_count": 4}
    return obj, linked, rows, contract


def patched_byte(elf, section_name, offset, data):
    section = elf.section_named(section_name)
    payload = bytearray(elf.payload)
    payload[section.offset + offset:section.offset + offset + len(data)] = data
    return ELF(bytes(payload))


class MembershipTests(unittest.TestCase):
    def prove(self, fixture_data=None):
        data = fixture_data or fixture()
        return m.Contribution(*data[:3], contract=data[3]).prove()

    def test_complete_proof_without_symbol_name_matching(self):
        result = self.prove()
        self.assertEqual("proved", result["component_code_data_membership"])
        self.assertEqual(3, len(result["exact_object_owned_function_instances"]))
        self.assertFalse(result["isolation_proved"])
        self.assertFalse(result["performance_authorized"])
        self.assertEqual([0x1000, 0x1020, 0x1040], [x["linked_address"] for x in result["exact_object_owned_function_instances"]])

    def test_REL_sections_at_zero_do_not_share_address_space(self):
        obj, *_ = fixture()
        self.assertNotEqual(obj.section_slice(1, 0, 1), obj.section_slice(2, 0, 1))
        with self.assertRaisesRegex(ProofError, "ET_REL has no common virtual"):
            obj.virtual_slice(0, 1)

    def test_opcode_change_rejected(self):
        obj, linked, rows, contract = fixture()
        linked = patched_byte(linked, ".text", 0, b"\x91")
        with self.assertRaisesRegex(ProofError, "non-relocated contribution bytes"):
            self.prove((obj, linked, rows, contract))

    def test_relocation_cannot_cover_opcode(self):
        obj, linked, rows, contract = fixture()
        index = next(i for i, row in enumerate(obj.relocations) if row.offset == 0x41 and row.target_section == 1)
        obj.relocations[index] = replace(obj.relocations[index], offset=0x40, kind=10)
        with self.assertRaisesRegex(ProofError, "MOV immediate"):
            self.prove((obj, linked, rows, contract))

    def test_overlapping_and_duplicate_relocations_rejected(self):
        obj, linked, rows, contract = fixture()
        obj.relocations.append(obj.relocations[0])
        with self.assertRaisesRegex(ProofError, "overlapping or duplicate"):
            self.prove((obj, linked, rows, contract))

    def test_wrong_relocation_type_rejected(self):
        obj, linked, rows, contract = fixture()
        obj.relocations[0] = replace(obj.relocations[0], kind=42)
        with self.assertRaisesRegex(ProofError, "unsupported requested"):
            self.prove((obj, linked, rows, contract))

    def test_wrong_runtime_target_rejected(self):
        obj, linked, rows, contract = fixture()
        linked = patched_byte(linked, ".text", 0x11, m.encode(4, 0x1310 - 4 - 0x1011))
        with self.assertRaisesRegex(ProofError, "actual linked relocation fill"):
            self.prove((obj, linked, rows, contract))

    def test_other_undefined_callback_rejected(self):
        obj, linked, rows, contract = fixture()
        index = next(i for i, x in enumerate(obj.symbols) if x.name == "memcpy")
        obj.symbols[index] = replace(obj.symbols[index], name="puts")
        with self.assertRaisesRegex(ProofError, "unexpected external callback"):
            self.prove((obj, linked, rows, contract))

    def test_duplicate_distinct_export_anchor_rejected(self):
        obj, linked, rows, contract = fixture()
        anchor = next(x for x in linked.symbols if x.name == m.ENTRY)
        linked.symbols.append(replace(anchor, value=0x1200))
        with self.assertRaisesRegex(ProofError, "duplicate distinct anchor"):
            self.prove((obj, linked, rows, contract))

    def test_same_extent_aliases_allowed(self):
        result = self.prove(fixture(function_alias=True))
        self.assertIn("entry_alias", result["exact_object_owned_function_instances"][0]["object_names"])
        self.assertIn("linked_alias", result["exact_object_owned_function_instances"][0]["linked_names"])

    def test_wrong_layout_fill_cannot_anchor_beyond_section(self):
        obj, linked, rows, contract = fixture()
        linked = patched_byte(linked, ".text", 0x25, (0x21ff).to_bytes(4, "little"))
        with self.assertRaisesRegex(ProofError, "virtual extent"):
            self.prove((obj, linked, rows, contract))

    def test_nonmerge_rodata_changed_rejected(self):
        obj, linked, rows, contract = fixture()
        linked = patched_byte(linked, ".rodata", 32, b"X")
        with self.assertRaisesRegex(ProofError, "non-relocated contribution bytes"):
            self.prove((obj, linked, rows, contract))

    def test_local_jump_pointer_wrong_target_rejected(self):
        obj, linked, rows, contract = fixture()
        linked = patched_byte(linked, ".rodata", 0, (0x1009).to_bytes(8, "little"))
        with self.assertRaisesRegex(ProofError, "actual linked relocation fill"):
            self.prove((obj, linked, rows, contract))

    def test_merge_entries_are_not_assumed_contiguous(self):
        result = self.prove()
        entries = [x for x in result["merged_entries"] if x["object_section"] == ".rodata.cst4"]
        self.assertEqual([0x2080, 0x2070], [x["linked_address"] for x in entries])
        self.assertTrue(all(not x["whole_section_contiguity_assumed"] for x in entries))

    def test_equal_merge_entries_may_alias(self):
        result = self.prove(fixture(merged_alias=True))
        entries = [x for x in result["merged_entries"] if x["object_section"] == ".rodata.cst4"]
        self.assertEqual([0x2050, 0x2050], [x["linked_address"] for x in entries])

    def test_merge_entry_last_byte_changed_rejected(self):
        obj, linked, rows, contract = fixture()
        linked = patched_byte(linked, ".rodata", 0x50 + 15, b"\xff")
        with self.assertRaisesRegex(ProofError, "merge entry bytes differ"):
            self.prove((obj, linked, rows, contract))

    def test_merge_alias_references_must_agree(self):
        obj, linked, rows, contract = fixture()
        linked = patched_byte(linked, ".text", 0x46, (0x2088).to_bytes(4, "little"))
        with self.assertRaisesRegex(ProofError, "merge entry references disagree"):
            self.prove((obj, linked, rows, contract))

    def test_merge_symbol_cannot_cross_entry(self):
        obj, linked, rows, contract = fixture()
        index = next(i for i, x in enumerate(obj.symbols) if x.name == "const16")
        obj.symbols[index] = replace(obj.symbols[index], value=8, size=16)
        with self.assertRaisesRegex(ProofError, "merge OBJECT symbol crosses"):
            self.prove((obj, linked, rows, contract))

    def test_wrong_function_extent_rejected(self):
        obj, linked, rows, contract = fixture()
        index = next(i for i, x in enumerate(linked.symbols) if x.name == "linked_helper__anon_999")
        linked.symbols[index] = replace(linked.symbols[index], size=31)
        with self.assertRaisesRegex(ProofError, "complete object extent"):
            self.prove((obj, linked, rows, contract))

    def test_relocation_width_overflow_rejected(self):
        with self.assertRaisesRegex(ProofError, "signed32 relocation overflow"):
            m.encode(11, 1 << 31)
        with self.assertRaisesRegex(ProofError, "unsigned relocation overflow"):
            m.encode(10, 1 << 32)

    def test_runtime_definition_must_be_unique(self):
        obj, linked, rows, contract = fixture()
        runtime = next(x for x in linked.symbols if x.name == "compiler_rt.memcpy.memcpyFast")
        linked.symbols.append(replace(runtime, value=0x1310))
        with self.assertRaisesRegex(ProofError, "runtime binding is missing or ambiguous"):
            self.prove((obj, linked, rows, contract))

    def test_relocation_cannot_cross_section_end(self):
        obj, linked, rows, contract = fixture()
        obj.relocations[0] = replace(obj.relocations[0], offset=95, kind=10)
        with self.assertRaisesRegex(ProofError, "relocation exceeds section boundary"):
            self.prove((obj, linked, rows, contract))

    def test_unused_merge_entry_is_unknown_not_contiguous_guess(self):
        obj, linked, rows, contract = fixture()
        section = obj.section_named(".rodata.cst4")
        obj.sections[section.index] = replace(section, size=12)
        with self.assertRaisesRegex(ProofError, "unreferenced/unproved merge entry"):
            self.prove((obj, linked, rows, contract))

    def test_overlapping_function_extents_rejected(self):
        obj, linked, rows, contract = fixture()
        helper = next(x for x in obj.symbols if x.name == "helper")
        obj.symbols.append(replace(helper, name="overlap", value=65, size=4))
        with self.assertRaisesRegex(ProofError, "overlapping distinct object function"):
            self.prove((obj, linked, rows, contract))

    def test_layout_return_register_semantics_are_checked(self):
        obj, linked, rows, contract = fixture()
        obj = patched_byte(obj, ".text", 0x24, bytes((0xB9,)))
        linked = patched_byte(linked, ".text", 0x24, bytes((0xB9,)))
        rows = [replace(row, data=bytes((0xB9,)) + row.data[1:], operands="ecx,0x0") if row.address == 0x24 else row for row in rows]
        with self.assertRaisesRegex(ProofError, "supported R32 pointer return"):
            self.prove((obj, linked, rows, contract))

    def test_actual_memcpy_tail_jump_relocation_supported(self):
        obj, linked, rows, contract = fixture()
        obj = patched_byte(obj, ".text", 0x10, bytes((0xE9,)))
        linked = patched_byte(linked, ".text", 0x10, bytes((0xE9,)))
        rows = [replace(row, data=bytes((0xE9,)) + row.data[1:], mnemonic="jmp") if row.address == 0x10 else row for row in rows]
        self.assertEqual("proved", self.prove((obj, linked, rows, contract))["component_code_data_membership"])

    def test_CALL_cannot_claim_merged_data_as_runtime(self):
        obj, linked, rows, contract = fixture()
        symbol = next(x for x in obj.symbols if x.name == "const16")
        obj.relocations[0] = replace(obj.relocations[0], symbol_index=symbol.index)
        linked = patched_byte(linked, ".text", 0x11, m.encode(4, 0x2050 - 4 - 0x1011))
        with self.assertRaisesRegex(ProofError, "not an allowed undefined runtime"):
            self.prove((obj, linked, rows, contract))

    def test_prefixed_indirect_callback_not_hidden_by_mnemonic(self):
        obj, linked, rows, contract = fixture()
        data = bytes.fromhex("3e ff d0")
        obj = patched_byte(obj, ".text", 0x18, data)
        linked = patched_byte(linked, ".text", 0x18, data)
        rows = [row for row in rows if not 0x18 <= row.address < 0x1b]
        rows.append(Instruction(0x18, data, "notrack", "call rax"))
        rows.sort(key=lambda row: row.address)
        with self.assertRaisesRegex(ProofError, "unexpected indirect callback"):
            self.prove((obj, linked, rows, contract))

    def test_suppressed_zero_padding_is_not_inferred(self):
        text = bytes.fromhex("90 00 00 00 00 c3")
        suppressed = [Instruction(0, bytes((0x90,)), "nop", ""), Instruction(5, bytes((0xc3,)), "ret", "")]
        result = m.disassembly_coverage(text, suppressed)
        self.assertFalse(result["complete"])
        self.assertEqual((1, 5, True), (result["gaps"][0]["start"], result["gaps"][0]["end"], result["gaps"][0]["all_zero"]))
        complete = [suppressed[0], Instruction(1, bytes((0, 0)), "add", "BYTE PTR [rax],al"),
                    Instruction(3, bytes((0, 0)), "add", "BYTE PTR [rax],al"), suppressed[1]]
        self.assertTrue(m.disassembly_coverage(text, complete)["complete"])

    def test_coverage_equal_byte_sum_cannot_hide_gap_overlap(self):
        rows = [Instruction(0, bytes((0x90, 0x90)), "nop", ""), Instruction(1, bytes((0x90, 0x90)), "nop", "")]
        coverage = m.disassembly_coverage(bytes((0x90,)) * 4, rows)
        self.assertEqual(4, coverage["decoded_bytes"])
        self.assertFalse(coverage["complete"])
        self.assertTrue(coverage["overlaps"] and coverage["gaps"])

    def test_observed_instruction_bytes_must_match_section(self):
        result = m.disassembly_coverage(bytes((0x90,)), [Instruction(0, bytes((0xc3,)), "ret", "")])
        self.assertFalse(result["complete"])
        self.assertTrue(result["byte_mismatches"])

    def test_post_window_profile_changes_only_known_entry_extent(self):
        current = m.proof_contract(m.CURRENT_LINKED_SHA)
        self.assertEqual(2233, current["entry_size"])
        self.assertEqual({key: value for key, value in m.CONTRACT.items() if key != "entry_size"},
                         {key: value for key, value in current.items() if key != "entry_size"})
        self.assertEqual(m.CONTRACT, m.proof_contract(m.DEFAULT_LINKED_SHA))

    def test_observer_uses_z_and_retains_real_coverage_on_unknown(self):
        from types import SimpleNamespace
        from unittest.mock import patch
        from pathlib import Path
        obj, linked, rows, _ = fixture()
        transcript = "\n".join(f" {row.address:x}: " + row.data.hex(" ") + "  " + row.mnemonic + " " + row.operands for row in rows)
        real_read = Path.read_bytes
        def read(path):
            if str(path) == "/memory/object.o":
                return obj.payload
            if str(path) == "/memory/linked.elf":
                return linked.payload
            return real_read(path)
        response = SimpleNamespace(returncode=0, stdout=transcript, stderr="")
        with patch.object(Path, "read_bytes", read), patch.object(m.subprocess, "run", return_value=response) as observer:
            report = m.inspect_paths("/memory/object.o", "/memory/linked.elf", None)
        self.assertIn("-z", observer.call_args.args[0])
        self.assertTrue(report["object_disassembly_coverage"]["complete"])
        self.assertEqual(obj.section_bytes(obj.section_named(".text").index).hex(), report["object_text_original_bytes"])
        self.assertEqual("unknown", report["component_code_data_membership"])
        self.assertFalse(report["performance_authorized"])


if __name__ == "__main__":
    unittest.main()
