"""Capture completed native/reference PMU draws without changing their sources."""
import argparse
import hashlib
import io
import json
from pathlib import Path
import subprocess
import tarfile


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def pack(native_root, reference_root, repository, destination):
    files = {}
    for prefix, root in (("native", native_root), ("reference", reference_root)):
        for path in sorted(root.rglob("*")):
            if not path.is_file():
                continue
            body = path.read_bytes()
            if body.startswith(b"\x7fELF"):
                continue
            name = prefix + "/" + path.relative_to(root).as_posix()
            files[name] = body
    files["native/pmu_evidence.py"] = (repository / "tools/decode/pmu_evidence.py").read_bytes()
    for name in ("compare.zig", "sampling.zig", "perf_group.zig"):
        files["native/sources/" + name] = (repository / "tools/decode" / name).read_bytes()
    require("reference/freeze.json" in files, "final reference freeze required")
    plan = json.loads(files["reference/plan.json"])
    fixtures = {}
    for task in plan["tasks"]:
        f = task["fixture"]
        key = "zstd_" + f["name"].replace("-", "") + "_" + f["size"] + "_" + str(f["level"]) + "_" + task["lifecycle"]
        fixtures[key] = f
    native_draws, reference_draws = [], []
    for key, fixture in fixtures.items():
        lifecycle = key.rsplit("_", 1)[1]
        for group in ("branches", "branch-misses"):
            for child in range(3):
                stem = "native/" + key + "-" + group + "-" + str(child)
                require(stem + ".json" in files and files[stem + ".exit"].strip() == b"0", "missing native draw")
                native_draws.append({"key": key, "lifecycle": lifecycle, "group": group, "child": child, "report": stem + ".json", "exit": stem + ".exit", "command": stem + ".command.json"})
    for name, body in sorted(files.items()):
        if not name.startswith("reference/raw/") or name.endswith((".command.json", ".stderr", ".stdout", ".exit")):
            continue
        try:
            first = json.loads(body.splitlines()[0])
        except (ValueError, IndexError, UnicodeDecodeError):
            continue
        if type(first) is not dict or first.get("event") != "provenance":
            continue
        keys = [key for key, f in fixtures.items() if f["input_sha256"] == first["input_sha256"] and key.endswith("_" + first["lifecycle"])]
        require(len(keys) == 1, "unexpected reference task")
        key, group = keys[0], first["group"]
        require(group in ("branches", "branch-misses"), "reference group")
        count = sum(d["key"] == key and d["group"] == group for d in reference_draws)
        path = Path(name)
        exits = [name.removesuffix(".stdout.jsonl") + ".exit", str(path.with_suffix(".exit")), name + ".exit"]
        exit_name = next((candidate for candidate in exits if candidate in files), None)
        require(exit_name is not None and files[exit_name].strip() == b"0", "reference exit")
        reference_draws.append({"key": key, "lifecycle": first["lifecycle"], "group": group, "child": count, "report": name, "exit": exit_name, "command": name.removesuffix(".stdout.jsonl") + ".command.json"})
    require(len(native_draws) == len(reference_draws) == 12, "completed 12+12 draws required")
    base = "8e9f46beab8d882ebae7aa49990653bcabe65f70"
    command = ["git", "diff", "--exit-code", base, "HEAD", "--", "src", "tools", "build.zig", "build.zig.zon"]
    diff = subprocess.run(command, cwd=repository, capture_output=True)
    require(diff.returncode == 0, "source changed since frozen probe")
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=repository, text=True).strip()
    library = Path(plan["reference"]["path"])
    probe = Path(json.loads(files["native/frozen.json"])["probe"])
    files["capture.json"] = (json.dumps({"schema": "vort.zstd-pmu-gap-capture.v1", "main_revision": head, "baseline_revision": base, "source_equivalence_command": command, "source_equivalence_exit": diff.returncode, "source_equivalence_stdout": diff.stdout.decode(), "reference_sha256": digest(library), "native_probe_sha256": digest(probe), "fixtures": fixtures, "native_draws": native_draws, "reference_draws": reference_draws, "scope": "Same fixtures and codec CPU; separately sampled APIs with different wrappers and validation CPU; not adoption evidence"}, indent=2, sort_keys=True) + "\n").encode()
    files["producer/pack.py"] = Path(__file__).read_bytes()
    inventory = "".join(hashlib.sha256(body).hexdigest() + "  " + name + "\n" for name, body in sorted(files.items()))
    files["SHA256SUMS.internal"] = inventory.encode()
    destination.mkdir(parents=True, exist_ok=False)
    with tarfile.open(destination / "raw.tar.xz", "w:xz", preset=6) as archive:
        for name, body in sorted(files.items()):
            info = tarfile.TarInfo(name)
            info.size, info.mode, info.mtime = len(body), 0o644, 0
            archive.addfile(info, io.BytesIO(body))
    (destination / "metadata.json").write_bytes(files["capture.json"])
    (destination / "pack.py").write_bytes(Path(__file__).read_bytes())
    print(json.dumps({"files": len(files), "raw_bytes": (destination / "raw.tar.xz").stat().st_size, "raw_sha256": digest(destination / "raw.tar.xz")}))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("native_root", type=Path)
    parser.add_argument("reference_root", type=Path)
    parser.add_argument("repository", type=Path)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    pack(args.native_root, args.reference_root, args.repository, args.destination)
