"""Build matched fixture pairs from Silesia and the pinned libzstd."""
import ctypes as c
import hashlib
import json
from pathlib import Path
import sys

out, corpus, library = map(Path, sys.argv[1:])
out.mkdir(parents=True, exist_ok=True)
zstd = c.CDLL(str(library))
zstd.ZSTD_createCCtx.restype = c.c_void_p
zstd.ZSTD_freeCCtx.argtypes = [c.c_void_p]
zstd.ZSTD_compressSequences.argtypes = [
    c.c_void_p, c.c_void_p, c.c_size_t, c.c_void_p, c.c_size_t, c.c_void_p, c.c_size_t
]
zstd.ZSTD_compressSequences.restype = c.c_size_t
zstd.ZSTD_compress.argtypes = [c.c_void_p, c.c_size_t, c.c_void_p, c.c_size_t, c.c_int]
zstd.ZSTD_compress.restype = c.c_size_t
zstd.ZSTD_isError.argtypes = [c.c_size_t]
zstd.ZSTD_versionString.restype = c.c_char_p
assert zstd.ZSTD_versionString() == b"1.6.0"


def compress(data, external=False):
    dest = c.create_string_buffer(len(data) * 2 + 1024)
    if external:
        ctx = zstd.ZSTD_createCCtx()
        assert ctx
        try:
            # No external matches. The compressor chooses the literal encoding.
            size = zstd.ZSTD_compressSequences(ctx, dest, len(dest), None, 0, data, len(data))
        finally:
            zstd.ZSTD_freeCCtx(ctx)
    else:
        size = zstd.ZSTD_compress(dest, len(dest), data, len(data), 3)
    assert not zstd.ZSTD_isError(size)
    return dest.raw[:size]


def first_block(wire):
    flag = wire[4]
    single = bool(flag & 32)
    fs = (1 if single else 0, 2, 4, 8)[flag >> 6]
    pos = 5 + int(not single) + fs + (0, 1, 2, 4)[flag & 3]
    header = int.from_bytes(wire[pos:pos + 3], "little")
    assert header & 1
    kind = (header >> 1) & 3
    if kind != 2:
        return ["raw", "rle"][kind], None, None
    block = wire[pos + 3:pos + 3 + (header >> 3)]
    kind = block[0] & 3
    fmt = block[0] >> 2 & 3
    if kind < 2:
        width = (1, 2, 1, 3)[fmt]
        n = int.from_bytes(block[:width], "little") >> (3 if width == 1 else 4)
        ns = width + (n if kind == 0 else 1)
    else:
        width = (3, 3, 4, 5)[fmt]
        bits = (10, 10, 14, 18)[fmt]
        sizes = int.from_bytes(block[:width], "little")
        ns = width + ((sizes >> (4 + bits)) & ((1 << bits) - 1))
    count = block[ns]
    if count >= 128:
        count = (((count - 128) << 8) + block[ns + 1] if count != 255 else
                 int.from_bytes(block[ns + 1:ns + 3], "little") + 0x7f00)
    return "compressed", ["raw", "rle", "huffman", "treeless"][kind], count


rows = {}


def save(name, data, wire, expected, producer, origin):
    shape = first_block(wire)
    assert shape == expected, (name, shape, expected)
    (out / f"{name}.plain").write_bytes(data)
    (out / f"{name}.zst").write_bytes(wire)
    rows[name] = dict(shape=shape, producer=producer, origin=origin, plain_bytes=len(data),
                      wire_bytes=len(wire), plain_sha256=hashlib.sha256(data).hexdigest(),
                      wire_sha256=hashlib.sha256(wire).hexdigest())


mozilla = (corpus / "mozilla").read_bytes()
offset = mozilla.index(bytes(256))
data = mozilla[offset:offset + 256]
save("rle-zero", data, compress(data, True), ("compressed", "rle", 0),
     "ZSTD_compressSequences without external matches", f"mozilla[{offset}:{offset+256}]")

dickens = (corpus / "dickens").read_bytes()
data = dickens[4096:4160]
# A non-single-segment, 1 KiB window permits the compressed payload
# (literal header + real bytes + sequence count) to exceed the decoded size.
payload = ((len(data) << 4) | 4).to_bytes(2, "little") + data + bytes(1)
wire = bytes.fromhex("28 b5 2f fd 00 00") + ((len(payload) << 3) | 5).to_bytes(3, "little") + payload
save("raw-zero", data, wire, ("compressed", "raw", 0), "explicit RFC 8878 framing", "dickens[4096:4160]")

data = mozilla[0:8]
save("outer-raw", data, compress(data), ("raw", None, None), "ZSTD_compress(level=3)", "mozilla[0:8]")
data = mozilla[64:80]
save("raw-sequences", data, compress(data), ("compressed", "raw", 1),
     "ZSTD_compress(level=3)", "mozilla[64:80]")
for offset in range(0, 16384, 64):
    data = dickens[offset:offset + 512]
    wire = compress(data)
    shape = first_block(wire)
    if shape[:2] == ("compressed", "huffman") and shape[2] > 0:
        save("huffman-sequences", data, wire, shape, "ZSTD_compress(level=3)", f"dickens[{offset}:{offset+512}]")
        break
else:
    raise ValueError("No Huffman fixture with at least one sequence")
(out / "fixtures.json").write_text(json.dumps(rows, indent=2) + "\n")
