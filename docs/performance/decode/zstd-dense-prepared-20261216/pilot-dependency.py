"""Load the pinned Medium archive as an offline content dependency.

The caller should pin heavy verification to CPU 0. Only the supplied package
and scratch cache are accessed; original absolute paths are inert metadata.
Archive Python, native images and codecs are never imported or executed.
The internal tar index is authoritative; an external index is unnecessary.
"""

from __future__ import annotations

from contextlib import ExitStack
import hashlib
import io
import json
from pathlib import Path
import re
import tarfile
import tempfile


_SCHEMA = "vort.zstd-medium-adoption-archive.v2"
_CANONICAL = {
    "bytes": 222566528,
    "sha256": "c61cd6d8907e34e9625bd7d559e35fbe687472ec23e3e1bd27603f318341e386",
}
_PARTS = [
    (67108864, "dfe4d8c196b72306b5b0a9b88c4462d43bc793b6f316c1da7e8fbae7dadd17c5"),
    (67108864, "6fe7dd88576af7eeb64cfe9c0b9ff08917b13a8ec94f8376f6ee98d42e0ec3a0"),
    (67108864, "504b4b0792d0fefae055f787d3766e8a14d1b30b720be3c5ac53b696cc64082b"),
    (21239936, "9aa44a12ae0536e0f46c3309949d1ce38ba7b3767c6e191a07c724f11f8214ff"),
]
_FILES = 25501
_BLOCK = 1 << 20
_TAR_BLOCK = 16 << 10
_METADATA = {
    "assets/input-map.json", "assets/full-gate.json", "plan.json",
    "native-frozen.json", "result.json", "source-states.json",
    "timing-terminal.json", "timing.exit",
}


def _require(ok: bool, message: str) -> None:
    if not ok:
        raise ValueError("Medium dependency: " + message)


def _digest(value: object) -> bool:
    return isinstance(value, str) and re.fullmatch(r"[0-9a-f]{64}", value) is not None


def _name(value: object) -> str:
    _require(isinstance(value, str) and bool(value), "empty/non-string archive member")
    _require(not value.startswith("/") and not any(c in value for c in "\\\x00\r\n")
             and ":" not in value.split("/", 1)[0]
             and all(part not in {"", ".", ".."} for part in value.split("/")),
             f"unsafe archive member {value!r}")
    return value


def _pairs(pairs: list[tuple]) -> dict:
    result = {}
    for key, value in pairs:
        _require(key not in result, f"duplicate JSON key {key!r}")
        result[key] = value
    return result


def _json(data: bytes, context: str) -> dict:
    value = json.loads(data, object_pairs_hook=_pairs)
    _require(isinstance(value, dict), f"{context} is not a JSON object")
    return value


def _descriptor(value: object, context: str) -> dict:
    _require(isinstance(value, dict) and type(value.get("bytes")) is int
             and value["bytes"] >= 0 and _digest(value.get("sha256")),
             f"invalid descriptor {context}")
    return {"bytes": value["bytes"], "sha256": value["sha256"]}


def _regular(path: Path) -> Path:
    _require(path.is_file() and not path.is_symlink(), f"missing/non-regular file {path}")
    return path


def _hash_file(path: Path) -> dict:
    checksum, size = hashlib.sha256(), 0
    with _regular(path).open("rb") as stream:
        for block in iter(lambda: stream.read(_BLOCK), b""):
            checksum.update(block)
            size += len(block)
    return {"bytes": size, "sha256": checksum.hexdigest()}


def _distribution(package: Path, metadata: dict) -> list[Path]:
    _require(metadata.get("schema") == _SCHEMA and metadata.get("files") == _FILES
             and metadata.get("archive") == _CANONICAL,
             "canonical archive metadata changed")
    distribution = metadata.get("distribution", {})
    parts = distribution.get("parts")
    _require(distribution.get("format") == "split-xz"
             and distribution.get("canonical_whole_preserved") is True
             and distribution.get("part_max_bytes") == 64 * (1 << 20)
             and isinstance(parts, list) and len(parts) == 4,
             "four-part distribution changed")
    paths, whole_hash, whole_size = [], hashlib.sha256(), 0
    for number, (part, (size, checksum)) in enumerate(zip(parts, _PARTS)):
        expected = dict(name=f"raw.tar.xz.part{number:03d}", bytes=size, sha256=checksum)
        _require(part == expected and size <= 64 * (1 << 20), "part metadata changed")
        path = _regular(package / expected["name"])
        part_hash, part_size = hashlib.sha256(), 0
        with path.open("rb") as stream:
            for block in iter(lambda: stream.read(_BLOCK), b""):
                part_hash.update(block)
                whole_hash.update(block)
                part_size += len(block)
                whole_size += len(block)
        _require(part_size == size and part_hash.hexdigest() == checksum,
                 f"part integrity mismatch {expected['name']}")
        paths.append(path)
    _require(whole_size == _CANONICAL["bytes"] and whole_hash.hexdigest() == _CANONICAL["sha256"],
             "concatenated canonical archive integrity mismatch")
    return paths


class _Parts(io.RawIOBase):
    """Read split compressed bytes sequentially without writing a whole archive."""

    def __init__(self, paths: list[Path]):
        super().__init__()
        self.paths = iter(paths)
        self.current = None
        self.checksum = hashlib.sha256()
        self.size = 0
        self.part_number = 0
        self.part_checksum = hashlib.sha256()
        self.part_size = 0

    def readable(self) -> bool:
        return True

    def read(self, size: int = -1) -> bytes:
        _require(size >= 0, "unbounded compressed read requested")
        output = bytearray()
        while len(output) < size:
            if self.current is None:
                path = next(self.paths, None)
                if path is None:
                    break
                self.current = _regular(path).open("rb")
            block = self.current.read(size - len(output))
            if block:
                output.extend(block)
                self.checksum.update(block)
                self.size += len(block)
                self.part_checksum.update(block)
                self.part_size += len(block)
            else:
                expected_size, expected_sha = _PARTS[self.part_number]
                _require(self.part_size == expected_size and self.part_checksum.hexdigest() == expected_sha,
                         f"part changed during tar stream {self.part_number}")
                self.part_number += 1
                self.part_checksum = hashlib.sha256()
                self.part_size = 0
                self.current.close()
                self.current = None
        return bytes(output)

    def verify_complete(self) -> None:
        # Consume compressed padding/footer even if tar reached its end marker.
        while self.read(_BLOCK):
            pass
        _require(self.part_number == 4 and self.size == _CANONICAL["bytes"]
                 and self.checksum.hexdigest() == _CANONICAL["sha256"],
                 "canonical bytes changed during tar integrity stream")

    def close(self) -> None:
        if self.current is not None:
            self.current.close()
            self.current = None
        super().close()


def _selection(provided: dict[str, dict] | None, needed: set[str]) -> dict[str, dict] | None:
    if provided is None:
        return None
    _require(isinstance(provided, dict), "provided member map must be a dict")
    selected = {}
    member_digests = {}
    for digest, value in provided.items():
        _require(_digest(digest) and isinstance(value, dict), "invalid provided digest descriptor")
        member = _name(value.get("member"))
        _require(type(value.get("bytes")) is int and value["bytes"] >= 0
                 and value.get("sha256", digest) == digest, "invalid provided bytes/sha256")
        _require(member not in member_digests or member_digests[member] == digest,
                 "one provided member has conflicting digests")
        member_digests[member] = digest
        if digest in needed:
            selected[digest] = dict(member=member, bytes=value["bytes"], sha256=digest)
    return selected


def _stream(paths: list[Path], blobs: Path, selected: dict[str, dict], temporary: dict[str, Path],
            *, first: bool) -> tuple[dict, dict, bytes | None]:
    by_member = {descriptor["member"]: digest for digest, descriptor in selected.items()}
    observed, documents, index_bytes = {}, {}, None
    copied = set()
    with _Parts(paths) as compressed, tarfile.open(fileobj=compressed, mode="r|xz", bufsize=_TAR_BLOCK) as archive:
        for member in archive:
            name = _name(member.name)
            _require(member.isreg() and not member.issparse() and member.size >= 0,
                     f"non-regular/sparse archive member {name}")
            _require(name not in observed, f"duplicate archive member {name}")
            digest = by_member.get(name)
            capture = first and (name in _METADATA or name == "artifact-index.json")
            if not first and digest is None:
                observed[name] = None
                continue
            stream = archive.extractfile(member)
            _require(stream is not None, f"missing archive contents {name}")
            checksum, size, data = hashlib.sha256(), 0, bytearray() if capture else None
            output = None
            destination = None
            if digest is not None:
                _require(member.size == selected[digest]["bytes"], f"selected member size mismatch {name}")
                destination = blobs / digest
                if destination.exists() or destination.is_symlink():
                    _require(_hash_file(destination) == _descriptor(selected[digest], name),
                             f"existing cache mismatch {digest}")
                else:
                    output = tempfile.NamedTemporaryFile(dir=blobs, prefix="." + digest + ".", delete=False)
                    temporary[digest] = Path(output.name)
            with ExitStack() as stack:
                stack.enter_context(stream)
                if output is not None:
                    stack.enter_context(output)
                while block := stream.read(_BLOCK):
                    checksum.update(block)
                    size += len(block)
                    if data is not None:
                        data.extend(block)
                    if output is not None:
                        output.write(block)
            _require(size == member.size, f"truncated archive member {name}")
            observed[name] = dict(bytes=size, sha256=checksum.hexdigest())
            if digest is not None:
                _require(observed[name] == _descriptor(selected[digest], name),
                         f"selected member digest mismatch {name}")
                copied.add(digest)
            if data is not None:
                if name == "artifact-index.json":
                    index_bytes = bytes(data)
                else:
                    documents[name] = bytes(data)
            if not first and copied == set(selected):
                break
        if first:
            compressed.verify_complete()
    _require(copied == set(selected), "selected dependency members are missing")
    return observed, documents, index_bytes


def _index(observed: dict, data: bytes | None) -> dict:
    _require(data is not None, "internal artifact-index.json missing")
    index = _json(data, "internal artifact-index.json")
    _require(len(index) == _FILES and set(observed) == set(index) | {"artifact-index.json"},
             "internal index membership/count mismatch")
    for member, descriptor in index.items():
        _name(member)
        _require(set(descriptor) == {"bytes", "sha256"}
                 and _descriptor(descriptor, member) == observed[member],
                 f"streamed member/index hash mismatch {member}")
    return index


def _inputs(documents: dict[str, dict], index: dict) -> dict:
    manifest = documents["assets/input-map.json"]
    originals = manifest.get("originals")
    _require(manifest.get("schema") == "vort.medium-archived-inputs.v1"
             and isinstance(originals, dict) and len(originals) == 6773,
             "source/store input-map scope mismatch")
    content_members = set()
    for original, value in originals.items():
        _require(isinstance(original, str) and bool(original), "invalid original-path metadata")
        descriptor = _descriptor(value, "input-map metadata")
        member = _name(value.get("path"))
        _require(member == "assets/input-blobs/" + descriptor["sha256"]
                 and index.get(member) == descriptor,
                 f"input-map payload mismatch for metadata path {original!r}")
        content_members.add(member)
    _require(len(content_members) == 3445
             and content_members == {name for name in index if name.startswith("assets/input-blobs/")},
             "content-addressed input store count/membership mismatch")
    plan, frozen = documents["plan.json"], documents["native-frozen.json"]
    source_files = {}
    for role, state in plan["source_states"].items():
        source_files[role] = len(state["sha256"])
        for snapshot in (state, state["dependency"]):
            for name, digest in snapshot["sha256"].items():
                original = snapshot["root"].rstrip("/") + "/" + _name(name)
                _require(original in originals and originals[original]["sha256"] == digest,
                         f"source snapshot lacks indexed content {role}/{name}")
    for fixture in frozen["fixtures"]:
        for path_key, digest_key, size_key in (
                ("input_path", "input_sha256", "input_bytes"),
                ("encoded_input_path", "encoded_sha256", "encoded_bytes")):
            descriptor = originals.get(fixture[path_key], {})
            _require(descriptor.get("sha256") == fixture[digest_key]
                     and descriptor.get("bytes") == fixture[size_key], "fixture metadata/content mismatch")
    for reference in frozen["references"].values():
        for original, digest in reference["file_sha256"].items():
            _require(original in originals and originals[original]["sha256"] == digest,
                     "reference metadata/content mismatch")
    return dict(original_paths=len(originals), content_blobs=len(content_members),
                source_files=source_files, fixture_records=len(frozen["fixtures"]))


def _basic_state(metadata: dict, documents: dict[str, dict], raw_documents: dict[str, bytes], index: dict) -> dict:
    plan, frozen, result = (documents[n] for n in ("plan.json", "native-frozen.json", "result.json"))
    _require(metadata.get("adopted") is False and metadata.get("performance_pass") is False
             and metadata.get("matrix_actual_returncode") == 2
             and metadata.get("full_gate_terminal_verified") is False
             and metadata.get("full_gate_exit_code") is None,
             "recorded partial/non-adoption state changed")
    verification = metadata.get("verification", {})
    _require(verification.get("declared_rows") == 144 and verification.get("rows_complete") == 139
             and verification.get("matrix_actual_returncode") == 2,
             "recorded basic matrix metadata changed")
    _require(plan["scope"] == result["scope"] and result["scope"]["rows"] == len(result["rows"]) == 144
             and len(frozen["tasks"]) == 144 and result.get("rows_complete") == 139
             and result.get("complete") is False and result.get("performance_pass") is False,
             "archived plan/native/result basic state changed")
    terminal = documents["timing-terminal.json"]
    _require(type(terminal.get("returncode")) is int and terminal["returncode"] == 2
             and raw_documents["timing.exit"] == b"2\n",
             "actual archived matrix terminal/exit marker mismatch")
    for suffix in ("stdout", "stderr"):
        _require(terminal.get(suffix + "_sha256") == index["timing." + suffix]["sha256"],
                 "matrix terminal stdio integrity mismatch")
    _require(terminal.get("plan_sha256") == index["plan.json"]["sha256"],
             "matrix terminal plan integrity mismatch")
    return dict(declared_rows=144, complete_rows=139, actual_matrix_returncode=2,
                adopted=False, matrix_complete=False, full_gate_terminal=None,
                matrix_statistics_recomputed=False, codec_processes_launched=0)


def load_dependency(package: Path, scratch: Path, needed_digests: set[str],
                    provided_members: dict[str, dict] | None = None) -> dict:
    """Verify all canonical bytes; cache only requested digests present in Medium.

    ``provided_members`` maps digest to ``{member, bytes}`` (optional sha256).
    With that map, selected members are copied during the integrity stream.
    Without it, a second stream copies digest matches from the verified index.
    Requested digests absent from Medium remain the importing archive's concern.
    Returned ``shared[digest]['path']`` is an actual scratch-cache filename.
    """
    package, scratch = Path(package), Path(scratch)
    _require(package.is_dir() and not package.is_symlink(), "unsafe package directory")
    _require(isinstance(needed_digests, set) and all(_digest(d) for d in needed_digests),
             "needed_digests must be a set of lowercase SHA256 values")
    selected = _selection(provided_members, needed_digests)
    metadata = _json(_regular(package / "archive.json").read_bytes(), "archive.json")
    parts = _distribution(package, metadata)
    _require(not scratch.is_symlink(), "unsafe scratch directory")
    scratch.mkdir(parents=True, exist_ok=True)
    _require(scratch.is_dir(), "scratch is not a directory")
    blobs = scratch / "blobs"
    _require(not blobs.is_symlink(), "unsafe blob cache directory")
    blobs.mkdir(exist_ok=True)
    temporary = {}
    try:
        observed, raw_documents, index_bytes = _stream(parts, blobs, selected or {}, temporary, first=True)
        index = _index(observed, index_bytes)
        _require(set(raw_documents) == _METADATA, "required metadata/source snapshots are missing")
        documents = {name: _json(data, name) for name, data in raw_documents.items() if name != "timing.exit"}
        inputs = _inputs(documents, index)
        basic = _basic_state(metadata, documents, raw_documents, index)
        if selected is None:
            selected = {}
            for member, descriptor in index.items():
                digest = descriptor["sha256"]
                if digest in needed_digests:
                    current = selected.get(digest)
                    if current is None or member == "assets/input-blobs/" + digest:
                        selected[digest] = dict(member=member, **descriptor)
            if selected:
                _stream(parts, blobs, selected, temporary, first=False)
        else:
            for digest, descriptor in selected.items():
                _require(index.get(descriptor["member"]) == _descriptor(descriptor, digest),
                         f"provided member does not match internal index {digest}")
            matching = needed_digests & {d["sha256"] for d in index.values()}
            _require(set(selected) == matching, "provided map omits requested shared digests")
        for digest, path in list(temporary.items()):
            path.replace(blobs / digest)
            del temporary[digest]
        cache_index = scratch / "artifact-index.json"
        _require(not cache_index.is_symlink(), "unsafe cached index")
        if cache_index.exists():
            _require(_regular(cache_index).read_bytes() == index_bytes, "existing cached index differs")
        else:
            with cache_index.open("xb") as stream:
                stream.write(index_bytes)
        shared = {digest: dict(**descriptor, path=str((blobs / digest).absolute()))
                  for digest, descriptor in selected.items()}
        verification = dict(verified=True, offline_only=True, archive_parts=4,
                            canonical_archive=dict(_CANONICAL), indexed_files=len(index),
                            regular_tar_members=len(observed),
                            indexed_payload_bytes=sum(d["bytes"] for d in index.values()),
                            needed_digests=len(needed_digests), shared_digests=len(shared),
                            selected_cache_bytes=sum(d["bytes"] for d in shared.values()),
                            archive_stream_passes=1 if provided_members is not None or not shared else 2,
                            internal_index_sha256=hashlib.sha256(index_bytes).hexdigest(),
                            cached_index_path=str(cache_index.absolute()), **inputs, **basic)
        return dict(metadata=metadata, index=index, shared=shared,
                    metadata_members=documents, verification=verification)
    finally:
        for path in temporary.values():
            path.unlink(missing_ok=True)
