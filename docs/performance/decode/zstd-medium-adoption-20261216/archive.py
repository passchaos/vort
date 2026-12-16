"""Seal and independently replay the unadopted current-source Medium slice.

The original frozen matrix, plan, public reports and terminal receipts are kept
byte-for-byte. Offline replay imports that matrix and checks its original logical
public argv without inventing a relocated terminal. Timing exit 2 is an honest
incomplete matrix result; an unreturned full build gate has no fabricated code.
"""

import argparse
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile
import traceback


SCHEMA = "vort.zstd-medium-adoption-archive.v2"
EXPECTED_MISSING = [
    "zstd_dickens_full_19_cold", "zstd_reymont_1048576_19_prepared",
    "zstd_webster_65536_3_prepared", "zstd_webster_1048576_3_prepared",
    "zstd_xml_full_3_cold",
]
EXPECTED_REGRESSIONS = ["zstd_mr_65536_19_cold", "zstd_osdb_full_19_cold"]


def read(path):
    return json.loads(Path(path).read_bytes())


def require(condition, message):
    if not condition:
        raise ValueError(message)


def identity(data):
    return dict(bytes=len(data), sha256=hashlib.sha256(data).hexdigest())


def file_identity(path):
    digest = hashlib.sha256()
    size = 0
    with Path(path).open("rb") as stream:
        for data in iter(lambda: stream.read(1 << 20), b""):
            digest.update(data)
            size += len(data)
    return dict(bytes=size, sha256=digest.hexdigest())


def write(path, value):
    Path(path).write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")


def receipt(root, mode, expected):
    saved = read(root / (mode + "-terminal.json"))
    require(saved["returncode"] == expected, f"{mode} actual terminal mismatch")
    require((root / (mode + ".exit")).read_text().strip() == str(expected), f"{mode} exit marker mismatch")
    for name in ("stdout", "stderr"):
        require(saved[name + "_sha256"] == file_identity(root / (mode + "." + name))["sha256"],
                f"{mode} {name} hash mismatch")
    require(saved["plan_sha256"] == file_identity(root / "plan.json")["sha256"], f"{mode} plan mismatch")
    if mode == "timing":
        require(saved["waited_terminal"] and saved["actual_os_argv"] == saved["argv"],
                "Timing actual OS argv was not externally observed")
        require(saved["recovery_ok"], "Timing external recovery failed")
    return saved


def verify_inputs(root, plan, frozen):
    manifest = read(root / "assets/input-map.json")
    originals = manifest["originals"]
    for original, descriptor in originals.items():
        path = root / descriptor["path"]
        require(file_identity(path) == {key: descriptor[key] for key in ("bytes", "sha256")},
                f"Archived input mismatch: {original}")
    for role, state in plan["source_states"].items():
        for name, checksum in state["sha256"].items():
            original = str(Path(state["root"]) / name)
            require(originals[original]["sha256"] == checksum, f"Source input missing: {role}/{name}")
        dependency = state["dependency"]
        for name, checksum in dependency["sha256"].items():
            original = str(Path(dependency["root"]) / name)
            require(originals[original]["sha256"] == checksum, f"Local dependency input missing: {name}")
    for fixture in frozen["fixtures"]:
        for path_key, hash_key, size_key in (("input_path", "input_sha256", "input_bytes"),
                                             ("encoded_input_path", "encoded_sha256", "encoded_bytes")):
            descriptor = originals[fixture[path_key]]
            require((descriptor["sha256"], descriptor["bytes"]) == (fixture[hash_key], fixture[size_key]),
                    f"Fixture input mismatch: {fixture[path_key]}")
    for reference in frozen["references"].values():
        for original, checksum in reference["file_sha256"].items():
            require(originals[original]["sha256"] == checksum, f"Reference input missing: {original}")
    return dict(original_paths=len(originals), blobs=len({value["path"] for value in originals.values()}),
                source_files={role: len(state["sha256"]) for role, state in plan["source_states"].items()},
                fixture_records=len(frozen["fixtures"]))


def verify_images(root, plan):
    provenance = read(root / "assets/provenance.json")
    require(provenance["probes"] == plan["probes"], "Probe provenance mismatch")
    require(provenance["patch_sha256"] == file_identity(root / "assets/production.patch")["sha256"],
            "Production patch mismatch")
    reports = {}
    for role, image in plan["probes"].items():
        current = root / "assets/images" / (role + ".elf")
        accepted = root / "assets/accepted" / (role + ".elf")
        saved = read(root / "assets" / (role + "-identity.json"))
        require(file_identity(current)["sha256"] == image["sha256"], f"Current {role} ELF mismatch")
        require(file_identity(accepted)["sha256"] == saved["accepted_elf_sha256"], f"Accepted {role} ELF mismatch")
        require(saved["current_elf_sha256"] == image["sha256"] and
                saved["accepted_elf_sha256"] == provenance["accepted_roles"][role], f"{role} ELF binding mismatch")
        require(provenance["builds"][role]["result"]["exit_code"] == 0, f"{role} probe build was not successful")
        process = subprocess.run([sys.executable, "-B", str(root / "assets/identity_elf.py"),
                                  str(current), str(accepted)], capture_output=True, text=True)
        require(process.returncode == 0, process.stderr)
        observed = json.loads(process.stdout)
        require({key: value for key, value in observed.items() if not key.endswith("_path")} ==
                {key: value for key, value in saved.items() if not key.endswith("_path")}, f"{role} ELF replay mismatch")
        require(observed["all_alloc_layout_equal"] and observed["all_alloc_bytes_equal"] and
                observed["all_load_layout_equal"], f"{role} runtime layout changed")
        reports[role] = dict(current_sha256=image["sha256"], accepted_sha256=saved["accepted_elf_sha256"],
                             runtime_layout_and_contents_equal=True)
    frozen = read(root / "native-frozen.json")
    reference = frozen["references"]["zstd"]
    require(file_identity(root / "assets/images/libzstd.elf")["sha256"] in reference["file_sha256"].values(),
            "Archived libzstd mismatch")
    require(file_identity(root / "assets/references/zstd.h")["sha256"] == reference["header_sha256"],
            "Archived reference header mismatch")
    return reports


def replay_matrix(root):
    """Recompute original windows, selection, paired CI and decisions offline."""
    origin = read(root / "capture-origin.json")
    sys.path.insert(0, str(root))
    names = ["matrix_confirm", "screen", "identity", "public_preflight", "evidence", "matrix"]
    previous = {name: sys.modules.pop(name, None) for name in names}
    old_argv = sys.argv
    try:
        import matrix_confirm as matrix
        original_require_public = matrix.require_public_receipt

        def require_public(plan, frozen):
            # The frozen public replay is unchanged; only its actual historical OS
            # argv is validated against the original logical root instead of relocation.
            receipt_value = matrix.public_checks(plan, frozen, replay=True)
            saved = read(root / "public-terminal.json")
            require(saved["argv"] == origin["public_actual_argv"], "Historical public actual argv mismatch")
            require(saved["argv"] == [origin["public_interpreter"], "-B",
                                      str(Path(origin["logical_root"]) / "matrix_confirm.py"), "public"],
                    "Public terminal does not bind the actual original matrix")
            receipt(root, "public", 0)
            require(saved["public_receipt_sha256"] == file_identity(root / "public.json")["sha256"],
                    "Public receipt terminal hash mismatch")
            require(receipt_value["report_count"] == 288, "Public report count mismatch")

        matrix.require_public_receipt = require_public
        sys.argv = [str(root / "matrix_confirm.py"), "timing", "--replay"]
        code = matrix.main()
        require(code == (0 if read(root / "result.json")["complete"] else 2), "Original matrix replay exit mismatch")
        matrix.require_public_receipt = original_require_public
        return dict(actual_original_algorithm_returncode=code, public_reports=288,
                    windows_selection_ci_decision_recomputed=True, codec_processes_launched=0,
                    historical_public_argv_preserved=True)
    finally:
        sys.argv = old_argv
        sys.path.remove(str(root))
        sys.path[:] = [path for path in sys.path if path != str(root / "helpers")]
        for name in names:
            sys.modules.pop(name, None)
            if previous[name] is not None:
                sys.modules[name] = previous[name]


def verify_gate(root):
    gate = read(root / "assets/full-gate.json")
    require(gate["session_id"] == 13147 and gate["pid"] == 1077871 and gate["root_starttime"] == 320676181,
            "Original full-gate identity mismatch")
    require(gate["status"] in ("live_observed", "terminal_unobserved"), "Unknown full-gate observation status")
    require(gate["exit_code"] is None and gate["result"] is None and not gate["terminal_verified"],
            "An unreturned full gate must not be marked successful")
    require("test check check-wasm" in gate["command"], "Full-gate command mismatch")
    return dict(status=gate["status"], session_id=13147, exit_code=None, terminal_verified=False,
                observation_utc=gate["observation_utc"])


def verify(root):
    root = Path(root).resolve()
    plan, result, frozen = [read(root / name) for name in ("plan.json", "result.json", "native-frozen.json")]
    require(len(result["rows"]) == result["scope"]["rows"] == 144, "Declared matrix rows changed")
    require(not result["complete"] and result["rows_complete"] == 139 and not result["performance_pass"],
            "This expanded slice must remain incomplete and unadopted")
    require(result["missing"] == EXPECTED_MISSING and result["regressions"] == EXPECTED_REGRESSIONS,
            "Missing or regression rows changed")
    require((result["windows"], result["children"], result["selected_windows"]) == (717, 4302, 283),
            "Saved matrix counts changed")
    require(plan["scope"] == result["scope"], "Original scope changed")
    receipt(root, "public", 0)
    receipt(root, "timing", 2)
    inputs = verify_inputs(root, plan, frozen)
    images = verify_images(root, plan)
    gate = verify_gate(root)
    replay = replay_matrix(root)
    tools = root / "assets/tools/management_verify.py"
    spec = importlib.util.spec_from_file_location("medium_management_verify", tools)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    management = module.verify_management(root)
    return dict(schema=SCHEMA, verified=True, adopted=False, performance_pass=False,
                declared_rows=144, rows_complete=139, windows=717, selected_windows=283, children=4302,
                matrix_actual_returncode=2, inputs=inputs, images=images, full_gate=gate,
                original_matrix_replay=replay, management=management,
                missing=result["missing"], regressions=result["regressions"], target_pass=result["target_pass"],
                target_gm=result["target_gm"], target_ci95=result["target_ci95"])


def pack(capture, package):
    package, capture = Path(package), Path(capture)
    verification = verify(capture)
    require(not (capture / "artifact-index.json").exists(), "Capture already contains an index")
    index = {}
    target = package / "raw.tar.xz"
    require(not target.exists(), "Refusing to overwrite an existing raw archive")
    with tarfile.open(target, "x:xz", preset=4) as archive:
        for path in sorted(capture.rglob("*")):
            if not path.is_file() or "__pycache__" in path.parts:
                continue
            require(not path.is_symlink(), f"Symlink in capture: {path}")
            name = path.relative_to(capture).as_posix()
            index[name] = file_identity(path)
            member = tarfile.TarInfo(name)
            member.size = index[name]["bytes"]
            with path.open("rb") as stream:
                archive.addfile(member, stream)
        data = (json.dumps(index, indent=2, sort_keys=True) + "\n").encode()
        member = tarfile.TarInfo("artifact-index.json")
        member.size = len(data)
        archive.addfile(member, io.BytesIO(data))
    metadata = dict(schema=SCHEMA, files=len(index), archive=file_identity(target),
                    adopted=False, performance_pass=False, matrix_actual_returncode=2,
                    queue_actual_returncode=1, full_gate_terminal_verified=False,
                    full_gate_exit_code=None, verification=verification,
                    verifier_sha256=file_identity(__file__)["sha256"])
    write(package / "archive.json", metadata)
    write(package / "artifact-index.json", index)
    write(package / "verification.json", verification)
    shutil.copyfile(capture / "result.json", package / "result.json")
    print(json.dumps(dict(event="packed", files=len(index), archive=metadata["archive"],
                          rows_complete=139, matrix_actual_returncode=2, adopted=False)), flush=True)


def replay(package, scratch):
    package = Path(package).resolve()
    metadata = read(package / "archive.json")
    require(metadata["schema"] == SCHEMA and not metadata["adopted"] and not metadata["performance_pass"],
            "Archive adoption metadata mismatch")
    with tempfile.TemporaryDirectory(prefix="vort-medium-adoption-offline-", dir=scratch) as directory:
        scratch_root, names = Path(directory), set()
        distribution = metadata.get("distribution")
        if distribution is not None:
            require(distribution["format"] == "split-xz" and len(distribution["parts"]) == 4,
                    "Archive split distribution mismatch")
            whole = scratch_root / "raw.tar.xz"
            seen_parts = set()
            with whole.open("xb") as target:
                for part in distribution["parts"]:
                    name = part["name"]
                    require(Path(name).name == name and name not in seen_parts and
                            0 < part["bytes"] <= 64 * 1024 * 1024, "Unsafe or oversized archive part")
                    seen_parts.add(name)
                    path = package / name
                    require(file_identity(path) == {key: part[key] for key in ("bytes", "sha256")},
                            f"Archive part hash mismatch: {name}")
                    with path.open("rb") as source:
                        shutil.copyfileobj(source, target)
        else:
            whole = package / "raw.tar.xz"
        require(file_identity(whole) == metadata["archive"], "Reassembled canonical archive hash mismatch")
        root = scratch_root / "extracted"
        root.mkdir()
        with tarfile.open(whole, "r:xz") as archive:
            for member in archive:
                name = Path(member.name)
                require(member.isfile() and member.name not in names and not name.is_absolute()
                        and ".." not in name.parts, f"Unsafe archive member: {member.name}")
                names.add(member.name)
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                with archive.extractfile(member) as source, path.open("xb") as target:
                    shutil.copyfileobj(source, target)
        index = read(root / "artifact-index.json")
        require(names == set(index) | {"artifact-index.json"} and len(index) == metadata["files"],
                "Archive membership mismatch")
        require(index == read(package / "artifact-index.json"), "External artifact index mismatch")
        for name, saved in index.items():
            require(file_identity(root / name) == saved, f"Artifact identity mismatch: {name}")
        verified = verify(root)
        require(verified == metadata["verification"], "Fresh-directory verification differs")
        require(read(root / "result.json") == read(package / "result.json"), "External result differs")
        print(json.dumps(dict(event="offline-replay-complete", files=len(index), rows_complete=139,
                              original_matrix_returncode=2, replay_verifier_returncode=0,
                              codec_processes_launched=0, adopted=False,
                              archive_parts=len(distribution["parts"]) if distribution else 0)), flush=True)
        return verified


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="mode", required=True)
    checker = sub.add_parser("verify")
    checker.add_argument("capture", type=Path)
    writer = sub.add_parser("pack")
    writer.add_argument("capture", type=Path)
    writer.add_argument("package", type=Path)
    reader = sub.add_parser("replay")
    reader.add_argument("package", type=Path)
    reader.add_argument("--scratch", type=Path)
    args = parser.parse_args()
    os.sched_setaffinity(0, {0})
    if args.mode == "verify":
        print(json.dumps(verify(args.capture), sort_keys=True), flush=True)
    elif args.mode == "pack":
        pack(args.capture, args.package)
    else:
        replay(args.package, args.scratch)


if __name__ == "__main__":
    main()
