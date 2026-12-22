"""Find frozen source frames and exact baseline executables in the two sibling handoff archives."""
import hashlib
import json
from pathlib import Path
import tarfile

ADMISSION = "e89de01679bd1fb05082bfa199333977f5ecdf6986e2ec3d6600eb1ec58a34e5"
PREFIX = "5e2457e97367c12aa3405dbcfcd80ccf14254735e8e30d885c8f6094818fb5fb"
BASE = "8a94cc7e2c75eec9db0867d0d90d10f4d08a495564f0e3098fe8d6bd15556934"


def sha(data):
    return hashlib.sha256(data).hexdigest()


def dependencies(root):
    candidates = {
        "admission": (ADMISSION, "source-segment-admission-20261222", "zstd-stream-admission-handoff-20261222"),
        "prefix": (PREFIX, "source-segment-prefix-20261222", "zstd-prefix-handoff-20261222"),
    }
    found = {}
    for label, (digest, published, staging) in candidates.items():
        archive = next((root / name / "observations.tar.xz" for name in (published, staging)
                        if (root / name / "observations.tar.xz").is_file()), None)
        if archive is None or sha(archive.read_bytes()) != digest:
            raise ValueError(f"Missing exact {label} archive in {root}")
        found[label] = archive
    return found


def restore_inputs(archives, wanted, directory):
    directory.mkdir(parents=True, exist_ok=True)
    left = set(wanted)
    locations = {}
    with tarfile.open(archives["admission"], "r|xz") as outer:
        for entry in outer:
            if entry.name not in ("dense/frozen.tar", "reservoir/frozen.tar"):
                continue
            with tarfile.open(fileobj=outer.extractfile(entry), mode="r|") as nested:
                for member in nested:
                    if not member.isfile():
                        continue
                    data = nested.extractfile(member).read()
                    digest = sha(data)
                    if digest in left:
                        (directory / digest).write_bytes(data)
                        locations[digest] = f"admission/{entry.name}/{member.name}"
                        left.remove(digest)
    # The disjoint-offset plaintext and wire are literal objects in the
    # prefix package. Read once, verifying file contents against the object ID.
    with tarfile.open(archives["prefix"], "r|xz") as source:
        for entry in source:
            parts = Path(entry.name).parts
            if len(parts) != 2 or parts[0] != "objects" or not parts[1].endswith(".bin"):
                continue
            digest = parts[1][:-4]
            if digest in left:
                data = source.extractfile(entry).read()
                assert sha(data) == digest
                (directory / digest).write_bytes(data)
                locations[digest] = "prefix/" + entry.name
                left.remove(digest)
    if left:
        raise ValueError(f"Missing input objects: {sorted(left)}")
    return locations


def wanted_inputs(clock):
    inputs = json.loads((clock / "inputs.json").read_bytes())
    out = {BASE, next(iter(inputs["reference"]["file_sha256"].values()))}
    for case in inputs["cases"].values():
        f = case["fixture"]
        out.update((f["input_sha256"], f["encoded_sha256"]))
    return out
