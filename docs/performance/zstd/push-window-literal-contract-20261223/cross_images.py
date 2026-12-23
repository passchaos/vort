"""Restore the exact original cross-target .image.gz files from Zstandard prefix patches.

restore(out, siblings) writes only tail-cross/records/*.image.gz in out. siblings
contains the published push-owned-history-screen-20261222 directory. pack()
can reproduce the concatenated patch object using the manifest's original CLI.
"""
import argparse
import gzip
import hashlib
import json
import os
from pathlib import Path
import struct
import subprocess
import tarfile
import tempfile
import zlib


HERE = Path(__file__).resolve().parent
OBJECT = "objects/cross-images.zst"


def digest(blob):
    return hashlib.sha256(blob).hexdigest()


def checked(blob, expected, label):
    if len(blob) != expected["size"] or digest(blob) != expected["sha256"]:
        raise ValueError(f"size or SHA-256 mismatch for {label}")
    return blob


def manifest():
    return json.loads((HERE / "cross-images.json").read_bytes())


def donor_files(recipe, siblings, work):
    dep = recipe["dependency"]
    source = Path(siblings) / dep["path"]
    sources = {}
    with source.open("rb") as stream:
        if source.stat().st_size != dep["size"]:
            raise ValueError(f"wrong source archive size for {source}")
        sha = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1 << 20), b""):
            sha.update(chunk)
        if sha.hexdigest() != dep["sha256"]:
            raise ValueError(f"wrong source archive SHA-256 for {source}")
        stream.seek(0)
        with tarfile.open(fileobj=stream, mode="r|xz") as archive:
            for member in archive:
                if member.name not in dep["members"]:
                    continue
                spec = dep["members"][member.name]
                if member.name in sources or not member.isfile() or member.size != spec["size"]:
                    raise ValueError(f"wrong donor member {member.name}")
                path = work / member.name
                with archive.extractfile(member) as reader:
                    path.write_bytes(checked(reader.read(), spec, member.name))
                sources[member.name] = path
    if sources.keys() != dep["members"].keys():
        raise ValueError("incomplete donor archive")
    return sources


def original_gzip(image, item):
    cfg = zlib.compressobj(9, zlib.DEFLATED, -15, 8, zlib.Z_DEFAULT_STRATEGY)
    body = cfg.compress(image) + cfg.flush()
    trailer = struct.pack("<II", zlib.crc32(image), len(image) & 0xFFFFFFFF)
    if trailer.hex() != item["gzip_trailer"]:
        raise ValueError(f"CRC/ISIZE mismatch for {item['path']}")
    data = bytes.fromhex(item["gzip_header"]) + body + trailer
    return checked(data, item, item["path"])


def restore(out, siblings):
    """Check the donor, deltas, images and gzip bytes before publishing any file."""
    recipe = manifest()
    obj = checked((HERE / OBJECT).read_bytes(), recipe["object"], OBJECT)
    out = Path(out)
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out, prefix=".cross-images-") as tmp:
        work = Path(tmp)
        sources = donor_files(recipe, siblings, work)
        ready = []
        pos = 0
        for item in recipe["files"]:
            ref = sources[item["against"]]
            delta = item["patch"]
            if delta["offset"] != pos:
                raise ValueError(f"unexpected patch offset for {item['path']}")
            chunk = checked(obj[pos:pos + delta["size"]], delta, item["id"])
            pos += len(chunk)
            patch = work / "current.patch.zst"
            patch.write_bytes(chunk)
            args = ["zstd", "-qd", "--long=25", "--patch-from=" + str(ref), "-c", str(patch)]
            image = checked(subprocess.check_output(args), item["image"], item["id"])
            raw = work / item["id"]
            raw.write_bytes(image)
            sources[item["id"]] = raw
            target = Path("tail-cross/records") / (item["id"] + ".image.gz")
            if target.as_posix() != item["path"]:
                raise ValueError(f"unexpected image path {item['path']}")
            zipped = work / target.name
            zipped.write_bytes(original_gzip(image, item))
            ready.append((zipped, out / target))
        if pos != len(obj):
            raise ValueError("unconsumed patch data")
        for zipped, target in ready:
            target.parent.mkdir(parents=True, exist_ok=True)
            os.replace(zipped, target)
    return len(ready)


def pack(source, siblings, destination):
    """Rebuild the frozen patch object from the original gzip files and public donor."""
    recipe = manifest()
    source = Path(source)
    destination = Path(destination)
    destination.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination, prefix=".cross-images-") as tmp:
        work = Path(tmp)
        inputs = donor_files(recipe, siblings, work)
        obj = bytearray()
        for item in recipe["files"]:
            gz = checked((source / item["path"]).read_bytes(), item, item["path"])
            data = checked(gzip.decompress(gz), item["image"], item["id"])
            if original_gzip(data, item) != gz:
                raise ValueError(f"cannot regenerate original gzip for {item['id']}")
            image = work / item["id"]
            image.write_bytes(data)
            ref = inputs[item["against"]]
            level = item["patch"]["level"]
            cmd = ["zstd", "-q"]
            if level > 19:
                cmd.append("--ultra")
            cmd += [f"-{level}", "--single-thread", "--long=25", "--patch-from=" + str(ref), str(image), "-c"]
            encoded = checked(subprocess.check_output(cmd), item["patch"], item["id"])
            if len(obj) != item["patch"]["offset"]:
                raise ValueError(f"unexpected pack offset for {item['id']}")
            obj.extend(encoded)
            inputs[item["id"]] = image
        checked(obj, recipe["object"], OBJECT)
        final = destination / OBJECT
        final.parent.mkdir(parents=True, exist_ok=True)
        candidate = work / "cross-images.zst"
        candidate.write_bytes(obj)
        os.replace(candidate, final)
    return len(obj)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    commands = cli.add_subparsers(dest="command", required=True)
    unpack = commands.add_parser("restore")
    unpack.add_argument("out", type=Path)
    unpack.add_argument("siblings", type=Path)
    repack = commands.add_parser("pack")
    repack.add_argument("source", type=Path)
    repack.add_argument("siblings", type=Path)
    repack.add_argument("destination", type=Path)
    args = cli.parse_args()
    if args.command == "restore":
        print(restore(args.out, args.siblings), "original gzip files restored")
    else:
        print(pack(args.source, args.siblings, args.destination), "patch bytes reproduced")
