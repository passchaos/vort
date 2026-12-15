"""Pure archive, JSON, patch, and disassembly-reading helpers for this package."""
import hashlib
import io
import json
from pathlib import Path, PurePosixPath
import re
import tarfile

MANIFEST = "internal-SHA256.json"


HASH = re.compile(r"[0-9a-f]{64}\Z")


INS = re.compile(r"^\s*([0-9a-f]+):\s+(\S+)\s*(.*)$")


HUNK = re.compile(rb"@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@[^\n]*\n\Z")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(blob):
    return hashlib.sha256(blob).hexdigest()


def object_pairs(pairs):
    value = {}
    for key, item in pairs:
        require(key not in value, "duplicate JSON key: " + key)
        value[key] = item
    return value


def parse_json(blob):
    def invalid_constant(value):
        raise ValueError("non-finite JSON number: " + value)
    return json.loads(blob, object_pairs_hook=object_pairs, parse_constant=invalid_constant)


def document(blobs, name):
    require(name in blobs, "missing evidence: " + name)
    return parse_json(blobs[name])


def safe_name(name):
    require(isinstance(name, str) and name and "\\" not in name and "\x00" not in name,
            "invalid member name")
    path = PurePosixPath(name)
    require(not path.is_absolute() and all(p not in ("", ".", "..") for p in name.split("/"))
            and str(path) == name, "unsafe member path: " + name)
    return name


def check_inventory(blobs):
    prefix='records/' if MANIFEST not in blobs and 'records/'+MANIFEST in blobs else ''
    manifest=prefix+MANIFEST;index=document(blobs,manifest)
    require(isinstance(index,dict) and {prefix+n for n in index}==set(blobs)-{manifest},'raw member inventory')
    for name,record in index.items():
        safe_name(name);require(isinstance(record,dict) and set(record)=={'bytes','sha256'} and type(record['bytes']) is int and len(blobs[prefix+name])==record['bytes'] and isinstance(record['sha256'],str) and HASH.fullmatch(record['sha256']) and sha(blobs[prefix+name])==record['sha256'],'raw member SHA256/bytes: '+name)
    return len(index)


def read_archive(raw):
    require(len(raw) <= 128 * 1024 * 1024, "compressed archive bound")
    blobs, seen, total = {}, set(), 0
    with tarfile.open(fileobj=io.BytesIO(raw), mode="r:xz") as archive:
        for member in archive:
            name = safe_name(member.name.rstrip("/") if member.isdir() else member.name)
            require(name not in seen, "duplicate archive member: " + name)
            seen.add(name)
            require(member.isdir() or member.isfile(), "archive links or special members: " + name)
            if member.isdir():
                continue
            total += member.size
            require(0 <= member.size <= 16 * 1024 * 1024 and total <= 256 * 1024 * 1024
                    and len(blobs) < 10000, "unpacked archive bound")
            stream = archive.extractfile(member)
            require(stream is not None, "unreadable archive member")
            blob = stream.read()
            require(len(blob) == member.size, "truncated archive member")
            blobs[name] = blob
    check_inventory(blobs)
    return blobs


def load(root):
    raw = (root / "raw.tar.xz").read_bytes()
    receipts = []
    for line in (root / "SHA256SUMS").read_text().splitlines():
        match = re.fullmatch(r"([0-9a-f]{64}) [ *](.+)", line)
        require(match is not None, "invalid package SHA256SUMS record")
        safe_name(match[2])
        if match[2] == "raw.tar.xz":
            receipts.append(match[1])
    require(len(receipts) == 1 and receipts[0] == sha(raw), "raw archive SHA256 binding")
    return read_archive(raw)


def apply_unified_patch(patch, originals):
    """Apply exact Git unified hunks, checking both offsets and every preimage."""
    outputs = {}
    blocks = re.split(rb"(?=^diff --git )", patch, flags=re.M)
    require(blocks[0] == b"", "unexpected patch prefix")
    for block in blocks[1:]:
        lines = block.splitlines(keepends=True)
        header = re.fullmatch(rb"diff --git a/(\S+) b/(\S+)\n", lines[0])
        require(header is not None and header[1] == header[2], "patch path identity")
        name = safe_name(header[1].decode())
        require(name in originals and name not in outputs, "patch changed-file set")
        source, output, cursor, i, hunks = originals[name].splitlines(keepends=True), [], 0, 1, 0
        expected_old = b"--- /dev/null\n" if not source else b"--- a/" + header[1] + b"\n"
        require(expected_old in lines and b"+++ b/" + header[1] + b"\n" in lines, "patch file headers")
        while i < len(lines):
            match = HUNK.fullmatch(lines[i])
            if match is None:
                require(lines[i].startswith((b"index ", b"new file mode ", b"--- ", b"+++ ")),
                        "unsupported patch header")
                i += 1
                continue
            old_count, new_count = int(match[2] or b"1"), int(match[4] or b"1")
            start = int(match[1]) - (1 if old_count else 0)
            new_start = int(match[3]) - (1 if new_count else 0)
            require(cursor <= start <= len(source), "patch old hunk range")
            output.extend(source[cursor:start])
            require(len(output) == new_start, "patch new hunk range")
            cursor, old, new = start, 0, 0
            i += 1
            while i < len(lines) and not lines[i].startswith(b"@@ "):
                line = lines[i]
                require(line[:1] in (b" ", b"+", b"-"), "unsupported patch hunk record")
                if line[:1] in (b" ", b"-"):
                    require(cursor < len(source) and source[cursor] == line[1:], "patch preimage")
                    cursor += 1
                    old += 1
                if line[:1] in (b" ", b"+"):
                    output.append(line[1:])
                    new += 1
                i += 1
            require((old, new) == (old_count, new_count), "patch hunk counts")
            hunks += 1
        require(hunks > 0, "patch lacks hunks")
        output.extend(source[cursor:])
        outputs[name] = b"".join(output)
    return outputs


def instructions(blob):
    return [(int(m[1], 16), m[2], m[3], line) for line in blob.decode().splitlines()
            if (m := INS.match(line))]


def block(text, anchor):
    """Locate braces after masking Zig strings and comments."""
    require(text.count(anchor) == 1, "unique source boundary: " + anchor)
    start = text.index(anchor)
    mask = re.sub(r'//[^\n]*|/\*[\s\S]*?\*/|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'',
                  lambda m: " " * len(m[0]), text)
    opening = mask.index("{", start)
    depth, cursor = 1, opening + 1
    while depth and cursor < len(mask):
        depth += (mask[cursor] == "{") - (mask[cursor] == "}")
        cursor += 1
    require(depth == 0, "closed source boundary")
    return text[start:opening], text[opening + 1:cursor - 1]


def check_result(result, published):
    require(result == published, "published replay result differs")


def reseal(blobs):
    prefix='records/' if MANIFEST not in blobs and 'records/'+MANIFEST in blobs else ''
    manifest=prefix+MANIFEST
    blobs[manifest]=json.dumps({name[len(prefix):]:{'bytes':len(blob),'sha256':sha(blob)} for name,blob in sorted(blobs.items()) if name!=manifest},sort_keys=True).encode()


def change_json(blobs, name, mutate):
    value = document(blobs, name)
    mutate(value)
    blobs[name] = json.dumps(value, sort_keys=True).encode()
