#!/usr/bin/env python3
"""Pure in-memory RELRO/vtable/slot/code negative controls; no ELF execution."""
import sys
sys.dont_write_bytecode = True
from dataclasses import replace
import struct
import unittest
import wide10_relro_refs as r
from wide10_membership_elf import ProofError, Relocation
from wide10_object_membership_tests import elf_bytes


def fixture(shift=0, section_name=".data.rel.ro", partial=False, tls=False, table_tls_only=False, cpu_onepast=False):
    text_base, data_base = 0x1000 + shift, 0x2000 + shift
    table = data_base + 32
    pointer = data_base + 56 if cpu_onepast else table
    raw_lea = bytes.fromhex("48 8d 05") + (pointer - text_base - 7).to_bytes(4, "little", signed=True)
    text = bytearray(b"\x90" * 0x400)
    text[:7] = raw_lea
    target_addresses = [text_base + 0x100 + index * 32 for index in range(4)]
    data = bytearray(b"\0" * 128)
    for index, target in enumerate(target_addresses):
        data[32 + index * 8:40 + index * 8] = target.to_bytes(8, "little")
    sections = [{"name": ".text", "kind": 1, "flags": 6, "address": text_base, "data": b"", "alignment": 16},
                {"name": section_name, "kind": 1, "flags": 3, "address": data_base, "data": bytes(data), "alignment": 8}]
    symbols = [{"name": "decode.compare.main", "kind": 2, "section": ".text", "value": text_base, "size": 7},
               {"name": "__anon_table", "kind": 1, "section": section_name, "value": table, "size": 32}]
    code = {text_base: [r.Instruction(text_base, raw_lea, "lea", f"rax,[rip+0x{pointer - text_base - 7:x}]")]}
    for index, (name, address) in enumerate(zip(r.SLOTS, target_addresses)):
        payload = bytes((0xB8,)) + index.to_bytes(4, "little") + bytes((0xC3,))
        text[address - text_base:address - text_base + 6] = payload
        symbols.append({"name": name, "kind": 2, "section": ".text", "value": address, "size": 6})
        code[address] = [r.Instruction(address, payload[:5], "mov", f"eax,0x{index:x}"), r.Instruction(address + 5, payload[5:], "ret", "")]
    sections[0]["data"] = bytes(text)
    if tls or table_tls_only:
        sections.append({"name": ".tdata", "kind": 1, "flags": 3 | r.SHF_TLS, "address": table, "data": b"X" * 32, "alignment": 8})
        symbols.append({"name": "tls_alias", "kind": 1, "section": ".tdata", "value": table, "size": 32})
    if table_tls_only:
        symbols = [symbol for symbol in symbols if symbol["name"] != "__anon_table"]
    if cpu_onepast:
        symbols = [symbol for symbol in symbols if symbol["name"] != "__anon_table"]
        symbols.append({"name": "Target.Cpu", "kind": 1, "section": section_name, "value": data_base, "size": 56})
    payload = bytearray(elf_bytes(2, sections, symbols))
    parsed = r.ELF(bytes(payload))
    text_section, data_section = parsed.section_named(".text"), parsed.section_named(section_name)
    phoff = len(payload)
    headers = [(1, 5, text_section.offset, text_base, text_base, 0x400, 0x400, 16),
               (1, 6, data_section.offset, data_base, data_base, 128, 128, 8),
               (r.PT_GNU_RELRO, 4, data_section.offset + 32, table, table, 24 if partial else 32, 24 if partial else 32, 1)]
    if tls or table_tls_only:
        tls_section = parsed.section_named(".tdata")
        headers.append((r.PT_TLS, 4, tls_section.offset, table, table, 32, 32, 8))
    for header in headers:
        payload += struct.pack("<IIQQQQQQ", *header)
    header = list(struct.unpack_from("<16sHHIQQQIHHHHHH", payload))
    header[5], header[9], header[10] = phoff, 56, len(headers)
    payload[:64] = struct.pack("<16sHHIQQQIHHHHHH", *header)
    view = r.Image(bytes(payload), observer=lambda function: code[function["address"]])
    return view, code


def fact(view):
    return r.inspect_reference(view, instruction_offset=0)


class RelroTests(unittest.TestCase):
    def test_full_RELRO_leaf_vtable_equivalent_with_relocations(self):
        a, _ = fixture()
        b, _ = fixture(shift=0x3000)
        left, right = fact(a), fact(b)
        self.assertNotEqual(left["OBJECT"]["raw_bytes"], right["OBJECT"]["raw_bytes"])
        result = r.compare_references(left, right)
        self.assertTrue(result["target_closure_proved"])
        self.assertTrue(result["normalization_permit"])
        self.assertFalse(result["performance_authorized"])

    def test_partial_RELRO_cover_rejected(self):
        view, _ = fixture(partial=True)
        with self.assertRaisesRegex(ProofError, "complete PT_GNU_RELRO"):
            fact(view)

    def test_function_interior_pointer_rejected(self):
        view, _ = fixture()
        section = view.elf.section_named(".data.rel.ro")
        payload = bytearray(view.elf.payload)
        payload[section.offset + 32:section.offset + 40] = (0x1101).to_bytes(8, "little")
        view.elf = r.ELF(bytes(payload))
        with self.assertRaisesRegex(ProofError, "precise expected FUNC start"):
            fact(view)

    def test_non_FUNC_target_rejected(self):
        view, _ = fixture()
        index = next(i for i, s in enumerate(view.elf.symbols) if s.name == r.SLOTS[0])
        view.elf.symbols[index] = replace(view.elf.symbols[index], info=1)
        with self.assertRaisesRegex(ProofError, "precise expected FUNC start"):
            fact(view)

    def test_slot_order_change_rejected(self):
        view, _ = fixture()
        section = view.elf.section_named(".data.rel.ro")
        payload = bytearray(view.elf.payload)
        start = section.offset + 32
        payload[start:start + 16] = payload[start + 8:start + 16] + payload[start:start + 8]
        view.elf = r.ELF(bytes(payload))
        with self.assertRaisesRegex(ProofError, "precise expected FUNC start"):
            fact(view)

    def test_same_named_target_changed_code_fails(self):
        a, _ = fixture()
        b, code = fixture()
        section = b.elf.section_named(".text")
        payload = bytearray(b.elf.payload)
        payload[section.offset + 0x101] = 7
        b.elf = r.ELF(bytes(payload))
        code[0x1100][0] = replace(code[0x1100][0], data=bytes.fromhex("b8 07 00 00 00"), operands="eax,0x7")
        result = r.compare_references(fact(a), fact(b))
        self.assertEqual("reject", result["reference_decision"])
        self.assertFalse(result["normalization_permit"])

    def test_mutable_data_not_promoted_even_with_RELRO_header(self):
        view, _ = fixture(section_name=".data")
        with self.assertRaisesRegex(ProofError, "narrow normal .data.rel.ro"):
            fact(view)

    def test_CPU_onepast_not_inside_OBJECT(self):
        view, _ = fixture(cpu_onepast=True)
        with self.assertRaisesRegex(ProofError, "one-past is excluded"):
            fact(view)

    def test_TLS_overlap_does_not_poison_ordinary_mapping(self):
        view, _ = fixture(tls=True)
        result = fact(view)
        self.assertEqual(".data.rel.ro", result["OBJECT"]["section"])
        self.assertEqual(32, result["OBJECT"]["size"])

    def test_TLS_only_OBJECT_not_claimed(self):
        view, _ = fixture(table_tls_only=True)
        with self.assertRaisesRegex(ProofError, "sized ordinary OBJECT"):
            fact(view)

    def test_dynamic_relocation_overlap_rejected(self):
        view, _ = fixture()
        view.elf.relocations.append(Relocation(0, 0, 0, 0, 0x2020, 8, 0, 0))
        with self.assertRaisesRegex(ProofError, "dynamic relocation overlaps"):
            fact(view)

    def test_ambiguous_OBJECT_extent_rejected(self):
        view, _ = fixture()
        obj = next(s for s in view.elf.symbols if s.name == "__anon_table")
        view.elf.symbols.append(replace(obj, name="overlap", size=40))
        with self.assertRaisesRegex(ProofError, "OBJECT extent missing/ambiguous"):
            fact(view)

    def test_same_extent_OBJECT_alias_supported(self):
        view, _ = fixture()
        obj = next(s for s in view.elf.symbols if s.name == "__anon_table")
        view.elf.symbols.append(replace(obj, name="same_extent_alias"))
        self.assertEqual(2, len(fact(view)["OBJECT"]["aliases"]))

    def test_RIP_register_text_mismatch_rejected(self):
        view, code = fixture()
        code[0x1000][0] = replace(code[0x1000][0], operands="rcx,[rip+0x1019]")
        with self.assertRaisesRegex(ProofError, "register/addressing text"):
            fact(view)

    def test_RIP_displacement_text_mismatch_rejected(self):
        view, code = fixture()
        code[0x1000][0] = replace(code[0x1000][0], operands="rax,[rip+0x1018]")
        with self.assertRaisesRegex(ProofError, "displacement text"):
            fact(view)

    def test_unproved_indirect_target_closure_stays_unknown(self):
        a, _ = fixture()
        b, _ = fixture()
        left, right = fact(a), fact(b)
        for value in (left, right):
            function = value["slots"][0]["function"]
            function["size"] = 2
            function["bytes"] = "ffd0"
            function["code_observations"] = [{"address": function["address"], "data": "ffd0", "mnemonic": "call", "operands": "rax"}]
        result = r.compare_references(left, right)
        self.assertEqual("unknown", result["reference_decision"])
        self.assertFalse(result["normalization_permit"])

    def test_RIP_trailing_immediate_change_is_not_erased(self):
        a, _ = fixture()
        b, _ = fixture()
        left, right = fact(a), fact(b)
        for value, immediate in ((left, 1), (right, 2)):
            function = value["slots"][0]["function"]
            raw = bytes.fromhex("80 3d 00 00 00 00") + bytes((immediate,))
            function["size"] = 7
            function["bytes"] = raw.hex()
            function["code_observations"] = [{"address": function["address"], "data": raw.hex(), "mnemonic": "cmp", "operands": f"BYTE PTR [rip+0x0],0x{immediate:x}"}]
        result = r.compare_references(left, right)
        self.assertEqual("reject", result["reference_decision"])

    def test_address_like_immediate_is_not_leaf_identity(self):
        a, _ = fixture()
        left, right = fact(a), fact(a)
        for value in (left, right):
            value["slots"][0]["function"]["address_like_immediate_observations"] = [{"instruction_offset": 0, "literal": "0x2000", "mapped_section": ".data.rel.ro"}]
        result = r.compare_references(left, right)
        self.assertEqual("unknown", result["reference_decision"])
        self.assertFalse(result["normalization_permit"])


if __name__ == "__main__":
    unittest.main()
