"""Narrow shared-setup instruction witness, never a performance release."""


def compare_setup(left, right, old_target, new_target, offset):
    if left.unresolved or right.unresolved:
        return None, "setup reference normalization is incomplete"
    if left.size != right.size or len(left.canonical) != len(right.canonical):
        return None, "setup extent/instruction count differs"
    differences = [(a, b) for a, b in zip(left.canonical, right.canonical) if a != b]
    if len(differences) != 1:
        return None, "setup differs outside one exact CALL binding"
    a, b = differences[0]
    if a[0] != offset or b[0] != offset or a[2] != "call" or b[2] != "call" or a[1] != b[1]:
        return None, "handoff is not the same encoded CALL instruction"
    lcall = [c for c in left.calls if c["offset"] == offset]
    rcall = [c for c in right.calls if c["offset"] == offset]
    if len(lcall) != 1 or len(rcall) != 1:
        return None, "handoff CALL instance is ambiguous"
    if lcall[0]["target"] != old_target.key or rcall[0]["target"] != new_target.key or \
            lcall[0]["target_offset"] != 0 or rcall[0]["target_offset"] != 0:
        return None, "handoff does not bind both precise target starts"
    linst = [i for i in left.instructions if i.address == left.address + offset]
    rinst = [i for i in right.instructions if i.address == right.address + offset]
    if len(linst) != 1 or len(rinst) != 1 or linst[0].data != rinst[0].data or \
            len(linst[0].data) != 5 or linst[0].data[0] != 0xe8:
        return None, "actual CALL bytes differ or are unsupported"
    for item, target in [(linst[0], old_target), (rinst[0], new_target)]:
        actual = item.address + 5 + int.from_bytes(item.data[1:], "little", signed=True)
        if actual != target.address:
            return None, "CALL displacement disagrees with target identity"
    return {"instruction_shape_proved": True, "size": left.size,
            "instruction_count": len(left.canonical), "handoff_offset": offset,
            "handoff_bytes": linst[0].data.hex(), "old_target_names": old_target.names,
            "new_target_names": new_target.names,
            "scope": "unchanged setup instructions except one precise CALL target binding",
            "target_semantic_equivalence": "requires codec/ABI evidence separately",
            "isolation_proved": False, "performance_authorized": False}, None
