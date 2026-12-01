#!/usr/bin/env python3
"""Pure data regressions for conservative x86 codegen normalization; no ELF tools."""
import sys
sys.dont_write_bytecode = True
import unittest
import wide10_codegen as c


def image(code, instructions, base=0x1000, rodata=b"", robase=0x2000, name="br.test", objects=(), functions=()):
    sections = {1: c.Section(1, ".text", base, 0, len(code), "AX", 16),
                2: c.Section(2, ".rodata", robase, len(code), len(rodata), "A", 8)}
    symbols = [c.Symbol(base, len(code), "FUNC", 1, name)] if not functions else [
        c.Symbol(base + offset, size, "FUNC", 1, label) for offset, size, label in functions]
    symbols += [c.Symbol(robase + offset, size, "OBJECT", 2, label) for offset, size, label in objects]
    items = [c.Instruction(base + offset, raw, mnemonic, operands, comment) for offset, raw, mnemonic, operands, comment in instructions]
    result = c.Image(code + rodata, sections, symbols, items)
    for fn in result.functions:
        c.normalize_function(result, fn)
    return result


def simple(raw, assembly, name="br.test"):
    mnemonic, _, operands = assembly.partition(" ")
    return image(raw, [(0, raw, mnemonic, operands, "")], name=name)


def rip_load(base=0x1000, robase=0x2000, value=b"A" * 16, register=0, immediate=None):
    if immediate is None:
        size, prefix, mnemonic = 8, bytes((0xC5, 0xF8, 0x10, 0x05 + register * 8)), "vmovups"
        operands = f"xmm{register},XMMWORD PTR [rip+0x{robase - base - size:x}]"
    else:
        size, prefix, mnemonic = 7, bytes((0x80, 0x3D)), "cmp"
        operands = f"BYTE PTR [rip+0x{robase - base - size:x}],0x{immediate:x}"
    raw = prefix + (robase - base - size).to_bytes(4, "little", signed=True)
    if immediate is not None:
        raw += bytes((immediate,))
    return image(raw, [(0, raw, mnemonic, operands, f"{robase:x} <__anon_123>")], base, value, robase)


def table_image(base=0x1000, robase=0x2000, targets=(32, 40, 48, 56), mask=3, bypass=False,
                clobber=False, unsigned=False, writable=False, truncated=False, middle=False):
    code = bytearray(b"\x90" * 64)
    rows = []
    def emit(offset, data, mnemonic, operands, comment=""):
        code[offset:offset + len(data)] = data
        rows.append((offset, data, mnemonic, operands, comment))
    emit(0, bytes((0x83, 0xE0, mask)), "and", f"eax,0x{mask:x}")
    emit(3, b"\x48\x8d\x0d" + (robase - base - 10).to_bytes(4, "little", signed=True), "lea",
         f"rcx,[rip+0x{robase - base - 10:x}]", f"{robase:x}")
    if unsigned:
        emit(10, b"\x8b\x04\x81", "mov", "eax,DWORD PTR [rcx+rax*4]")
        emit(13, b"\x48\x01\xc8", "add", "rax,rcx")
        jump = 16
    else:
        emit(10, b"\x48\x63\x04\x81", "movsxd", "rax,DWORD PTR [rcx+rax*4]")
        emit(14, b"\x48\x01\xc8", "add", "rax,rcx")
        jump = 17
    if clobber:
        emit(jump, b"\xb8\x00\x00\x00\x00", "mov", "eax,0x0")
        jump += 5
    emit(jump, b"\xff\xe0", "jmp", "rax")
    for offset in (32, 40, 48, 56):
        if middle and offset == 32:
            emit(32, b"\xb8\x01\x00\x00\x00", "mov", "eax,0x1")
            emit(37, b"\xc3", "ret", "")
        elif bypass and offset == 56:
            emit(56, b"\xe9" + (3 - 61).to_bytes(4, "little", signed=True), "jmp", f"{base + 3:x} <br.test+0x3>")
        else:
            emit(offset, b"\xc3", "ret", "")
    covered = {offset + i for offset, data, *_ in rows for i in range(len(data))}
    rows += [(offset, b"\x90", "nop", "", "") for offset in range(64) if offset not in covered]
    rows.sort(key=lambda item: item[0])
    payload = b"".join((base + offset - robase).to_bytes(4, "little", signed=True) for offset in targets)
    if truncated:
        payload = payload[:8]
    result = image(bytes(code), rows, base=base, robase=robase, rodata=payload)
    if writable:
        result.sections[2].flags = "WA"
        c.normalize_function(result, result.functions[0])
    return result


class NormalizeTests(unittest.TestCase):
    def decision(self, a, b):
        return c.compare_body(a.functions[0], b.functions[0])["decision"]

    def test_register_change_rejected(self):
        self.assertEqual("reject", self.decision(simple(b"\x89\xf8", "mov eax,edi"), simple(b"\x89\xf0", "mov eax,esi")))

    def test_immediate_change_rejected(self):
        self.assertEqual("reject", self.decision(simple(b"\x83\xf8\x01", "cmp eax,0x1"), simple(b"\x83\xf8\x02", "cmp eax,0x2")))

    def test_local_branch_offset_and_condition_rejected(self):
        def branch(opcode, displacement):
            code = b"\x85\xc0" + bytes((opcode, displacement)) + b"\x90\x90\xc3"
            target = 0x1004 + displacement
            items = [(0, code[:2], "test", "eax,eax", ""), (2, code[2:4], "jne" if opcode == 0x75 else "je", f"{target:x} <br.test+0x{target - 0x1000:x}>", ""),
                     (4, b"\x90", "nop", "", ""), (5, b"\x90", "nop", "", ""), (6, b"\xc3", "ret", "", "")]
            return image(code, items)
        self.assertEqual("reject", self.decision(branch(0x75, 2), branch(0x75, 1)))
        self.assertEqual("reject", self.decision(branch(0x75, 2), branch(0x74, 2)))

    def test_pure_rip_relocation_equivalent(self):
        self.assertEqual("equivalent", self.decision(rip_load(), rip_load(base=0x3000, robase=0x6000)))

    def test_rodata_change_rejected(self):
        self.assertEqual("reject", self.decision(rip_load(), rip_load(value=b"B" + b"A" * 15)))

    def test_rip_register_bits_not_masked(self):
        self.assertEqual("reject", self.decision(rip_load(), rip_load(register=1)))

    def test_immediate_after_rip_displacement_not_masked(self):
        self.assertEqual("reject", self.decision(rip_load(value=b"A", immediate=1), rip_load(value=b"A", immediate=2)))

    def test_missing_rodata_is_unknown(self):
        a = rip_load(value=b"")
        self.assertTrue(a.functions[0].unresolved)
        self.assertEqual("unknown", self.decision(a, a))

    def test_address_like_immediate_is_not_erased(self):
        a = simple(b"\xb8\x00\x10\x00\x00", "mov eax,0x1000")
        b = simple(b"\xb8\x01\x10\x00\x00", "mov eax,0x1001")
        self.assertEqual("unknown", self.decision(a, b))
        self.assertTrue(c.compare_body(a.functions[0], b.functions[0])["invariant_body_differs"])

    def test_only_anonymous_symbol_suffix_normalized(self):
        self.assertEqual("br.readMinimalDistance__anon_#", c.family("br.readMinimalDistance__anon_123"))
        self.assertNotEqual(c.family("readBits(8)"), c.family("readBits(10)"))
        a = simple(b"\xc3", "ret", "br.readMinimalDistance__anon_123")
        b = simple(b"\xc3", "ret", "br.readMinimalDistance__anon_987")
        report = c.compare_images(a, b)
        self.assertEqual("equivalent_direct_symbol_graph", report["families"][0]["decision"])
        self.assertEqual("unknown", report["isolation_decision"])
        self.assertFalse(report["performance_authorized"])

    def test_direct_call_relocation_and_callee_semantics(self):
        def calls(base, gap, target_code=b"\xc3"):
            code = b"\xe8" + (gap - 5).to_bytes(4, "little", signed=True) + b"\xc3" + b"\x90" * (gap - 6) + target_code
            items = [(0, code[:5], "call", f"{base + gap:x} <br.callee__anon_12>", ""), (5, b"\xc3", "ret", "", "")]
            if target_code == b"\xc3":
                items.append((gap, target_code, "ret", "", ""))
            else:
                items += [(gap, target_code[:2], "inc", "eax", ""), (gap + 2, b"\xc3", "ret", "", "")]
            return image(code, items, base=base, functions=[(0, 6, "br.caller"), (gap, len(target_code), "br.callee__anon_12")])
        a, b = calls(0x1000, 16), calls(0x4000, 32)
        self.assertIn((a.functions[0].key, b.functions[0].key), c.equivalent_relation(a, b))
        changed = calls(0x4000, 32, b"\xff\xc0\xc3")
        self.assertEqual("equivalent", self.decision(a, changed))  # caller local tokens alone match
        self.assertNotIn((a.functions[0].key, changed.functions[0].key), c.equivalent_relation(a, changed))
        self.assertNotEqual("equivalent_direct_symbol_graph", c.compare_images(a, changed)["families"][1]["decision"])

    def test_instance_multiplicity_cannot_pass(self):
        a = simple(b"\xc3", "ret", "br.readMinimalDistance__anon_1")
        b = image(b"\xc3\xc3", [(0, b"\xc3", "ret", "", ""), (1, b"\xc3", "ret", "", "")],
                  functions=[(0, 1, "br.readMinimalDistance__anon_2"), (1, 1, "br.readMinimalDistance__anon_3")])
        report = c.compare_images(a, b)
        self.assertEqual("unknown", report["families"][0]["decision"])
        self.assertFalse(report["families"][0]["body_multiset_equal"])

    def test_indirect_call_cannot_prove_equivalence(self):
        a = simple(b"\xff\xd0", "call rax")
        self.assertEqual("unknown", self.decision(a, a))

    def test_parser_retains_raw_encoding_and_registers(self):
        rows = c.parse_instructions(" 1000:\t48 83 f8 03\tcmp rax,0x3\n 1004:\tc3\tret\n")
        self.assertEqual(b"\x48\x83\xf8\x03", rows[0].data)
        self.assertEqual("rax,0x3", rows[0].operands)
        self.assertEqual(2, len(rows))

    def test_branch_comment_cannot_override_encoded_target(self):
        code = b"\x75\x00\x90\xc3"
        a = image(code, [(0, code[:2], "jne", "1003 <br.test+0x3>", ""), (2, b"\x90", "nop", "", ""), (3, b"\xc3", "ret", "", "")])
        self.assertEqual("unknown", self.decision(a, a))
        self.assertIn("encoded branch target", a.functions[0].unresolved[0]["reason"])

    def test_rodata_pointer_alias_topology_retained(self):
        def pointers(second):
            raw, items = b"", []
            for offset, target in [(0, 0x2000), (7, second)]:
                data = b"\x48\x8d\x05" + (target - 0x1000 - offset - 7).to_bytes(4, "little", signed=True)
                raw += data
                items.append((offset, data, "lea", f"rax,[rip+0x{target - 0x1000 - offset - 7:x}]", f"{target:x} <__anon_1>"))
            return image(raw, items, rodata=b"A" * 16, objects=[(0, 8, "__anon_1"), (8, 8, "__anon_2")])
        self.assertEqual("reject", self.decision(pointers(0x2000), pointers(0x2008)))

    def test_callee_instance_swap_cannot_hide_in_equal_multiset(self):
        def cloned(call_offset):
            code = bytearray(b"\x90" * 38)
            code[:6] = b"\xe8" + (call_offset - 5).to_bytes(4, "little", signed=True) + b"\xc3"
            items = [(0, bytes(code[:5]), "call", f"{0x1000 + call_offset:x} <br.helper__anon_1>", ""), (5, b"\xc3", "ret", "", "")]
            for offset, immediate in ((16, 1), (32, 2)):
                raw = b"\xb8" + immediate.to_bytes(4, "little")
                code[offset:offset + 6] = raw + b"\xc3"
                items += [(offset, raw, "mov", f"eax,0x{immediate:x}", ""), (offset + 5, b"\xc3", "ret", "", "")]
            return image(bytes(code), items, functions=[(0, 6, "br.caller"), (16, 6, "br.helper__anon_1"), (32, 6, "br.helper__anon_2")])
        a, b = cloned(16), cloned(32)
        report = c.compare_images(a, b)
        helpers = next(x for x in report["families"] if x["family"] == ("br.helper__anon_#",))
        caller = next(x for x in report["families"] if x["family"] == ("br.caller",))
        self.assertTrue(helpers["body_multiset_equal"])
        self.assertTrue(caller["body_multiset_equal"])
        self.assertFalse(caller["outgoing_direct_symbol_graph_equivalent"])
        self.assertEqual("unknown", caller["decision"])


    def test_review_remains_explicitly_partial(self):
        original = c.compare_images(rip_load(), rip_load())
        report = c.review_report(original)
        self.assertTrue(report["review_is_partial"])
        self.assertFalse(report["full_rodata_payloads_in_review"])
        self.assertEqual("unknown", report["isolation_decision"])
        self.assertFalse(report["performance_authorized"])

    def test_retired_target_route_is_exact_and_frozen(self):
        exact = simple(b"\xc3", "ret", c.EXPECTED_RETIRED_ROUTE)
        other = simple(b"\xc3", "ret", "br.processWideExternalLiteralLookupCompressedPayloadNative__anon_999")
        self.assertFalse(c.is_declared_target(exact, exact.functions[0], c.DEFAULT_TARGETS))
        exact.elf_sha256 = other.elf_sha256 = c.EXPECTED_SCALAR_SHA
        self.assertTrue(c.is_declared_target(exact, exact.functions[0], c.DEFAULT_TARGETS))
        self.assertFalse(c.is_declared_target(other, other.functions[0], c.DEFAULT_TARGETS))

    def test_readelf_hex_size_preserves_complete_dictionary_extent(self):
        rows = c.parse_symbols("   936: 00000000010104c8 0x1dfa1 OBJECT LOCAL DEFAULT 11 __anon_35872\n   937: 00000000010104d0 32 OBJECT LOCAL DEFAULT 11 decimal\n")
        self.assertEqual([122785, 32], [row.size for row in rows])
        self.assertEqual("__anon_35872", rows[0].name)

    def test_complete_object_last_byte_is_compared(self):
        def pointer(data):
            raw = b"\x48\x8d\x05" + (0x2000 - 0x1000 - 7).to_bytes(4, "little", signed=True)
            return image(raw, [(0, raw, "lea", "rax,[rip+0xff9]", "2000")], rodata=data,
                         objects=[(0, len(data), "__anon_1")])
        self.assertEqual("reject", self.decision(pointer(b"dictionary\x00"), pointer(b"dictionary\x01")))
        a = pointer(b"dictionary\x00")
        self.assertEqual(len(b"dictionary\x00"), a.functions[0].references[0]["byte_count"])

    def test_relative_jump_table_relocation_equivalent(self):
        a, b = table_image(), table_image(base=0x4000, robase=0x8000)
        self.assertEqual("equivalent", self.decision(a, b))
        ref = a.functions[0].references[0]
        self.assertEqual(16, ref["byte_count"])
        self.assertEqual([32, 40, 48, 56], ref["entry_target_offsets"])
        self.assertFalse(a.functions[0].unresolved)
        self.assertEqual(1, len(a.functions[0].resolved_control_transfers))
        self.assertNotEqual(ref["bytes"], b.functions[0].references[0]["bytes"])

    def test_relative_table_entry_order_change_rejected(self):
        self.assertEqual("reject", self.decision(table_image(), table_image(targets=(40, 32, 48, 56))))

    def test_relative_table_mask_change_rejected(self):
        self.assertEqual("reject", self.decision(table_image(), table_image(mask=1)))

    def test_relative_table_target_outside_function_unknown(self):
        bad = table_image(targets=(32, 40, 48, 128))
        self.assertEqual("unknown", self.decision(bad, bad))

    def test_relative_table_target_inside_instruction_unknown(self):
        bad = table_image(targets=(33, 40, 48, 56), middle=True)
        self.assertEqual("unknown", self.decision(bad, bad))

    def test_relative_table_direct_entry_bypasses_mask_unknown(self):
        bad = table_image(bypass=True)
        self.assertEqual("unknown", self.decision(bad, bad))

    def test_relative_table_jump_target_clobber_unknown(self):
        bad = table_image(clobber=True)
        self.assertEqual("unknown", self.decision(bad, bad))

    def test_unsigned_table_load_is_not_relative_signed_proof(self):
        bad = table_image(unsigned=True)
        self.assertEqual("unknown", self.decision(bad, bad))

    def test_relative_table_extent_is_not_guessed(self):
        bad = table_image(truncated=True)
        self.assertEqual("unknown", self.decision(bad, bad))
        mutable = table_image(writable=True)
        self.assertEqual("unknown", self.decision(mutable, mutable))

    def test_non_contiguous_mask_remains_unknown(self):
        bad = table_image(mask=5)
        self.assertEqual("unknown", self.decision(bad, bad))


if __name__ == "__main__":
    unittest.main()
