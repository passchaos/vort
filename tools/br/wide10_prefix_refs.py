"""Normal ABI-entry proof of four-entry prefix-parser relative dispatches.

This module consumes instruction bytes, never audit verdicts. It proves only the
logical 16-byte read window under the declared x86-64 SysV/valid-pointer ABI.
Allocation extent, arbitrary middle entries and global indirect reachability
remain unknown. Unsupported instructions/dataflow conservatively return unknown.
"""
from collections import deque
from dataclasses import dataclass
import hashlib
import re
import struct

from wide10_codegen_refs import (REG32, REG64, and32_bound, encoded_add,
                                 encoded_lea, encoded_load, jump_register)

ROOTS = REG64
N16 = ("ax", "cx", "dx", "bx", "sp", "bp", "si", "di") + tuple(f"r{i}w" for i in range(8, 16))
N8 = ("al", "cl", "dl", "bl", "spl", "bpl", "sil", "dil") + tuple(f"r{i}b" for i in range(8, 16))
CC = ("o", "no", "b", "ae", "e", "ne", "be", "a", "s", "ns", "p", "np", "l", "ge", "le", "g")
UNKNOWN = ("unknown",)
STACK_TAINT = ("stack_address_bits",)
VOLATILE = {"rax", "rcx", "rdx", "rsi", "rdi", "r8", "r9", "r10", "r11"}
PRESERVED = {"rbx", "rbp", "r12", "r13", "r14", "r15"}
MAX_STATES = 40000


class Unproven(Exception):
    pass


def fail(reason):
    raise Unproven(reason)


def reg(number, bits, rex=True):
    if bits == 8 and not rex and 4 <= number <= 7:
        return ("reg", ROOTS[number - 4], 8, 8)
    return ("reg", ROOTS[number], bits, 0)


def mem(width, base, index=None, scale=1, displacement=0):
    return ("mem", width, base, index, scale, displacement)


def imm(value):
    return ("imm", value)


def parse_operand(text):
    for names, bits in ((REG64, 64), (REG32, 32), (N16, 16), (N8, 8)):
        if text in names:
            return reg(names.index(text), bits)
    if text in ("ah", "ch", "dh", "bh"):
        return ("reg", ROOTS[("ah", "ch", "dh", "bh").index(text)], 8, 8)
    match = re.fullmatch(r"(?:(BYTE|WORD|DWORD|QWORD) PTR )?\[([^]]+)\]", text)
    if match:
        width = {None: 0, "BYTE": 1, "WORD": 2, "DWORD": 4, "QWORD": 8}[match[1]]
        base, index, scale, displacement = None, None, 1, 0
        for term in re.findall(r"[+-]?[^+-]+", match[2]):
            sign = -1 if term.startswith("-") else 1
            value = term.lstrip("+-")
            if "*" in value:
                name, factor = value.split("*")
                if sign != 1 or name not in ROOTS or index is not None:
                    fail("unparsed indexed memory operand")
                index, scale = name, int(factor, 0)
            elif value in ROOTS or value == "rip":
                if sign != 1 or base is not None:
                    fail("unparsed memory base")
                base = value
            else:
                number = int(value, 0)
                if number >= 1 << 63:
                    number -= 1 << 64
                displacement += sign * number
        return mem(width, base, index, scale, displacement)
    try:
        return imm(int(text, 0))
    except ValueError:
        fail("unparsed operand: " + text)


def prefixes(data):
    pos, bits = 0, 32
    while pos < len(data) and data[pos] in (0x66, 0x2E):
        if data[pos] == 0x66:
            bits = 16
        pos += 1
    rex = 0
    if pos < len(data) and 0x40 <= data[pos] <= 0x4F:
        rex = data[pos]
        pos += 1
        if rex & 8:
            bits = 64
    return pos, bits, rex


def rm_operand(data, pos, bits, rex):
    if pos >= len(data):
        fail("truncated ModRM")
    modrm = data[pos]
    mode, number = modrm >> 6, modrm & 7
    result = reg(((modrm >> 3) & 7) + (8 if rex & 4 else 0), bits, bool(rex))
    pos += 1
    if mode == 3:
        return result, reg(number + (8 if rex & 1 else 0), bits, bool(rex)), pos, (modrm >> 3) & 7
    base, index, scale, displacement = None, None, 1, 0
    if number == 4:
        if pos >= len(data):
            fail("truncated SIB")
        sib = data[pos]
        pos += 1
        scale = 1 << (sib >> 6)
        ix = ((sib >> 3) & 7) + (8 if rex & 2 else 0)
        if ix != 4:
            index = ROOTS[ix]
        number = sib & 7
        if not (mode == 0 and number == 5):
            base = ROOTS[number + (8 if rex & 1 else 0)]
    elif mode == 0 and number == 5:
        base = "rip"
    else:
        base = ROOTS[number + (8 if rex & 1 else 0)]
    width = 1 if mode == 1 else 4 if mode == 2 or mode == 0 and number == 5 else 0
    if pos + width > len(data):
        fail("truncated address displacement")
    if width:
        displacement = int.from_bytes(data[pos:pos + width], "little", signed=True)
        pos += width
    return result, mem(bits // 8, base, index, scale, displacement), pos, (modrm >> 3) & 7


@dataclass(frozen=True)
class Op:
    name: str
    args: tuple = ()
    target: int | None = None


def _control(instruction):
    """Decode all transfer opcodes even when disassembly claims a harmless op."""
    data = instruction.data
    if data and data[0] in (0xF0, 0xF2, 0xF3, 0x64, 0x65, 0x67):
        fail("unsupported instruction prefix in complete CFG")
    pos, _, rex = prefixes(data)
    if pos >= len(data):
        fail("empty instruction encoding")
    code = data[pos]
    target, name, width, start = None, None, 0, pos + 1
    if code in (0xE8, 0xE9, 0xEB):
        name, width = ("call", 4) if code == 0xE8 else ("jmp", 1 if code == 0xEB else 4)
    elif 0x70 <= code <= 0x7F:
        name, width = "j" + CC[code & 15], 1
    elif code == 0x0F and pos + 1 < len(data) and 0x80 <= data[pos + 1] <= 0x8F:
        name, width, start = "j" + CC[data[pos + 1] & 15], 4, pos + 2
    elif code == 0xC3:
        if pos or len(data) != 1 or instruction.mnemonic != "ret" or instruction.operands:
            fail("RET opcode/operand mismatch")
        return Op("ret")
    elif code == 0xFF and pos + 1 < len(data) and (data[pos + 1] >> 3) & 7 in (2, 3, 4, 5):
        result = jump_register(instruction)
        if result is not None:
            return Op("indirect", (reg(ROOTS.index(result), 64),))
        fail("unknown indirect control transfer")
    elif code in (0xC2, 0xCA, 0xCB, 0xCC, 0xCD, 0xCE, 0xCF, 0xEA, 0x9A, 0xF1, 0xF4) or 0xE0 <= code <= 0xE3 or data[pos:pos + 2] in (b"\x0f\x05", b"\x0f\x07", b"\x0f\x0b", b"\x0f\x34", b"\x0f\x35", b"\xc7\xf8", b"\xc6\xf8"):
        fail("unsupported control opcode")
    if name is not None:
        if pos:
            fail("unsupported direct-transfer prefix")
        if len(data) != start + width:
            fail("direct transfer encoding length mismatch")
        target = instruction.address + len(data) + int.from_bytes(data[start:], "little", signed=True)
        match = re.fullmatch(r"([0-9a-fA-F]+)(?:\s+<[^>]+>)?", instruction.operands)
        if instruction.mnemonic != name or not match or int(match[1], 16) != target:
            fail("direct transfer opcode/operand mismatch")
        return Op(name, target=target)
    if instruction.mnemonic.startswith(("j", "call", "loop", "ret")):
        fail("transfer mnemonic disagrees with opcode")
    return None


def decode(instruction):
    transfer = _control(instruction)
    if transfer is not None:
        return transfer
    data = instruction.data
    pos, bits, rex = prefixes(data)
    code = data[pos]
    pos += 1
    name, args = None, ()
    if code == 0x90:
        name = "nop"
    elif code == 0x0F:
        code = data[pos]
        pos += 1
        if code == 0x1F:
            _, _, pos, extension = rm_operand(data, pos, bits, rex)
            if extension:
                fail("NOP extension mismatch")
            name = "nop"
        elif code in (0xB6, 0xB7):
            source_bits = 8 if code == 0xB6 else 16
            destination_number = ((data[pos] >> 3) & 7) + (8 if rex & 4 else 0)
            _, source, pos, _ = rm_operand(data, pos, source_bits, rex)
            dest = reg(destination_number, bits)
            name, args = "movzx", (dest, source)
        elif 0x90 <= code <= 0x9F:
            _, destination, pos, _ = rm_operand(data, pos, 8, rex)
            name, args = "set" + CC[code & 15], (destination,)
        elif 0x40 <= code <= 0x4F:
            destination, source, pos, _ = rm_operand(data, pos, bits, rex)
            name, args = "cmov" + CC[code & 15], (destination, source)
    elif 0x50 <= code <= 0x5F:
        if bits == 16:
            fail("unsupported 16-bit push/pop")
        name = "push" if code < 0x58 else "pop"
        args = (reg((code & 7) + (8 if rex & 1 else 0), 64),)
    elif 0xB0 <= code <= 0xBF:
        width = 1 if code < 0xB8 else bits // 8
        value = int.from_bytes(data[pos:pos + width], "little")
        pos += width
        name, args = "mov", (reg((code & 7) + (8 if rex & 1 else 0), width * 8, bool(rex)), imm(value))
    elif code in (0x88, 0x89, 0x8A, 0x8B, 0x8D, 0x63):
        width = 8 if code in (0x88, 0x8A) else 32 if code == 0x63 else bits
        destination, source, pos, _ = rm_operand(data, pos, width, rex)
        if code == 0x63:
            destination = reg(ROOTS.index(destination[1]), bits)
            name, args = "movsxd", (destination, source)
        elif code == 0x8D:
            if source[0] != "mem":
                fail("LEA requires memory addressing")
            name, args = "lea", (destination, (source[0], 0) + source[2:])
        elif code in (0x88, 0x89):
            name, args = "mov", (source, destination)
        else:
            name, args = "mov", (destination, source)
    elif code in (0xC6, 0xC7):
        width = 8 if code == 0xC6 else bits
        _, destination, pos, extension = rm_operand(data, pos, width, rex)
        if extension:
            fail("MOV immediate extension mismatch")
        size = 1 if code == 0xC6 else 2 if bits == 16 else 4
        value = int.from_bytes(data[pos:pos + size], "little", signed=bits == 64)
        pos += size
        name, args = "mov", (destination, imm(value & ((1 << width) - 1)))
    elif code in (0x80, 0x81, 0x83):
        width = 8 if code == 0x80 else bits
        _, destination, pos, extension = rm_operand(data, pos, width, rex)
        size = 1 if code in (0x80, 0x83) else 2 if bits == 16 else 4
        value = int.from_bytes(data[pos:pos + size], "little", signed=code == 0x83 or width == 64)
        pos += size
        name = ("add", "or", "adc", "sbb", "and", "sub", "xor", "cmp")[extension]
        args = (destination, imm(value & ((1 << width) - 1)))
    elif code in (0x84, 0x85):
        left, right, pos, _ = rm_operand(data, pos, 8 if code == 0x84 else bits, rex)
        name, args = "test", (right, left)
    elif code < 0x40 and code & 7 <= 5:
        group = code >> 3
        if group < 8:
            name = ("add", "or", "adc", "sbb", "and", "sub", "xor", "cmp")[group]
            variant = code & 7
            width = 8 if variant in (0, 2, 4) else bits
            if variant < 4:
                left, right, pos, _ = rm_operand(data, pos, width, rex)
                args = (right, left) if variant < 2 else (left, right)
            else:
                size = 1 if width == 8 else 2 if width == 16 else 4
                value = int.from_bytes(data[pos:pos + size], "little", signed=width == 64)
                pos += size
                args = (reg(0, width), imm(value & ((1 << width) - 1)))
    elif code in (0xA8, 0xA9):
        width = 8 if code == 0xA8 else bits
        size = 1 if width == 8 else 2 if width == 16 else 4
        value = int.from_bytes(data[pos:pos + size], "little", signed=width == 64) & ((1 << width) - 1)
        pos += size
        name, args = "test", (reg(0, width), imm(value))
    elif code in (0xC0, 0xC1, 0xD0, 0xD1, 0xD2, 0xD3, 0xF6, 0xF7, 0xFE, 0xFF):
        width = 8 if code in (0xC0, 0xD0, 0xD2, 0xF6, 0xFE) else bits
        _, destination, pos, extension = rm_operand(data, pos, width, rex)
        if code in (0xC0, 0xC1, 0xD0, 0xD1, 0xD2, 0xD3):
            name = {0: "rol", 4: "shl", 5: "shr", 7: "sar"}.get(extension)
            count = imm(data[pos]) if code in (0xC0, 0xC1) else imm(1) if code in (0xD0, 0xD1) else reg(1, 8)
            pos += int(code in (0xC0, 0xC1))
            args = (destination, count)
        elif code in (0xFE, 0xFF):
            name = {0: "inc", 1: "dec"}.get(extension)
            args = (destination,)
        elif extension in (2, 3):
            name, args = ("not" if extension == 2 else "neg"), (destination,)
        elif extension == 0:
            size = 1 if width == 8 else 2 if width == 16 else 4
            value = int.from_bytes(data[pos:pos + size], "little", signed=width == 64) & ((1 << width) - 1)
            pos += size
            name, args = "test", (destination, imm(value))
    elif code == 0xC4 and pos + 3 < len(data):
        if rex or bits == 16:
            fail("unsupported prefix before VEX instruction")
        vex2, vex3, opcode = data[pos:pos + 3]
        pos += 3
        if vex2 & 31 == 2 and opcode in (0xF7, 0xF5):
            fake_rex = 0x40 | ((~vex2 >> 5) & 7) | (8 if vex3 & 128 else 0)
            width = 64 if vex3 & 128 else 32
            destination, source, pos, _ = rm_operand(data, pos, width, fake_rex)
            count = reg((~vex3 >> 3) & 15, width)
            name = {1: "shlx", 2: "sarx", 3: "shrx"}.get(vex3 & 3) if opcode == 0xF7 else "bzhi" if vex3 & 3 == 0 else None
            args = (destination, source, count)
    if name is None or pos != len(data):
        fail("unsupported or malformed instruction encoding: " + instruction.mnemonic)
    if name == "nop":
        if instruction.mnemonic not in ("nop", "data16", "cs"):
            fail("NOP opcode/operand mismatch")
    else:
        parsed = tuple(parse_operand(value) for value in instruction.operands.split(",") if value)
        if instruction.mnemonic != name or parsed != args:
            fail("opcode/operand mismatch: " + instruction.mnemonic + " " + instruction.operands)
    return Op(name, args)


def walk(edges, start, removed=None):
    seen, pending = set(), [start]
    while pending:
        node = pending.pop()
        if node == removed or node in seen:
            continue
        seen.add(node)
        pending.extend(edges.get(node, ()))
    return seen


def cfg(image, function, table_jump=None, targets=()):
    instructions = function.instructions
    if not instructions or instructions[0].address != function.address:
        fail("function normal entry instruction unavailable")
    by_address, edges, transfers = {}, {}, {}
    cursor = function.address
    for instruction in instructions:
        if instruction.address != cursor or not instruction.data:
            fail("function instruction coverage gap/overlap")
        if image.bytes_at(instruction.address, len(instruction.data)) != instruction.data:
            fail("instruction bytes disagree with image")
        by_address[instruction.address] = instruction
        cursor += len(instruction.data)
    if cursor != function.address + function.size:
        fail("function instruction coverage does not match extent")
    for instruction in instructions:
        transfer = _control(instruction)
        following = instruction.address + len(instruction.data)
        if transfer is None or transfer.name == "call":
            successors = (following,)
        elif transfer.name == "ret":
            successors = ()
        elif transfer.name == "indirect":
            if instruction.address != table_jump:
                fail("unknown indirect in complete normal-entry CFG")
            successors = tuple(targets)
        elif transfer.name == "jmp":
            successors = (transfer.target,)
        else:
            successors = (transfer.target, following)
        if any(target not in by_address for target in successors):
            fail("CFG target outside function or not instruction boundary")
        edges[instruction.address] = successors
        if transfer:
            transfers[instruction.address] = transfer
    return by_address, edges, transfers


def touched(op):
    result = set()
    for argument in op.args:
        if argument[0] == "reg":
            result.add(argument[1])
        elif argument[0] == "mem":
            result.update(value for value in argument[2:4] if value)
    return result


def writes(op):
    if op.name in ("cmp", "test", "nop", "push", "ret", "call", "indirect") or op.name.startswith("j"):
        return ()
    return op.args[:1]


def leaf_reader(image, function, held_register):
    if not function or not function.names or not all(re.fullmatch(r"bitstream\.BitReader\.readBits__anon_\d+", name) for name in function.names):
        fail("callee is not a recognized BitReader.readBits leaf")
    rows, edges, transfers = cfg(image, function)
    explicit_writes, touched_registers, operations = [], set(), {}
    for address, instruction in rows.items():
        op = decode(instruction)
        operations[address] = op
        if op.name == "call" or op.name == "indirect":
            fail("BitReader.readBits callee contains call/indirect")
        touched_registers.update(touched(op))
        for destination in writes(op):
            if destination[0] == "reg" and destination[1] in ("rdi", "rsi"):
                fail("leaf rewrites scratch/reader pointer register")
            if destination[0] == "mem":
                _, width, base, index, _, offset = destination
                scratch = base == "rdi" and index is None and 0 <= offset and offset + width <= 4
                reader = base == "rsi" and index is None and (offset, width) in ((24, 8), (32, 1))
                if not (scratch or reader) or op.name != "mov":
                    fail("leaf has unknown reader/scratch memory write")
                explicit_writes.append({"offset": address - function.address, "region": "return_scratch" if scratch else "reader", "byte_offset": offset, "width": width})
    if held_register == "r13" and "r13" in touched_registers:
        fail("leaf touches held r13")
    # Verify its implicit stack writes as well. A forged leaf must not redirect
    # rsp into caller scratch and then use PUSH to overwrite an index spill.
    # The supported leaf shape saves original callee-saved registers, restores
    # them in order, and has no other rsp writes on any entry-to-return path.
    pending, seen, max_stack = [(function.address, (), frozenset())], set(), 0
    while pending:
        node, stack, changed = pending.pop()
        key = (node, stack, changed)
        if key in seen:
            continue
        seen.add(key)
        if len(seen) > 5000:
            fail("leaf stack proof state bound exceeded")
        op = operations[node]
        if op.name == "push":
            source = op.args[0]
            if source[0] != "reg" or source[2] != 64 or source[1] not in PRESERVED or source[1] in stack or source[1] in changed:
                fail("leaf has unproven implicit stack save")
            stack += (source[1],)
            max_stack = max(max_stack, len(stack) * 8)
        elif op.name == "pop":
            destination = op.args[0]
            if destination[0] != "reg" or not stack or destination[1] != stack[-1]:
                fail("leaf stack restore does not match its save")
            changed = changed - {destination[1]}
            stack = stack[:-1]
        else:
            for destination in writes(op):
                if destination[0] != "reg":
                    continue
                root = destination[1]
                if root == "rsp":
                    fail("leaf rewrites rsp outside verified push/pop frame")
                if root in PRESERVED:
                    if root not in stack:
                        fail("leaf clobbers unsaved callee-saved register")
                    changed = changed | {root}
            if op.name == "ret" and (stack or changed):
                fail("leaf return does not restore its stack/register ABI")
        pending.extend((target, stack, changed) for target in edges[node])
    return {"address": function.address, "names": function.names,
            "code_sha256": hashlib.sha256(image.bytes_at(function.address, function.size)).hexdigest(),
            "instruction_count": len(rows), "no_calls_or_indirect": True,
            "held_register": held_register, "r13_touched": "r13" in touched_registers,
            "held_r13_untouched": held_register != "r13" or "r13" not in touched_registers,
            "stack_and_callee_saved_registers_verified": True,
            "max_implicit_stack_save_bytes": max_stack,
            "explicit_memory_writes": explicit_writes,
            "scratch_write_extent": [0, 4], "reader_write_ranges": [[24, 32], [32, 33]],
            "cfg_edges": {str(address - function.address): [target - function.address for target in successors] for address, successors in edges.items()}}


def number(value, origin=None):
    return ("int", value, origin)


def pointer(region, offset=0):
    return ("ptr", region, offset)


class State:
    def __init__(self):
        self.regs = {name: UNKNOWN for name in ROOTS}
        self.slots = {}
        self.flags = None

    def copy(self):
        result = State()
        result.regs, result.slots, result.flags = self.regs.copy(), self.slots.copy(), self.flags
        return result

    def key(self):
        return tuple(self.regs[name] for name in ROOTS), tuple(sorted(self.slots.items())), self.flags


def address_of(state, operand, instruction):
    _, _, base, index, scale, offset = operand
    value = pointer("code", instruction.address + len(instruction.data)) if base == "rip" else state.regs.get(base, number(0))
    if index:
        extra = state.regs[index]
        if extra == STACK_TAINT or extra[0] == "ptr" and extra[1] == "stack":
            return STACK_TAINT
        if extra[0] != "int":
            return pointer(value[1], None) if value[0] == "ptr" else UNKNOWN
        offset += extra[1] * scale
    if value[0] == "ptr":
        return pointer(value[1], None if value[2] is None else value[2] + offset)
    return number(value[1] + offset) if value[0] == "int" else UNKNOWN


def read(state, operand, instruction):
    if operand[0] == "imm":
        return number(operand[1])
    if operand[0] == "reg":
        value = state.regs[operand[1]]
        if value[0] == "int":
            return number((value[1] >> operand[3]) & ((1 << operand[2]) - 1), value[2])
        return value if operand[2] == 64 else STACK_TAINT if value == STACK_TAINT or value[0] == "ptr" and value[1] == "stack" else UNKNOWN
    location = address_of(state, operand, instruction)
    if location[0] == "ptr" and location[1] == "stack" and location[2] is not None:
        exact = state.slots.get((location[2], operand[1]))
        if exact is not None:
            return exact
        span = (location[2], location[2] + operand[1])
        if any(overlap(span, (start, start + width)) and (value == STACK_TAINT or value[0] == "ptr" and value[1] == "stack") for (start, width), value in state.slots.items()):
            return STACK_TAINT
        return UNKNOWN
    if location == pointer("reader", 0) and operand[1] == 8:
        return pointer("input", 0)
    return UNKNOWN


def overlap(left, right):
    return left[0] < right[1] and right[0] < left[1]


def set_value(state, destination, value, instruction, protected, store_address, records):
    if destination[0] == "reg":
        root, bits, shift = destination[1:]
        if bits in (32, 64):
            state.regs[root] = number(value[1] & ((1 << bits) - 1), value[2]) if value[0] == "int" else value if bits == 64 else STACK_TAINT if value == STACK_TAINT or value[0] == "ptr" and value[1] == "stack" else UNKNOWN
        else:
            previous = state.regs[root]
            if value[0] == "int" and previous[0] == "int":
                mask = ((1 << bits) - 1) << shift
                state.regs[root] = number((previous[1] & ~mask) | ((value[1] << shift) & mask))
            else:
                state.regs[root] = STACK_TAINT if previous == STACK_TAINT or previous[0] == "ptr" and previous[1] == "stack" or value == STACK_TAINT or value[0] == "ptr" and value[1] == "stack" else UNKNOWN
        return
    location = address_of(state, destination, instruction)
    if location[0] != "ptr" or location[2] is None:
        fail("unresolved memory write may alias index spill")
    _, region, start = location
    width = destination[1]
    if region == "stack":
        span = (start, start + width)
        sp = state.regs["rsp"]
        if sp[0] != "ptr" or sp[1] != "stack" or sp[2] is None or start < sp[2] or span[1] > 0:
            fail("local write exceeds allocated stack frame")
        if protected is not None and overlap(span, protected) and instruction.address != store_address:
            fail("index stackslot overwritten")
        for key in tuple(state.slots):
            if overlap(span, (key[0], key[0] + key[1])):
                previous = state.slots[key]
                if key != (start, width) and (previous == STACK_TAINT or previous[0] == "ptr" and previous[1] == "stack"):
                    state.slots[key] = STACK_TAINT
                else:
                    del state.slots[key]
        state.slots[(start, width)] = value
    else:
        if value == STACK_TAINT or value[0] == "ptr" and value[1] == "stack":
            fail("local stack address escapes through external store")
        if region == "reader" and (start, width) not in ((24, 8), (32, 1)):
            fail("caller has unknown reader write")
        if region not in ("reader", "external"):
            fail("memory write is outside declared ABI objects")
    records.add((instruction.address, region, start, width))


def flags_for(left, right, bits, name):
    if left[0] == right[0] == "ptr" and left[1] == right[1] and left[2] is not None and right[2] is not None:
        left, right = number(left[2]), number(right[2])
    if left[0] != "int" or right[0] != "int":
        return None
    mask, sign = (1 << bits) - 1, 1 << (bits - 1)
    a, b = left[1] & mask, right[1] & mask
    result = (a - b) & mask if name in ("cmp", "sub") else (a + b) & mask if name == "add" else a & b if name in ("and", "test") else a ^ b if name == "xor" else a | b
    carry = a < b if name in ("cmp", "sub") else a + b > mask if name == "add" else False
    overflow = bool(((a ^ b) & (a ^ result) if name in ("cmp", "sub") else ~(a ^ b) & (a ^ result)) & sign) if name in ("cmp", "sub", "add") else False
    return (result == 0, carry, bool(result & sign), overflow, (result & 255).bit_count() % 2 == 0)


def condition(flags, suffix):
    if flags is None:
        return None
    z, c, s, o, p = flags
    return {"o": o, "no": not o, "b": c, "ae": not c, "e": z, "ne": not z,
            "be": c or z, "a": not c and not z, "s": s, "ns": not s, "p": p,
            "np": not p, "l": s != o, "ge": s == o, "le": z or s != o, "g": not z and s == o}[suffix]


def execute(state, op, instruction, mask_address, protected, store_address, records):
    name, args = op.name, op.args
    if name == "nop" or name.startswith("j") or name in ("call", "ret", "indirect"):
        return [state]
    if name == "push":
        sp = state.regs["rsp"]
        if sp[0] != "ptr" or sp[1] != "stack" or sp[2] is None:
            fail("unresolved stack push")
        state.regs["rsp"] = pointer("stack", sp[2] - 8)
        set_value(state, mem(8, "rsp"), read(state, args[0], instruction), instruction, protected, store_address, records)
        return [state]
    if name == "pop":
        fail("pop on entry-to-dispatch path")
    destination = args[0]
    bits = destination[2] if destination[0] == "reg" else destination[1] * 8
    if instruction.address == mask_address:
        result = []
        for value in range(4):
            branch = state.copy()
            set_value(branch, destination, number(value, mask_address), instruction, protected, store_address, records)
            branch.flags = flags_for(number(value), number(3), 32, "and")
            result.append(branch)
        return result
    left = read(state, destination, instruction)
    right = read(state, args[1], instruction) if len(args) > 1 else number(1)
    value = UNKNOWN
    if name in ("mov", "movzx", "movsxd"):
        value = right
        if name == "movsxd" and value[0] == "int" and value[1] & (1 << 31):
            value = number(value[1] - (1 << 32))
    elif name == "lea":
        value = address_of(state, args[1], instruction)
    elif name in ("cmp", "test"):
        state.flags = flags_for(left, right, bits, name)
        return [state]
    elif name.startswith("set"):
        result = condition(state.flags, name[3:])
        value = number(int(result)) if result is not None else UNKNOWN
    elif name.startswith("cmov"):
        result = condition(state.flags, name[4:])
        if result is None:
            other = state.copy()
            set_value(other, destination, right, instruction, protected, store_address, records)
            return [state, other]
        value = right if result else left
    elif name in ("add", "sub") and left[0] == "ptr" and right[0] == "int":
        amount = right[1]
        if amount >= 1 << (bits - 1):
            amount -= 1 << bits
        value = pointer(left[1], None if left[2] is None else left[2] + (amount if name == "add" else -amount))
        state.flags = None
    elif name == "xor" and args[0] == args[1]:
        value = number(0)
        state.flags = flags_for(number(0), number(0), bits, "xor")
    elif name in ("add", "sub", "and", "xor", "or", "inc", "dec"):
        operation = "add" if name == "inc" else "sub" if name == "dec" else name
        if left[0] == right[0] == "int":
            a, b = left[1], right[1]
            value = number({"add": lambda: a + b, "sub": lambda: a - b, "and": lambda: a & b,
                            "xor": lambda: a ^ b, "or": lambda: a | b}[operation]())
        # INC/DEC preserve CF. Conservatively discard flags here rather than
        # accidentally pruning a path with an incorrect carry calculation.
        state.flags = None if name in ("inc", "dec") else flags_for(left, right, bits, operation)
    elif name in ("shr", "shl", "sar", "rol", "shrx", "shlx", "sarx", "bzhi"):
        source = read(state, args[1], instruction) if len(args) == 3 else left
        count = read(state, args[2], instruction) if len(args) == 3 else right
        if source[0] == count[0] == "int":
            shift = count[1] & (63 if bits == 64 else 31)
            a = source[1] & ((1 << bits) - 1)
            if name in ("shr", "shrx"):
                value = number(a >> shift)
            elif name in ("shl", "shlx"):
                value = number(a << shift)
            elif name == "bzhi":
                value = number(a & ((1 << min(count[1] & 255, bits)) - 1))
        if name not in ("shrx", "shlx", "sarx"):
            state.flags = None
    else:
        fail("unsupported path semantics: " + name)
    if value == UNKNOWN and any(item == STACK_TAINT or item[0] == "ptr" and item[1] == "stack" for item in (left, right)):
        value = STACK_TAINT
    set_value(state, destination, value, instruction, protected, store_address, records)
    return [state]


def abi_reader(function, decoded):
    # Zig may elide a constant alphabet argument. Identify the actual argument
    # layout through encoded entry loads of all three reader cursor fields,
    # before that argument register is overwritten. Calls subsequently prove
    # that this same argument supplies each leaf's reader pointer.
    candidates = []
    for candidate in ("rdi", "rsi"):
        fields = set()
        for node in sorted(decoded):
            op = decoded[node]
            if op.name == "call":
                break
            if op.name in ("mov", "movzx") and len(op.args) == 2:
                source = op.args[1]
                if source[0] == "mem" and source[2] == candidate and source[3] is None:
                    fields.add((source[5], source[1]))
            if fields >= {(16, 8), (24, 8), (32, 1)}:
                candidates.append(candidate)
                break
            if any(destination[0] == "reg" and destination[1] == candidate for destination in writes(op)):
                break
    if len(candidates) != 1:
        fail("encoded entry reader pointer ABI is ambiguous")
    reader = candidates[0]
    if function.names and all(re.fullmatch(r"br\.readPrefixCodeRuntimeInto__anon_\d+", name) for name in function.names):
        external = "rsi" if reader == "rdi" else "rdx"
        return reader, external, "reader:" + reader + "; header:" + external + ("; alphabet:rdi" if reader == "rsi" else "; constant alphabet elided")
    if reader == "rsi" and function.names and all(re.fullmatch(r"br\.readPrefixCode__anon_\d+", name) for name in function.names):
        return reader, "rdi", "hidden-result:rdi; reader:rsi"
    fail("prefix function ABI is unknown")


def _resolve(image, function, lea_index, address):
    instructions = function.instructions
    if lea_index < 0 or lea_index + 3 >= len(instructions):
        fail("prefix dispatch chain incomplete")
    lea = instructions[lea_index]
    match = re.fullmatch(r"(\w+),\[rip(?:[+-]0x[0-9a-fA-F]+)?\]", lea.operands)
    if lea.mnemonic != "lea" or not match or match[1] not in ROOTS or not encoded_lea(lea, match[1], address):
        fail("prefix LEA encoding/register/address mismatch")
    base, cursor, reload = match[1], lea_index + 1, None
    if instructions[cursor].mnemonic == "mov":
        candidate = decode(instructions[cursor])
        if candidate.name != "mov" or candidate.args[0][0] != "reg" or candidate.args[0][2] != 64 or candidate.args[1][0] != "mem" or candidate.args[1][1] != 8 or candidate.args[1][2] != "rbp" or candidate.args[1][3] is not None:
            fail("prefix optional reload is not a QWORD rbp-local load")
        reload = instructions[cursor]
        reload_op = candidate
        cursor += 1
    load, add, jump = instructions[cursor:cursor + 3]
    match = re.fullmatch(r"(\w+),DWORD PTR \[(\w+)\+(\w+)\*4\]", load.operands)
    if load.mnemonic != "movsxd" or not match:
        fail("prefix table requires signed DWORD index*4 load")
    result, table, index = match.groups()
    if table != base or result not in ROOTS or index not in ROOTS or result == base or index == base or not encoded_load(load, result, base, index):
        fail("prefix MOVSXD encoding/dataflow mismatch")
    if reload and reload_op.args[0][1] != index:
        fail("prefix reload does not supply dispatch index")
    if add.mnemonic != "add" or add.operands != result + "," + base or not encoded_add(add, result, base):
        fail("prefix ADD encoding/dataflow mismatch")
    if jump_register(jump) != result:
        fail("prefix JMP encoding/dataflow mismatch")
    chain = instructions[lea_index:cursor + 3]
    if any(a.address + len(a.data) != b.address for a, b in zip(chain, chain[1:])):
        fail("prefix dispatch chain has a gap")
    if any(image.direct_entries.get(row.address) for row in chain[1:]):
        fail("parsed direct entry bypasses prefix use chain")
    section = image.section_at(address)
    if not section or "A" not in section.flags or "W" in section.flags or "X" in section.flags:
        fail("prefix table is not allocated read-only data")
    payload = image.bytes_at(address, 16)
    if payload is None or len(payload) != 16:
        fail("prefix logical table window exceeds file-backed section")
    entries = list(struct.unpack("<4i", payload))
    targets = [address + item for item in entries]
    boundaries = {row.address for row in instructions}
    if len(set(targets)) != 4 or any(target not in boundaries or not function.address <= target < function.address + function.size for target in targets):
        fail("prefix table target is not a distinct local instruction boundary")
    if any(target in {row.address for row in chain} for target in targets):
        fail("prefix table target enters its own use chain")
    rows, edges, transfers = cfg(image, function, jump.address, targets)
    reachable = walk(edges, function.address)
    reverse = {node: [] for node in rows}
    for node, successors in edges.items():
        for successor in successors:
            reverse[successor].append(node)
    paths = reachable & walk(reverse, jump.address)
    if jump.address not in reachable:
        fail("prefix dispatch unreachable from normal entry")
    store_address, storage = None, None
    if reload:
        storage = reload_op.args[1]
        stores = []
        for node in paths:
            instruction = rows[node]
            if instruction.mnemonic == "mov":
                op = decode(instruction)
                if op.args[0] == storage:
                    stores.append((node, op))
        if len(stores) != 1 or stores[0][1].args[1][0] != "reg" or stores[0][1].args[1][2] != 64:
            fail("index stackslot has no unique encoded QWORD store")
        store_address, store_op = stores[0]
        bound_register = store_op.args[1][1]
        if jump.address in walk(edges, function.address, store_address):
            fail("index stackslot store does not dominate dispatch")
    else:
        bound_register = index
    candidates = [(node, and32_bound(rows[node])) for node in paths]
    masks = [(node, bound) for node, bound in candidates if bound and bound["mask"] == 3 and bound["register64"] == bound_register and jump.address not in walk(edges, function.address, node)]
    if len(masks) != 1:
        fail("encoded AND32 imm3 does not uniquely dominate prefix dispatch")
    mask_address, bound = masks[0]
    if store_address and store_address not in walk(edges, mask_address):
        fail("mask/store dataflow order unresolved")
    if store_address and store_address in walk(edges, function.address, mask_address):
        fail("mask does not dominate index store")
    decoded = {node: decode(rows[node]) for node in paths}
    reader_register, external_register, abi = abi_reader(function, decoded)
    call_proofs, callees = {}, {}
    for node in paths:
        op = decoded[node]
        if op.name == "call":
            callee = image.function_at(op.target)
            if not callee or callee.address != op.target:
                fail("call target is not a complete leaf normal entry")
            if op.target not in callees:
                callees[op.target] = leaf_reader(image, callee, index if not reload else None)
            call_proofs[node] = callees[op.target]
    initial = State()
    initial.regs[reader_register] = pointer("reader")
    initial.regs[external_register] = pointer("external")
    initial.regs["rsp"] = pointer("stack")
    pending, seen = deque([(function.address, initial)]), set()
    records, call_spans, proven_values, semantic_nodes = set(), set(), set(), set()
    protected = None
    # rbp's fixed frame address is derived from encoded prologue execution.
    # Before that point no explicit local memory writes may use an unknown base.
    while pending:
        node, state = pending.popleft()
        if node not in paths:
            continue
        key = (node, state.key())
        if key in seen:
            continue
        seen.add(key)
        if len(seen) > MAX_STATES:
            fail("prefix path state bound exceeded")
        semantic_nodes.add(node)
        instruction, op = rows[node], decoded[node]
        if storage and state.regs["rbp"][0] == "ptr":
            location = address_of(state, storage, instruction)
            span = (location[2], location[2] + 8) if location[0] == "ptr" and location[1] == "stack" and location[2] is not None else None
            if span is None or protected is not None and protected != span:
                fail("index stackslot frame address is not unique")
            protected = span
            for written_node, region, start, width in records:
                if region == "stack" and overlap((start, start + width), protected) and written_node != store_address:
                    fail("index stackslot overwritten on earlier path")
        if node == load.address:
            value = state.regs[index]
            if value[0] != "int" or not 0 <= value[1] <= 3 or value[2] != mask_address:
                fail("dispatch index is not the preserved AND32 imm3 value")
            proven_values.add(value[1])
        if node == jump.address:
            continue
        if op.name == "call":
            scratch, reader = state.regs["rdi"], state.regs["rsi"]
            if scratch[0] != "ptr" or scratch[1] != "stack" or scratch[2] is None or reader != pointer("reader"):
                fail("leaf call scratch/reader aliases are not proven")
            span = (scratch[2], scratch[2] + 4)
            sp = state.regs["rsp"]
            if sp[0] != "ptr" or sp[1] != "stack" or sp[2] is None or span[0] < sp[2] or span[1] > 0:
                fail("leaf return scratch exceeds allocated stack frame")
            if any(region == "stack" and decoded[written_node].name == "push" and overlap(span, (start, start + width)) for written_node, region, start, width in records):
                fail("leaf return scratch overlaps saved-register stack storage")
            if protected is not None and overlap(span, protected):
                fail("leaf return scratch overlaps index spill")
            call_spans.add((node, *span))
            for slot in tuple(state.slots):
                if overlap(span, (slot[0], slot[0] + slot[1])):
                    del state.slots[slot]
            for register in VOLATILE:
                state.regs[register] = UNKNOWN
            state.flags = None
            next_states = [state]
        else:
            next_states = execute(state, op, instruction, mask_address, protected, store_address, records)
        for result_state in next_states:
            successors = edges[node]
            if op.name.startswith("j") and op.name != "jmp":
                chosen = condition(result_state.flags, op.name[1:])
                successors = successors if chosen is None else successors[:1] if chosen else successors[1:]
            pending.extend((successor, result_state.copy()) for successor in successors if successor in paths)
    if not proven_values or jump.address not in semantic_nodes:
        fail("no mechanically verified normal-entry dispatch path")
    if protected is not None and any(overlap((start, end), protected) for _, start, end in call_spans):
        fail("leaf scratch overlaps future index spill")
    offsets = [target - function.address for target in targets]
    dispatch_offsets = {"mask": mask_address - function.address, "lea": lea.address - function.address,
                        "load": load.address - function.address, "add": add.address - function.address,
                        "jump": jump.address - function.address}
    invariant = {"kind": "and32_bounded_signed_relative_jump_table", "entry_bytes": 4,
                 "entry_target_offsets": offsets, "index_mask": 3, "index_register": index,
                 "base_register": base, "result_register": result, "dispatch_offsets": dispatch_offsets}
    proof = {"scope": "complete normal ABI-entry CFG and all entry-to-dispatch paths",
             "abi": "x86-64 SysV; " + abi,
             "assumptions": ["valid caller reader/result pointers refer to objects outside this function's local stack frame",
                             "the ordinary SysV CALL/RET boundary separates callee stack saves from allocated caller locals"],
             "function_code_sha256": hashlib.sha256(image.bytes_at(function.address, function.size)).hexdigest(),
             "cfg_edges": {str(node - function.address): [item - function.address for item in successors] for node, successors in edges.items()},
             "entry_to_dispatch_offsets": sorted(node - function.address for node in paths),
             "semantic_visited_offsets": sorted(node - function.address for node in semantic_nodes),
             "semantic_state_count": len(seen), "dispatch_index_values": sorted(proven_values),
             "mask_dominates_dispatch": True, "mask_removed_reachable_offsets": sorted(node - function.address for node in walk(edges, function.address, mask_address)),
             "index_storage": {"kind": "qword_stackslot", "base": "rbp", "displacement": storage[5], "frame_byte_range": list(protected), "store_offset": store_address - function.address, "reload_offset": reload.address - function.address,
                               "store_dominates_dispatch": True} if storage else {"kind": "register", "register": index},
             "writes": [{"offset": node - function.address, "region": region, "byte_offset": start, "width": width} for node, region, start, width in sorted(records)],
             "calls": [{"offset": node - function.address, "leaf": call_proofs[node]} for node in sorted(call_proofs)],
             "scratch_ranges": [{"call_offset": node - function.address, "frame_byte_range": [start, end]} for node, start, end in sorted(call_spans)],
             "instruction_rows": [rows[node].raw or {"offset": node - function.address, "bytes": rows[node].data.hex(), "mnemonic": rows[node].mnemonic, "operands": rows[node].operands} for node in sorted(paths)],
             "allocation_extent": "unknown", "arbitrary_middle_entry": "unknown", "global_indirect_reachability": "unknown"}
    return {"kind": invariant["kind"], "section": section.name, "address": address, "object_start": address,
            "bytes": payload.hex(), "sha256": hashlib.sha256(payload).hexdigest(), "byte_count": 16,
            "signed_relative_entries": entries, "entry_target_addresses": targets, "entry_target_offsets": offsets,
            "bound": bound, "dispatch_offsets": dispatch_offsets, "normalization_invariant": invariant,
            "scope": "logical four-entry signed32 table; normal ABI-entry prefix index proof",
            "proof": proof, "proof_limit": "allocation extent, arbitrary middle entry and global indirect reachability remain unknown"}


def resolve_prefix_jump_table(image, function, lea_index, address):
    """Return (reference, None), or (None, explicit conservative reason)."""
    try:
        return _resolve(image, function, lea_index, address), None
    except (Unproven, ValueError, IndexError, KeyError, OverflowError, TypeError) as error:
        return None, "prefix dispatch unknown: " + str(error)
