"""Pack or restore the original tail-public experiment. Restore needs no Git checkout or build tree."""
import argparse
import ctypes
import ctypes.util
import hashlib
import io
import json
from pathlib import Path, PurePosixPath
import re
import struct
import subprocess
import sys
import tarfile
import tempfile
import zlib


HERE = Path(__file__).resolve().parent
INDEX = HERE / "public-files.json"
LOCAL = "objects/public-records.tar.xz"
ORIGINAL_SEAL = "4ccf848043be755178ed5760d418fd0181ff47fc58dda507580ad608390c4455"
WIRES = "push-owned-history-screen-20261222/objects/wires.tar.xz"
WIRES_SHA = "8de774c0f4e7a5aa3801821c594efc8b27fad06b9d67f76fbe2953a220966f36"
DONOR_WIRE = "fixtures/dickens-1m.on"
FULL_MEMBER = "dickens-full.zst"
DELTA_MEMBER = "dickens-1m.zst.delta"
HEADER = bytes.fromhex("1f8b08000000000000ff")
PLACEMENT = "push-window-literal-placement-20261223"
PLACEMENT_SUM = "bfdca201ab96cda1f38b4a2f7df3f419f1d9b50e05c87035dd8dfad50536dc59"
PLACEMENT_RECORDS = "e9802330f30920776597d4afd3eb8271c498b86253f66cd717ee79073e4fd518"
PLACEMENT_MEMBERS = {"production.json":"window-tail-release-screen/build.json",
                     "production.patch":"window-tail-release-screen/candidate.patch"}


def sha(data):
    return hashlib.sha256(data).hexdigest()


def require(condition, message):
    if not condition:
        raise ValueError(message)


def child(name):
    p = PurePosixPath(name)
    require(name == p.as_posix() and not p.is_absolute() and p.parts and ".." not in p.parts, "invalid package path: " + name)
    return name


def original_paths(manifest):
    require(sha(manifest) == ORIGINAL_SEAL, "unexpected tail-public SHA256SUMS")
    rows = {}
    for line in manifest.decode().splitlines():
        sig, name = line.split("  ", 1)
        require(re.fullmatch("[0-9a-f]{64}", sig) and child(name) not in rows, "invalid manifest entry")
        rows[name] = sig
    require("SHA256SUMS" not in rows and len(rows) == 500, "unexpected original inventory")
    rows["SHA256SUMS"] = ORIGINAL_SEAL
    return rows


def verify_data(data, signature, label):
    require(sha(data) == signature, "digest mismatch: " + label)
    return data


def packed_gzip(plain):
    # Original Python gzip.compress level 4, mtime=0, fixed XFL and OS (255).
    encoder = zlib.compressobj(4, zlib.DEFLATED, -15)
    body = encoder.compress(plain) + encoder.flush()
    return HEADER + body + struct.pack("<II", zlib.crc32(plain), len(plain) & 0xffffffff)


def read_members(path, expected_sha, wanted=None):
    payload = verify_data(path.read_bytes(), expected_sha, path.name)
    found = {}
    seen = set()
    with tarfile.open(fileobj=io.BytesIO(payload), mode="r:xz") as archive:
        for member in archive:
            name = child(member.name)
            require(member.isfile() and name not in seen, "duplicate or non-file member: " + name)
            seen.add(name)
            if wanted is None or name in wanted:
                found[name] = archive.extractfile(member).read()
    if wanted is not None:
        require(set(found) == set(wanted), "missing wire archive member")
    return found


def disassemble_gzip(data):
    require(data.startswith(HEADER), "unsupported original gzip header")
    decoder = zlib.decompressobj(31)
    plain = decoder.decompress(data) + decoder.flush()
    require(decoder.eof and not decoder.unused_data and not decoder.unconsumed_tail, "invalid gzip member")
    require(packed_gzip(plain) == data, "level-4 replay differs from original gzip bytes")
    return plain


def placement_data(folder):
    verify_data((folder/"SHA256SUMS").read_bytes(),PLACEMENT_SUM,PLACEMENT+"/SHA256SUMS")
    records=read_members(folder/"records.tar.xz",PLACEMENT_RECORDS,list(PLACEMENT_MEMBERS.values()))
    return {name:records[member] for name,member in PLACEMENT_MEMBERS.items()}


def zstd_decode(src, size, dictionary=b""):
    # The checked delta is a Zstd frame with the full wire as a raw reference dictionary.
    require(0 < size <= 16 * 1024 * 1024, "unexpected output size")
    path = ctypes.util.find_library("zstd")
    if not path:
        raise RuntimeError("restoring the checked wire and raw fixtures requires libzstd")
    lib = ctypes.CDLL(path)
    ptr, count = ctypes.c_void_p, ctypes.c_size_t
    lib.ZSTD_createDCtx.argtypes = []
    lib.ZSTD_createDCtx.restype = ptr
    lib.ZSTD_freeDCtx.argtypes = [ptr]
    lib.ZSTD_freeDCtx.restype = count
    lib.ZSTD_decompress_usingDict.argtypes = [ptr, ptr, count, ptr, count, ptr, count]
    lib.ZSTD_decompress_usingDict.restype = count
    dest = ctypes.create_string_buffer(size)
    ctx = lib.ZSTD_createDCtx()
    if not ctx:
        raise MemoryError("ZSTD_createDCtx")
    try:
        actual = lib.ZSTD_decompress_usingDict(ctx, dest, size, src, len(src), dictionary or None, len(dictionary))
        require(actual == size, "libzstd failed to reconstruct a registered original")
        return dest.raw
    finally:
        lib.ZSTD_freeDCtx(ctx)


def local_archive(chunks):
    with io.BytesIO() as stream:
        with tarfile.open(fileobj=stream, mode="w:xz", preset=6) as tar:
            for name, data in sorted(chunks.items()):
                entry = tarfile.TarInfo(name)
                entry.size = len(data)
                entry.mtime = 0
                entry.mode = 0o644
                tar.addfile(entry, io.BytesIO(data))
        return stream.getvalue()


def pack(original, siblings, placement=None):
    original, siblings = Path(original), Path(siblings)
    manifest = (original / "SHA256SUMS").read_bytes()
    expected = original_paths(manifest)
    require(set(expected) == {p.relative_to(original).as_posix() for p in original.rglob("*") if p.is_file()}, "incomplete original acquisition")
    original_bytes = {name: verify_data((original/name).read_bytes(), sig, name) for name,sig in expected.items()}
    raw = {name:dict(wire=name.removesuffix(".raw")+".on", size=len(data))
           for name,data in original_bytes.items() if name.startswith("fixtures/") and name.endswith(".raw")}
    donor = read_members(siblings / WIRES, WIRES_SHA, [FULL_MEMBER, DELTA_MEMBER])
    checked_wire = zstd_decode(donor[DELTA_MEMBER], len(original_bytes[DONOR_WIRE]), donor[FULL_MEMBER])
    verify_data(checked_wire, expected[DONOR_WIRE], DONOR_WIRE)
    for name, desc in raw.items():
        verify_data(zstd_decode(original_bytes[desc["wire"]], desc["size"]), expected[name], name)
    for name,data in placement_data(placement or siblings/PLACEMENT).items():
        verify_data(data,expected[name],name)
    omit = {expected[n] for n in [DONOR_WIRE, *raw, *PLACEMENT_MEMBERS]}
    first = {}
    chunks = {}
    gzip_files = []
    for name,data in sorted(original_bytes.items()):
        sig = expected[name]
        if name.endswith(".jsonl.gz"):
            gzip_files.append(name)
        if sig in omit or sig in first:
            continue
        first[sig] = name
        if name.endswith(".jsonl.gz"):
            chunks["expanded/"+name] = disassemble_gzip(data)
        else:
            chunks["verbatim/"+name] = data
    archive = local_archive(chunks)
    (HERE / LOCAL).parent.mkdir(exist_ok=True)
    (HERE / LOCAL).write_bytes(archive)
    unique_gzip = {expected[n] for n in gzip_files}
    index = dict(schema="vort.zstd.window-literal-contract.public-files.v1",
        manifest_sha256=ORIGINAL_SEAL, original_files=len(expected), original_bytes=sum(map(len,original_bytes.values())),
        original_unique_byte_streams=len(set(expected.values())), gzip_paths=len(gzip_files),
        gzip_unique_streams=len(unique_gzip), gzip_original_path_bytes=sum(len(original_bytes[n]) for n in gzip_files),
        gzip_header_hex=HEADER.hex(), gzip_level=4, zlib_pack_runtime=zlib.ZLIB_RUNTIME_VERSION,
        local=dict(path=LOCAL, sha256=sha(archive), bytes=len(archive),members=len(chunks)),
        placement=dict(package=PLACEMENT,manifest_sha256=PLACEMENT_SUM,archive="records.tar.xz",
                       archive_sha256=PLACEMENT_RECORDS,members=PLACEMENT_MEMBERS),
        donor=dict(path=WIRES, sha256=WIRES_SHA,full=FULL_MEMBER,delta=DELTA_MEMBER,
                   full_sha256=sha(donor[FULL_MEMBER]),delta_sha256=sha(donor[DELTA_MEMBER]),
                   derived_wire=DONOR_WIRE,wire_bytes=len(checked_wire)), raw_from_wire=raw)
    INDEX.write_text(json.dumps(index,indent=2,sort_keys=True)+"\n")
    return index


def restore(out, siblings):
    """Write exactly the 501 original files beneath out; siblings is docs/performance/zstd."""
    out, siblings = Path(out), Path(siblings)
    index = json.loads(INDEX.read_bytes())
    require(index["schema"]=="vort.zstd.window-literal-contract.public-files.v1" and
            index["manifest_sha256"]==ORIGINAL_SEAL and index["local"]["path"]==LOCAL, "wrong public index")
    dep = index["donor"]
    require((dep["path"],dep["sha256"],dep["full"],dep["delta"],dep["derived_wire"]) ==
            (WIRES,WIRES_SHA,FULL_MEMBER,DELTA_MEMBER,DONOR_WIRE), "wrong public donor")
    require(index["placement"]==dict(package=PLACEMENT,manifest_sha256=PLACEMENT_SUM,archive="records.tar.xz",
            archive_sha256=PLACEMENT_RECORDS,members=PLACEMENT_MEMBERS),"wrong placement donor")
    chunks = read_members(HERE / LOCAL, index["local"]["sha256"])
    expected = original_paths(chunks["verbatim/SHA256SUMS"])
    require(len(chunks)==index["local"]["members"], "local object inventory")
    values = {}
    for member,data in chunks.items():
        method,name = member.split("/",1)
        require(child(name) in expected and method in ("expanded","verbatim"), "unknown member "+member)
        if method=="expanded":
            require(name.endswith(".jsonl.gz"), "unknown expanded object")
            data = packed_gzip(data)
        sig = expected[name]
        require(sig not in values, "duplicate stored content")
        values[sig] = verify_data(data, sig, name)
    donor = read_members(siblings/WIRES, WIRES_SHA, [FULL_MEMBER,DELTA_MEMBER])
    for name,key in [(FULL_MEMBER,"full_sha256"),(DELTA_MEMBER,"delta_sha256")]:
        verify_data(donor[name],dep[key],name)
    values[expected[DONOR_WIRE]] = verify_data(zstd_decode(donor[DELTA_MEMBER],dep["wire_bytes"],donor[FULL_MEMBER]),expected[DONOR_WIRE],DONOR_WIRE)
    for name,data in placement_data(siblings/PLACEMENT).items():
        values[expected[name]]=verify_data(data,expected[name],name)
    for name,desc in index["raw_from_wire"].items():
        require(name in expected and desc["wire"] in expected, "unregistered decoded fixture")
        values[expected[name]] = verify_data(zstd_decode(values[expected[desc["wire"]]],desc["size"]),expected[name],name)
    require(set(values)==set(expected.values()) and len(expected)==index["original_files"] and
            sum(len(values[sig]) for sig in expected.values())==index["original_bytes"],"incomplete original payload")
    out.mkdir(parents=True, exist_ok=True)
    # Validate the whole source graph and destination before writing any files.
    for name,sig in expected.items():
        dest=out/name
        require(dest.resolve().is_relative_to(out.resolve()) and not dest.is_symlink(), "non-local destination: "+name)
        if dest.exists():
            require(dest.is_file() and sha(dest.read_bytes())==sig, "destination already differs: "+name)
    for name,sig in expected.items():
        dest=out/name
        if not dest.exists():
            dest.parent.mkdir(parents=True,exist_ok=True)
            dest.write_bytes(values[sig])
    return dict(files=len(expected),original_bytes=index["original_bytes"],manifest_sha256=ORIGINAL_SEAL)


def default_siblings():
    for p in (HERE.parent,HERE.parent.parent/"zstd"):
        if (p/WIRES).is_file():
            return p
    raise FileNotFoundError("pass --siblings pointing to the published Zstd study directory")


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pack",type=Path,metavar="ORIGINAL",help="rebuild the content archive from the original source directory")
    parser.add_argument("--out",type=Path,help="retain restored originals at this path")
    parser.add_argument("--siblings",type=Path)
    parser.add_argument("--pack-placement",type=Path,help="pack from a staged copy of the pinned placement sibling")
    parser.add_argument("--scratch",type=Path,help="parent for an independent temporary restoration")
    opt=parser.parse_args()
    siblings=opt.siblings or default_siblings()
    if opt.pack:
        print(json.dumps(pack(opt.pack,siblings,opt.pack_placement),indent=2))
        return
    def verify(folder):
        info=restore(folder,siblings)
        data=subprocess.check_output([sys.executable,"-I","-B",str(folder/"verify.py")])
        state=json.loads(data)
        require(state["files"]==500 and state["tail"]["pairs"]==234,"original verifier rejected the restored evidence")
        print(json.dumps(dict(**info,original_verifier=state),indent=2))
    if opt.out:
        verify(opt.out)
    else:
        with tempfile.TemporaryDirectory(dir=opt.scratch)as directory:
            verify(Path(directory))


if __name__=="__main__":
    main()
