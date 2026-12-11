# Upstream decoder contracts used in Vort

## Deflate dictionary identity and history

In zlib 1.3.1, `deflateSetDictionary` computes Adler-32 over the complete
preset for a zlib wrapper, then keeps the useful end of the dictionary.
`inflateSetDictionary` checks the complete supplied dictionary in the DICT
state before passing its bytes to the window updater. zlib-ng retains that
ordering. Its `updatewindow` takes the last window directly when the supplied
span fills it. zlib-rs expresses the same rule with a suffix slice and checks
the DICTID before extending the inflate window. [zlib encode](https://github.com/madler/zlib/blob/51b7f2abdade71cd9bb0e7a373ef2610ec6f9daf/deflate.c#L550) · [zlib decode](https://github.com/madler/zlib/blob/51b7f2abdade71cd9bb0e7a373ef2610ec6f9daf/inflate.c#L1298) · [zlib-ng window](https://github.com/zlib-ng/zlib-ng/blob/a04670521df1c4274a23b7fc78478509838f74a2/inflate.c#L328) · [zlib-ng dictionary](https://github.com/zlib-ng/zlib-ng/blob/a04670521df1c4274a23b7fc78478509838f74a2/deflate.c#L448) · [zlib-rs encode](https://github.com/trifectatechfoundation/zlib-rs/blob/7daf3c0d95f2ea56a464d0b71097e7079bf43430/zlib-rs/src/deflate.rs#L607) · [zlib-rs decode](https://github.com/trifectatechfoundation/zlib-rs/blob/7daf3c0d95f2ea56a464d0b71097e7079bf43430/zlib-rs/src/inflate.rs#L2763)

Vort's caller-owned builder accumulates the ID across chunks while keeping a
32 KiB ring. A prepared binding can serve multiple zlib members after the
caller releases the dictionary prefix. The raw pipe path seeds history
directly and skips checksum work. A large regular raw preset needs only a
suffix read. Tests use system zlib to produce a stream from a preset file
larger than 128 MiB. The local libdeflate zlib decoder explicitly rejects
FDICT, so the preset interoperability gate uses zlib-compatible encoders. [Vort lifecycle](../formats/deflate-dictionary-borrows.md) · [Pipe checks](../formats/deflate-stdio-cli.md) · [libdeflate FDICT handling](https://github.com/ebiggers/libdeflate/blob/c7e5386b309ae5f7b064e78adf033a6fd13c7428/lib/zlib_decompress.c#L70)

The same black-box gate passed against both the native CLI and the 32-bit
WASI command adapter for each encoder below. It checks raw and wrapped
streams, DICTID validation, concatenation, live pipes and the large preset
case. The producer reported its runtime version on every run.

| Reference encoder | Reported runtime | Library selection for the Python producer |
| --- | --- | --- |
| System zlib | `1.2.11` | Default system library |
| zlib 1.3.1 | `1.3.1` | `LD_LIBRARY_PATH` to the CMake shared build of `51b7f2ab` |
| zlib-ng | `1.3.2.zlib-ng` | `LD_LIBRARY_PATH` to the compatibility build of `a0467052` |
| zlib-rs | `1.3.0-zlib-rs-0.6.9` | `LD_PRELOAD` of the release `libz_rs.so` from the `libz-rs-sys-cdylib` manifest at `7daf3c0d` |

For dictionary rotation, libzstd selects a prepared `DDict` by each frame's
ID when multiple-dictionary mode is enabled. Vort applies per-member lookup
to zlib's full Adler-32 DICTID using the caller-owned `ZlibDictionarySet`.
Prepared entries retain the history suffix and the complete DICTID. The
native and 32-bit WASI regressions alternate two zlib-produced members with
512-byte and 32 KiB declared windows. Each preset exceeds 64 KiB, and both
payloads depend on the preset history. The live
`run-zlib-dictionary-resume-diff` gate also covers rotation under bytewise,
small-chunk, and whole-input schedules. [libzstd frame dictionary selection](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress.c#L352) · [Vort dictionary set contract](../formats/deflate-dictionary-borrows.md#preparing-zlib-dictionaries)

## Zstandard frame boundaries and output placement

When legacy support is compiled in, libzstd checks the magic and finds the
compressed size of a legacy frame before calling its versioned decoder.
The multi-frame driver advances by that compressed extent. Vort's single-frame
source API stops at the same boundary and tests it with a source that refuses
reads into the suffix. Its legacy corpus includes a v0.6 frame with a wrong
declared decoded length. The versioned decoder produces 70,000 bytes and the
generic reference entry point rejects the mismatch. The fixture record
identifies both outcomes. [libzstd driver](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress.c#L1088) · [Version dispatch](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/legacy/zstd_legacy.h#L56) · [Vort fixture record](../zstd-legacy-formats.md)

libzstd also guards unread input during in-place decoding. Its frame loop
can cap compressed and RLE output at the current input pointer. The raw
block path uses an overlap-safe move. Vort's append API accepts arbitrary
caller placement, including a later frame or a dictionary in the append
destination. It tests the exact write span and charges staging when
publication would overwrite a borrow. The regression includes an RLE first
frame followed by a raw frame and a trained-dictionary stream from libzstd.
[libzstd block loop](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress.c#L996) · [Upstream placement contract](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/zstd.h#L1537) · [Vort append contract](../formats/zstd-decode-memory.md)

For the RLE-plus-raw case libzstd 1.6.0 independently decoded 100 bytes.
Placing the wire 12 bytes inside the target span made Vort `cc3ce139`
return `InvalidMagic` and modify the borrowed frame. At `168f070`, the same
call published all 100 expected bytes. The regression also places the wire
immediately after the target and verifies the exact zero-staging budget.

## Brotli history allocation

libbrotli 1.2.0's `BrotliCalculateRingBufferSize` skips metadata and uses
the current position plus the remaining data meta-block length to choose a
power-of-two ring up to the window. `BrotliEnsureRingBuffer` allocates the
new storage, copies retained bytes and releases the old allocation.
[Upstream sizing](https://github.com/google/brotli/blob/558fc647cdaf391228d614ca85f711e02e4e583b/c/dec/decode.c#L1664) · [Upstream allocation](https://github.com/google/brotli/blob/558fc647cdaf391228d614ca85f711e02e4e583b/c/dec/decode.c#L1395)

Vort's allocating summary validates the stream without publishing plaintext.
It can release an exhausted history ring and replay with the observed missing
distance. Once it sees the final data meta-block, the exact decoded extent
also bounds useful ring growth. On the same 1 MiB Silesia XML stream with
a 24-bit window, this reduced peak codec-requested heap from 16,777,280
to 1,048,656 bytes. The measurements compare Vort revisions using the
same libbrotli-produced bytes. [Matched inputs, budgets and reproduction](brotli-summary-history-budget-20261210.md)

A simple Huffman tree with one symbol consumes zero input bits. libbrotli's
simple-table builder records zero in the code's bit-count field. Vort's
distance diagnostics now derive that width from the singleton tag. Reading
the inactive table width had made the allocation-failure diagnostic test
index a 16-bin histogram at 170 in Debug. The regression seeds the unused
table with width 15 and requires the referenced singleton in bin zero.
[Upstream simple-table builder](https://github.com/google/brotli/blob/558fc647cdaf391228d614ca85f711e02e4e583b/c/dec/huffman.c#L261)
