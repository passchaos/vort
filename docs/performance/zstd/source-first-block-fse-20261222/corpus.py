"""Check the extended ledgers and optionally reproduce their Silesia fixtures offline."""
import argparse
import ctypes
import hashlib
import json
from pathlib import Path
import zipfile


ROOT = Path(__file__).resolve().parent
INPUT_FIELDS = ("name", "size", "level", "input_bytes", "input_sha256", "encoded_bytes",
                "encoded_sha256", "input_first_byte")
SIZES_AND_CAPS = (("65536", 4096), ("1048576", 65536), ("full", 65536))


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def checked_bytes(data, size, sha, label):
    require(len(data) == size and digest(data) == sha, f"Size or SHA-256 mismatch for {label}")


def check_inputs(manifest, path):
    raw = path.read_bytes()
    sha = digest(raw)
    require(sha == manifest["provenance"]["extended_inputs_sha256"], f"Unexpected ledger {path}")
    inputs = json.loads(raw)
    cases = inputs["cases"]
    expected = manifest["cases"]
    require(set(cases) == set(expected), f"Different rows in {path}")
    gen = manifest["generator"]
    ref = inputs["reference"]
    require(ref["file_sha256"][ref["path"]] == gen["library_sha256"], "Different reference library")
    for field in ("version", "source_revision", "compiler", "flags", "header_sha256",
                  "asm_enabled", "build_system"):
        require(ref[field] == gen[field], f"Different reference {field}")
    for key, item in cases.items():
        row = expected[key]
        fixture = item["fixture"]
        projected = {field: fixture[field] for field in INPUT_FIELDS}
        projected["cap"] = item["cap"]
        require(projected == row, f"Different fixture metadata for {key}")
        require(fixture["scope"] == "silesia" and fixture["codec"] == "zstd", key)
        require(fixture["key"] == f"zstd/{row['name']}/{row['size']}/{row['level']}", key)
        require(fixture["generator"] == dict(api=gen["api"], version=gen["version"],
                                             level=row["level"]), f"Different producer for {key}")
    return sha


def check_archive(manifest, path):
    record = manifest["archive"]
    checked_bytes(path.read_bytes(), record["archive_bytes"], record["archive_sha256"], path)
    with zipfile.ZipFile(path) as archive:
        members = manifest["members"]
        require(sorted(archive.namelist()) == sorted(members), "Different ZIP members")
        for name, row in members.items():
            checked_bytes(archive.read(name), row["bytes"], row["sha256"], name)
    return record["archive_sha256"]


def check_frozen(manifest, directory):
    hashes = manifest["provenance"]
    for name, key in (("native-frozen.json", "native_frozen_sha256"),
                      ("receipt.json", "frozen_restoration_receipt_sha256"),
                      ("restore.py", "frozen_restore_script_sha256")):
        require(digest((directory / name).read_bytes()) == hashes[key], f"Changed frozen {name}")
    receipt = json.loads((directory / "receipt.json").read_bytes())
    require(receipt["counts"] == {"plaintext": 36, "encoded": 72}, "Different frozen counts")
    observed = {}
    for row in receipt["files"]:
        name = Path(row["path"]).name
        checked_bytes((directory / "fixtures" / name).read_bytes(), row["bytes"], row["sha256"], name)
        require(name not in observed, f"Duplicate frozen file {name}")
        observed[name] = (row["bytes"], row["sha256"])
    expected = {}
    for row in manifest["cases"].values():
        name = f"{row['name']}.{row['size']}"
        expected[f"{name}.plain"] = (row["input_bytes"], row["input_sha256"])
        expected[f"{name}.zstd.{row['level']}.wire"] = (row["encoded_bytes"], row["encoded_sha256"])
    require(observed == expected, "Frozen files differ from the extended inputs")
    return receipt["counts"]


def open_lib(generator, path):
    checked_bytes(path.read_bytes(), generator["library_bytes"], generator["library_sha256"], path)
    lib = ctypes.CDLL(str(path.resolve()))
    size = ctypes.c_size_t
    lib.ZSTD_versionString.argtypes = []
    lib.ZSTD_versionString.restype = ctypes.c_char_p
    require(lib.ZSTD_versionString().decode() == generator["version"], "Different runtime version")
    lib.ZSTD_compressBound.argtypes = [size]
    lib.ZSTD_compressBound.restype = size
    lib.ZSTD_compress.argtypes = [ctypes.c_void_p, size, ctypes.c_void_p, size, ctypes.c_int]
    lib.ZSTD_compress.restype = size
    lib.ZSTD_isError.argtypes = [size]
    lib.ZSTD_isError.restype = ctypes.c_uint
    return lib


def reproduce(manifest, corpus, library, frozen):
    lib = open_lib(manifest["generator"], library)
    encoded_bytes = 0
    generated = 0
    for name, member in manifest["members"].items():
        full = (corpus / name).read_bytes()
        checked_bytes(full, member["bytes"], member["sha256"], name)
        for size, cap in SIZES_AND_CAPS:
            plain = full if size == "full" else full[:int(size)]
            for level in (3, 19):
                key = f"{name}.{size}.L{level}.cap{cap}"
                row = manifest["cases"][key]
                checked_bytes(plain, row["input_bytes"], row["input_sha256"], f"{key} plaintext")
                require(plain[0] == row["input_first_byte"], f"Different first byte for {key}")
                capacity = lib.ZSTD_compressBound(len(plain))
                out = ctypes.create_string_buffer(capacity)
                count = lib.ZSTD_compress(out, capacity, plain, len(plain), level)
                require(not lib.ZSTD_isError(count), f"ZSTD_compress failed for {key}")
                encoded = out[:count]
                checked_bytes(encoded, row["encoded_bytes"], row["encoded_sha256"], key)
                if frozen:
                    wire = frozen / "fixtures" / f"{name}.{size}.zstd.{level}.wire"
                    require(wire.read_bytes() == encoded, f"Frozen wire differs for {key}")
                encoded_bytes += count
                generated += 1
    return {"verified_source_members": len(manifest["members"]), "wire_count": generated,
            "wire_bytes": encoded_bytes, "library_sha256": manifest["generator"]["library_sha256"],
            "direct_frozen_wire_comparisons": generated if frozen else 0}


def main():
    arg = argparse.ArgumentParser(description=__doc__)
    arg.add_argument("--inputs", required=True, action="extend", nargs="+", type=Path,
                     help="one or both preserved extended inputs.json files")
    arg.add_argument("--archive", type=Path, help="local original silesia.zip")
    arg.add_argument("--frozen", type=Path, help="local frozen registry containing fixtures/ and receipt.json")
    arg.add_argument("--corpus", type=Path, help="directory containing the 12 local Silesia files")
    arg.add_argument("--lib", type=Path, help="pinned default-ASM libzstd shared library for reproduction")
    args = arg.parse_args()
    if bool(args.corpus) != bool(args.lib):
        arg.error("--corpus and --lib must be supplied together")
    raw = (ROOT / "corpus.json").read_bytes()
    manifest = json.loads(raw)
    members = manifest["members"]
    require(len(members) == 12, "Expected 12 Silesia members")
    keys = {f"{name}.{size}.L{level}.cap{cap}" for name in members
            for size, cap in SIZES_AND_CAPS for level in (3, 19)}
    require(keys == set(manifest["cases"]), "Different 72-condition grid")
    report = {"schema": "vort.zstd-source-first-block.extended-corpus-verification.v1",
              "manifest_sha256": digest(raw), "verifier_sha256": digest(Path(__file__).read_bytes()),
              "conditions": len(keys), "input_ledger_sha256": [check_inputs(manifest, p) for p in args.inputs]}
    if args.archive:
        report["verified_zip_sha256"] = check_archive(manifest, args.archive)
    if args.frozen:
        report["verified_frozen_files"] = check_frozen(manifest, args.frozen)
    if args.corpus:
        report["reproduction"] = reproduce(manifest, args.corpus, args.lib, args.frozen)
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
