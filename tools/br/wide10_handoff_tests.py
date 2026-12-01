import unittest
from copy import deepcopy
from types import SimpleNamespace as N
from wide10_handoff import compare_setup


def fixture():
    def setup(address, target):
        call = bytes.fromhex("e87a000000")
        return N(address=address, size=8, unresolved=[],
                 canonical=[[0, "90", "nop", ""], [1, "e8 LINK LINK LINK LINK", "call", target]],
                 calls=[{"offset": 1, "target": (address + 128, 7), "target_offset": 0}],
                 instructions=[N(address=address, data=b"\x90"), N(address=address+1, data=call)])
    a, b = setup(1000, "old"), setup(2000, "new")
    return a, b, N(key=(1128, 7), address=1128, names=["old"]), N(key=(2128, 7), address=2128, names=["new"])


class HandoffTests(unittest.TestCase):
    def test_one_precise_binding(self):
        proof, reason = compare_setup(*fixture(), 1)
        self.assertIsNone(reason)
        self.assertTrue(proof["instruction_shape_proved"])
        self.assertFalse(proof["performance_authorized"])

    def test_other_instruction_or_size_change(self):
        for change in ["register", "immediate", "size", "unknown"]:
            a, b, old, new = fixture()
            if change == "size": b.size += 1
            elif change == "unknown": b.unresolved = [{"reason": "unknown data"}]
            else: b.canonical[0][3] = change
            self.assertIsNone(compare_setup(a, b, old, new, 1)[0])

    def test_target_middle_wrong_instance_or_bytes(self):
        for change in ["middle", "instance", "bytes", "duplicate"]:
            a, b, old, new = fixture()
            if change == "middle": b.calls[0]["target_offset"] = 1
            elif change == "instance": b.calls[0]["target"] = (9999, 7)
            elif change == "bytes": b.instructions[1].data = bytes.fromhex("e87b000000")
            else: b.calls.append(deepcopy(b.calls[0]))
            self.assertIsNone(compare_setup(a, b, old, new, 1)[0])


if __name__ == "__main__": unittest.main()
