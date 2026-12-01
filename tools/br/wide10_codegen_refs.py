"""Focused data-only proof for AND32-bounded signed relative jump tables.

No adjacent-symbol guesses. A reference is recognized only after a finite mask,
exact indexed MOVSXD/add/jump use chain, file-backed read-only bounds, local
instruction-boundary targets, and absence of parsed direct entries bypassing the
mask. Unresolved indirect entries remain a global codegen proof limitation.
"""
import hashlib
import re
import struct

REG32 = ("eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi") + tuple(f"r{i}d" for i in range(8, 16))
REG64 = ("rax", "rcx", "rdx", "rbx", "rsp", "rbp", "rsi", "rdi") + tuple(f"r{i}" for i in range(8, 16))
ALIASES = dict(zip(REG32, REG64)) | {name: name for name in REG64}


def and32_bound(instruction):
    """Verify encoded 32-bit AND register and unsigned resulting mask."""
    match = re.fullmatch(r"(\w+),0x([0-9a-fA-F]+)", instruction.operands)
    if instruction.mnemonic != "and" or not match or match.group(1) not in REG32:
        return None
    register, immediate = match.group(1), int(match.group(2), 16)
    data, index, high = instruction.data, 0, 0
    if data and 0x40 <= data[0] <= 0x4F:
        if data[0] & 8:
            return None  # 64-bit AND does not zero-extend an index
        high = 8 if data[0] & 1 else 0
        index = 1
    if index == 0 and len(data) == 5 and data[0] == 0x25:
        actual_register, actual_mask = "eax", int.from_bytes(data[1:], "little")
    elif index + 2 < len(data) and data[index] in (0x81, 0x83) and data[index + 1] & 0xF8 == 0xE0:
        actual_register = REG32[high + (data[index + 1] & 7)]
        width = 1 if data[index] == 0x83 else 4
        if len(data) != index + 2 + width:
            return None
        actual_mask = int.from_bytes(data[index + 2:], "little", signed=width == 1) & 0xFFFFFFFF
    else:
        return None
    if register != actual_register or immediate != actual_mask or immediate > 4095 or immediate & (immediate + 1):
        return None
    return {"register32": register, "register64": ALIASES[register], "mask": immediate, "entries": immediate + 1}


def jump_register(instruction):
    if instruction.mnemonic != "jmp" or instruction.operands not in REG64:
        return None
    data, index, high = instruction.data, 0, 0
    if data and 0x40 <= data[0] <= 0x4F:
        high = 8 if data[0] & 1 else 0
        index = 1
    if len(data) == index + 2 and data[index] == 0xFF and data[index + 1] & 0xF8 == 0xE0:
        actual = REG64[high + (data[index + 1] & 7)]
        return actual if actual == instruction.operands else None
    return None


def encoded_lea(instruction, register, address):
    data = instruction.data
    return (len(data) == 7 and 0x48 <= data[0] <= 0x4F and data[1] == 0x8D
            and data[2] & 0xC7 == 0x05
            and REG64[((data[2] >> 3) & 7) + (8 if data[0] & 4 else 0)] == register
            and instruction.address + 7 + int.from_bytes(data[3:], "little", signed=True) == address)


def encoded_load(instruction, result, base, index):
    data = instruction.data
    if len(data) != 4 or not 0x48 <= data[0] <= 0x4F or data[1] != 0x63 or data[2] & 0xC7 != 4:
        return False
    if data[3] >> 6 != 2 or data[3] & 7 == 5 or (data[3] >> 3) & 7 == 4 and not data[0] & 2:
        return False
    return (REG64[((data[2] >> 3) & 7) + (8 if data[0] & 4 else 0)] == result
            and REG64[(data[3] & 7) + (8 if data[0] & 1 else 0)] == base
            and REG64[((data[3] >> 3) & 7) + (8 if data[0] & 2 else 0)] == index)


def encoded_add(instruction, result, base):
    data = instruction.data
    if len(data) != 3 or not 0x48 <= data[0] <= 0x4F or data[1] not in (0x01, 0x03) or data[2] & 0xC0 != 0xC0:
        return False
    left = REG64[(data[2] & 7) + (8 if data[0] & 1 else 0)]
    right = REG64[((data[2] >> 3) & 7) + (8 if data[0] & 4 else 0)]
    return (left, right) == ((result, base) if data[1] == 0x01 else (base, result))


def resolve_relative_jump_table(image, function, lea_index, address):
    instructions = function.instructions
    if lea_index == 0 or lea_index + 3 >= len(instructions):
        return None, "relative table use chain incomplete"
    mask_instruction, lea = instructions[lea_index - 1:lea_index + 1]
    bound = and32_bound(mask_instruction)
    if not bound or mask_instruction.address + len(mask_instruction.data) != lea.address:
        return None, "relative table lacks immediately dominating encoded AND32 bound"
    base_match = re.fullmatch(r"(\w+),\[rip(?:[+-]0x[0-9a-fA-F]+)?\]", lea.operands)
    if lea.mnemonic != "lea" or not base_match or base_match.group(1) not in REG64:
        return None, "relative table base LEA register unresolved"
    base = base_match.group(1)
    if not encoded_lea(lea, base, address):
        return None, "relative table LEA encoding/register/address mismatch"
    if base == bound["register64"]:
        return None, "table base LEA overwrites bounded index"
    load, add = instructions[lea_index + 1:lea_index + 3]
    load_match = re.fullmatch(r"(\w+),DWORD PTR \[(\w+)\+(\w+)\*4\]", load.operands)
    if load.mnemonic != "movsxd" or not load_match:
        return None, "relative table requires signed DWORD index*4 load"
    result, table, index = load_match.groups()
    if result not in REG64 or result == base or table != base or index != bound["register64"]:
        return None, "relative table load register/dataflow mismatch"
    if not encoded_load(load, result, base, index):
        return None, "relative table MOVSXD encoding/dataflow mismatch"
    if add.mnemonic != "add" or add.operands != result + "," + base or not encoded_add(add, result, base):
        return None, "relative table target must add the same table base"
    if lea.address + len(lea.data) != load.address or load.address + len(load.data) != add.address:
        return None, "relative table instruction chain has a gap"
    jump_index = lea_index + 3
    while jump_index < min(len(instructions), lea_index + 7):
        instruction = instructions[jump_index]
        if jump_register(instruction) == result:
            break
        if instruction.mnemonic not in ("mov", "movzx", "movsx", "movsxd", "nop"):
            return None, "relative table jump is not reached by a straight safe use chain"
        destination = instruction.operands.split(",", 1)[0]
        if instruction.mnemonic != "nop" and (destination not in ALIASES or ALIASES[destination] == result):
            return None, "intervening instruction may clobber the jump target"
        jump_index += 1
    else:
        return None, "relative table register JMP unresolved"
    jump = instructions[jump_index]
    chain = instructions[lea_index - 1:jump_index + 1]
    if any(a.address + len(a.data) != b.address for a, b in zip(chain, chain[1:])):
        return None, "relative table chain coverage gap"
    interior = {instruction.address for instruction in chain[1:]}
    for target in interior:
        if image.direct_entries.get(target):
            return None, "parsed direct entry bypasses the index mask"
    section = image.section_at(address)
    if not section or "W" in section.flags or "X" in section.flags:
        return None, "relative table is not in a read-only allocated data section"
    size = bound["entries"] * 4
    payload = image.bytes_at(address, size)
    if payload is None:
        return None, "bounded relative table exceeds file-backed section"
    entries = list(struct.unpack("<" + "i" * bound["entries"], payload))
    targets = [address + relative for relative in entries]
    boundaries = {instruction.address for instruction in instructions}
    if any(target not in boundaries or not function.address <= target < function.address + function.size for target in targets):
        return None, "relative entry does not target an instruction boundary in the same function"
    if any(target in interior for target in targets):
        return None, "relative table entry bypasses its own mask/use chain"
    offsets = [target - function.address for target in targets]
    dispatch_offsets = {"mask": mask_instruction.address - function.address, "lea": lea.address - function.address,
                        "load": load.address - function.address, "add": add.address - function.address,
                        "jump": jump.address - function.address}
    invariant = {"kind": "and32_bounded_signed_relative_jump_table", "entry_bytes": 4,
                 "entry_target_offsets": offsets, "index_mask": bound["mask"], "index_register": index,
                 "base_register": base, "result_register": result, "dispatch_offsets": dispatch_offsets}
    return {"kind": invariant["kind"], "section": section.name, "address": address, "object_start": address,
            "bytes": payload.hex(), "sha256": hashlib.sha256(payload).hexdigest(), "byte_count": size,
            "signed_relative_entries": entries, "entry_target_addresses": targets, "entry_target_offsets": offsets,
            "bound": bound, "dispatch_offsets": dispatch_offsets, "normalization_invariant": invariant,
            "scope": "exact bounded signed32 relative table; same-function instruction targets",
            "proof_instruction_rows": [instruction.raw for instruction in chain],
            "proof_limit": "parsed direct entries checked; unresolved indirect entry reachability remains global unknown"}, None
