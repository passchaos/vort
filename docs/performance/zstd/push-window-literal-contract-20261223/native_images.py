"""Restore three original compressed contract ELF files from one published donor and BSDIFF40.

restore(out, siblings) uses only the Python standard library. The optional build
command accepts the pinned, prebuilt Ubuntu bsdiff executable to reproduce the
three standard patches from original files.
"""
import argparse
import bz2
import ctypes
import ctypes.util
import gzip
import hashlib
import json
import lzma
import os
from pathlib import Path
import struct
import subprocess
import tarfile
import tempfile
import zlib

HERE = Path(__file__).resolve().parent
MANIFEST = HERE / "native-images.json"
DONOR = {
    "archive": "push-owned-history-screen-20261222/objects/contract-images.tar.xz",
    "archive_sha256": "c612b166a53214ba1afd0d34467b347f33ac50806d4d02ca03d2bbca5156543a",
    "member": "base.so",
    "size": 10487760,
    "sha256": "ef7d3fed8b721ec59abbfbbc5875c316c910db3a23f15900e6f8d965cb7c746e",
}
GENERATOR = {
    "package": "Ubuntu bsdiff 4.3-23 amd64",
    "url": "https://archive.ubuntu.com/ubuntu/pool/universe/b/bsdiff/bsdiff_4.3-23_amd64.deb",
    "deb_sha256": "74359bc075366cd244dfdfa64b2cb1fcef0ecd00da45ff4a699349d09a6970d6",
    "member": "usr/bin/bsdiff",
    "executable_sha256": "6ae0f6bb3e47193eb14c62be3ea1eee164cfe1974f7fc7479b8beaa50aa9d0d9",
}
# Stable dependency order. Each tuple holds the target, its reference and its original path.
LAYOUT = (
    ("transitions-base", "published-base", "tail-transitions/executables/base.so.gz"),
    ("cross-base", "transitions-base", "tail-cross/records/native-base.so.xz"),
    ("transitions-tail", "transitions-base", "tail-transitions/executables/tail.so.gz"),
)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def check(condition, message):
    if not condition:
        raise ValueError(message)


def require_hash(data, expected, label):
    check(digest(data) == expected, "SHA-256 mismatch for " + label)
    return data


def published_base(siblings):
    archive = Path(siblings) / DONOR["archive"]
    require_hash(archive.read_bytes(), DONOR["archive_sha256"], str(archive))
    with tarfile.open(archive, "r:xz") as bundle:
        member = bundle.getmember(DONOR["member"])
        check(member.isfile() and member.size == DONOR["size"], "unexpected public ELF member")
        raw = bundle.extractfile(member).read()
    return require_hash(raw, DONOR["sha256"], DONOR["member"])


def off64(data, pos):
    """BSDIFF40 signed-magnitude little-endian offset."""
    unsigned = struct.unpack_from("<Q", data, pos)[0]
    return -(unsigned & ((1 << 63) - 1)) if unsigned >> 63 else unsigned


def apply_bsdiff(source, patch, expected_size):
    check(len(patch) >= 32 and patch[:8] == b"BSDIFF40", "invalid BSDIFF40 header")
    controls_size, differences_size, size = (off64(patch, pos) for pos in (8, 16, 24))
    check(controls_size >= 0 and differences_size >= 0 and size == expected_size, "unexpected BSDIFF40 size")
    cut = 32 + controls_size
    end = cut + differences_size
    check(end <= len(patch), "truncated BSDIFF40 blocks")
    controls = bz2.decompress(patch[32:cut])
    differences = bz2.decompress(patch[cut:end])
    extras = bz2.decompress(patch[end:])
    check(len(controls) % 24 == 0 and len(differences) + len(extras) == size, "inconsistent BSDIFF40 streams")
    output = bytearray()
    old = diff = extra = 0
    for pos in range(0, len(controls), 24):
        add, insert, seek = (off64(controls, pos+i) for i in (0, 8, 16))
        check(add >= 0 and insert >= 0 and diff+add <= len(differences) and extra+insert <= len(extras),
              "invalid BSDIFF40 operation")
        row = bytearray(differences[diff:diff+add])
        # BSDIFF40 treats out-of-bounds donor bytes as zero.
        lo, hi = max(0, -old), min(add, len(source)-old)
        if lo < hi:
            row[lo:hi] = bytes((x+y) & 255 for x,y in zip(row[lo:hi], source[old+lo:old+hi]))
        output.extend(row)
        output.extend(extras[extra:extra+insert])
        old += add + seek
        diff += add
        extra += insert
    check((len(output), diff, extra) == (size, len(differences), len(extras)), "incomplete BSDIFF40 output")
    return bytes(output)


def rewrap(raw, wrapper):
    if wrapper["format"] == "xz":
        check(wrapper == {"format": "xz", "check": "CRC64", "preset": 1}, "unexpected XZ recipe")
        return lzma.compress(raw, format=lzma.FORMAT_XZ, check=lzma.CHECK_CRC64, preset=1)
    check(wrapper["format"] == "gzip" and wrapper["level"] == 3 and wrapper["header_hex"] == "1f8b08000000000000ff",
          "unexpected gzip recipe")
    # Using our recorded 10-byte header avoids the standard library's platform- and version-dependent OS byte.
    enc = zlib.compressobj(3, zlib.DEFLATED, -15, 8, zlib.Z_DEFAULT_STRATEGY)
    return (bytes.fromhex(wrapper["header_hex"]) + enc.compress(raw) + enc.flush()
            + struct.pack("<II", zlib.crc32(raw) & 0xffffffff, len(raw) & 0xffffffff))


def restore(out, siblings):
    """Materialize all three original paths under out and return their compressed SHA-256 values."""
    out = Path(out)
    meta = json.loads(MANIFEST.read_bytes())
    check(meta["schema"] == "vort.native-contract-images.v1" and meta["donor"] == DONOR, "unexpected donor or schema")
    rows = meta["images"]
    check(len(rows) == len(LAYOUT), "unexpected native object count")
    sources = {"published-base": published_base(siblings)}
    pending = {}
    for (role, base, path), rec in zip(LAYOUT, rows):
        filename = "objects/native-" + role + ".bsdiff"
        check((rec["role"], rec["base"], rec["path"], rec["patch"]) == (role, base, path, filename),
              "unexpected native object mapping")
        patch = require_hash((HERE/filename).read_bytes(), rec["patch_sha256"], filename)
        check(len(patch) == rec["patch_bytes"], "unexpected native patch length")
        raw = apply_bsdiff(sources[base], patch, rec["elf_bytes"])
        require_hash(raw, rec["elf_sha256"], path + " ELF")
        check(raw.startswith(b"\x7fELF"), "restored payload is not an ELF file")
        sources[role] = raw
        data = rewrap(raw, rec["wrapper"])
        require_hash(data, rec["original_sha256"], path + " original compressed bytes")
        check(len(data) == rec["original_bytes"], "unexpected original compressed length")
        pending[path] = data
    for path, data in pending.items():
        dest = out/path
        dest.parent.mkdir(parents=True, exist_ok=True)
        if dest.is_file() and dest.read_bytes() == data:
            continue
        with tempfile.NamedTemporaryFile(dir=dest.parent, prefix=".native-image-", delete=False) as f:
            staged = Path(f.name)
            try:
                f.write(data)
                f.flush()
                os.fchmod(f.fileno(), 0o644)
                os.replace(staged, dest)
            finally:
                staged.unlink(missing_ok=True)
    return {path: digest(data) for path,data in pending.items()}


def build(originals, siblings, bsdiff):
    require_hash(bsdiff.read_bytes(), GENERATOR["executable_sha256"], str(bsdiff))
    objects = HERE/"objects"
    objects.mkdir(exist_ok=True)
    rows = []
    with tempfile.TemporaryDirectory(prefix="native-build-", dir=objects) as work:
        work = Path(work)
        (work/"published-base").write_bytes(published_base(siblings))
        for role, base, path in LAYOUT:
            packed = (originals/path).read_bytes()
            if path.endswith(".xz"):
                wrapper = {"format": "xz", "check": "CRC64", "preset": 1}
                raw = lzma.decompress(packed)
            else:
                wrapper = {"format": "gzip", "level": 3, "header_hex": packed[:10].hex()}
                raw = gzip.decompress(packed)
            check(rewrap(raw, wrapper) == packed, "recompression differs for " + path)
            (work/role).write_bytes(raw)
            filename = "objects/native-" + role + ".bsdiff"
            output = work/(role+".bsdiff")
            subprocess.run([bsdiff.resolve(), work/base, work/role, output], check=True)
            patch = output.read_bytes()
            check(apply_bsdiff((work/base).read_bytes(), patch, len(raw)) == raw, "BSDIFF40 regeneration mismatch")
            rows.append({"role": role, "base": base, "path": path, "elf_bytes": len(raw), "elf_sha256": digest(raw),
                         "original_bytes": len(packed), "original_sha256": digest(packed), "wrapper": wrapper,
                         "patch": filename, "patch_bytes": len(patch), "patch_sha256": digest(patch)})
        for row in rows:
            os.replace(work/(row["role"]+".bsdiff"), HERE/row["patch"])
    lib = ctypes.CDLL(ctypes.util.find_library("lzma"))
    lib.lzma_version_string.restype = ctypes.c_char_p
    meta = {"schema": "vort.native-contract-images.v1", "donor": DONOR, "generator": GENERATOR,
            "compression_libraries_at_pack": {"zlib": zlib.ZLIB_RUNTIME_VERSION, "liblzma": lib.lzma_version_string().decode()},
            "images": rows, "original_bytes": sum(r["original_bytes"] for r in rows),
            "patch_bytes": sum(r["patch_bytes"] for r in rows)}
    MANIFEST.write_text(json.dumps(meta, indent=2)+"\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="op", required=True)
    unpack = sub.add_parser("restore")
    unpack.add_argument("out", type=Path)
    generate = sub.add_parser("build")
    generate.add_argument("originals", type=Path)
    generate.add_argument("--bsdiff", type=Path, required=True)
    for p in (unpack, generate):
        p.add_argument("--siblings", type=Path, required=True)
    args = parser.parse_args()
    if args.op == "build":
        build(args.originals, args.siblings, args.bsdiff)
    else:
        print(json.dumps(restore(args.out, args.siblings), sort_keys=True))
