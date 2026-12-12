#!/usr/bin/env python3
"""Extract the pinned zlib-ng fixtures used by the opt-in Source differential.

From the repository root, run:

    corpus=$(mktemp -d)
    python3 tools/deflate/prepare_source_decode_corpus.py "$HOME/Work/zlib-ng" "$corpus"
    VORT_DEFLATE_UPSTREAM_CORPUS="$corpus" zig build -j2 run-deflate-wrapped-source-decode-diff

For a zlib-ng compatibility build, pass -Dzlib-ng-root to the same Zig command.
"""

import argparse
import pathlib
import re
import subprocess
import zlib


UPSTREAM = "a04670521df1c4274a23b7fc78478509838f74a2"
MAX_PLAIN_BYTES = 1 << 20
INFCOVER = {
    "fixed": -15,
    "stored": -15,
    "pull 17": -15,
    "long code": -15,
    "length extra": -15,
    "long distance and extra": -15,
    "window end": -15,
    "inflate_fast TYPE return": -15,
    "copy direct from output": -15,
    "check adler32": 15,
    "check gzip length": 31,
}


def read_upstream(checkout, path):
    return subprocess.check_output(["git", "-C", checkout, "show", f"{UPSTREAM}:{path}"])


def fixtures(checkout):
    source = read_upstream(checkout, "test/infcover.c").decode()
    pattern = r'\b(?:inf|try)\(\s*((?:"[0-9a-fA-F ]*"\s*)+),\s*"([^"]+)"'
    vectors = {
        name: bytes(int(word, 16) for word in re.findall(r"[0-9a-fA-F]+", hex_strings))
        for hex_strings, name in re.findall(pattern, source)
        if name in INFCOVER
    }
    for name, bits in INFCOVER.items():
        yield name, bits, vectors[name]

    pack_source = read_upstream(checkout, "test/test_inflate_gh_1600.cc").decode()
    pack_object = re.search(r"packobj\[\] = \{([^}]+)\}", pack_source).group(1)
    pack_wire = bytes(int(word, 16) for word in re.findall(r"0x[0-9a-fA-F]+", pack_object))
    yield "GH-1600 git pack object", 15, pack_wire
    yield "GH-979 pigz-2.6.tar.gz", 31, read_upstream(checkout, "test/GH-979/pigz-2.6.tar.gz")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("checkout", type=pathlib.Path, help="zlib-ng checkout containing the pinned commit")
    parser.add_argument("output_dir", type=pathlib.Path)
    args = parser.parse_args()
    args.output_dir.mkdir(parents=True, exist_ok=True)

    print(f"upstream={UPSTREAM} plaintext_reference={zlib.ZLIB_RUNTIME_VERSION}")
    for name, bits, wire in fixtures(args.checkout):
        decoder = zlib.decompressobj(bits)
        plain = decoder.decompress(wire, MAX_PLAIN_BYTES + 1)
        if not decoder.eof or decoder.unconsumed_tail or len(plain) > MAX_PLAIN_BYTES:
            raise ValueError(f"{name} did not decode completely within {MAX_PLAIN_BYTES} bytes")
        (args.output_dir / f"{name}.wire").write_bytes(wire)
        (args.output_dir / f"{name}.plain").write_bytes(plain)
        print(f"{name} wire={len(wire)} member={len(wire) - len(decoder.unused_data)} plain={len(plain)}")


if __name__ == "__main__":
    main()
