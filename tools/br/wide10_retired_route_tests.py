import unittest
from wide10_retired_route import identify


SYMBOL = "br.processWideExternalLiteralLookupCompressedPayloadNative__anon_123"
FIXTURE = """
 <0><0>: Abbrev Number: 1 (DW_TAG_compile_unit)
 <1><10>: Abbrev Number: 2 (DW_TAG_subprogram)
 <11> DW_AT_name: (string) processWideExternalLiteralLookupCompressedPayloadCore__anon_12
 <2><20>: Abbrev Number: 3 (DW_TAG_formal_parameter)
 <21> DW_AT_name: (string) auxiliary_tail_lookups
 <22> DW_AT_type: (ref4) <0x1>, bool
 <2><30>: Abbrev Number: 3 (DW_TAG_formal_parameter)
 <31> DW_AT_name: (string) fixed_nine_bit_peek
 <32> DW_AT_type: (ref4) <0x1>, bool
 <1><100>: Abbrev Number: 2 (DW_TAG_subprogram)
 <101> DW_AT_linkage_name: (string) br.processWideExternalLiteralLookupCompressedPayloadNative__anon_123
 <102> DW_AT_low_pc: (addr) 0x1000
 <103> DW_AT_high_pc: (data4) 0x80
 <2><110>: Abbrev Number: 3 (DW_TAG_formal_parameter)
 <111> DW_AT_name: (string) reader
 <112> DW_AT_type: (ref4) <0x2>, *br.fast_bit_reader.Reader
 <2><120>: Abbrev Number: 3 (DW_TAG_formal_parameter)
 <121> DW_AT_name: (string) header
 <122> DW_AT_type: (ref4) <0x3>, *br.decoder.decode_types.MinimalCompressedHeader
 <2><130>: Abbrev Number: 4 (DW_TAG_inlined_subroutine)
 <131> DW_AT_abstract_origin: (ref4) <0x10>
 <3><140>: Abbrev Number: 3 (DW_TAG_formal_parameter)
 <141> DW_AT_abstract_origin: (ref4) <0x20>
 <142> DW_AT_const_value: (udata) 0
 <3><150>: Abbrev Number: 3 (DW_TAG_formal_parameter)
 <151> DW_AT_abstract_origin: (ref4) <0x30>
 <152> DW_AT_const_value: (udata) 0
"""


class RetiredRouteTests(unittest.TestCase):
    def check_unknown(self, text, symbol=SYMBOL, address=0x1000, size=0x80):
        proof, reason = identify(text, symbol, address, size)
        self.assertIsNone(proof)
        self.assertIsInstance(reason, str)

    def test_one_exact_false_false_specialization(self):
        proof, reason = identify(FIXTURE, SYMBOL, 0x1000, 0x80)
        self.assertIsNone(reason)
        self.assertFalse(proof["performance_authorized"])
        self.assertEqual([p["name"] for p in proof["parameters"]],
                         ["auxiliary_tail_lookups", "fixed_nine_bit_peek"])

    def test_absolute_high_pc(self):
        proof, reason = identify(FIXTURE.replace("(data4) 0x80", "(addr) 0x1080"), SYMBOL, 0x1000, 0x80)
        self.assertIsNotNone(proof)
        self.assertIsNone(reason)

    def test_true_and_missing_parameters(self):
        for value in ["(udata) -1", "(udata) 1", "(udata) 256", "(data1) 0"]:
            self.check_unknown(FIXTURE.replace("<142> DW_AT_const_value: (udata) 0", "<142> DW_AT_const_value: " + value))
        self.check_unknown(FIXTURE.replace("<152> DW_AT_const_value: (udata) 0", ""))

    def test_extent_and_native_name_are_exact(self):
        self.check_unknown(FIXTURE, address=0x1001)
        self.check_unknown(FIXTURE, size=0x81)
        self.check_unknown(FIXTURE, symbol=SYMBOL.replace("Native", "Portable"))

    def test_standard_reader_and_header_types_are_exact(self):
        for original in ["*br.fast_bit_reader.Reader", "*br.decoder.decode_types.MinimalCompressedHeader"]:
            self.check_unknown(FIXTURE.replace(original, original + "Other"))
        self.check_unknown(FIXTURE.replace("<0x1>, bool", "<0x1>, u8"))

    def test_parameters_from_unrelated_core_do_not_count(self):
        self.check_unknown(FIXTURE.replace("processWideExternalLiteralLookupCompressedPayloadCore__anon_12", "someOtherCore"))

    def test_missing_and_cyclic_origin(self):
        self.check_unknown(FIXTURE.replace("<0x20>", "<0x999>"))
        self.check_unknown(FIXTURE.replace("<21> DW_AT_name:", "<23> DW_AT_abstract_origin: (ref4) <0x140>\n <21> DW_AT_name:"))

    def test_duplicate_die_and_parameter_are_unknown(self):
        self.check_unknown(FIXTURE + "\n <1><100>: Abbrev Number: 2 (DW_TAG_subprogram)\n")
        self.check_unknown(FIXTURE + "\n <3><160>: Abbrev Number: 3 (DW_TAG_formal_parameter)\n <161> DW_AT_abstract_origin: (ref4) <0x20>\n <162> DW_AT_const_value: (udata) 0\n")


if __name__ == "__main__":
    unittest.main()
