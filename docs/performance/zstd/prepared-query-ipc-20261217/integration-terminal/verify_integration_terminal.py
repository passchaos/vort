#!/usr/bin/env python3
"""Verify frozen Boltha integration89884 and unchanged Vort44553 originals."""

import argparse
import gzip
import hashlib
import json
from pathlib import Path
import runpy
import subprocess


EXPECTED = {
    "boltha-full-launch-identity.json": (901, "7b566ab2a24799c247f86affe5a3e8997a501ddd6b627771d982b51875c211dc"),
    "boltha-full-launch-tool-receipt.json": (131, "9148bf7dda0ebfd9c77800f4f33c661b803fede329ad9197805ce82a14d839f7"),
    "boltha-full-terminal-tool-receipt.json": (126, "48ed24bd46b1f0c0c1e74fe9ae557b81b2bc8d19009ef9f212ff4fed8092cb9a"),
    "boltha-full-final-verification.json": (1114, "5b665a4b7671474940ed2afbd6e3ce229b2a5f8d25188c34e0bd111fbb825cd0"),
}
VORT = "913052793beb696fbdbc539386a66a06793530fd"
BOLTHA = "a34b7fbd62d87edf59502b87fd34b5e247c72f71"
CORE = "453f25690f33ca4abd3d35bb0917703c22bff790"
VORT_CANONICAL_SHA = "b7368aada2ed315d68493919e2f6eaf337b34f7b1275e67c19cccd5514ae4fa3"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def fixed_git(vort_repo, boltha_repo, source_bytes):
    def git(repo, *args):
        return subprocess.check_output(["git", *args], cwd=repo)
    require(git(vort_repo, "rev-parse", VORT + "^").decode().strip()
            == "e4b4524fdfa7f1a0bf66a63d497d95f6e863ade9", "fixed integrated Vort parent")
    for path, data in source_bytes.items():
        require(git(vort_repo, "show", VORT + ":" + path) == data, "fixed integrated timed source: " + path)
    require(not git(boltha_repo, "diff", "--name-only", CORE, BOLTHA, "--",
                    "src", "build.zig", "build.zig.zon"), "fixed Boltha453/A34 build inputs")
    zon = git(boltha_repo, "show", BOLTHA + ":build.zig.zon").decode()
    require('.vort = .{ .path = "../vort" }' in zon, "actual fixed ../vort dependency")
    return {"vort_source": VORT, "boltha_source": BOLTHA, "boltha_core": CORE,
            "build_inputs_equal": True, "dependency_path": "../vort",
            "scope": "fixed objects only; no current HEAD or future-main constraint"}


def verify_integration_terminal(bundle: Path, state: dict, source_bytes: dict,
                                vort_repo=None, boltha_repo=None) -> dict:
    """Reusable in either repository; all original tools are parsed as data."""
    bundle = Path(bundle).resolve()
    originals = {}
    for name, (count, expected) in EXPECTED.items():
        data = (bundle / name).read_bytes()
        require(len(data) == count and digest(data) == expected, "unchanged integration original: " + name)
        originals[name] = json.loads(data)
    launch = originals["boltha-full-launch-identity.json"]
    tool = originals["boltha-full-launch-tool-receipt.json"]
    terminal = originals["boltha-full-terminal-tool-receipt.json"]
    final = originals["boltha-full-final-verification.json"]
    require(tool["session_id"] == state["session_id"] == final["session_id"] == 89884
            and tool["chunk_id"] == state["launch_chunk"] == "4b8804"
            and "exit_code" not in tool, "actual background integration launch")
    require(terminal["chunk_id"] == final["terminal_chunk"] == state["terminal_chunk"] == "618f84"
            and terminal["exit_code"] == final["exit_code"] == state["exit_code"] == 0
            and "session_id" not in terminal, "actual closed terminal without invented session")
    require(final["status"] == "completed" and state["status"] == "INTEGRATION_COMPLETED", "completed integration state")
    require(launch["launched_after_successful_ff"] is True
            and final["launched_after_successful_ff"] is True, "recorded launch after successful FF")
    require(launch["vort_integrated_source_HEAD"] == final["vort_integrated_source_HEAD"]
            == state["integrated_vort_source_commit"] == VORT, "fixed integrated source913")
    require(launch["boltha_source_HEAD"] == final["boltha_source_HEAD"] == state["boltha_source_commit"] == BOLTHA
            and state["boltha_core_source_commit"] == CORE, "fixed Boltha source/core")
    hashes = {path: digest(data) for path, data in source_bytes.items()}
    require(len(hashes) == 3 and hashes == launch["source_sha256"] == final["source_sha256"]
            == state["source_sha256"], "three timed integrated source hashes")
    require(launch["dependency_path"] == state["dependency_path"] == "../vort", "recorded dependency path")
    require(state["recorded_at_utc"] == final["recorded_at_utc"], "actual final recorded time")
    for key, name in (("launch_identity", "boltha-full-launch-identity.json"),
                      ("launch_tool_receipt", "boltha-full-launch-tool-receipt.json"),
                      ("terminal_receipt", "boltha-full-terminal-tool-receipt.json"),
                      ("final_verification_receipt", "boltha-full-final-verification.json")):
        require(state[key] == "integration-terminal/" + name, "original integration state path")
    require(state["log"] == "integration-terminal/boltha-full-integrated.log.gz", "original Root gzip path")
    stored = (bundle / "boltha-full-integrated.log.gz").read_bytes()
    require(len(stored) == 1975 and digest(stored)
            == "7a09e9537ac5115a96338555c1b356a7c4d6f49d34b178e0170064276b36d27b", "Root original integration gzip")
    require(stored[:3] == b"\x1f\x8b\x08" and stored[3] == 0
            and stored[4:8] == b"\0\0\0\0", "Root gzip timestamp/empty filename")
    raw = gzip.decompress(stored)
    require(len(raw) == 37409 and digest(raw)
            == "83307d7e6f384224d8b7e78926ea0bfa8b17d94d59d2b728e3914b33c81c5eb1", "exact original integration plaintext")
    require(final["log"] == {"bytes": len(raw), "sha256": digest(raw), "gzip_bytes": len(stored),
            "gzip_sha256": digest(stored)}, "actual final integration log binding")
    summary = "Build Summary: 215/215 steps succeeded; 17964/17964 tests passed"
    require(final["build_summary"] == summary and summary in raw.decode(), "actual integration full summary")
    gate_path = bundle.parent / state["vort_gate_state"]
    gate_bytes = gate_path.read_bytes()
    require(digest(gate_bytes) == VORT_CANONICAL_SHA, "Vort44553 canonical unchanged")
    gate = json.loads(gate_bytes)
    require(gate["session_id"] == launch["vort_full_gate_session"] == final["vort_full_gate_session"]
            == state["vort_gate_session"] == 44553
            and gate["exit_code"] == launch["vort_full_gate_exit_code"] == final["vort_full_gate_exit_code"] == 0,
            "actual already completed Vort44553 dependency")
    gate_helper = runpy.run_path(str(bundle.parent / "gate-terminal/verify_gate_terminal.py"),
                                run_name="unchanged_vort_gate_helper")
    vort_gate = gate_helper["verify_gate_terminal"](bundle.parent / "gate-terminal", gate, source_bytes)
    if vort_repo is None or boltha_repo is None:
        projects = [ancestor for ancestor in bundle.parents
                    if (ancestor / "vort/.git").exists() and (ancestor / "boltha/.git").exists()]
        require(bool(projects), "supply fixed Git repository paths")
        vort_repo = vort_repo or projects[0] / "vort"
        boltha_repo = boltha_repo or projects[0] / "boltha"
    source = fixed_git(vort_repo, boltha_repo, source_bytes)
    return {"status": "pass", "session_id": 89884, "launch_chunk": "4b8804", "terminal_chunk": "618f84",
            "exit_code": 0, "build_summary": summary, "source_files": 3, "launched_after_successful_ff": True,
            "direct_terminal_has_session_field": False, "original_log_bytes": len(raw),
            "original_log_sha256": digest(raw), "stored_gzip_bytes": len(stored),
            "stored_gzip_sha256": digest(stored), "vort_gate": vort_gate, "fixed_source": source,
            "scope": "frozen integration89884 plus unchanged44553; no process or gate operation"}


def main():
    bundle = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--state", type=Path)
    parser.add_argument("--source-root", type=Path)
    args = parser.parse_args()
    state = json.loads((args.state or bundle.parent / "integration-state.json").read_bytes())
    root = args.source_root or bundle.parent / "raw/final-source"
    source = {path: (root / path).read_bytes() for path in state["source_sha256"]}
    print(json.dumps(verify_integration_terminal(bundle, state, source), indent=2))


if __name__ == "__main__":
    main()
