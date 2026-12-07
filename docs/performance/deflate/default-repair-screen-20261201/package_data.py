"""Standard-library package reader; exact original-path mappings, no execution."""
import hashlib
import json
from pathlib import Path, PurePosixPath
import tarfile


class EvidenceError(ValueError):
    pass


def need(condition, label):
    if not condition:
        raise EvidenceError(label)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def file_digest(path):
    value = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(block)
    return value.hexdigest()


def safe_member(name):
    path = PurePosixPath(name)
    need(not path.is_absolute() and ".." not in path.parts and str(path) == name, "unsafe package member")


def checksums(root):
    listed = set()
    for line in (root / "SHA256SUMS").read_text().splitlines():
        expected, name = line.split("  ", 1)
        safe_member(name)
        need(name not in listed and len(expected) == 64, "duplicate or malformed package checksum")
        path = root / name
        need(path.is_file() and not path.is_symlink() and file_digest(path) == expected, "package checksum: " + name)
        listed.add(name)
    need(listed == {str(path.relative_to(root)) for path in root.rglob("*") if path.is_file() and path.name != "SHA256SUMS"},
         "package file set differs from SHA256SUMS")


class Package:
    def __init__(self, root):
        self.root = Path(root).resolve()
        checksums(self.root)
        self.manifest = json.loads((self.root / "package-manifest.json").read_text())
        need(file_digest(self.root / "evidence.tar.gz") == self.manifest["evidence_archive_sha256"], "evidence archive SHA")
        self.payloads = {}
        with tarfile.open(self.root / "evidence.tar.gz", "r:gz") as archive:
            for member in archive:
                safe_member(member.name)
                need(member.isfile() and member.name not in self.payloads, "non-file or duplicate evidence member")
                self.payloads[member.name] = archive.extractfile(member).read()
        expected = {item["member"] for item in self.manifest["artifacts"].values() if item["storage"] == "evidence.tar.gz"}
        need(set(self.payloads) == expected, "evidence archive file set")
        for original in self.manifest["artifacts"]:
            self.data(original)

    def data(self, original):
        original = str(original)
        need(original in self.manifest["artifacts"], "original path absent from package: " + original)
        item = self.manifest["artifacts"][original]
        need(Path(original).is_absolute(), "original path must be absolute")
        safe_member(item["member"])
        payload = self.payloads[item["member"]] if item["storage"] == "evidence.tar.gz" else (self.root / item["member"]).read_bytes()
        need(len(payload) == item["bytes"] and digest(payload) == item["sha256"], "copied artifact size/SHA: " + original)
        return payload

    def json(self, original):
        return json.loads(self.data(original))

    def original_files(self):
        for original, item in self.manifest["artifacts"].items():
            path = Path(original)
            need(path.is_file() and path.stat().st_size == item["bytes"] and file_digest(path) == item["sha256"],
                 "original/copied path or SHA: " + original)
        return len(self.manifest["artifacts"])
