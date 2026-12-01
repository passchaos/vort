"""Pure-data positive and hostile-path tests; no ELF/tool/codec execution."""
import sys
sys.dont_write_bytecode = True
import struct
import unittest
from dataclasses import dataclass

from wide10_prefix_refs import resolve_prefix_jump_table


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
    instructions: list
    names: list


@dataclass
class Section:
    name: str
    address: int
    size: int
    flags: str = "A"


class Image:
    def __init__(self, functions, table_address, table, writable=False):
        self.functions = functions
        self.table_address, self.table = table_address, table
        self.section = Section(".rodata", table_address, len(table), "WA" if writable else "A")
        self.direct_entries = {}
        for function in functions:
            for row in function.instructions:
                if row.mnemonic.startswith(("j", "call")) and not row.operands.startswith(("r", "QWORD")):
                    target = int(row.operands.split()[0], 16)
                    self.direct_entries.setdefault(target, []).append(row.raw or str(row.address))

    def function_at(self, address):
        return next((function for function in self.functions if function.address <= address < function.address + function.size), None)

    def section_at(self, address):
        return self.section if self.section.address <= address < self.section.address + self.section.size else None

    def bytes_at(self, address, size):
        if self.table_address <= address and address + size <= self.table_address + len(self.table):
            return self.table[address - self.table_address:address - self.table_address + size]
        function = self.function_at(address)
        if not function or address + size > function.address + function.size:
            return None
        data = b"".join(row.data for row in function.instructions)
        return data[address - function.address:address - function.address + size]


class Builder:
    def __init__(self, base):
        self.base, self.rows, self.cursor = base, [], base

    def emit(self, raw, mnemonic, operands=""):
        row = Instruction(self.cursor, bytes.fromhex(raw), mnemonic, operands)
        self.rows.append(row)
        self.cursor += len(row.data)
        return row

    def call(self, address):
        raw = b"\xe8" + (address - self.cursor - 5).to_bytes(4, "little", signed=True)
        return self.emit(raw.hex(), "call", f"{address:x} <bitstream.BitReader.readBits__anon_1>")

    def lea(self, address):
        displacement = address - self.cursor - 7
        return self.emit((b"\x48\x8d\x05" + displacement.to_bytes(4, "little", signed=True)).hex(), "lea", f"rax,[rip+0x{displacement:x}]")

    def function(self, name):
        return Function(self.base, self.cursor - self.base, self.rows, [name])


def fixture(*, register=False, middle=False, overwrite=False, partial=False, alias_write=False,
            escape=False, scratch_overlap=False, reader_write=False, unknown_callee=False,
            callee_write=False, r13_touch=False, r13_read=False, callee_call=False,
            indirect=False, mask_mismatch=False, reload_mismatch=False, al_mask=False,
            register_clobber=False, reader_secondary=False, hidden_result=False,
            loop=False, loop_overlap=False, unknown_loop_index=False,
            truncated_escape=False, outside_frame=False, callee_indirect=False,
            scratch_overrun=False, push16=False, leaf_stack_pivot=False,
            leaf_unsaved=False, leaf_saved=False, base=0x1000, table_address=0x3000):
    callee_address = base + 0x1000
    leaf = Builder(callee_address)
    if leaf_stack_pivot:
        leaf.emit("4889fc", "mov", "rsp,rdi")
    if leaf_unsaved:
        leaf.emit("41bc00000000", "mov", "r12d,0x0")
    if leaf_saved:
        leaf.emit("53", "push", "rbx")
        leaf.emit("bb00000000", "mov", "ebx,0x0")
    if r13_touch:
        leaf.emit("41bd00000000", "mov", "r13d,0x0")
    if r13_read:
        leaf.emit("4c89e8", "mov", "rax,r13")
    if callee_call:
        leaf.call(callee_address)
    if callee_indirect:
        leaf.emit("ffe0", "jmp", "rax")
    leaf.emit("488907" if scratch_overrun else "c70700000000", "mov", "QWORD PTR [rdi],rax" if scratch_overrun else "DWORD PTR [rdi],0x0")
    leaf.emit("48894628" if callee_write else "48894618", "mov", "QWORD PTR [rsi+0x28]" + ",rax" if callee_write else "QWORD PTR [rsi+0x18],rax")
    leaf.emit("c6462000", "mov", "BYTE PTR [rsi+0x20],0x0")
    if leaf_saved:
        leaf.emit("5b", "pop", "rbx")
    leaf.emit("c3", "ret")
    main = Builder(base)
    main.emit("6655" if push16 else "55", "push", "rbp")
    main.emit("4889e5", "mov", "rbp,rsp")
    main.emit("4155", "push", "r13")
    main.emit("4883ec78", "sub", "rsp,0x78")
    main.emit("4c8b5610" if reader_secondary else "4c8b5710", "mov", "r10,QWORD PTR [rsi+0x10]" if reader_secondary else "r10,QWORD PTR [rdi+0x10]")
    main.emit("4c8b5e18" if reader_secondary else "4c8b5f18", "mov", "r11,QWORD PTR [rsi+0x18]" if reader_secondary else "r11,QWORD PTR [rdi+0x18]")
    main.emit("0fb64e20" if reader_secondary else "0fb64f20", "movzx", "ecx,BYTE PTR [rsi+0x20]" if reader_secondary else "ecx,BYTE PTR [rdi+0x20]")
    main.emit("4989fc" if hidden_result else "4989d4" if reader_secondary else "4989f4", "mov", "r12,rdi" if hidden_result else "r12,rdx" if reader_secondary else "r12,rsi")
    main.emit("488975d0" if reader_secondary else "48897dd0", "mov", "QWORD PTR [rbp-0x30],rsi" if reader_secondary else "QWORD PTR [rbp-0x30],rdi")
    bypass = main.emit("0f8400000000", "je", "0") if middle else None
    if al_mask:
        main.emit("80e103", "and", "cl,0x3")
    elif register:
        main.emit("4183e507" if mask_mismatch else "4183e503", "and", "r13d,0x3")
    else:
        main.emit("83e107" if mask_mismatch else "83e103", "and", "ecx,0x3")
    if not register:
        main.emit("48894db8", "mov", "QWORD PTR [rbp-0x48],rcx")
    if register_clobber:
        main.emit("4531ed", "xor", "r13d,r13d")
    main.emit("488d7db8" if scratch_overlap else "488d7dc4", "lea", "rdi,[rbp-0x48]" if scratch_overlap else "rdi,[rbp-0x3c]")
    main.emit("488b75d0", "mov", "rsi,QWORD PTR [rbp-0x30]")
    if escape:
        main.emit("488d45b8", "lea", "rax,[rbp-0x48]")
        main.emit("49890424", "mov", "QWORD PTR [r12],rax")
    if truncated_escape:
        main.emit("488d45b8", "lea", "rax,[rbp-0x48]")
        main.emit("89c2", "mov", "edx,eax")
        main.emit("49891424", "mov", "QWORD PTR [r12],rdx")
    if outside_frame:
        main.emit("488d8500feffff", "lea", "rax,[rbp-0x200]")
        main.emit("488910", "mov", "QWORD PTR [rax],rdx")
    if reader_write:
        main.emit("48894628", "mov", "QWORD PTR [rsi+0x28],rax")
    main.call(callee_address)
    if overwrite:
        main.emit("488945b8", "mov", "QWORD PTR [rbp-0x48],rax")
    if partial:
        main.emit("8845b9", "mov", "BYTE PTR [rbp-0x47],al")
    if alias_write:
        main.emit("488d45b8", "lea", "rax,[rbp-0x48]")
        main.emit("488910", "mov", "QWORD PTR [rax],rdx")
    loop_exit, loop_dispatch = None, None
    if loop:
        main.emit("4d89ee" if register else "4c8b75b8", "mov", "r14,r13" if register else "r14,QWORD PTR [rbp-0x48]")
        main.emit("4183fe01", "cmp", "r14d,0x1")
        loop_exit = main.emit("0f8600000000", "jbe", "0")
        main.emit("4d8d76ff", "lea", "r14,[r14-0x1]")
        main.emit("4989c7" if unknown_loop_index else "4531ff", "mov" if unknown_loop_index else "xor", "r15,rax" if unknown_loop_index else "r15d,r15d")
        initial_compare = main.emit("eb00", "jmp", "0")
        loop_store = main.emit("664289447db6" if loop_overlap else "664289447d88", "mov", "WORD PTR [rbp+r15*2-0x4a],ax" if loop_overlap else "WORD PTR [rbp+r15*2-0x78],ax")
        main.emit("49ffc7", "inc", "r15")
        compare = main.emit("4d39fe", "cmp", "r14,r15")
        initial_compare.data = b"\xeb" + (compare.address - initial_compare.address - 2).to_bytes(1, "little", signed=True)
        initial_compare.operands = f"{compare.address:x}"
        loop_dispatch = main.emit("7400", "je", "0")
        main.emit("488d7dc4", "lea", "rdi,[rbp-0x3c]")
        main.emit("488b75d0", "mov", "rsi,QWORD PTR [rbp-0x30]")
        main.call(callee_address)
        back = main.emit("eb00", "jmp", "0")
        back.data = b"\xeb" + (loop_store.address - back.address - 2).to_bytes(1, "little", signed=True)
        back.operands = f"{loop_store.address:x}"
    lea_index = len(main.rows)
    lea = main.lea(table_address)
    if loop_dispatch:
        loop_dispatch.data = b"\x74" + (lea.address - loop_dispatch.address - 2).to_bytes(1, "little", signed=True)
        loop_dispatch.operands = f"{lea.address:x}"
    if not register:
        main.emit("488b75b8" if reload_mismatch else "488b7db8", "mov", "rdi,QWORD PTR [rbp-0x48]")
    main.emit("4a630ca8" if register else "48630cb8", "movsxd", "rcx,DWORD PTR [rax+r13*4]" if register else "rcx,DWORD PTR [rax+rdi*4]")
    main.emit("4801c1", "add", "rcx,rax")
    main.emit("ffe1", "jmp", "rcx")
    targets = []
    for position in range(4):
        targets.append(main.cursor)
        if indirect and position == 0:
            main.emit("ffe0", "jmp", "rax")
        else:
            main.emit("b800000000", "mov", "eax,0x0")
            main.emit("c3", "ret")
    if bypass:
        bypass.data = b"\x0f\x84" + (lea.address - bypass.address - 6).to_bytes(4, "little", signed=True)
        bypass.operands = f"{lea.address:x} <br.readPrefixCodeRuntimeInto__anon_1>"
    if loop_exit:
        loop_exit.data = b"\x0f\x86" + (targets[0] - loop_exit.address - 6).to_bytes(4, "little", signed=True)
        loop_exit.operands = f"{targets[0]:x}"
    table = struct.pack("<4i", *(target - table_address for target in targets))
    main_fn, leaf_fn = main.function("br.readPrefixCode__anon_1" if hidden_result else "br.readPrefixCodeRuntimeInto__anon_1"), leaf.function("unknown.helper" if unknown_callee else "bitstream.BitReader.readBits__anon_1")
    return Image([main_fn, leaf_fn], table_address, table), main_fn, lea_index


def resolve(data):
    image, function, index = data
    return resolve_prefix_jump_table(image, function, index, image.table_address)


class PrefixRefsTests(unittest.TestCase):
    def unknown(self, data, fragment):
        ref, reason = resolve(data)
        self.assertIsNone(ref)
        self.assertIn(fragment, reason)

    def test_spilled_bound_with_analyzed_leaf_and_relocation(self):
        left, reason = resolve(fixture())
        right, other = resolve(fixture(base=0x5000, table_address=0x9000))
        self.assertIsNone(reason)
        self.assertIsNone(other)
        self.assertEqual(16, left["byte_count"])
        self.assertEqual([0, 1, 2, 3], left["proof"]["dispatch_index_values"])
        self.assertEqual(left["normalization_invariant"], right["normalization_invariant"])
        self.assertNotEqual(left["proof"]["function_code_sha256"], right["proof"]["function_code_sha256"])
        self.assertNotIn("proof", left["normalization_invariant"])
        self.assertEqual("unknown", left["proof"]["allocation_extent"])
        self.assertEqual("unknown", left["proof"]["arbitrary_middle_entry"])
        self.assertEqual("unknown", left["proof"]["global_indirect_reachability"])

    def test_held_r13_bound(self):
        ref, reason = resolve(fixture(register=True))
        self.assertIsNone(reason)
        self.assertEqual("register", ref["proof"]["index_storage"]["kind"])
        self.assertTrue(ref["proof"]["calls"][0]["leaf"]["held_r13_untouched"])

    def test_explicit_alphabet_argument_and_hidden_result_abis(self):
        for hidden in (False, True):
            ref, reason = resolve(fixture(reader_secondary=True, hidden_result=hidden))
            self.assertIsNone(reason)
            self.assertIn("reader:rsi", ref["proof"]["abi"])

    def test_bounded_loop_and_all_feasible_index_values(self):
        for register in (False, True):
            ref, reason = resolve(fixture(register=register, loop=True))
            self.assertIsNone(reason)
            self.assertEqual([2, 3], ref["proof"]["dispatch_index_values"])

    def test_only_three_entry_path_overwrites_spill(self):
        self.unknown(fixture(loop=True, loop_overlap=True), "stackslot overwritten")

    def test_unknown_loop_write_address(self):
        self.unknown(fixture(loop=True, unknown_loop_index=True), "unresolved memory write")

    def test_truncated_local_address_cannot_escape(self):
        self.unknown(fixture(truncated_escape=True), "escapes")

    def test_local_write_is_inside_allocated_frame(self):
        self.unknown(fixture(outside_frame=True), "exceeds allocated stack frame")

    def test_leaf_indirect_is_unknown(self):
        self.unknown(fixture(callee_indirect=True), "unknown indirect")

    def test_leaf_four_byte_return_scratch_is_enforced(self):
        self.unknown(fixture(scratch_overrun=True), "unknown reader/scratch memory write")

    def test_leaf_cannot_redirect_implicit_stack_writes(self):
        self.unknown(fixture(leaf_stack_pivot=True), "rewrites rsp")

    def test_leaf_callee_saved_registers_are_verified(self):
        self.unknown(fixture(leaf_unsaved=True), "unsaved callee-saved")
        ref, reason = resolve(fixture(leaf_saved=True))
        self.assertIsNone(reason)
        leaf = ref["proof"]["calls"][0]["leaf"]
        self.assertTrue(leaf["stack_and_callee_saved_registers_verified"])
        self.assertEqual(8, leaf["max_implicit_stack_save_bytes"])

    def test_mask_does_not_dominate(self):
        self.unknown(fixture(middle=True), "does not dominate")

    def test_qword_slot_overwrite(self):
        self.unknown(fixture(overwrite=True), "unique encoded QWORD store")

    def test_partial_slot_overwrite(self):
        self.unknown(fixture(partial=True), "stackslot overwritten")

    def test_slot_write_through_alias(self):
        self.unknown(fixture(alias_write=True), "stackslot overwritten")

    def test_local_address_escape(self):
        self.unknown(fixture(escape=True), "escapes")

    def test_leaf_scratch_spill_overlap(self):
        self.unknown(fixture(scratch_overlap=True), "scratch overlaps index spill")

    def test_unknown_callee(self):
        self.unknown(fixture(unknown_callee=True), "recognized BitReader")

    def test_leaf_unknown_reader_write(self):
        self.unknown(fixture(callee_write=True), "unknown reader/scratch memory write")

    def test_caller_unknown_reader_write(self):
        self.unknown(fixture(reader_write=True), "unknown reader write")

    def test_leaf_r13_clobber(self):
        self.unknown(fixture(register=True, r13_touch=True), "touches held r13")

    def test_leaf_r13_read_is_also_forbidden(self):
        self.unknown(fixture(register=True, r13_read=True), "touches held r13")

    def test_index_register_clobber(self):
        self.unknown(fixture(register=True, register_clobber=True), "preserved AND32")

    def test_nonleaf_callee(self):
        self.unknown(fixture(callee_call=True), "contains call/indirect")

    def test_mask_opcode_operand_disagreement(self):
        self.unknown(fixture(mask_mismatch=True), "encoded AND32")

    def test_reload_opcode_operand_disagreement(self):
        self.unknown(fixture(reload_mismatch=True), "opcode/operand mismatch")

    def test_al_mask_is_not_32bit_index_proof(self):
        self.unknown(fixture(al_mask=True), "encoded AND32")

    def test_table_boundary(self):
        data = fixture()
        data[0].table = data[0].table[:12]
        data[0].section.size = 12
        self.unknown(data, "exceeds file-backed")

    def test_non_instruction_target(self):
        data = fixture()
        entries = list(struct.unpack("<4i", data[0].table))
        entries[0] += 1
        data[0].table = struct.pack("<4i", *entries)
        self.unknown(data, "instruction boundary")

    def test_unknown_indirect_in_complete_cfg(self):
        self.unknown(fixture(indirect=True), "unknown indirect in complete")

    def test_writable_table(self):
        data = fixture()
        data[0].section.flags = "WA"
        self.unknown(data, "read-only")

    def test_bytes_cannot_disagree_with_disassembly(self):
        data = fixture()
        row = data[1].instructions[1]
        row.operands = "rbp,rax"
        self.unknown(data, "opcode/operand mismatch")

    def test_movzx_destination_field_is_not_a_high_byte_alias(self):
        data = fixture()
        row = next(row for row in data[1].instructions if row.mnemonic == "movzx")
        row.data = bytes.fromhex("0fb66720")  # ESP destination, not an AH/EAX alias.
        row.operands = "eax,BYTE PTR [rdi+0x20]"
        self.unknown(data, "opcode/operand mismatch")

    def test_16bit_push_cannot_claim_64bit_frame_effect(self):
        self.unknown(fixture(push16=True), "16-bit push/pop")


if __name__ == "__main__":
    unittest.main()
