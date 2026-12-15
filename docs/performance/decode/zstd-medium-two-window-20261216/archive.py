"""Seal and replay the two-window Zstd measurement."""

import argparse
import ast
from collections import Counter
import hashlib
import io
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile


def read(path):
    return json.loads(path.read_bytes())


def render(data):
    return (json.dumps(data, indent=2, sort_keys=True) + "\n").encode()


def identity(data):
    return {"bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()}


def files(root):
    return sorted(path for path in root.rglob("*") if path.is_file()
                  and "__pycache__" not in path.relative_to(root).parts)


def add(archive, name, data):
    member = tarfile.TarInfo(name)
    member.size = len(data)
    archive.addfile(member, io.BytesIO(data))


def verify_receipts(root):
    assert (root / "run.exit").read_text().strip() == "0"
    assert (root / "run.stderr").stat().st_size == 0
    result = read(root / "result.json")
    lines = (root / "run.stdout").read_text().splitlines()
    expected = {key: value for key, value in result.items()
                if key not in ("rows", "scope")}
    assert ast.literal_eval(lines[-1]) == expected
    timing = root / "timing"
    windows = sorted(timing.rglob("window.json"))
    assert len(windows) == result["windows"]
    assert result["children"] == 6 * len(windows)
    expected_lines = []
    expected_files = set()
    for path in windows:
        label, phase, epoch, cpu, _ = path.relative_to(timing).parts
        data = read(path)
        assert data["cpu"] == int(cpu)
        fields = [label, int(phase), epoch, data["cpu"],
                  round(data["busy"] * 100, 4), round(data["ratio"], 7),
                  data["qualifies"]]
        expected_lines.append(" ".join(map(str, fields)))
        expected_files.add(path)
        for role in result["scope"]["roles"]:
            for draw in range(result["scope"]["children_per_role"]):
                expected_files.add(path.with_name(f"{role}-{draw}.json"))
    assert set(files(timing)) == expected_files
    assert Counter(lines[:-1]) == Counter(expected_lines)


def pack(source, package):
    verify_receipts(source)
    assert not (source / "artifact-index.json").exists()
    assert not (package / "archive.json").exists()
    raw = package / "raw.tar.xz"
    index = {}
    with tarfile.open(raw, "x:xz", preset=4) as archive:
        for path in files(source):
            assert not path.is_symlink(), path
            name = path.relative_to(source).as_posix()
            data = path.read_bytes()
            add(archive, name, data)
            index[name] = identity(data)
        add(archive, "artifact-index.json", render(index))
    metadata = {
        "schema": "vort.zstd-medium-two-window-archive.v1",
        "archive": identity(raw.read_bytes()),
        "indexed_files": len(index),
        "members": len(index) + 1,
        "uncompressed_file_bytes": sum(item["bytes"] for item in index.values()),
    }
    (package / "archive.json").write_bytes(render(metadata))
    print(json.dumps(metadata, sort_keys=True))


def extract(archive, root):
    names = set()
    for member in archive:
        name = Path(member.name)
        assert member.isfile() and member.name not in names
        assert not name.is_absolute() and ".." not in name.parts
        names.add(member.name)
        dest = root / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        with archive.extractfile(member) as src, dest.open("xb") as dst:
            shutil.copyfileobj(src, dst)
    return names


def replay(package, scratch):
    metadata = read(package / "archive.json")
    raw = package / "raw.tar.xz"
    assert metadata["schema"] == "vort.zstd-medium-two-window-archive.v1"
    assert identity(raw.read_bytes()) == metadata["archive"]
    with tempfile.TemporaryDirectory(dir=scratch) as directory:
        root = Path(directory)
        with tarfile.open(raw, "r:xz") as archive:
            names = extract(archive, root)
        index = read(root / "artifact-index.json")
        assert names == set(index) | {"artifact-index.json"}
        assert len(names) == metadata["members"]
        assert len(index) == metadata["indexed_files"]
        assert sum(item["bytes"] for item in index.values()) == metadata["uncompressed_file_bytes"]
        for name, item in sorted(index.items()):
            assert identity((root / name).read_bytes()) == item, name
        verify_receipts(root)
        subprocess.run([sys.executable, "-B", str(root / "matrix_confirm.py"), "--replay"],
                       cwd=root, check=True)
        print(f"Verified {len(index)} archived files and every measurement receipt.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)
    pack_parser = subparsers.add_parser("pack")
    pack_parser.add_argument("capture", type=Path)
    pack_parser.add_argument("package", type=Path)
    replay_parser = subparsers.add_parser("replay")
    replay_parser.add_argument("package", type=Path)
    replay_parser.add_argument("--scratch", type=Path)
    args = parser.parse_args()
    if args.command == "pack":
        pack(args.capture, args.package)
    else:
        replay(args.package, args.scratch)


if __name__ == "__main__":
    main()
