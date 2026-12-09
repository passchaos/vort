"""Check the command-rewrite evidence without running a benchmark."""
import gzip
import json
import math
from pathlib import Path
import statistics


ROOT = Path(__file__).resolve().parent
ROWS = json.loads(gzip.decompress((ROOT / "rows.json.gz").read_bytes()))
MANIFEST = json.loads((ROOT / "manifest.json").read_text())
SUMMARY = json.loads((ROOT / "summary.json").read_text())
BIT_FIELDS = ("framing_bits", "tree_header_bits", "command_bits", "literal_bits", "distance_bits")
SEMANTIC_FIELDS = ("literals", "copies", "copied_bytes", "copy_len_2", "copy_len_3", "dictionary_copies", "dictionary_bytes")


def check_stats(stats, encoded_bytes, input_bytes):
    assert sum(stats[field] for field in BIT_FIELDS) == 8 * encoded_bytes
    assert stats["literals"] + stats["copied_bytes"] + stats["dictionary_bytes"] == input_bytes
    assert stats["copy_len_2"] + stats["copy_len_3"] <= stats["copies"]
    assert 0 <= stats["npostfix"] <= 3
    assert 0 <= stats["ndirect"] <= 15 << stats["npostfix"]


assert len(ROWS) == 72
keys = {(row["name"], row["size"], row["quality"]) for row in ROWS}
names = {row["name"] for row in ROWS}
assert len(names) == 12
assert keys == {(name, size, quality) for name in names for size in (4096, 16384, 65536) for quality in (10, 11)}
verified_wires = 0
for row in ROWS:
    assert "error" not in row
    report = row["report"]
    assert report["schema"] == "vort.brotli.command-rewrite.v1"
    assert report["semantic_commands_verified"]
    assert report["input_sha256"] == row["input_sha256"]
    assert report["reference_sha256"] == row["reference_sha256"]
    assert report["input_bytes"] == row["size"]
    assert report["quality"] == row["quality"]
    assert row["reference_version"] == "1.2.0"
    assert row["historical_reference_version"] == "1.0.9"
    assert report["normal_bytes"] == row["normal_bytes"] == row["historical_vort_bytes"]
    assert report["reference_bytes"] == row["reference_bytes"] == row["historical_reference_bytes"]
    provenance = report["provenance"]
    assert provenance["executable_sha256"] in MANIFEST["measured_executables"]
    assert provenance["optimize"] == "ReleaseFast"
    assert provenance["zig_version"] == "0.16.0"
    assert provenance["target_cpu"] == "skylake+pku+sgx"
    assert provenance["cpu_affinity"] == "15"
    for key, size_key in (("reference", "reference_bytes"), ("normal", "normal_bytes"), ("rewritten", "rewritten_bytes")):
        check_stats(report[key], report[size_key], row["size"])
    assert report["reference_commands"] == report["rewritten_commands"]
    for field in SEMANTIC_FIELDS:
        assert report["reference"][field] == report["rewritten"][field]
    variants = [report["remodeled_reference_blocks"], *report["fixed_reference_context"], *report["fixed_reference_joint"]]
    for variant in variants:
        if variant is None:
            continue
        check_stats(variant["stats"], variant["bytes"], row["size"])
        for field in SEMANTIC_FIELDS:
            assert variant["stats"][field] == report["reference"][field]
    verified = row["reference_verified_wires"]
    assert len(verified) == 1 + sum(variant is not None for variant in variants)
    assert verified[0]["sha256"] == report["rewritten_sha256"]
    assert verified[0]["bytes"] == report["rewritten_bytes"]
    assert len({wire["path"] for wire in verified}) == len(verified)
    assert sorted(wire["bytes"] for wire in verified) == sorted([report["rewritten_bytes"], *(variant["bytes"] for variant in variants if variant is not None)])
    verified_wires += len(verified)

assert verified_wires == SUMMARY["independent_reference_decodes"] == 357
for quality in (10, 11):
    group = [row for row in ROWS if row["quality"] == quality]
    measured = math.exp(statistics.mean(math.log(row["normal_bytes"] / row["reference_bytes"]) for row in group))
    assert math.isclose(measured, SUMMARY["quality_ratios"][str(quality)], rel_tol=1e-12)
print("Verified 72 rows, exact bit/semantic accounting, 357 reference-decode records, and size ratios.")
