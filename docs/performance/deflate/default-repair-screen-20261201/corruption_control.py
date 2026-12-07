#!/usr/bin/env python3
"""Data-only targeted raw-ns corruption control; never edits package or original files."""
import sys
sys.dont_write_bytecode = True
import copy
import json
from pathlib import Path
from contracts import EPOCH
from package_data import EvidenceError, Package, digest, need
from verify import verify


def run(package):
    mutant = copy.copy(package)
    mutant.manifest = copy.deepcopy(package.manifest)
    mutant.payloads = dict(package.payloads)
    path = EPOCH + "/diagnostic/run-manifest.json"
    raw = mutant.json(path)
    raw["pairs"][0]["processes"]["candidate"]["ns"] += 1
    payload = (json.dumps(raw, indent=2, sort_keys=True) + "\n").encode()
    entry = mutant.manifest["artifacts"][path]
    # Deliberately rebind the transfer inventory to bypass its checksum layer.
    # The original saved child JSON remains unchanged; the semantic check must fail.
    entry.update({"bytes": len(payload), "sha256": digest(payload)})
    mutant.payloads[entry["member"]] = payload
    try:
        verify(mutant)
    except EvidenceError as error:
        need(str(error) == "pair/raw ns mismatch", "corruption rejected by an unexpected layer: " + str(error))
        return {"passed": True, "control": "first-pair candidate cached ns +1; transfer SHA rebound",
                "expected_rejection": "pair/raw ns mismatch", "actual_rejection": str(error),
                "package_or_original_file_edited": False, "codec_or_timing_executed": False}
    raise EvidenceError("targeted raw-ns corruption was accepted")


if __name__ == "__main__":
    print(json.dumps(run(Package(Path(__file__).resolve().parent)), indent=2, sort_keys=True))
