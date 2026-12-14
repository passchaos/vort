#!/usr/bin/env python3
"""Replay three frozen Huffman pipeline variants with Python only.

Default stdout is the deterministic result. --negative-tests emits
{result, negative_tests}; --check compares the actual selected output.
This tool never builds, executes a codec, samples perf, or measures timing.
"""
import argparse
import copy
import difflib
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import re
import sys
import tarfile
import textwrap

ROOT = Path(__file__).resolve().parent
MANIFEST = "internal-SHA256SUMS.json"
HASH = re.compile(r"[0-9a-f]{64}\Z")
INS = re.compile(r"^\s*([0-9a-f]+):\s+(\S+)\s*(.*)$")
HUNK = re.compile(rb"@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@[^\n]*\n\Z")
VARIANTS = ("plain", "noalias", "fixed")
SOURCE_ROOT = "src/zstd.zig"
SOURCE_LOOKUP = "src/zstd/literals/huffman_lookup.zig"
PIPELINE = "src/zstd/literals/huffman_four_pipeline.zig"
FIXED = "src/zstd/literals/huffman_five_fixed.zig"
BASE_REVISION = "beb25a7d79dad5c7756473d757aa975eaf5e4c7a"
CLAIMS = {"adopted", "advance_to_timing", "timing_started", "timing_completed", "timing_eligible",
          "current_full144_completed", "full_gate_completed", "incremental_control_built",
          "production_executor_hits_measured", "dynamic_timing", "production_copy_calls_verified", "sao_dynamic_asm_verified"}
CONFIG = json.loads(r'''{
  "early": {
    "initial-compiler-failure": {
      "after": {
        "src/zstd.zig": "dddf95177cda1a5015561f7d478ca814571dac0dfe0574b337d1bc9b9a5daf3d",
        "src/zstd/literals/huffman_entry_layout_tests.zig": "3e7086e224155bb7b2aac355fa8471db865e50b9336c0aa8b7f4c22e142a1865",
        "src/zstd/literals/huffman_four_pipeline.zig": "80d1bd84960715a29d46065e60d9a6e21ceaa973819d264f3a99fb8b712b45a9",
        "src/zstd/literals/huffman_four_pipeline_fixtures/manifest.json": "dd52096fd6865cc30a6ccaf78642288b66eb441d926fa96609fb52cb17e7cbbf",
        "src/zstd/literals/huffman_four_pipeline_fixtures/narrow.frame.hex": "6748b7efdc6ee6b16fa6279d0a5a7afd27cd29ca3f38e0d3be73e808fb35f044",
        "src/zstd/literals/huffman_four_pipeline_fixtures/wide.frame.hex": "69a20fca3586c8ac33dbb4f4c1e3622db0e23056370758227ba814d3c446c51b",
        "src/zstd/literals/huffman_four_pipeline_routing_tests.zig": "ed4f0cc398e040f389f2ace0f35f9030c3c45e3fe73ad14ca80a8a170720ecda",
        "src/zstd/literals/huffman_lookup.zig": "266d1e66295c580ef51ea9befeecf2582892c7c7ce7086929886e4c0211cf8de"
      },
      "identity_count": 3320,
      "identity_sha256": "fa1df959418c97d1b2f89aacdaf66d3c7f5b838bb598d2502951a7b62f64a850",
      "patch_sha256": "66118404cd016198a684c783f34400b0be61d8400b2e96d8bb2021cfd7c17dd4"
    },
    "initial-runtime-fixture-failure": {
      "after": {
        "src/zstd.zig": "60d82f76c670df140e72131c7b948bf9a7d570f90c6da339043c46d92812c96f",
        "src/zstd/literals/huffman_entry_layout_tests.zig": "3e7086e224155bb7b2aac355fa8471db865e50b9336c0aa8b7f4c22e142a1865",
        "src/zstd/literals/huffman_four_pipeline.zig": "a346a7b2a30044f122d3ed702aa8650ea118ec16ca45e92c689a6c90be99ebd6",
        "src/zstd/literals/huffman_four_pipeline_fixtures/manifest.json": "dd52096fd6865cc30a6ccaf78642288b66eb441d926fa96609fb52cb17e7cbbf",
        "src/zstd/literals/huffman_four_pipeline_fixtures/narrow.frame.hex": "6748b7efdc6ee6b16fa6279d0a5a7afd27cd29ca3f38e0d3be73e808fb35f044",
        "src/zstd/literals/huffman_four_pipeline_fixtures/wide.frame.hex": "69a20fca3586c8ac33dbb4f4c1e3622db0e23056370758227ba814d3c446c51b",
        "src/zstd/literals/huffman_four_pipeline_routing_tests.zig": "ed4f0cc398e040f389f2ace0f35f9030c3c45e3fe73ad14ca80a8a170720ecda",
        "src/zstd/literals/huffman_lookup.zig": "266d1e66295c580ef51ea9befeecf2582892c7c7ce7086929886e4c0211cf8de"
      },
      "identity_count": 3320,
      "identity_sha256": "5a09c281d6eee1731173def9ec38e816e7ba2c86f59a9e882b55b6425724b6b7",
      "patch_sha256": "a7cbcd8617a4e6b5777e7233c67c25c0e3cfc717f93e2e47f477d5d12fa1ee51"
    }
  },
  "fixed": {
    "after": {
      "src/zstd.zig": "b1b9da640f611d3b22e7132f553153814fdbc3534dd6234b2b60701e2fef8fc6",
      "src/zstd/literals/huffman_entry_layout_tests.zig": "3e7086e224155bb7b2aac355fa8471db865e50b9336c0aa8b7f4c22e142a1865",
      "src/zstd/literals/huffman_five_fixed.zig": "261858a0fdb4b72c1bd161b479a406aad14a1836b2f42ababd81544eaf3e4a95",
      "src/zstd/literals/huffman_four_pipeline.zig": "1b20120f3ec73e10387fe6ffe5f9cf1817215a10d3176094ef02d56f51008256",
      "src/zstd/literals/huffman_four_pipeline_fixtures/manifest.json": "dd52096fd6865cc30a6ccaf78642288b66eb441d926fa96609fb52cb17e7cbbf",
      "src/zstd/literals/huffman_four_pipeline_fixtures/narrow.frame.hex": "6748b7efdc6ee6b16fa6279d0a5a7afd27cd29ca3f38e0d3be73e808fb35f044",
      "src/zstd/literals/huffman_four_pipeline_fixtures/wide.frame.hex": "69a20fca3586c8ac33dbb4f4c1e3622db0e23056370758227ba814d3c446c51b",
      "src/zstd/literals/huffman_four_pipeline_routing_tests.zig": "e694c68aed7460bb9e8cbe455c7f64737a847099dcae92ab3149b0eec84ed38d",
      "src/zstd/literals/huffman_lookup.zig": "266d1e66295c580ef51ea9befeecf2582892c7c7ce7086929886e4c0211cf8de"
    },
    "before": {
      "src/zstd.zig": "24faaefd3924aeca44e4a470db404ba385fc4a72fcefb2ccfcedc10b11b7e311",
      "src/zstd/literals/huffman_lookup.zig": "2f3382b2b018e493f06f9081337536ce0b342e7bfb1a00f6776919dd9acb478d"
    },
    "identity_count": 3321,
    "identity_sha256": "1cbbe2bf419504855ad0ca95220fa14f521341938e814a6f841dde525ae027ee",
    "loops": {
      "eight": {
        "byte_stores": 0,
        "conditional_branches": 5,
        "end_exclusive": "0x12b2add",
        "initial_word_loads_before_first_store": null,
        "instructions": 240,
        "stack_references": 21,
        "start": "0x12b26c0",
        "word_loads": 32
      },
      "five": {
        "byte_stores": 20,
        "conditional_branches": 5,
        "end_exclusive": "0x12b2e0f",
        "initial_word_loads_before_first_store": 4,
        "instructions": 198,
        "stack_references": 25,
        "start": "0x12b2b00",
        "word_loads": 20
      },
      "fixed_body": {
        "byte_stores": 20,
        "conditional_branches": 0,
        "end_exclusive": "0x12b2d3a",
        "instructions": 120,
        "register_assignment": "bits r8-r11; outputs r12-r15; table rbx; pending rax/rcx/rdx/rsi",
        "shlx": 20,
        "stack_references": 0,
        "start": "0x12b2b6c",
        "word_loads": 20
      }
    },
    "patch_sha256": "6810a8aa078c97f714252d39ef023a0f3b42d5ec648641ddd974cd31275e35d0",
    "roles": {
      "baseline": {
        "entries": [
          {
            "address": "0x12b2480",
            "asm": "baseline-0.asm",
            "asm_sha256": "52b33929ed3518020b08f25b6bd6362dfdd78ebb7846f1a7cdfa3217f4fa5652",
            "bytes": 2919,
            "calls": [],
            "code": "baseline-0.code",
            "code_sha256": "cd6e39fa8e6961ea5e61576d174513b3c870176a8ddbb0203015e316e85622c5",
            "conditional_branches": 21,
            "instructions": 698,
            "rsp_subtractions": [
              "12b248d:\tsub    rsp,0x38"
            ],
            "stack_references": 100,
            "symbol": "zstd.decodeFourStreamHuffmanReservoirNative"
          }
        ],
        "probe_sha256": "f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c"
      },
      "candidate": {
        "entries": [
          {
            "address": "0x12b2480",
            "asm": "candidate-0.asm",
            "asm_sha256": "8b50d13146828b90a4c26906331f6bed568fe2511156c6861929fbc74a314eb7",
            "bytes": 2573,
            "calls": [],
            "code": "candidate-0.code",
            "code_sha256": "f575f2f8f6bfc9c2d4532a8393a221076c858f5a8c04e9f00623f56e04deabed",
            "conditional_branches": 22,
            "instructions": 621,
            "rsp_subtractions": [],
            "stack_references": 84,
            "symbol": "zstd.literals.huffman_four_pipeline.reservoir"
          }
        ],
        "probe_sha256": "8c481d92956b896f7856307dce84e1a4f6872fea1353db0f2de1b43da6cb1af6"
      },
      "global_pack6_diagnostic": {
        "entries": [
          {
            "address": "0x12b2380",
            "asm": "global_pack6_diagnostic-0.asm",
            "asm_sha256": "0ec1187f27828d46e3ae9643d04021a1ce59da7a1b983e2911ecc176857eddd8",
            "bytes": 2683,
            "calls": [],
            "code": "global_pack6_diagnostic-0.code",
            "code_sha256": "a51feedc121c94c0748aed1cbdd611c786b49d2d427648faf8b112cf73e9ee4e",
            "conditional_branches": 22,
            "instructions": 631,
            "rsp_subtractions": [],
            "stack_references": 75,
            "symbol": "zstd.decodeFourStreamHuffmanReservoirNative"
          }
        ],
        "probe_sha256": "52aea03046b97739b03ad3a5fc875fa85c13f0b31c8c1c0e167d5f29bc41c120"
      }
    }
  },
  "gate": {
    "cg": {
      "eight_stack_references_max": 17,
      "five_calls": 0,
      "five_conditional_branches_max": 5,
      "five_output_base_stack_loads_max": 1,
      "five_stack_references_max": 11,
      "five_stores": 20,
      "five_word_loads": 20,
      "four_initial_entries_before_first_store": true,
      "no_extra_final_lookup": true,
      "no_hot_test_counter": true,
      "whole_conditional_branches_max": 21,
      "whole_instructions_max": 698,
      "whole_stack_references_max": 75
    },
    "full": {
      "ci_excludes_parity": true,
      "every_row_min": 0.98,
      "geomean_min": 1.03,
      "rows": 144,
      "sao_cold_and_prepared_min": 1.2
    },
    "pilot": {
      "child_measured": 6,
      "child_warmup": 2,
      "children_per_side": 3,
      "controls": [
        "nci/65536/L19/cold",
        "x-ray/65536/L3/prepared",
        "xml/65536/L19/cold"
      ],
      "every_control_min": 0.98,
      "no_performance_selected_retries": true,
      "outer_rounds": 8,
      "physical_cpu_choices": [
        11,
        2,
        13,
        4,
        6
      ],
      "resamples": 2000,
      "sao_cold_and_prepared_min": 1.2,
      "sibling_busy_max": 0.01,
      "target_ci_excludes_parity": true,
      "targets": [
        "sao/full/L3/cold",
        "sao/full/L3/prepared",
        "dickens/1048576/L3/prepared",
        "mozilla/full/L3/prepared"
      ],
      "targets_geomean_min": 1.03
    }
  },
  "noalias": {
    "after": {
      "src/zstd.zig": "67eaae2deb8757b1d4e7089989b8190525b662deb6a259460f395a7026a9084c",
      "src/zstd/literals/huffman_entry_layout_tests.zig": "3e7086e224155bb7b2aac355fa8471db865e50b9336c0aa8b7f4c22e142a1865",
      "src/zstd/literals/huffman_four_pipeline.zig": "51f5764f2ef17389b53baeaf9d81d9e38ad68e980a6d8dc7800b3c0d2ae7713f",
      "src/zstd/literals/huffman_four_pipeline_fixtures/manifest.json": "dd52096fd6865cc30a6ccaf78642288b66eb441d926fa96609fb52cb17e7cbbf",
      "src/zstd/literals/huffman_four_pipeline_fixtures/narrow.frame.hex": "6748b7efdc6ee6b16fa6279d0a5a7afd27cd29ca3f38e0d3be73e808fb35f044",
      "src/zstd/literals/huffman_four_pipeline_fixtures/wide.frame.hex": "69a20fca3586c8ac33dbb4f4c1e3622db0e23056370758227ba814d3c446c51b",
      "src/zstd/literals/huffman_four_pipeline_routing_tests.zig": "ed4f0cc398e040f389f2ace0f35f9030c3c45e3fe73ad14ca80a8a170720ecda",
      "src/zstd/literals/huffman_lookup.zig": "266d1e66295c580ef51ea9befeecf2582892c7c7ce7086929886e4c0211cf8de"
    },
    "before": {
      "src/zstd.zig": "24faaefd3924aeca44e4a470db404ba385fc4a72fcefb2ccfcedc10b11b7e311",
      "src/zstd/literals/huffman_lookup.zig": "2f3382b2b018e493f06f9081337536ce0b342e7bfb1a00f6776919dd9acb478d"
    },
    "identity_count": 3320,
    "identity_sha256": "1ab4a4e0c17e2849c65c3c3d0010617fd9956874e0a791a86be9acc1966c273b",
    "loops": {
      "eight": {
        "byte_stores": 0,
        "conditional_branches": 5,
        "end_exclusive": "0x12b2ae1",
        "initial_word_loads_before_first_store": null,
        "instructions": 244,
        "stack_references": 22,
        "start": "0x12b26c0",
        "word_loads": 32
      },
      "five": {
        "byte_stores": 20,
        "conditional_branches": 5,
        "end_exclusive": "0x12b2ea2",
        "initial_word_loads_before_first_store": 4,
        "instructions": 208,
        "stack_references": 27,
        "start": "0x12b2b50",
        "word_loads": 20
      }
    },
    "patch_sha256": "c5a4274519c20a089ce1129c33a3f209c1b701696c160d9080cb5441ee9b180d",
    "roles": {
      "baseline": {
        "entries": [
          {
            "address": "0x12b2480",
            "asm": "baseline-0.asm",
            "asm_sha256": "52b33929ed3518020b08f25b6bd6362dfdd78ebb7846f1a7cdfa3217f4fa5652",
            "bytes": 2919,
            "calls": [],
            "code": "baseline-0.code",
            "code_sha256": "cd6e39fa8e6961ea5e61576d174513b3c870176a8ddbb0203015e316e85622c5",
            "conditional_branches": 21,
            "instructions": 698,
            "rsp_subtractions": [
              "12b248d:\tsub    rsp,0x38"
            ],
            "stack_references": 100,
            "symbol": "zstd.decodeFourStreamHuffmanReservoirNative"
          }
        ],
        "probe_sha256": "f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c"
      },
      "candidate": {
        "entries": [
          {
            "address": "0x12b2480",
            "asm": "candidate-0.asm",
            "asm_sha256": "4897dd31ec60d565672520adad480b18d68c33e2089e04534312e25ffa5b1a77",
            "bytes": 2768,
            "calls": [],
            "code": "candidate-0.code",
            "code_sha256": "4273777a176c835a924f04540ed42283b9d109dfb34e802ced0b1a6531ea314d",
            "conditional_branches": 22,
            "instructions": 660,
            "rsp_subtractions": [
              "12b248d:\tsub    rsp,0x18"
            ],
            "stack_references": 99,
            "symbol": "zstd.literals.huffman_four_pipeline.reservoir"
          }
        ],
        "probe_sha256": "582215e020944245fe73415f972cf268bef7f2ea6efda7bb8ee3b52e224dbf40"
      },
      "global_pack6_diagnostic": {
        "entries": [
          {
            "address": "0x12b2380",
            "asm": "global_pack6_diagnostic-0.asm",
            "asm_sha256": "0ec1187f27828d46e3ae9643d04021a1ce59da7a1b983e2911ecc176857eddd8",
            "bytes": 2683,
            "calls": [],
            "code": "global_pack6_diagnostic-0.code",
            "code_sha256": "a51feedc121c94c0748aed1cbdd611c786b49d2d427648faf8b112cf73e9ee4e",
            "conditional_branches": 22,
            "instructions": 631,
            "rsp_subtractions": [],
            "stack_references": 75,
            "symbol": "zstd.decodeFourStreamHuffmanReservoirNative"
          }
        ],
        "probe_sha256": "52aea03046b97739b03ad3a5fc875fa85c13f0b31c8c1c0e167d5f29bc41c120"
      }
    }
  },
  "plain": {
    "after": {
      "src/zstd.zig": "67eaae2deb8757b1d4e7089989b8190525b662deb6a259460f395a7026a9084c",
      "src/zstd/literals/huffman_entry_layout_tests.zig": "3e7086e224155bb7b2aac355fa8471db865e50b9336c0aa8b7f4c22e142a1865",
      "src/zstd/literals/huffman_four_pipeline.zig": "a346a7b2a30044f122d3ed702aa8650ea118ec16ca45e92c689a6c90be99ebd6",
      "src/zstd/literals/huffman_four_pipeline_fixtures/manifest.json": "dd52096fd6865cc30a6ccaf78642288b66eb441d926fa96609fb52cb17e7cbbf",
      "src/zstd/literals/huffman_four_pipeline_fixtures/narrow.frame.hex": "6748b7efdc6ee6b16fa6279d0a5a7afd27cd29ca3f38e0d3be73e808fb35f044",
      "src/zstd/literals/huffman_four_pipeline_fixtures/wide.frame.hex": "69a20fca3586c8ac33dbb4f4c1e3622db0e23056370758227ba814d3c446c51b",
      "src/zstd/literals/huffman_four_pipeline_routing_tests.zig": "ed4f0cc398e040f389f2ace0f35f9030c3c45e3fe73ad14ca80a8a170720ecda",
      "src/zstd/literals/huffman_lookup.zig": "266d1e66295c580ef51ea9befeecf2582892c7c7ce7086929886e4c0211cf8de"
    },
    "before": {
      "src/zstd.zig": "24faaefd3924aeca44e4a470db404ba385fc4a72fcefb2ccfcedc10b11b7e311",
      "src/zstd/literals/huffman_lookup.zig": "2f3382b2b018e493f06f9081337536ce0b342e7bfb1a00f6776919dd9acb478d"
    },
    "identity_count": 3320,
    "identity_sha256": "6b6034646d651573d0d7cb95fcde111fa6eeaff1b0441f15779fa51b456732b7",
    "loops": {
      "eight": {
        "byte_stores": 0,
        "conditional_branches": 5,
        "end_exclusive": "0x12b2ae1",
        "initial_word_loads_before_first_store": null,
        "instructions": 244,
        "stack_references": 22,
        "start": "0x12b26c0",
        "word_loads": 32
      },
      "five": {
        "byte_stores": 20,
        "conditional_branches": 5,
        "end_exclusive": "0x12b2ea2",
        "initial_word_loads_before_first_store": 4,
        "instructions": 208,
        "stack_references": 27,
        "start": "0x12b2b50",
        "word_loads": 20
      }
    },
    "patch_sha256": "119b9b198e68ac14bad2828773925ff72a8e8ee1ed3587e41fed1ccdb5e240d1",
    "roles": {
      "baseline": {
        "entries": [
          {
            "address": "0x12b2480",
            "asm": "baseline-0.asm",
            "asm_sha256": "52b33929ed3518020b08f25b6bd6362dfdd78ebb7846f1a7cdfa3217f4fa5652",
            "bytes": 2919,
            "calls": [],
            "code": "baseline-0.code",
            "code_sha256": "cd6e39fa8e6961ea5e61576d174513b3c870176a8ddbb0203015e316e85622c5",
            "conditional_branches": 21,
            "instructions": 698,
            "rsp_subtractions": [
              "12b248d:\tsub    rsp,0x38"
            ],
            "stack_references": 100,
            "symbol": "zstd.decodeFourStreamHuffmanReservoirNative"
          }
        ],
        "probe_sha256": "f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c"
      },
      "candidate": {
        "entries": [
          {
            "address": "0x12b2480",
            "asm": "candidate-0.asm",
            "asm_sha256": "1ec3ba624a0dd1e24c9cd816551d3be933e8091965634ed48d37b18fbd3b528f",
            "bytes": 2768,
            "calls": [],
            "code": "candidate-0.code",
            "code_sha256": "4273777a176c835a924f04540ed42283b9d109dfb34e802ced0b1a6531ea314d",
            "conditional_branches": 22,
            "instructions": 660,
            "rsp_subtractions": [
              "12b248d:\tsub    rsp,0x18"
            ],
            "stack_references": 99,
            "symbol": "zstd.literals.huffman_four_pipeline.reservoir"
          }
        ],
        "probe_sha256": "3c4dfa8448f8bf96c755a5ada1eb49c225798edcede43267d6dc5ca6f10b5fb4"
      },
      "global_pack6_diagnostic": {
        "entries": [
          {
            "address": "0x12b2380",
            "asm": "global_pack6_diagnostic-0.asm",
            "asm_sha256": "0ec1187f27828d46e3ae9643d04021a1ce59da7a1b983e2911ecc176857eddd8",
            "bytes": 2683,
            "calls": [],
            "code": "global_pack6_diagnostic-0.code",
            "code_sha256": "a51feedc121c94c0748aed1cbdd611c786b49d2d427648faf8b112cf73e9ee4e",
            "conditional_branches": 22,
            "instructions": 631,
            "rsp_subtractions": [],
            "stack_references": 75,
            "symbol": "zstd.decodeFourStreamHuffmanReservoirNative"
          }
        ],
        "probe_sha256": "52aea03046b97739b03ad3a5fc875fa85c13f0b31c8c1c0e167d5f29bc41c120"
      }
    }
  },
  "reference": {
    "audit.txt": "8170e2c4b3f20363a02a64a3ab7385567a93a131730621fb2f16bdcde03297ba",
    "copy8-census-corrected.exit": "9a271f2a916b0b6ee6cecb2426f0b3206ef074578be55d9bc94f6f3fe3ab86aa",
    "copy8-census-corrected.json": "265feb2dd47b853edf96a32c44266d399dedb9206c1f975f82fb9ee2bd61e03c",
    "literals-calls.asm": "d7a12861231ccb0c9d0534bb427b1ac5a323e016696e468edd5acca3b3320139",
    "literals-flags.asm": "d6e957b30b49382565e47daca9139dfa48cc1f919c8a62397e29b89fad84bf80",
    "pinned.identity.json": "3075aab634ac436726e1f88eb1387368dfc90ebb51fae23a1a3bca2ba449e7e2",
    "pinned.nm.txt": "88412d3e3f9bad423ddedc1798c11c735fb6c49b9e1ede5a54dfa96aa5acd5eb",
    "x1-dispatch.asm": "e838639955bf410d4b3c422678d676ca05db966227e6d772cf206ddae45bd966",
    "x1-fast-wrapper.asm": "af1ea04ab0d9da63fdb6f54dda2f87aeb889b2150c9aa99e8963ab15610b3473"
  }
}''')


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(blob):
    return hashlib.sha256(blob).hexdigest()


def object_pairs(pairs):
    value = {}
    for key, item in pairs:
        require(key not in value, "duplicate JSON key: " + key)
        value[key] = item
    return value


def parse_json(blob):
    def invalid_constant(value):
        raise ValueError("non-finite JSON number: " + value)
    return json.loads(blob, object_pairs_hook=object_pairs, parse_constant=invalid_constant)


def document(blobs, name):
    require(name in blobs, "missing evidence: " + name)
    return parse_json(blobs[name])


def safe_name(name):
    require(isinstance(name, str) and name and "\\" not in name and "\x00" not in name,
            "invalid member name")
    path = PurePosixPath(name)
    require(not path.is_absolute() and all(p not in ("", ".", "..") for p in name.split("/"))
            and str(path) == name, "unsafe member path: " + name)
    return name


def check_inventory(blobs):
    index = document(blobs, MANIFEST)
    require(isinstance(index, dict) and set(index) == set(blobs) - {MANIFEST}, "raw member inventory")
    for name, digest in index.items():
        safe_name(name)
        require(isinstance(digest, str) and HASH.fullmatch(digest) and sha(blobs[name]) == digest,
                "raw member SHA256: " + name)
    return len(index)


def read_archive(raw):
    require(len(raw) <= 128 * 1024 * 1024, "compressed archive bound")
    blobs, seen, total = {}, set(), 0
    with tarfile.open(fileobj=io.BytesIO(raw), mode="r:xz") as archive:
        for member in archive:
            name = safe_name(member.name.rstrip("/") if member.isdir() else member.name)
            require(name not in seen, "duplicate archive member: " + name)
            seen.add(name)
            require(member.isdir() or member.isfile(), "archive links or special members: " + name)
            if member.isdir():
                continue
            total += member.size
            require(0 <= member.size <= 16 * 1024 * 1024 and total <= 256 * 1024 * 1024
                    and len(blobs) < 10000, "unpacked archive bound")
            stream = archive.extractfile(member)
            require(stream is not None, "unreadable archive member")
            blob = stream.read()
            require(len(blob) == member.size, "truncated archive member")
            blobs[name] = blob
    check_inventory(blobs)
    return blobs


def load(root):
    raw = (root / "raw.tar.xz").read_bytes()
    receipts = []
    for line in (root / "SHA256SUMS").read_text().splitlines():
        match = re.fullmatch(r"([0-9a-f]{64}) [ *](.+)", line)
        require(match is not None, "invalid package SHA256SUMS record")
        safe_name(match[2])
        if match[2] == "raw.tar.xz":
            receipts.append(match[1])
    require(len(receipts) == 1 and receipts[0] == sha(raw), "raw archive SHA256 binding")
    return read_archive(raw)


def apply_unified_patch(patch, originals):
    """Apply exact Git unified hunks, checking both offsets and every preimage."""
    outputs = {}
    blocks = re.split(rb"(?=^diff --git )", patch, flags=re.M)
    require(blocks[0] == b"", "unexpected patch prefix")
    for block in blocks[1:]:
        lines = block.splitlines(keepends=True)
        header = re.fullmatch(rb"diff --git a/(\S+) b/(\S+)\n", lines[0])
        require(header is not None and header[1] == header[2], "patch path identity")
        name = safe_name(header[1].decode())
        require(name in originals and name not in outputs, "patch changed-file set")
        source, output, cursor, i, hunks = originals[name].splitlines(keepends=True), [], 0, 1, 0
        expected_old = b"--- /dev/null\n" if not source else b"--- a/" + header[1] + b"\n"
        require(expected_old in lines and b"+++ b/" + header[1] + b"\n" in lines, "patch file headers")
        while i < len(lines):
            match = HUNK.fullmatch(lines[i])
            if match is None:
                require(lines[i].startswith((b"index ", b"new file mode ", b"--- ", b"+++ ")),
                        "unsupported patch header")
                i += 1
                continue
            old_count, new_count = int(match[2] or b"1"), int(match[4] or b"1")
            start = int(match[1]) - (1 if old_count else 0)
            new_start = int(match[3]) - (1 if new_count else 0)
            require(cursor <= start <= len(source), "patch old hunk range")
            output.extend(source[cursor:start])
            require(len(output) == new_start, "patch new hunk range")
            cursor, old, new = start, 0, 0
            i += 1
            while i < len(lines) and not lines[i].startswith(b"@@ "):
                line = lines[i]
                require(line[:1] in (b" ", b"+", b"-"), "unsupported patch hunk record")
                if line[:1] in (b" ", b"-"):
                    require(cursor < len(source) and source[cursor] == line[1:], "patch preimage")
                    cursor += 1
                    old += 1
                if line[:1] in (b" ", b"+"):
                    output.append(line[1:])
                    new += 1
                i += 1
            require((old, new) == (old_count, new_count), "patch hunk counts")
            hunks += 1
        require(hunks > 0, "patch lacks hunks")
        output.extend(source[cursor:])
        outputs[name] = b"".join(output)
    return outputs


def replace_once(blob, old, new, label):
    require(blob.count(old) == 1, label + " unique source anchor")
    return blob.replace(old, new, 1)


def instructions(blob):
    return [(int(m[1], 16), m[2], m[3], line) for line in blob.decode().splitlines()
            if (m := INS.match(line))]


def subset(blobs, prefix):
    return {name[len(prefix):]: blob for name, blob in blobs.items() if name.startswith(prefix)}


def block(text, anchor):
    """Locate braces after masking Zig strings and comments."""
    require(text.count(anchor) == 1, "unique source boundary: " + anchor)
    start = text.index(anchor)
    mask = re.sub(r'//[^\n]*|/\*[\s\S]*?\*/|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'',
                  lambda m: " " * len(m[0]), text)
    opening = mask.index("{", start)
    depth, cursor = 1, opening + 1
    while depth and cursor < len(mask):
        depth += (mask[cursor] == "{") - (mask[cursor] == "}")
        cursor += 1
    require(depth == 0, "closed source boundary")
    return text[start:opening], text[opening + 1:cursor - 1]


def scope_boundaries(before, after, variant):
    old, new = before[SOURCE_ROOT].decode(), after[SOURCE_ROOT].decode()
    for name in ("const SourceHuffmanCodec = struct", "const SourceHuffmanTable = struct", "fn decodeFourStreamHuffmanReservoirImpl("):
        require(block(old, name) == block(new, name), "unchanged shared/generic boundary: " + name)
    old_head, old_tail = block(old, "fn finishCompleteHuffmanStream(")
    new_head, new_tail = block(new, "fn finishCompleteHuffmanStream(")
    require(old_tail == new_tail and new_head == old_head.replace("lookup: *const CompleteHuffmanLiteralLookup", "lookup: anytype"), "generic tail body and anytype-only header")
    prep = block(old, "fn decodeCompleteFourStreamHuffman(")[1]
    common_prep = block(new, "fn decodeCompleteFourStreamHuffmanWith(")[1]
    require(common_prep == prep.replace("decodeFourStreamHuffmanReservoir(&readers", "bulk(&readers", 1), "common preparation changes only bulk name")
    require("CompleteHuffmanLiteralLookup, decodeFourStreamHuffmanReservoir" in block(new, "fn decodeCompleteFourStreamHuffman(")[1]
            and "PackedHuffmanLiteralLookup, huffman_four_pipeline.reservoir" in block(new, "fn decodePackedCompleteFourStreamHuffman(")[1], "old and packed wrapper routes")
    native = block(new, "fn decodeLargeFourStreamHuffmanNative(")[1]
    expected = "huffman_four_pipeline.uses_fixed_registers" if variant == "fixed" else "builtin.target.cpu.arch == .x86_64"
    require(native.strip() == "return decodeLargeFourStreamHuffmanImpl(" + expected + ", section, dest);", "local native target boundary")
    require(block(new, "fn decodeLargeFourStreamHuffmanPortable(")[1].strip() == "return decodeLargeFourStreamHuffmanImpl(false, section, dest);", "portable old route")
    old_lookup, new_lookup = before[SOURCE_LOOKUP].decode(), after[SOURCE_LOOKUP].decode()
    require(block(old_lookup, "fn Table(") == block(new_lookup, "fn Table("), "incomplete lookup unchanged")
    default = block(new_lookup, "fn CompleteTable(")[1]
    packed = block(new_lookup, "fn PackedCompleteTable(")[1]
    compact = lambda s: re.sub(r"\s+", "", s)
    require(compact(default) == "returnCompleteTableWithEntry(max_bits,packedstruct(u16){symbol:u8,bit_count:u8,});", "default CompleteTable remains symbol-low/count-high")
    require(compact(packed) == "returnCompleteTableWithEntry(max_bits,packedstruct(u16){bit_count:u6,symbol:u8,padding:u2=0,});", "private packed6 table layout")
    old_body = block(old_lookup, "fn CompleteTable(")[1]
    entry = "pub const CompleteEntry = packed struct(u16) {\n            symbol: u8,\n            bit_count: u8,\n        };"
    require(old_body.count(entry) == 1 and block(new_lookup, "fn CompleteTableWithEntry(")[1]
            == old_body.replace(entry, "pub const CompleteEntry = EntryType;"), "table builder body changes only entry type")
    module = after[PIPELINE].decode()
    head = block(module, "fn reservoir(")[0]
    require(head.count("noalias") == (1 if variant == "noalias" else 0), "private reservoir noalias boundary")
    require("noalias" not in block(module, "fn five(")[0], "five input/output boundary permits aliasing")
    if variant == "fixed":
        fixed = after[FIXED].decode()
        require("pub const supported = builtin.os.tag == .linux and builtin.cpu.arch == .x86_64 and\n    std.Target.x86.featureSetHas(builtin.cpu.features, .bmi2);" in fixed, "fixed Linux x64 BMI2 support boundary")
        require("const decode_five = if (uses_fixed_registers) fixed_five.five else five;" in module
                and ".memory = true" in fixed and ".cc = true" in fixed, "fixed fallback and assembly clobbers")
        assembly = re.findall(r"^\s*\\\\ (.*)$", fixed, re.M)
        require(len(assembly) == 120 and not any(re.search(r"%%(?:rdi|rbp|rsp)\b", line) for line in assembly)
                and {op: sum(line.startswith(op + " ") for line in assembly)
                     for op in ("movq", "shrq", "movzwl", "shlxq", "shrl", "movb")}
                == {op: 20 for op in ("movq", "shrq", "movzwl", "shlxq", "shrl", "movb")},
                "fixed source has 120 instructions without RDI/RBP/RSP")
    return {"shared_source_body_unchanged": True, "generic_reservoir_unchanged": True,
            "generic_tail_body_unchanged": True, "common_preparation_bulk_only": True,
            "default_layout": "symbol:u8,bit_count:u8", "private_layout": "bit_count:u6,symbol:u8,padding:u2=0",
            "local_target": "Linux x86_64 BMI2" if variant == "fixed" else "x86_64",
            "unsupported_target_uses_old_route": True, "noalias_scope": "private lookup only" if variant == "noalias" else "none"}


def verify_epoch(files, expected, before):
    after = subset(files, "source-after/")
    require(set(after) == set(expected["after"]), "changed source snapshot inventory")
    originals = {name: before.get(name, b"") for name in after}
    require(apply_unified_patch(files["source.patch"], originals) == after, "source patch reconstruction")
    identities = document(files, "source-identity.json")
    require(isinstance(identities, dict) and len(identities) == expected["identity_count"], "whole-source identity count")
    for name, digest in identities.items():
        safe_name(name)
        require(isinstance(digest, str) and HASH.fullmatch(digest), "source identity digest")
    registry = document(files, "registry.json")
    require(registry["sources"] == expected["after"] and registry["source_identity_count"] == len(identities)
            and registry["source_identity_sha256"] == sha(files["source-identity.json"]) == expected["identity_sha256"], "whole-source/registry identity")
    for name, blob in after.items():
        require(sha(blob) == identities.get(name) == expected["after"][name], "changed source identity: " + name)
    require(sha(files["source.patch"]) == expected["patch_sha256"], "frozen patch identity")
    require(registry["base_revision"] == BASE_REVISION and registry["gate"] == CONFIG["gate"]
            and registry["final_source_frozen"] is True, "frozen revision and unchanged full gate")
    return after


def metrics(rows):
    return {"instructions": len(rows), "conditional_branches": sum(bool(re.search(r"\s+j(?!mp)[a-z]+\s", line)) for _, _, _, line in rows),
            "stack_references": sum(bool(re.search(r"\[(?:r|e)(?:sp|bp)[^]]*\]", line)) for _, _, _, line in rows),
            "word_loads": sum(op == "movzx" and "WORD PTR [" in args for _, op, args, _ in rows),
            "byte_stores": sum(op == "mov" and args.startswith("BYTE PTR [") for _, op, args, _ in rows),
            "calls": [line.strip() for _, op, _, line in rows if op == "call"],
            "rsp_subtractions": [line.strip() for _, op, args, line in rows if op == "sub" and args.startswith("rsp,")]}


def fixed_body(rows):
    actual = [(op, args.replace("+0x0]", "]")) for _, op, args, _ in rows]
    expected = []
    assignments = list(zip(("r8", "r9", "r10", "r11"), ("rax", "rcx", "rdx", "rsi"),
                           ("eax", "ecx", "edx", "esi"), ("al", "cl", "dl", "sil"), ("r12", "r13", "r14", "r15")))
    def load(bits, pending, word):
        return [("mov", pending + "," + bits), ("shr", pending + ",0x35"), ("movzx", word + ",WORD PTR [rbx+" + pending + "*2]")]
    for bits, pending, word, _, _ in assignments:
        expected.extend(load(bits, pending, word))
    for index in range(5):
        for bits, pending, word, byte, output in assignments:
            address = output + ("+" + hex(index) if index else "")
            expected.extend([("shlx", bits + "," + bits + "," + pending), ("shr", word + ",0x6"), ("mov", "BYTE PTR [" + address + "]," + byte)])
            if index < 4:
                expected.extend(load(bits, pending, word))
    require(actual == expected and len(actual) == 120, "exact fixed-register 120-instruction schedule and memory scope")
    return {"instructions": 120, "families": {"index_move": 20, "index_shr53": 20, "table_word_load": 20,
                                              "raw_count_shlx": 20, "symbol_shr6": 20, "symbol_store": 20},
            "stack_references": 0, "conditional_branches": 0, "calls": 0, "extra_input_reads": 0,
            "register_assignment": "bits r8-r11; outputs r12-r15; table rbx; pending rax/rcx/rdx/rsi"}


def verify_codegen(files, variant):
    metadata = document(files, "codegen.json")
    require(set(metadata) == {"scope", "baseline", "candidate", "global_pack6_diagnostic", "shared_source_if_retained"}
            and "no timing" in metadata["scope"], "static codegen scope and role inventory")
    require(metadata["shared_source_if_retained"]["present"] is False, "shared source is not probe codegen evidence")
    facts, rows_by_role = {}, {}
    for role, expected in CONFIG[variant]["roles"].items():
        recorded = metadata[role]
        require(recorded["probe_sha256"] == expected["probe_sha256"] and len(recorded["entries"]) == 1, role + " recorded probe identity")
        entry = recorded["entries"][0]
        frozen = expected["entries"][0]
        require(entry["symbol"] == frozen["symbol"] and entry["address"] == frozen["address"]
                and entry["asm"] == frozen["asm"] and entry["code"] == frozen["code"], role + " symbol binding")
        asm, code = files[entry["asm"]], files[entry["code"]]
        require(sha(asm) == entry["asm_sha256"] and sha(code) == entry["code_sha256"], role + " actual asm/code SHA256")
        rows, start = instructions(asm), int(entry["address"], 16)
        require(rows and rows[0][0] == start and all(start <= pc < start + len(code) for pc, _, _, _ in rows)
                and all(a[0] < b[0] for a, b in zip(rows, rows[1:])), role + " full instruction range")
        actual = metrics(rows)
        for key in ("instructions", "conditional_branches", "stack_references", "calls", "rsp_subtractions"):
            require(actual[key] == entry[key] == frozen[key], role + " extractor " + key)
        require(len(code) == entry["bytes"] == frozen["bytes"], role + " machine byte count")
        facts[role] = {"recorded_probe_sha256": recorded["probe_sha256"], "symbol": entry["symbol"], "bytes": len(code),
                       **{k: actual[k] for k in ("instructions", "conditional_branches", "stack_references", "calls", "rsp_subtractions")},
                       "asm_sha256": sha(asm), "code_sha256": sha(code)}
        rows_by_role[role] = rows
    loops, ranges = document(files, "loop-facts.json"), {}
    require(set(loops) == set(CONFIG[variant]["loops"]), "loop range inventory")
    whole = rows_by_role["candidate"]
    require(not any(op in {"lock", "xadd"} or "test_calls" in args or "test_five_batches" in args
                    for _, op, args, _ in whole), "no production hot test counter")
    pcs, start = {row[0] for row in whole}, int(metadata["candidate"]["entries"][0]["address"], 16)
    code = files[metadata["candidate"]["entries"][0]["code"]]
    for name, frozen in CONFIG[variant]["loops"].items():
        record = loops[name]
        lo, hi = int(record["start"], 16), int(record["end_exclusive"], 16)
        require(record["start"] == frozen["start"] and record["end_exclusive"] == frozen["end_exclusive"]
                and start <= lo < hi <= start + len(code) and lo in pcs and hi in pcs, name + " exact instruction boundaries")
        selected = [row for row in whole if lo <= row[0] < hi]
        actual = metrics(selected)
        for key in ("instructions", "conditional_branches", "stack_references", "word_loads", "byte_stores"):
            require(actual[key] == record[key] == frozen[key], name + " actual range " + key)
        require(actual["calls"] == [], name + " no calls")
        if name == "five":
            first = next(i for i, (_, op, args, _) in enumerate(selected) if op == "mov" and args.startswith("BYTE PTR ["))
            initial = metrics(selected[:first])["word_loads"]
            require(initial == record["initial_word_loads_before_first_store"] == 4, "four initial entries before first store")
        elif name == "eight":
            require(record["initial_word_loads_before_first_store"] is None, "eight vector-store scope")
        else:
            require(sum(op == "shlx" for _, op, _, _ in selected) == record["shlx"] == 20, "fixed twenty raw-count shifts")
        ranges[name] = {"start_inclusive": hex(lo), "end_exclusive": hex(hi), "machine_bytes": hi - lo,
                        "code_sha256": sha(code[lo - start:hi - start]),
                        **{k: actual[k] for k in ("instructions", "conditional_branches", "stack_references", "word_loads", "byte_stores")}}
        if name == "fixed_body":
            ranges[name]["schedule"] = fixed_body(selected)
    decision = document(files, "cg-decision.json")
    require(decision["schema"] == ("vort.zstd-huf-four-entry-cg-decision.v1" if variant == "plain" else "vort.zstd-huf-pipeline-cg-decision.v1")
            and decision["decision"] == "REJECT_NO_TIMING" and decision["advance_to_timing"] is False
            and decision["adopted"] is False and decision["loop_facts"] == loops, "decision binds actual loops and rejects timing")
    limits = CONFIG["gate"]["cg"]
    failed = {"whole_conditional_branches": {"actual": facts["candidate"]["conditional_branches"], "maximum": limits["whole_conditional_branches_max"]},
              "whole_stack_references": {"actual": facts["candidate"]["stack_references"], "maximum": limits["whole_stack_references_max"]},
              "five_stack_references": {"actual": ranges["five"]["stack_references"], "maximum": limits["five_stack_references_max"]},
              "eight_stack_references": {"actual": ranges["eight"]["stack_references"], "maximum": limits["eight_stack_references_max"]}}
    require(failed == decision["failed_limits"] and all(x["actual"] > x["maximum"] for x in failed.values()), "four unchanged failing CG limits")
    if variant != "plain":
        require(decision["incremental_control_built"] is False and decision["timing_windows"] == 0, "no timing control or windows")
    for role, expected in CONFIG[variant]["roles"].items():
        frozen = expected["entries"][0]
        require(facts[role]["asm_sha256"] == frozen["asm_sha256"] and facts[role]["code_sha256"] == frozen["code_sha256"], role + " frozen asm/code identity")
    return {"roles": facts, "ranges": ranges, "failed_cg_limits": failed, "cg_gate_passed": False}


def command(files, stage, target="test-zstd"):
    argv = document(files, stage + ".command.json")
    require(isinstance(argv, list) and all(isinstance(x, str) for x in argv)
            and argv[:5] == ["taskset", "-c", "6", "zig", "build"] and argv[-1] == target, "preserved command target: " + stage)
    mode = "ReleaseFast" if stage == "probe-build" else "ReleaseSafe"
    require("-Dtarget=x86_64-linux-gnu" in argv and "-Dcpu=skylake+pku+sgx" in argv and "-Doptimize=" + mode in argv
            and "-j1" in argv and "--summary" in argv and argv[argv.index("--summary") + 1] == "all", "matched command options")
    filters = {"contracts": "Zstandard complete Huffman entry layout", "reservoir-control": "persistent Huffman reservoir",
               "real-control": "zstd native decoder accepts", "source-control": "Zstd source Huffman", "inplace-control": "in-place and disjoint"}
    if stage in filters:
        require([x for x in argv if x.startswith("-Dzstd-test-filter=")] == ["-Dzstd-test-filter=" + filters[stage]], "exact stage filter")
    return argv


def verify_failures(files, before):
    facts = {}
    for number, name in enumerate(CONFIG["early"], 1):
        early = subset(files, name + "/")
        verify_epoch(early, CONFIG["early"][name], before)
        require(early["contracts.exit"].strip() == b"1" and document(early, "state.json")
                == {"stage": "contracts", "terminal": True, "exit": 1}, "early failure exit/state")
        require(document(early, "registry.json")["stages"] == [{"stage": "contracts", "exit": 1}] * number, "preserved early stage history")
        command(early, "contracts")
        log = early["contracts.log"].decode()
        if name == "initial-compiler-failure":
            require("Build Summary: 2/5 steps succeeded (1 failed)" in log and "2 compilation errors" in log
                    and "cannot represent integer value '64'" in log and "SourceReadFailed" in log, "two original compiler failures")
        else:
            require("Build Summary: 3/5 steps succeeded (1 failed); 20/21 tests passed (1 failed)" in log, "original fixture failure summary")
            require(early["direct.exit"].strip() == b"1" and "FAIL (InvalidBlockPlan)" in early["direct.log"].decode()
                    and "20 passed; 0 skipped; 1 failed." in early["direct.log"].decode(), "direct fixture failure receipt")
            argv = document(early, "direct.command.json")
            require(argv[:3] == ["taskset", "-c", "6"] and len(argv) == 4 and argv[-1].endswith("/vort-zstd-tests"), "preserved direct failure command")
        facts[name] = {"exit": 1, "patch_sha256": CONFIG["early"][name]["patch_sha256"],
                       "source_identity_sha256": CONFIG["early"][name]["identity_sha256"], "log_sha256": sha(early["contracts.log"])}
    return facts


def verify_validation(files, variant):
    stages = ("contracts", "reservoir-control", "real-control", "source-control", "probe-build") if variant == "plain" else ("contracts", "inplace-control", "probe-build")
    registry = document(files, "registry.json")
    history = ([{"stage": "contracts", "exit": 1}] * 2 if variant == "plain" else []) + [{"stage": x, "exit": 0} for x in stages]
    require(registry["stages"] == history, "complete ordered failure/final stage history")
    require(document(files, "state.json") == {"stage": "probe-build", "terminal": True, "exit": 0}, "terminal successful probe-build")
    verification = document(files, "final-verification.json")
    require(verification["schema"] == "vort.zstd-huf-pipeline-validation.v1" and verification["variant"] == variant
            and set(verification["stages"]) == set(stages) and verification["decision"] == "REJECT_NO_TIMING"
            and verification["adopted"] is False and verification["timing_windows"] == 0, "final verification scope")
    tests = {"contracts": 21, "reservoir-control": 12, "real-control": 39, "source-control": 14, "inplace-control": 13}
    facts = {}
    for stage in stages:
        require(files.get(stage + ".exit", b"").strip() == b"0", "final exit receipt: " + stage)
        target = "build-decode-compare" if stage == "probe-build" else "test-zstd"
        command(files, stage, target)
        log = files[stage + ".log"].decode()
        rows = re.findall(r"^Build Summary: (\d+)/(\d+) steps succeeded(?:; (\d+)/(\d+) tests passed)?\s*$", log, re.M)
        require(len(rows) == 1 and len(re.findall(r"^Build Summary:", log, re.M)) == 1, "one final successful summary")
        successful, total, passed, test_total = rows[0]
        expected = ("11", "") if stage == "probe-build" else ("5", str(tests[stage]))
        require((successful, passed) == expected and successful == total and passed == test_total
                and re.search(r"^" + re.escape(target) + r" success$", log, re.M), "final summary counts")
        receipt = {"exit": 0, "successful_steps": int(successful), "total_steps": int(total),
                   "tests_passed": int(passed) if passed else None, "tests_total": int(test_total) if test_total else None}
        require(verification["stages"][stage] == receipt, "final receipt/log binding")
        facts[stage] = {**receipt, "command_sha256": sha(files[stage + ".command.json"]), "log_sha256": sha(files[stage + ".log"])}
    return facts


def verify_reference(files):
    require(set(files) == set(CONFIG["reference"]), "reference static evidence inventory")
    for name, digest in CONFIG["reference"].items():
        require(sha(files[name]) == digest, "reference frozen identity: " + name)
    identity = document(files, "pinned.identity.json")
    require(identity["library_sha256"] == "ff67de9643e7cc0ce88265af3a6f4503c09ef107c094186980484751914ac9c8"
            and identity["scope"] == "static symbols/call targets only; no SAO dynamic call observation", "pinned static library scope")
    census = document(files, "copy8-census-corrected.json")
    analysis = census["analysis"]
    require(census["schema"] == "vort.zstd.short-distance-census.v1" and census["complete"] is True
            and analysis["scope"] == "sequence-shape profile only" and analysis["output_writes"] is False
            and analysis["production_executor_hits_measured"] is False and analysis["dynamic_timing"] is False
            and analysis["timing_eligible"] is False and files["copy8-census-corrected.exit"].strip() == b"0", "sequence-shape census has no dynamic executor or timing evidence")
    audit = files["audit.txt"].decode()
    require("not dynamic SAO execution" in audit and "no production executor hit or timing measured" in audit, "audit excludes dynamic claims")
    return {"files_verified": len(files), "pinned_library_sha256": identity["library_sha256"], "scope": identity["scope"],
            "sequence_shape_scope": analysis["scope"], "production_executor_hits_measured": False,
            "dynamic_timing": False, "production_copy_calls_verified": False, "sao_dynamic_asm_verified": False,
            "full_census_matrix_replayed": False}


def verify(blobs):
    members = check_inventory(blobs)
    require(members == 181 and len(blobs) == 182, "final archive member count")
    require({name.split("/", 1)[0] for name in blobs if name != MANIFEST}
            == {*VARIANTS, "reference", "source-audit", "fixed-source-audit"}, "six archive evidence prefixes")
    for name in blobs:
        if name.endswith(".json"):
            reject_claims(document(blobs, name))
    sources, codegen, validation, failures = {}, {}, {}, {}
    after_by_variant = {}
    for variant in VARIANTS:
        files = subset(blobs, variant + "/")
        before = subset(files, "source-before/")
        require(set(before) == set(CONFIG[variant]["before"]), "source preimage inventory")
        for name, digest in CONFIG[variant]["before"].items():
            require(sha(before[name]) == digest, "source preimage identity")
        # Check semantic boundaries before identity pins for resealed negatives.
        scope = scope_boundaries(before, subset(files, "source-after/"), variant)
        after = verify_epoch(files, CONFIG[variant], before)
        after_by_variant[variant] = after
        sources[variant] = {"changed_files": sorted(after), "changed_source_count": len(after), "patch_reconstructed": True,
                            "patch_sha256": CONFIG[variant]["patch_sha256"], "source_identity_count": CONFIG[variant]["identity_count"],
                            "source_identity_sha256": CONFIG[variant]["identity_sha256"], "boundaries": scope}
        codegen[variant] = verify_codegen(files, variant)
        validation[variant] = verify_validation(files, variant)
        if variant == "plain":
            failures = verify_failures(files, before)
    plain, noalias, fixed = (after_by_variant[x] for x in VARIANTS)
    require(set(plain) == set(noalias) and all(plain[n] == noalias[n] for n in plain if n != PIPELINE), "A/B all other changed source bytes equal")
    require(plain[PIPELINE].count(b"    lookup: *const Lookup,\n") == 2
            and noalias[PIPELINE] == plain[PIPELINE].replace(b"    lookup: *const Lookup,\n", b"    noalias lookup: *const Lookup,\n", 1), "A/B exactly one private lookup keyword delta")
    require(blobs["noalias/pre-keyword-module.zig"] == plain[PIPELINE], "noalias preserved pre-keyword module")
    require(blobs["plain/candidate-0.code"] == blobs["noalias/candidate-0.code"], "A/B complete raw kernel code equality")
    require(block(plain[PIPELINE].decode(), "if (width <= 7)")[1] == block(fixed[PIPELINE].decode(), "if (width <= 7)")[1], "fixed eight-body source unchanged")
    return {"schema": "vort.zstd-huf-four-entry-cg-replay.v1", "complete_replay": True, "raw_members_verified": members,
            "sources": sources, "codegen": codegen, "validation": validation, "early_plain_failures": failures,
            "plain_noalias_raw_kernel_equal": True, "plain_noalias_delta": "one private reservoir lookup noalias keyword",
            "reference": verify_reference(subset(blobs, "reference/")), "predeclared_gate": CONFIG["gate"],
            "decision": "REJECT_NO_TIMING", "advance_to_timing": False, "adopted": False, "timing_started": False,
            "incremental_control_built": False, "current_full144_completed": False, "full_gate_completed": False,
            "performance_claim": "none", "source_or_probe_executions": 0, "build_executions": 0,
            "decode_executions": 0, "perf_executions": 0, "timing_executions": 0}


def reject_claims(value):
    if isinstance(value, dict):
        for key, item in value.items():
            if key in CLAIMS:
                require(item is False, "unsubstantiated timing/adoption/full-gate claim: " + key)
            if key in {"performance_claim", "timing_claim"}:
                require(item == "none", "unsubstantiated performance claim")
            reject_claims(item)
    elif isinstance(value, list):
        for item in value:
            reject_claims(item)


def check_result(result, published):
    require(result == published, "published replay result differs")


def reseal(blobs):
    blobs[MANIFEST] = json.dumps({name: sha(blob) for name, blob in sorted(blobs.items())
                                 if name != MANIFEST}, sort_keys=True).encode()


def change_json(blobs, name, mutate):
    value = document(blobs, name)
    mutate(value)
    blobs[name] = json.dumps(value, sort_keys=True).encode()


def negative_tests(blobs, result):
    cases = []
    def json_case(label, path, mutate):
        altered = dict(blobs)
        change_json(altered, path, mutate)
        reseal(altered)
        cases.append((label, lambda: verify(altered)))
    def byte_case(label, path, mutate, variant=None, kind=None):
        altered = dict(blobs)
        altered[path] = mutate(altered[path])
        if kind:
            change_json(altered, variant + "/codegen.json", lambda v: v["candidate"]["entries"][0].update({kind + "_sha256": sha(altered[path])}))
        reseal(altered)
        cases.append((label, lambda: verify(altered)))
    byte_case("default-layout-changed", "plain/source-after/" + SOURCE_LOOKUP, lambda b: b.replace(b"symbol: u8,\n        bit_count: u8,", b"bit_count: u8,\n        symbol: u8,", 1))
    byte_case("shared-source-boundary", "plain/source-after/" + SOURCE_ROOT, lambda b: b.replace(b"const SourceHuffmanCodec = struct {", b"const SourceHuffmanCodec = struct {\n    const changed = true;", 1))
    byte_case("fixed-unsupported-route", "fixed/source-after/" + FIXED, lambda b: b.replace(b"builtin.os.tag == .linux", b"builtin.os.tag == .windows", 1))
    byte_case("noalias-output-boundary", "noalias/source-after/" + PIPELINE, lambda b: b.replace(b"    dest: []u8,", b"    noalias dest: []u8,", 1))
    byte_case("patch-hunk-boundary", "plain/source.patch", lambda b: b.replace(b"@@ -2044,6 +2044,8 @@", b"@@ -2045,6 +2044,8 @@", 1))
    byte_case("missing-final-exit", "fixed/contracts.exit", lambda b: b"")
    byte_case("failed-final-summary", "plain/contracts.log", lambda b: b.replace(b"21/21 tests passed", b"20/21 tests passed"))
    json_case("dropped-early-stage-history", "plain/registry.json", lambda v: v.update(stages=v["stages"][2:]))
    byte_case("early-failure-exit-forged", "plain/initial-compiler-failure/contracts.exit", lambda b: b"0\n")
    byte_case("early-fixture-error-forged", "plain/initial-runtime-fixture-failure/direct.log", lambda b: b.replace(b"InvalidBlockPlan", b"CorruptFrame"))
    json_case("fixed-body-range", "fixed/loop-facts.json", lambda v: v["fixed_body"].update(end_exclusive="0x12b2d39"))
    json_case("five-stack-count", "noalias/loop-facts.json", lambda v: v["five"].update(stack_references=11))
    byte_case("fixed-register-input-read", "fixed/candidate-0.asm", lambda b: b.replace(b"movzx  eax,WORD PTR [rbx+rax*2]", b"movzx  eax,WORD PTR [r8+rax*2]", 1), "fixed", "asm")
    byte_case("fixed-register-count-order", "fixed/candidate-0.asm", lambda b: b.replace(b"shlx   r8,r8,rax", b"shlx   r8,r8,rcx", 1), "fixed", "asm")
    byte_case("A-B-code-byte", "noalias/candidate-0.code", lambda b: bytes([b[0] ^ 1]) + b[1:], "noalias", "code")
    json_case("relaxed-whole-stack-gate", "plain/registry.json", lambda v: v["gate"]["cg"].update(whole_stack_references_max=99))
    json_case("relaxed-failed-limit", "fixed/cg-decision.json", lambda v: v["failed_limits"]["five_stack_references"].update(maximum=25))
    json_case("timing-claim", "fixed/cg-decision.json", lambda v: v.update(advance_to_timing=True))
    json_case("adoption-claim", "noalias/cg-decision.json", lambda v: v.update(adopted=True))
    json_case("production-executor-claim", "reference/copy8-census-corrected.json", lambda v: v["analysis"].update(production_executor_hits_measured=True))
    json_case("dynamic-SAO-reference-claim", "reference/pinned.identity.json", lambda v: v.update(scope="SAO actual dynamic ASM"))
    published = copy.deepcopy(result)
    published["current_full144_completed"] = True
    cases.append(("published-full144-claim", lambda: check_result(result, published)))
    rejected = []
    for label, run in cases:
        try:
            run()
        except (ValueError, KeyError, TypeError, IndexError, StopIteration) as error:
            rejected.append({"case": label, "rejected": True, "reason": str(error)})
        else:
            raise ValueError("negative semantic mutation accepted: " + label)
    require(len(rejected) >= 12, "negative semantic mutation count")
    return {"all_rejected": True, "semantic_mutations": len(rejected), "cases": rejected}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT, help="directory containing raw.tar.xz and SHA256SUMS")
    parser.add_argument("--check", type=Path, help="compare the complete deterministic result with this JSON file")
    parser.add_argument("--negative-tests", action="store_true", help="also reject resealed semantic mutations in memory")
    args = parser.parse_args()
    os.sched_setaffinity(0, {0})
    blobs = load(args.root)
    result = verify(blobs)
    output = {"result": result, "negative_tests": negative_tests(blobs, result)} if args.negative_tests else result
    if args.check:
        check_result(output, parse_json(args.check.read_bytes()))
    print(json.dumps(output, indent=2, sort_keys=True))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, TypeError, IndexError, OSError, tarfile.TarError) as error:
        print("replay rejected: " + str(error), file=sys.stderr)
        sys.exit(1)
