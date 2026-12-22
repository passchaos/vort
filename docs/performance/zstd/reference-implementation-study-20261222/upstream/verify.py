"""Verify the pinned excerpts, wire-header census and historical 1X exposure offline."""
import argparse
from collections import Counter
import gzip
import hashlib
import json
from pathlib import Path
import tarfile


ROOT = Path(__file__).resolve().parent
MAGIC = b"\x28\xb5\x2f\xfd"


def require(ok, label):
    if not ok:
        raise ValueError(label)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def le(data):
    return int.from_bytes(data, "little")


def frame_len(descriptor):
    single = bool(descriptor & 32)
    require(not descriptor & 24, "Unexpected reserved or unused frame bit")
    return 5 + (not single) + (0, 1, 2, 4)[descriptor & 3] + (int(single), 2, 4, 8)[descriptor >> 6]


def literal_shape(data):
    kind = data[0] & 3
    fmt = (data[0] >> 2) & 3
    if kind < 2:
        width = (1, 2, 1, 3)[fmt]
        regenerated = le(data[:width]) >> (3 if width == 1 else 4)
        return width, regenerated if kind == 0 else 1
    width = (3, 3, 4, 5)[fmt]
    bits = (10, 10, 14, 18)[fmt]
    return width, le(data[:width]) >> (4 + bits)


def seq_section(data):
    first = data[0]
    if first == 255:
        n, width = 0x7f00 + le(data[1:3]), 3
    elif first >= 128:
        n, width = ((first - 128) << 8) + data[1], 2
    else:
        n, width = first, 1
    require(len(data) >= width + bool(n), "Truncated sequence section")
    mode = data[width] if n else None
    require(mode is None or not mode & 3, "Reserved sequence mode bits")
    return n, width + bool(n), mode


def project(wire):
    require(wire.startswith(MAGIC), "Not a modern Zstandard frame")
    pos = frame_len(wire[4])
    frame = wire[:pos].hex()
    blocks = []
    while True:
        header = wire[pos:pos+3]
        require(len(header) == 3, "Truncated block header")
        value = le(header)
        kind, size = (value >> 1) & 3, value >> 3
        require(kind != 3, "Reserved block type")
        n = 1 if kind == 1 else size
        pos += 3
        body = wire[pos:pos+n]
        require(len(body) == n, "Truncated block")
        entry = [header.hex()]
        if kind == 2:
            width, payload = literal_shape(body)
            seq = body[width+payload:]
            count, used, _ = seq_section(seq)
            require(count or len(seq) == used, "Extra bytes after zero sequences")
            entry.extend((body[:width].hex(), seq[:used].hex()))
        blocks.append(entry)
        pos += n
        if value & 1:
            break
    require(len(wire) == pos + (4 if wire[4] & 4 else 0), "Unexpected frame length")
    return dict(frame=frame, blocks=blocks, footer=wire[pos:].hex())


def per_wire(row):
    head = bytes.fromhex(row["frame"])
    require(head.startswith(MAGIC) and len(head) == frame_len(head[4]), "Frame header")
    require(not head[4] & 3, "Unexpected dictionary ID in frozen cohort")
    stored = len(head)
    prior = [None] * 3
    counts = Counter()
    for i, entry in enumerate(row["blocks"]):
        header = bytes.fromhex(entry[0])
        v = le(header)
        k, size = (v >> 1) & 3, v >> 3
        require(len(header) == 3 and k < 3 and bool(v & 1) == (i + 1 == len(row["blocks"])), "Block header")
        stored += 3 + (1 if k == 1 else size)
        counts["all_blocks"] += 1
        if k < 2:
            require(len(entry) == 1, "Unexpected literal header")
            continue
        require(len(entry) == 3, "Missing compressed headers")
        lit, seq = map(bytes.fromhex, entry[1:])
        width, payload = literal_shape(lit)
        n, used, mode = seq_section(seq)
        require(width == len(lit) and used == len(seq) and width + payload + used <= size, "Header extent")
        if not n:
            require(width + payload + used == size, "Extra zero-sequence bytes")
            continue
        counts["sequence_blocks"] += 1
        counts["sequences"] += n
        modes = [(mode >> s) & 3 for s in (6, 4, 2)]
        effective = [old if m == 3 else m for m, old in zip(modes, prior)]
        require(None not in effective, "Repeat before prior table")
        prior = effective
        if 1 in effective:
            counts["rle_blocks"] += 1
            counts["sequences_in_rle_blocks"] += n
        counts["explicit_rle_fields"] += modes.count(1)
        counts["inherited_rle_fields"] += sum(m == 3 and e == 1 for m, e in zip(modes, effective))
    footer = bytes.fromhex(row["footer"])
    require(len(footer) == (4 if head[4] & 4 else 0) and stored + len(footer) == row["wire_bytes"], "Wire size")
    return counts


def census(rows):
    total = Counter(dict(all_blocks=0, sequence_blocks=0, sequences=0, rle_blocks=0, sequences_in_rle_blocks=0,
                         explicit_rle_fields=0, inherited_rle_fields=0))
    hits = []
    require(len({r["wire_sha256"] for r in rows}) == len(rows), "Duplicate cohort wire")
    for r in rows:
        found = per_wire(r)
        total.update(found)
        if found["rle_blocks"]:
            hits.append(dict(key=r["key"], blocks=found["rle_blocks"], sequences=found["sequences_in_rle_blocks"]))
    return dict(wires=len(rows), **total, affected_wires=len(hits),
                affected_members=sorted({hit["key"].split("/")[1] for hit in hits}), affected=hits)


def trace_histogram(path):
    histogram = Counter()
    frames = 0
    continuation = False
    with gzip.open(path, "rb") as stream:
        for line in stream:
            fields = line.split()
            if fields[0] == b"b":
                base, start = int(fields[3]), int(fields[9])
                if base == start == 0:
                    frames += 1
                    if frames == 2:
                        break
                continuation = base > 0
            elif continuation:
                require(fields[0] in (b"s", b"o"), "Sequence trace")
                histogram[int(fields[2])] += 1
    require(frames >= 1, "Empty trace")
    return {str(k): v for k,v in sorted(histogram.items())}


def exposure(histogram):
    h = {int(k): v for k,v in histogram.items()}
    return dict(continuation_sequences=sum(h.values()), nonempty_runs=sum(n for k,n in h.items() if k),
                literal_bytes=sum(k*n for k,n in h.items()), runs_at_least_five=sum(n for k,n in h.items() if k >= 5),
                literal_bytes_in_runs_at_least_five=sum(k*n for k,n in h.items() if k >= 5))


def verify_sources(metadata):
    archive = ROOT / "source-files.tar.xz"
    require(sha(archive.read_bytes()) == metadata["archive_sha256"], "Source archive digest")
    with tarfile.open(archive, "r:xz") as tf:
        require(sorted(tf.getnames()) == sorted(metadata["files"]), "Source archive inventory")
        official = json.load(tf.extractfile("provenance/v1.21.0.info"))
        receipt = json.load(tf.extractfile("provenance/source-receipt.json"))
        go = metadata["revisions"]["klauspost"]
        tag = tf.extractfile("provenance/v1.21.0.ls-remote").read().decode().split()
        require(official["Version"] == go["tag"] and official["Origin"] == go["module_origin"]
                and tag == [go["revision"], "refs/tags/" + go["tag"]]
                and official["Origin"]["Hash"] == go["revision"] and official["Origin"]["Ref"] == tag[1],
                "Different Go tag or module origin")
        require(receipt["origin"] == go["raw_base"] ==
                f"https://raw.githubusercontent.com/{go['project']}/{go['revision']}/", "Wrong source origin")
        for name, item in metadata["files"].items():
            raw = tf.extractfile(name).read()
            require(len(raw) == item["bytes"] and sha(raw) == item["sha256"], name)
            obj = b"blob " + str(len(raw)).encode() + b"\0" + raw
            require(hashlib.sha1(obj).hexdigest() == item["git_blob"], name)
            project, filename = name.split("/", 1)
            if project in metadata["revisions"]:
                repo = metadata["revisions"][project]
                url = f"https://github.com/{repo['project']}/blob/{repo['revision']}/{filename}"
                require(item["url"] == url, "Wrong pinned file URL")
                if project == "klauspost" and filename != "LICENSE":
                    require(receipt["files"][filename] == [len(raw), sha(raw)], "Original raw receipt")
            lines = raw.splitlines(keepends=True)
            for span in item.get("passages", []):
                lo, hi = span["lines"]
                require(1 <= lo <= hi <= len(lines) and sha(b"".join(lines[lo-1:hi])) == span["sha256"]
                        and span["url"] == f"{item['url']}#L{lo}-L{hi}", name)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--inputs", type=Path, nargs=2, metavar=("SOURCE", "MIXED"),
                    help="optionally check the two original inputs.json ledgers and rerun on their frozen wire bytes")
    ap.add_argument("--wire-dir", action="append", type=Path, default=[],
                    help="also search this directory for fixtures by original basename or SHA-256")
    ap.add_argument("--wire-cohort", choices=["ordinary_source", "mixed_size"],
                    help="restrict full-wire checks with --wire-dir to one cohort; both header ledgers still replay")
    ap.add_argument("--trace", type=Path, help="optionally rebuild the histogram from the original geometry-full.trace.gz")
    args = ap.parse_args()
    if args.wire_cohort and (not args.wire_dir or args.inputs):
        ap.error("--wire-cohort requires --wire-dir alone")
    m = json.loads((ROOT / "sources.json").read_bytes())
    verify_sources(m)
    archive = (ROOT / "wire-headers.json.gz").read_bytes()
    require(sha(archive) == m["wire_headers_sha256"], "Header archive digest")
    cohorts = json.loads(gzip.decompress(archive))
    wire_sets = [{r["wire_sha256"] for r in rows} for rows in cohorts.values()]
    require(m["cohort_overlap"] == dict(shared_wire_hashes=len(set.intersection(*wire_sets)),
                                        distinct_wire_hashes=len(set.union(*wire_sets))), "Wire overlap")
    for i, name in enumerate(("ordinary_source", "mixed_size")):
        rows = cohorts[name]
        if args.inputs:
            ledger = args.inputs[i].read_bytes()
            require(sha(ledger) == m["cohorts"][name]["inputs_sha256"], "Frozen ledger")
            cases = json.loads(ledger)["cases"]
            require(set(cases) == {r["condition"] for r in rows}, "Ledger cases differ")
        if args.inputs or (args.wire_dir and args.wire_cohort in (None, name)):
            for row in rows:
                options = [d/n for d in args.wire_dir for n in (row["filename"], row["wire_sha256"])]
                if args.inputs:
                    fx = cases[row["condition"]]["fixture"]
                    require((row["wire_bytes"], row["wire_sha256"], row["key"]) ==
                            (fx["encoded_bytes"],fx["encoded_sha256"],fx["key"]), "Different wire")
                    options.append(Path(fx["encoded_input_path"]))
                filename = next((p for p in options if p.is_file()), None)
                require(filename is not None, f"Missing {row['filename']}")
                wire = filename.read_bytes()
                require(sha(wire) == row["wire_sha256"] and len(wire) == row["wire_bytes"], str(filename))
                require(project(wire) == {k:row[k] for k in ("frame","blocks","footer")}, "Different projection")
        result = census(rows)
        require(result == m["cohorts"][name]["result"], name)
        print(name, result["wires"], "wires;", result["rle_blocks"], "/", result["sequence_blocks"],
              "sequence blocks using RLE;", result["sequences_in_rle_blocks"], "/", result["sequences"], "sequences")
    trace = m["proposal"]["exposure"]
    if args.trace:
        require(sha(args.trace.read_bytes()) == trace["trace_sha256"] and
                trace_histogram(args.trace) == trace["literal_run_histogram"], "Original trace differs")
    require(exposure(trace["literal_run_histogram"]) == trace["counts"], "Exposure differs")
    print("Verified", len(m["files"]), "source/provenance files and the continuation literal histogram.")


if __name__ == "__main__":
    main()
