# Decoder functional baseline on reference-produced streams, 2026-12-06

The decode performance work of December 6 changed the Deflate block loop,
the Zstd sequence loop and the Brotli tree handling. This note records a
smoke check of those decoders against streams produced by the reference
encoders with less common settings. It is a correctness check only; it makes
no performance claim.

## Producers and build

- `zstd` command line 1.4.8 (system).
- libbrotlienc 1.2.0 and zlib-ng 2.2 (`libz.so.1.3.2.zlib-ng`) from the
  local checkouts under `~/Work`, called through a small C program that
  uses `BrotliEncoderCompressStream` and `deflateInit2`.
- The decoders were built with Zig 0.16.0 in ReleaseSafe from a working copy
  of the December 6 sources. It differs from `7393a7336` in two equivalent
  local variations: the Zstd medium executor also reads its symbol fields
  from the table entry, and the Deflate header parser predates the
  error-path accounting fix. The entry points were `zstd.decodeFrameAlloc`,
  `zstd.decodeFrameAllocWithDictionary`, `br.decodeStreamIntoWithOptions`,
  `deflate.decodeZlibOrGzip`, `deflate.decodeZlibOrGzipWithDictionary`,
  `deflate.decodeRawAuto`, `deflate.decodeRawAutoWithDictionary` and
  `deflate.decodeGzipConcatenated`.

Every decoded output was compared byte for byte with the input.

## Zstd

Input `samba` (21,606,400 bytes) unless noted.

| Producer settings | Result |
| --- | --- |
| `--long=27 -3`, `--ultra -22`, `--no-check -3`, `--rsyncable -3`, `--fast=5 -3`, `--adapt -3`, `-0`, `-1` | match |
| `--long=31 --ultra -19` | match |
| empty input, one-byte input | match |
| two frames concatenated | both frames decoded |
| frame compressed with a dictionary trained by `zstd --train` from eleven 64 KiB prefixes | match with `decodeFrameAllocWithDictionary` |

`decodeFrameAlloc` accepts a window of 2^31 bytes. libzstd refuses a window
above 2^27 unless the caller raises `ZSTD_d_windowLogMax`; Vort decodes into
a caller-provided buffer, so the bound is the caller's.

## Brotli

Input `samba` unless noted; decoded with `allow_large_window = true`.

| Producer settings | Result |
| --- | --- |
| quality 0, 1, 5, 9, 10, 11 with `LGWIN` 22 | match |
| quality 11 with `LGWIN` 10, 16 and 24 | match |
| quality 9 in text and font modes | match |
| quality 11 with `LGWIN` 25 and 30 on `mozilla` (51,220,480 bytes) | match |
| quality 9 with a raw 64 KiB dictionary | match with the dictionary attached as a raw prefix |
| quality 6, 9 and 11 with a metadata meta-block in the middle, written by libbrotli's `BROTLI_OPERATION_EMIT_METADATA` | match |

Without the dictionary attached, the dictionary stream fails with
`UnsupportedBrotliFeature`.

## Deflate, zlib and gzip

Input `samba` unless noted.

| Producer settings | Result |
| --- | --- |
| zlib, levels 0, 1, 6 and 9 | match |
| zlib, strategies filtered, Huffman-only, RLE and fixed at level 6 | match |
| zlib with a 512-byte window (`windowBits` 9) | match |
| gzip (`windowBits` 31) at levels 6 and 9, and with a 512-byte window | match |
| raw Deflate at levels 0, 1, 6 and 9, with 32 KiB and 512-byte windows, fixed strategy | match |
| zlib with a dictionary | match with `decodeZlibOrGzipWithDictionary` |
| raw Deflate with a dictionary | match with `decodeRawAutoWithDictionary` |
| `gzip -9` and `gzip -1` from the system gzip | match |
| two gzip members from zlib-ng, two from GNU gzip, one member twice | match with `decodeGzipConcatenated` |
| gzip headers with `FEXTRA`, `FNAME`, `FCOMMENT` and `FHCRC`, each alone and all together, written by hand around a zlib-ng payload | match |
| the same header with a wrong `FHCRC` | `BadGzipHeader` |

`decodeGzip` and `decodeZlibOrGzip` decode one member and report
`TrailingData` for a second one. This matches libdeflate, whose
`libdeflate_gzip_decompress` also stops after the first member and whose
`libdeflate_gzip_decompress_ex` handles a multi-member stream.

## Not covered

- Legacy Zstandard formats (v0.1 to v0.7) and magicless frames.
- Brotli serialized shared dictionaries produced by a reference tool.
- Streaming decode with arbitrary input and output chunk sizes; only the
  one-shot entry points were exercised.
