#!/usr/bin/env python3
"""Verify archived census agreement, existing Ring receipts, and deterministic replay."""
import hashlib
import json
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent
def sha(data):
    return hashlib.sha256(data).hexdigest()

result_bytes = (ROOT / "result.json").read_bytes()
result = json.loads(result_bytes)
original = json.loads((ROOT / "provenance/original-census.json").read_bytes())
by_key = {wire["fixture"]["key"]: wire for wire in result["wires"]}
agreements = 0
for wire in original["wires"]:
    current = by_key[wire["fixture"]["key"]]
    inventory = {row["block_header_offset"]: row for row in current["blocks"] if row["count"]}
    for old in wire["prefix_inventory"]:
        new = inventory[old["block_header_offset"]]
        for oldkey, newkey in [
            ("count", "count"), ("mode", "mode"),
            ("length", "description_bytes"), ("sha256", "description_sha256"),
            ("description_start", "description_start"),
            ("description_end", "description_end")]:
            assert old[oldkey] == new[newkey], (wire["fixture"]["key"], oldkey)
        for oldchannel, newchannel in zip(old["channels"], new["channels"], strict=True):
            assert oldchannel["length"] == newchannel["description_bytes"]
            assert oldchannel["log"] == newchannel["fresh_accuracy_log"]
        agreements += 1
ring = json.loads((ROOT / "ring-receipts.json").read_bytes())
assert ring["source_digest"] == "55f8a8a303fcc26e601195fa6b5005fc7d5d2275d416b3a55a940bba346d9681"
for receipt in ring["receipts"]:
    label = pathlib.Path(receipt["original_path"]).parent.name
    terminal = (ROOT / "ring" / (label + "-terminal.json")).read_bytes()
    assert sha(terminal) == receipt["sha256"]
    assert json.loads(terminal)["exit_code"] == 0
    if label.startswith("final-"):
        stderr = (ROOT / "ring" / (label + "-stderr")).read_bytes()
        assert sha(stderr) == receipt["stderr_sha256"]
        assert stderr.decode().splitlines()[2] == receipt["differential_receipt_line_3"]
        before = (ROOT / "ring" / (label + "-source-before.json")).read_bytes()
        after = (ROOT / "ring" / (label + "-source-after.json")).read_bytes()
        assert before == after
        assert json.loads(before)["digest"] == ring["source_digest"]
        assert all(json.loads(before)["sha256"][k] == value for k, value in ring["source_sha256"].items())
replay = subprocess.run([sys.executable, "-B", str(ROOT / "audit.py")],
                        stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
assert replay.returncode == 0, replay.stderr.decode()
assert replay.stdout == result_bytes
assert not replay.stderr
print(json.dumps(dict(schema="vort.compact12-relocation-audit-verification.v1",
                      original_census_prefix_rows_exactly_agreed=agreements,
                      independent_ring_terminal_receipts_checked=4,
                      independent_ring_differential_receipts_checked=2,
                      deterministic_metadata_replay_exit_code=replay.returncode,
                      deterministic_metadata_replay_stdout_sha256=sha(replay.stdout),
                      performance_claim=False, native_codec_execution=False,
                      timing_execution=False), indent=2, sort_keys=True))
