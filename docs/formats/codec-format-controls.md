# Codec format controls

The zlib encoder exposes the RFC 1950 history window independently of generic
DEFLATE search settings. Zstd decoding can explicitly accept a mismatched
content checksum. Both controls retain the established default behavior.

## zlib encoder window

`ZlibEncodeOptions.window_bits` accepts 9 through 15, inclusive, and defaults
to 15. `ZlibFrameEncoder` owns reusable output scratch and accepts these options
at initialization or through `setOptions`. Its `encodeAlloc`, `encodeAppend`,
`encodeInto` and `encodeScratch` methods expose the same encoding modes:
stored, fixed, dynamic, dynamic literals, best, adaptive splitting and the PNG
ultrafast encoder. Stored scatter input has corresponding
`encodeStoredChunks*` methods. The package also exports
`encodeZlibFrameAlloc`, `encodeZlibFrameAppend`, `encodeZlibFrameInto` and
`zlibEncodeOptionsForLevel` for one-shot use and zlib levels 0 through 9.

`dictionary` is borrowed and supported in every mode. `block_len` selects
explicit stored, fixed, dynamic, dynamic-literal or best splitting; adaptive
mode uses `split_options`. A zero block length or a block length supplied to
adaptive/PNG mode returns `InvalidBlockPlan` before encoding. Dynamic-literal
mode emits a dynamic tree with literal-only payload, including dictionary and
split configurations.

`compression.lz77_options.window_len` can further reduce the search window. Every candidate
must respect the smaller of that setting and `2^window_bits`, including best
fallback candidates and adaptive or split-block history. The default fallback
previously restored the full 32 KiB search window; it now retains the caller's
window limit. Header CINFO advertises the selected window, FCHECK satisfies
RFC 1950 and DICTID hashes the complete caller dictionary. Matching retains
only its usable history suffix. An explicit empty one-shot dictionary retains
the existing FDICT=1, DICTID=1 behavior.

Incremental fixed and best zlib encoder options expose the same `window_bits`.
The advertised window locks when header emission begins. Runtime parameter
updates and public raw-option mutations cannot enlarge it. Resetting or
starting the next stream can select a different valid window. Generic raw
encoder window binding constrains effective matching without rewriting the
caller's managed active/requested parameter identity. Incremental empty
dictionaries retain their existing FDICT=0 behavior.

The facade validates windows before initialization or `setOptions` changes
state. Legacy incremental constructors remain infallible; `step`,
`requestParams` and `nextStream` reject invalid windows with
`InvalidZlibWindow` before output or parameter mutation. Window 15 delegates
to the corresponding legacy zlib encoding path
to preserve default wire bytes. The PNG facade adjusts the legal wrapper
header around the existing distance-one encoder.
`ZlibEncodeError` owns the new framing error; generic raw encoders and decoders
retain their existing error set.

## zlib decoder window admission

`ZlibDecodeOptions.max_window_bits` and `ZlibIncrementalDecoder.Options.max_window_bits`
accept limits from 8 through 15 (default 15). Auto decoding forwards
`ZlibOrGzipDecodeOptions.zlib.max_window_bits` or the incremental
`max_zlib_window_bits` to the zlib child only. Raw Deflate and gzip are unchanged.

Each zlib member first validates its complete CMF/FLG bytes. A declared window
above the configured limit returns `OutputLimitExceeded` before reading DICTID
or decoding that member. A limit below 8 returns `InvalidBlockPlan` after fixed
header validation. A recognized next member cannot be ignored as trailing data
when its window exceeds the limit. The admission limit applies to the
declaration and leaves the caller-owned history requirement unchanged.

`test-zlib-or-gzip-auto`, `test-zlib-or-gzip-auto-x86`, and
`test-zlib-or-gzip-auto-wasm` exercise this policy on the three execution targets.
For the same small stored payload, system libz 1.2.11 and local zlib-ng 1.3.2
both accepted exactly the declarations at or below the selected 8-, 9-, or
15-bit cap, in `inflateInit2` direct and auto modes (`wbits` and `32 + wbits`).

### Enforce the declared match distance

Set `ZlibDecodeOptions.enforce_window_distance` or
`ZlibIncrementalDecoder.Options.enforce_window_distance` to true to reject
matches farther back than the CMF/CINFO window in each member. The
autodetector uses `ZlibOrGzipDecodeOptions.zlib.enforce_window_distance` for
whole-buffer calls and `enforce_zlib_window_distance` for incremental calls.
Both default to false. The option applies to zlib members only.

A match exactly at the declared distance is legal when the history contains
its source. A farther match returns `InvalidMatch` before copying it.
Preset DICTID validation still hashes the full dictionary, and an accepted
preset cannot authorize a distance beyond the window. The check is
independent of Adler validation and the header admission limit above.
Decode into caller buffers and incrementally published output can retain the
prefix before the error. The append APIs keep their existing rollback contract.

The limit also applies to direct chunks, concatenated decode and PNG
consumers of these options. A declared 32 KiB window uses the existing
match kernels. Smaller strict windows use a distance-limited loop where
required. The option leaves the caller-owned history requirement unchanged.

For the upstream comparison, compress `prefix + prefix[:300]` as raw
Deflate at level 9, where `prefix = random.Random(320).randbytes(1024)`.
Wrap it with CMF `0x18`, computed FCHECK and the plaintext Adler-32.
The 1,094-byte fixture has SHA-256
`fc96d988ae3ef39db7d9e3abc547acd5e76661b962bfe57549796d929f4cf91d`.
Default zlib 1.3.1, zlib-ng 1.3.2 and Vort produce 1,324 bytes.
zlib built with `INFLATE_STRICT`, zlib-ng with `WITH_INFLATE_STRICT=ON`,
and Vort with the option enabled produce a valid 1,025-byte prefix before
rejecting the distance. The Vort regression also tests the exact boundary
and the first excessive distance under native and 32-bit WASI.
[zlib distance check](https://github.com/madler/zlib/blob/51b7f2abdade71cd9bb0e7a373ef2610ec6f9daf/inflate.c#L1122) · [zlib-ng distance check](https://github.com/zlib-ng/zlib-ng/blob/a04670521df1c4274a23b7fc78478509838f74a2/inflate.c#L1052)

## Brotli declared window admission

`BrotliDecodeOptions.max_window_bits` is an optional ceiling on the
stream's WBITS declaration. Set it to a value from 10 through 30.
The default uses the normal format limits. Standard Brotli admits
window widths from 10 through 24. `allow_large_window` separately enables
the extended header and its widths from 10 through 30.

A valid header above the ceiling returns `OutputLimitExceeded`. An
out-of-range ceiling returns `InvalidBlockPlan` after the window header
is parsed. A truncated or malformed window header retains its format
error. The policy is separate from the caller's decoded-output, history,
header scratch and working-memory limits.

The cap applies to whole-buffer and prefix decode, exact-size allocation
and append, summaries, preflight, and both copy and borrow incremental
steps. Capped chunk joins admit the window before copying compressed
scratch, after checking the existing buffer and dictionary borrows.
Random-access preflight and verified decode read one byte for a standard
header and two bytes for a complete extended header before reading payload
pages. A refused window leaves plaintext, history and output staging
untouched. Incremental counters report the accepted header prefix and
diagnostics report `raise_window_limit`.

The test uses a 17-byte stream produced by libbrotli 1.2.0's streaming
encoder with quality 6 and LGWIN=24 from `window policy`. It decodes
to 13 bytes. A cap of 24 admits it and a cap of 23 rejects it before
allocating or writing plaintext, even with a 13-byte history limit.
The harness also exercises the extended header, metadata-only streams,
split input and allocation failure precedence.
[libbrotli window parsing](https://github.com/google/brotli/blob/558fc647cdaf391228d614ca85f711e02e4e583b/c/dec/decode.c#L146) · [Extended header and allocation order](https://github.com/google/brotli/blob/558fc647cdaf391228d614ca85f711e02e4e583b/c/dec/decode.c#L2566)

## Zstd block size limits

`ZstdFrameDecodeOptions.max_block_size` accepts 1 byte through 128 KiB,
with 128 KiB as the default. It caps the declared output of Raw and RLE
blocks, the declared encoded size of compressed blocks, and the actual
regenerated size of compressed blocks. The same policy applies to standard,
magicless, concatenated and v0.1–v0.7 legacy frames. Invalid configuration
returns `InvalidBlockPlan`. A block that violates the format's maximum
returns `CorruptFrame`. Exceeding the caller's block cap returns
`OutputLimitExceeded`.

The options-based size pass checks the cap before allocating plaintext or
publishing output. This covers owned, into, append and reusable scratch
entry points, including a configured reusable decoder. Chunked entry points
also check declared block lengths before writing compressed join scratch.
Detecting the actual regenerated length can require entropy parsing after
the join. Refusal leaves previously retained or caller-owned plaintext
untouched.

`ZstdNativeSeekableRangeDecodeOptions.max_block_size` applies to complete
frames in the selected range entries. The initial scan checks their
declared block sizes before allocating output or writing frame scratch.
Regenerated lengths are checked before staging each selected entry. A later
failure can leave the verified prefix from earlier entries. Unselected
entries do not undergo block checks. Source-backed and incremental decoders
expose the same cap through their own option types.
[Source decode](zstd-source-output.md#bound-each-block) · [Incremental workspaces](zstd-compressed-workspace.md#optional-per-block-limit)

On the tested 2 KiB RLE frame, libzstd 1.6.0 stream decoding rejects a
1 KiB `ZSTD_d_maxBlockSize` while `ZSTD_decompressDCtx` accepts that frame.
Vort rejects it under that cap on both paths. The regressions also use
a libzstd frame whose 19-byte compressed block regenerates to 2 KiB.
The cap accepts that block at 2 KiB and refuses it at 1 KiB before
publishing any one-shot output.
[libzstd block policy](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/zstd.h#L2578)

## Zstd skippable payload quota

`max_skippable_bytes` caps the sum of the declared payload lengths in a
logical stream. The default is the maximum stream count. An empty skippable
frame uses one frame slot and zero payload bytes. A complete over-budget
header returns `OutputLimitExceeded` before testing its payload bounds.

`ZstdFrameDecodeOptions` applies the cap on size queries, owned, into, append
and reusable in-memory decode. Chunked entry points check it before writing
the compressed join scratch. A refusal leaves existing output unchanged.

`ZstdSourceStreamDecodeOptions` and `ZstdSourceStreamCursor.initWithLimits`
apply the cap while traversing a random-access source. The cursor exposes
`skippableBytes()`, and stream inspection, decode results and complete-element
checkpoints expose `skippable_bytes`. A resumed operation charges the bytes
already recorded in its checkpoint. Incremental decoders expose the same
option and can retry the header after raising the budget.
[Source checkpoint policy](zstd-source-output.md#resume-an-interrupted-source-stream) · [Incremental retry](zstd-frame-window-limit.md#incremental-admission-retry)

## Zstd content checksum policy

`ZstdFrameDecodeOptions.ignore_content_checksum` and
`ZstdNativeIncrementalFrameDecoder.Options.ignore_content_checksum` default
to `false`. Set the flag to `true` to skip the comparison with the frame's
content checksum. A checksummed frame still requires all four footer bytes;
the option preserves frame parsing, content-size checks, dictionary selection,
output limits, cumulative counts and heap quotas.

The flag propagates through one-shot and reusable decoders, caller output and
append destinations, chunks, concatenated frames, dictionary and dictionary-set
selection, standard and magicless frames, source adapters and all incremental
input policies. Incremental footer consumption, frame counts, trailing input,
`nextStream` and reset retain the normal progress contract. Existing entry
points without options remain strict.

The [standard-stream CLI](zstd-stdio-cli.md) also uses this strict checksum
policy. It accepts an explicit window limit and defaults to 128 MiB of
advertised window when `-` selects stdin or stdout.

## Validation and references

Run the focused codec and package contracts on the three execution targets:

```sh
zig build -j2 test-codec-format-controls
zig build -j2 test-codec-format-controls-x86
zig build -j2 test-codec-format-controls-wasm
zig build -j2 run-codec-format-controls-diff -- \
  --reference-zstd /home/passchaos/Work/zstd/lib/libzstd.so.1.6.0
```

The differential driver uses public package APIs. Its independent Python
DEFLATE parser checks every stored, fixed and dynamic block, reconstructs all
literal and copy output, validates complete dictionary and content checksums,
and checks each copy distance against the declared window. Ordinary system
zlib decompression can accept excessive distances when the caller's output
buffer already contains history; successful decompression alone cannot prove
window compliance. Boundary controls also exercise continuation at a literal
prefix with fresh output storage.

Zstd reference decoding uses an actual library supporting
`ZSTD_d_forceIgnoreChecksum` (parameter 1002), with standard and magicless
frames and strict/ignore policy controls. Reference receipts retain the loaded
library path, version, library/header hashes and supported parameter values.
Malformed structure and incomplete footers must still fail in ignore mode.
These are functional compatibility checks; they establish no throughput or
compression-ratio claim.

The 2026-11-07 frozen-source gates passed 130 tests on each of native, x86 and
WASI: 15 selected DEFLATE tests, 26 selected Zstd tests and 89 package consumer
and import-discovery tests. The native/x86 reference matrix passed all 472
cases (272 zlib and 200 Zstd), using zlib 1.2.11 and local libzstd 1.6.0.
`zig-out/codec-format-controls/report.json` retains the case results and
reference/probe provenance; `events.jsonl` retains the individual receipts.
`zig-out/codec-format-controls-wasm.json` records actual execution and hashes
of all three WASI test artifacts.
