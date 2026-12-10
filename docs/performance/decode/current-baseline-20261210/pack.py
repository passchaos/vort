#!/usr/bin/env python3
"""Package the complete frozen 7aea36c matrix without probe binaries or fixtures."""
import argparse
import io
import json
from pathlib import Path
import subprocess
import sys
import tarfile

import verify


def write(path, data):
    temporary = path.with_suffix(path.suffix + ".tmp")
    temporary.write_bytes(data)
    temporary.replace(path)


def archive_files(path, files):
    temporary = path.with_suffix(".xz.tmp")
    with tarfile.open(temporary, "w:xz", preset=6, format=tarfile.PAX_FORMAT) as archive:
        for name, data in sorted(files.items()):
            info = tarfile.TarInfo(name)
            info.size, info.mode, info.mtime = len(data), 0o644, 0
            archive.addfile(info, io.BytesIO(data))
    temporary.replace(path)


def diagnostic_files(root):
    files = {}
    for directory in ("coverage", "scope-coverage"):
        for path in sorted((root / directory).iterdir()):
            verify.require(path.is_file() and not path.is_symlink(), "Unexpected diagnostic member type")
            files[directory + "/" + path.name] = path.read_bytes()
    files["scope-source.json"] = (root / "scope-source.json").read_bytes()
    source = json.loads(files["scope-source.json"])
    for name, digest in source["files"].items():
        content = (root / "tree" / name).read_bytes()
        verify.require(verify.sha_bytes(content) == digest, "Diagnostic source snapshot changed: " + name)
        files["sources/" + name] = content
    probes = {"scope": root / "scope-probe",
              "legacy": root / "tree/.zig-cache/o/a3e93f2d521668cdd72157f4a73ad6bf/vort-br-literal-pair-probe"}
    for label, path in probes.items():
        files[label + "-probe.identity.json"] = verify.json_bytes({"path": str(path), **verify.identity(path)})
    files["provenance.json"] = verify.json_bytes({
        "legacy_source_status": "recorded-base-and-hash-bound-executable; exact modified source unavailable",
        "scope_source_status": "recorded-base-plus-hash-bound-ten-file-overlay",
        "scope_probe_path": str(probes["scope"]), "legacy_probe_path": str(probes["legacy"]),
    })
    for name in ("literal-pair-scope-native-gate.log", "literal-pair-scope-wasm-gate.log"):
        files["logs/" + name] = (root / name).read_bytes()
    return files


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--epoch", type=Path, default=Path("/tmp/vort-decode-current-20261210.mplc50q2"))
    parser.add_argument("--output", type=Path, default=Path(__file__).resolve().parent)
    parser.add_argument("--repo", type=Path, default=verify.find_repo())
    parser.add_argument("--diagnostics", type=Path, default=Path("/tmp/vort-br-dual-literals-20261210.umus3cqk"))
    args = parser.parse_args()
    epoch, output = args.epoch.resolve(), args.output.resolve()
    matrix = epoch / "matrix"
    files = {"matrix/" + name: (matrix / name).read_bytes() for name in ("manifest.json", "summary.json", "matrix.csv")}
    files.update({"epoch/initial.json": (epoch / "initial.json").read_bytes(),
                  "epoch/matrix.log": (epoch / "matrix.log").read_bytes()})
    for path in sorted((matrix / "rows").iterdir()):
        verify.require(path.is_file() and not path.is_symlink(), "Unexpected raw-row file type")
        files["rows/" + path.name] = path.read_bytes()
    for name in verify.HELPERS:
        files[name] = subprocess.check_output(["git", "show", verify.REVISION + ":" + name], cwd=args.repo)
    manifest = verify.check_registry(files)
    print("Checking frozen Git blobs and live fixture/reference/executable identities...", flush=True)
    audit = verify.source_git_audit(manifest, args.repo)
    verify.require(audit["available"], "Packing requires the frozen Git objects for source binding")
    live = verify.verify_live(manifest)
    print("Replaying every selected report and child, then recomputing paired bootstrap statistics...", flush=True)
    _, summary, aggregate = verify.validate_epoch(files)
    diagnostics = diagnostic_files(args.diagnostics.resolve())
    aggregate["diagnostics"] = verify.validate_diagnostics(diagnostics, manifest, files["matrix/manifest.json"])
    output.mkdir(parents=True, exist_ok=True)
    archive_path = output / "raw.tar.xz"
    archive_files(archive_path, files)
    archive_files(output / "diagnostics.tar.xz", diagnostics)
    write(output / "summary.json", verify.json_bytes(summary))
    write(output / "aggregate.json", verify.json_bytes(aggregate))
    for name in ("pack.py", "verify.py"):
        original = Path(__file__).resolve().parent / name
        if original != output / name:
            write(output / name, original.read_bytes())
    package = {
        "schema": "vort.decode-frozen-package.v1",
        "frozen_revision": verify.REVISION,
        "measurement_scope": "Frozen 7aea36c epoch only; subsequent HEAD revisions were not measured by this matrix",
        "source_registry_sha256": verify.SOURCE_DIGEST,
        "source_registry_member": "matrix/manifest.json#source",
        "frozen_git_blob_audit": audit,
        "probe_path_at_measurement": manifest["probe"],
        "probe": live[manifest["probe"]],
        "build_command": verify.BUILD,
        "environment": manifest["environment"],
        "references": manifest["references"],
        "selection_policy": verify.SELECTION,
        "counts": verify.COUNTS,
        "diagnostics": {"archive_members": 450, "legacy_reports": 72, "scoped_reports": 144,
                        "scope_source_registry_member": "scope-source.json", "throughput_measured": False},
        "archive_scope": "All original selected/child JSON and RSS/stderr bytes, matrix manifest/CSV/summary/log, initial build binding, four frozen Python validators",
        "verification_scope": "Replay recorded output, guard, consumption, mix and provenance claims; no decoder execution. Live hashes checked once per unique file at packaging and optionally during replay",
        "live_files_verified_at_packaging": len(live) + 2,
        "replay_python": sys.version,
        "files": {name: verify.identity(output / name) for name in ("raw.tar.xz", "diagnostics.tar.xz", "summary.json", "aggregate.json", "pack.py", "verify.py")},
    }
    write(output / "manifest.json", verify.json_bytes(package))
    print(f"Packed {len(files)} members, 360 selected rows + 1080 raw children; archive {archive_path.stat().st_size} bytes", flush=True)
    print(f"Preserved {len(diagnostics)} diagnostic members: 72 legacy reports + 144 scoped reports + source overlay; no binaries", flush=True)
    for key, value in aggregate["groups"].items():
        print(f"{key}: time {value['time_ratio_geomean']:.6f}x, throughput {value['throughput_ratio_geomean']:.6f}x, "
              f"time CI95 {value['ci95']}; {value['lifecycle_match']}", flush=True)


if __name__ == "__main__":
    main()
