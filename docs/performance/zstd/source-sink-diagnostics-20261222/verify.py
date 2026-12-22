"""Restore the archived observations and recompute the diagnostic results offline."""
import argparse
import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile
import zlib

HERE = Path(__file__).resolve().parent
BASELINE = HERE.parent / "decode-literal-cap-20261222" / "source-sink.tar.xz"


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read(path):
    return json.loads(path.read_bytes())


def relative(name):
    path = Path(name)
    if path.is_absolute() or ".." in path.parts:
        raise ValueError(f"Invalid archive path {name!r}")
    return path


def unpack(archive, target):
    """Accept files, directories and prior in-archive hardlinks only."""
    for member in archive:
        dest = target / relative(member.name)
        if member.isdir():
            dest.mkdir(parents=True, exist_ok=True)
            continue
        dest.parent.mkdir(parents=True, exist_ok=True)
        if member.isfile():
            with archive.extractfile(member) as source, dest.open("xb") as output:
                shutil.copyfileobj(source, output)
        elif member.islnk():
            prior = target / relative(member.linkname)
            if not prior.is_file():
                raise ValueError(f"Missing archived hardlink target {member.linkname}")
            os.link(prior, dest)
        else:
            raise ValueError(f"Unsupported tar entry {member.name}")


def shared_objects(archive, cache):
    with tarfile.open(archive) as outer:
        probe = gzip.decompress(outer.extractfile("vort-zstd-source-sink-compare.gz").read())
        (cache / sha(probe)).write_bytes(probe)
        nested = outer.extractfile("inputs.tar.xz").read()
    with tarfile.open(fileobj=io.BytesIO(nested), mode="r:xz") as inputs:
        for member in inputs:
            if member.isfile():
                data = inputs.extractfile(member).read()
                (cache / sha(data)).write_bytes(data)


def restore(tmp):
    tar = tmp / "observations.tar"
    subprocess.run(["zstd", "-q", "-d", "--long=26", str(HERE / "observations.tar.zst"), "-o", str(tar)], check=True)
    tree = tmp / "evidence"
    tree.mkdir()
    with tarfile.open(tar) as package:
        unpack(package, tree)
    tar.unlink()
    index = read(tree / "archive-index.json")
    assert index["schema"] == 1 and sha(BASELINE.read_bytes()) == index["baseline_archive_sha256"]
    cache = tmp / "artifacts"
    cache.mkdir()
    shared_objects(BASELINE, cache)
    for digest, item in index["objects"].items():
        dest = cache / digest
        if item["location"] == "delta":
            dictionary = cache / item["dictionary"]
            subprocess.run(["zstd", "-q", "-d", "--long=26", "--patch-from=" + str(dictionary),
                            str(tree / relative(item["path"])), "-o", str(dest)], check=True)
        elif item["location"] == "literal":
            shutil.copyfile(tree / relative(item["path"]), dest)
        else:
            assert item["location"] == "baseline"
        assert sha(dest.read_bytes()) == digest, digest

    for item in index["gzip_members"]:
        dest = tree / relative(item["path"])
        plain = Path(str(dest) + ".inflate")
        assert sha(plain.read_bytes()) == item["raw_sha256"]
        encoder = zlib.compressobj(item["level"], zlib.DEFLATED, -15)
        with dest.open("xb") as writer, plain.open("rb") as reader:
            writer.write(bytes.fromhex(item["header"]))
            while data := reader.read(1024 * 1024):
                writer.write(encoder.compress(data))
            writer.write(encoder.flush())
            writer.write(bytes.fromhex(item["trailer"]))
        assert sha(dest.read_bytes()) == item["sha256"], dest
        plain.unlink()

    # Rebuild the nested tar containers from byte-exact regular members.
    # Each source manifest also retains the original compressed-container hash.
    for name, record in index["archives"].items():
        dest = tree / relative(name)
        dest.parent.mkdir(parents=True, exist_ok=True)
        options = {"mode": "w:xz", "preset": 0} if name.endswith(".xz") else {"mode": "w:gz", "compresslevel": 1}
        with tarfile.open(dest, **options) as archive:
            for member in record["members"]:
                relative(member["name"])
                source = cache / member["sha256"]
                assert source.stat().st_size == member["bytes"]
                entry = tarfile.TarInfo(member["name"])
                entry.size, entry.mode = member["bytes"], member["mode"]
                with source.open("rb") as data:
                    archive.addfile(entry, data)
    for folder in index["folders"]:
        manifest = tree / relative(folder) / "SHA256SUMS"
        for line in manifest.read_text().splitlines():
            expect, name = line.split(maxsplit=1)
            key = str(Path(folder) / relative(name.lstrip("*")))
            if key in index["archives"]:
                assert expect == index["archives"][key]["source_archive_sha256"]
            else:
                assert expect == sha((tree / key).read_bytes()), key
    return tree


def replay(directory, script, *args, env=None):
    subprocess.run([sys.executable, "-B", str(directory / script), *args], cwd=directory, env=env, check=True)


def verify(tmp):
    tree = restore(tmp)
    callback = tree / "zstd-stream-callback-cost-20261222"
    # Use the original analysis programs in this private directory. They also
    # check per-child hashes, output guards, fault records and group running time.
    with tarfile.open(callback / "data.tar.xz") as measurements:
        unpack(measurements, callback)
    for name, digest in read(callback / "data-hashes.json").items():
        assert sha((callback / relative(name)).read_bytes()) == digest
    outputs = ["callback-cost.csv", "phase-cost.csv", "stage-summary.json", "quiet-summary.json",
               "within-call-summary.json", "within-call.csv", "counter-calibration-summary.json", "README.md"]
    expected = {f: sha((callback / f).read_bytes()) for f in outputs}
    for script in ["analyze.py", "quiet-analyze.py", "envelope-analyze.py", "inspect-calibration.py",
                   "verify-io.py", "report.py"]:
        replay(callback, script)
    assert all(sha((callback / f).read_bytes()) == v for f, v in expected.items())

    execution = tree / "zstd-stream-segment-execution-20261222"
    clock = tree / "zstd-stream-segment-clock-20261222"
    reservoir = tree / "zstd-stream-segment-reservoir-20261222"
    cursor = tree / "zstd-source-raw-cursor-20261222"
    faults = tree / "zstd-source-raw-cursor-contract-20261222"
    replay(execution, "verify.py")
    replay(clock, "verify-archive.py")
    results = ["cutoff/result.json", "cutoff/per-row.csv"]
    before = {n: sha((clock / n).read_bytes()) for n in results}
    replay(clock, "analyze.py", "cutoff", env={**os.environ, "VORT_DECODE_TOOLS": str(clock / "offline")})
    assert all(sha((clock / n).read_bytes()) == v for n, v in before.items())
    terminal = read(clock / "terminal-summary.json")
    assert (terminal["qualified_slots"], terminal["expected_slots"], terminal["paired_production_children"]) == (30, 48, 1626)
    assert not read(clock / results[0])["pass_screen"]
    replay(reservoir, "verify.py")
    replay(cursor, "verify.py")
    replay(faults, "verify.py")
    cursor_ids = read(cursor / "identity.json")
    contracts = read(faults / "receipt.json")
    assert contracts["candidate_patch_sha256"] == cursor_ids["patch"]
    for role in ("base", "candidate"):
        field = "baseline" if role == "base" else "candidate"
        assert contracts[field + "_actual_executable_sha256"] == cursor_ids[role + "_sha256"]
    print("Verified callback costs, the 30/48 segment screen, reservoir contracts,",
          "the 5/72 raw-cursor screen and 4,275 fault/retry cases.")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with Python assertions enabled.")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--extract-to", type=Path, help="Keep reconstructed archives and raw observations in a new directory")
    args = parser.parse_args()
    if args.extract_to is not None:
        args.extract_to.mkdir(parents=True, exist_ok=False)
        verify(args.extract_to.resolve())
    else:
        with tempfile.TemporaryDirectory(prefix="vort-stream-diagnostics-") as scratch:
            verify(Path(scratch))
