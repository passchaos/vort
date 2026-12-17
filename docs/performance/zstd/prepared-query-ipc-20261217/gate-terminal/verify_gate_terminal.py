#!/usr/bin/env python3
"""Verify frozen new Vort gate44553 files; no gate command is executed."""

import argparse
import gzip
import hashlib
import json
from pathlib import Path


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def verify_gate_terminal(bundle: Path, canonical: dict, source_bytes: dict) -> dict:
    """Reusable by either repository with its canonical and saved source bytes."""
    bundle = Path(bundle).resolve()
    direct_bytes = (bundle / "full-gate-terminal-tool-receipt.json").read_bytes()
    final_bytes = (bundle / "full-gate-final-verification.json").read_bytes()
    stored = (bundle / "vort-full-gate.log.gz").read_bytes()
    require(len(direct_bytes) == 126 and digest(direct_bytes)
            == "7ce25c9addcf71afa03718f1540d3b5b548b89c7bcefe51cec9ba68a32dc543e", "unchanged actual closed-tool result")
    require(len(final_bytes) == 1088 and digest(final_bytes)
            == "bccaf0ce23880407a6f1ce1f013c87a526b87308f156b1d3a6379e075c7487e2", "unchanged actual final metadata")
    direct = json.loads(direct_bytes)
    final = json.loads(final_bytes)
    require(direct["chunk_id"] == final["terminal_chunk"] == canonical["terminal_chunk"] == "b18ceb"
            and direct["exit_code"] == final["exit_code"] == canonical["exit_code"] == 0, "actual terminal identity")
    require("session_id" not in direct and "session" not in direct, "direct original has no invented session")
    require(final["status"] == "completed" and canonical["status"] == "FULL_GATE_COMPLETED"
            and final["session_id"] == canonical["session_id"] == 44553
            and canonical["decision"] == "ACCEPT_CANDIDATE", "new completed gate44553")
    require(canonical["terminal_receipt"] == "gate-terminal/full-gate-terminal-tool-receipt.json"
            and canonical["final_verification_receipt"] == "gate-terminal/full-gate-final-verification.json"
            and canonical["log"] == "gate-terminal/vort-full-gate.log.gz", "original terminal paths")
    require(canonical["recorded_at_utc"] == final["recorded_at_utc"], "actual recorded time, not invented end time")
    launch = json.loads((bundle.parent / canonical["launch_identity"]).read_bytes())
    tool = json.loads((bundle.parent / canonical["launch_tool_receipt"]).read_bytes())
    require(tool["session_id"] == 44553 and tool["chunk_id"] == canonical["start_tool_chunk"] == "5f4cb9"
            and "exit_code" not in tool, "unchanged original background launch")
    require(final["source_commit"] == launch["source_commit"] == canonical["candidate_source_commit"]
            == "913052793beb696fbdbc539386a66a06793530fd", "fixed gated candidate")
    require(final["parent_commit"] == launch["parent_commit"] == canonical["candidate_parent_revision"]
            == "e4b4524fdfa7f1a0bf66a63d497d95f6e863ade9", "actual gated parent")
    hashes = {path: digest(data) for path, data in source_bytes.items()}
    require(len(hashes) == 3 and hashes == final["source_sha256"]
            == launch["source_sha256"] == canonical["source_sha256"], "three saved timed source identities")
    require(final["worktree_clean"] is True and final["source_matches_timed"] is True, "actual final source check")
    require(len(stored) == 20353 and digest(stored)
            == "ffa13a6e84424abb7a5112dd90a31483917f9c3b0bf28a6ecd790621fe13b3e1", "Root original gzip bytes")
    require(stored[:3] == b"\x1f\x8b\x08" and stored[3] == 0
            and stored[4:8] == b"\0\0\0\0", "Root gzip timestamp/empty filename")
    raw = gzip.decompress(stored)
    require(len(raw) == 266518 and digest(raw)
            == "63164682da3566f1e110514a3cb56e3531bb639fe7ad43b4354984fd1decadff", "original plaintext recovered exactly")
    require(final["log"] == {"bytes": len(raw), "sha256": digest(raw),
            "gzip_bytes": len(stored), "gzip_sha256": digest(stored)}, "actual final log binding")
    summary = "Build Summary: 573/573 steps succeeded; 6547/6549 tests passed (2 skipped)"
    require(final["build_summary"] == summary and summary in raw.decode(), "actual completed summary")
    require(final["old33837_used_as_new_gate"] is False
            and canonical["superseded_gate_is_candidate_evidence"] is False, "old gate is not new proof")
    return {"status": "pass", "session_id": 44553, "terminal_chunk": "b18ceb", "exit_code": 0,
            "source_files": 3, "build_summary": summary, "original_log_bytes": len(raw),
            "original_log_sha256": digest(raw), "stored_gzip_bytes": len(stored),
            "stored_gzip_sha256": digest(stored), "direct_has_session_field": False,
            "scope": "static new Vort gate only; no new Boltha integration gate asserted"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--canonical", type=Path)
    parser.add_argument("--source-root", type=Path)
    args = parser.parse_args()
    bundle = Path(__file__).resolve().parent
    canonical_path = args.canonical or bundle.parent / "gate-state.json"
    canonical = json.loads(canonical_path.read_bytes())
    source_root = args.source_root or bundle.parent / "raw/final-source"
    source = {path: (source_root / path).read_bytes() for path in canonical["source_sha256"]}
    print(json.dumps(verify_gate_terminal(bundle, canonical, source), indent=2))


if __name__ == "__main__":
    main()
