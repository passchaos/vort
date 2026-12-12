# Deflate, Zstd and Brotli functionality review

The review started from `9488ccb16daa0ba4a24260546137092e8af0e527` with
Zig 0.16.0. It covers the public stream and source APIs, reference wire
compatibility, dictionary selection, resource admission and publication
after failures. The earlier repository-wide `test check check-wasm` run
started at `bd6e57c` and completed 539 steps with 6,459 tests passed and two
skipped. The current review uses the scoped gates below.

## Verified coverage

| Family | Gates and coverage | Upstream |
| --- | --- | --- |
| Deflate | 189 tests across dynamic Huffman admission, wide offsets, Source block pauses, in-stream dictionaries, wrapper detection, verified member publication and checkpoints. Incremental fuzz smoke passed. | zlib 1.2.11 and zlib-ng 1.3.2 passed the raw and wrapped Source and stream dictionary differentials. |
| Zstd | 224 tests in the Source reverse, admission, quota and skippable observer groups. The range fix then passed 226 native and x86 tests, executed WASI and range and dictionary CLI checks. | libzstd 1.6.0 passed Source sink and full-dictionary differentials, including four rotation frames, 12 reference boundaries and two source budget replays. |
| Brotli | 515 native and x86 tests passed with WASI prefix, Source, length pledge and metadata checks. The smoke counter fix passed all 50 seeds. The dictionary parser and builder run passed 28 tests. | libbrotli 1.2.0 passed Source encode and decode, RAW compound dictionaries and 16 prefix fixtures in 32 native and x86 executions. An experimental build passed 22 serialized and four ordered attachment cases. |

Reproduction entry points include `check-deflate-dynamic-admission`,
`test-deflate-wide-decode`, `test-deflate-auto-source-verified`,
`run-deflate-wrapped-source-decode-diff` and
`run-deflate-stream-dictionary-diff` for Deflate. Use
`-Dzlib-ng-root=../zlib-ng` with a compat build for the second reference.
`check-zstd-source-reverse`, `run-zstd-source-sink-diff`,
`run-zstd-full-dictionary-diff` and `test-zstd-seekable-range-cli` cover the
Zstd rows. For Brotli use `test-br-prefix-decode` and its `-x86` and `-wasm`
variants, `run-br-incremental-fuzz-smoke`, `run-br-prefix-decode-diff`,
`run-br-source-decode-diff`, `run-br-encoder-take-output-diff` and
`run-br-compound-dictionary-diff`.

## Reproducible differences closed in this review

- The serialized Brotli dictionary parser and builder require the final
  stringlet's length field to be zero. The 17-byte fixture with a one-byte
  NUL stringlet and no separate terminator is refused. The corresponding
  18-byte fixture with a terminator is accepted by Vort and by the
  experimental parser from libbrotli `558fc647`. The builder rejection
  preserves the caller's output. [Parser and builder contract](../formats/brotli-serialized-dictionary.md)
- The Brotli smoke driver now checks bytes accepted at each step and the
  completed member size separately. The first failing seed, index 15,
  accepted 14 bytes and returned one as lookahead. The committed member
  was 13 bytes. The corrected smoke run classified 23 accepted, 14 rejected
  and 13 incomplete seeds. [Accounting checks](../../src/br/incremental/fuzz_driver.zig)
- Source seekable range decoding now admits supported v0.1 through v0.7
  frames, sizes their caller workspace and verifies each selected frame
  before publishing its intersection. Upstream contrib with legacy support
  verified mixed archives for v0.5, v0.6 and v0.7. The Vort CLI matched four
  ranges per archive, including both boundaries and the full plaintext.
  [Source seekable contracts](../formats/zstd-source-seekable.md)

## Callback recovery and Brotli error classification

- The Deflate Source decoders now expose `syncToFullFlush`. Twelve cases
  per reference compare the marker offset, recovered plaintext and consumed
  extent with zlib 1.2.11 and zlib-ng 1.3.2. They cover raw, zlib, gzip and
  auto-detection with both single-byte and buffered reads. The old zlib
  release reports an ISIZE mismatch after emitting the expected recovered
  gzip output and consuming the full footer. Vort applies the caller's
  configured footer checks. Native, x86 and WASI coverage also includes
  Deflate64 and callback failures midway through a marker or write.
  [Callback recovery contract](../formats/deflate-wide-decode.md#recover-a-callback-source)
- Zstd Source can retain a decoded block that reaches the output cap and
  continue after a limit update. The 3-byte cap and 9-byte two-Raw-block
  fixture resumes without reading the retained block or publishing its
  predecessor again. Native, x86 and WASI tests also cover compressed blocks,
  magicless and legacy frames, and verified publication. libzstd 1.6.0
  independently decodes the unpledged compressed fixture to 3,047 bytes.
  [Frame output cap contract](../formats/zstd-source-output.md#retry-an-output-cap-within-a-frame)
- Brotli's nine-byte fixture `420000084458401211` requests a history copy
  past the current meta-block. libbrotli v1.2.0 reports
  `FORMAT_BLOCK_LENGTH_2`. A one-byte history cap now preserves Vort's
  `CorruptFrame` error. The legal `aaaa` control still reports its history
  capacity failure. The regressions cover the fast and general classifiers,
  incremental input fragmentation, and Source decoding.
  [History error fixtures](../../src/br/incremental/history_error_tests.zig)

## Deflate Source block restart points

The zlib, gzip and auto-detecting Source decoders can now deliver a nonfinal
payload block, stop at its bit boundary and save the current window for raw
restart. The reference fixture has a 42-byte first block and a dependent
42-byte suffix. Independent zlib `Z_BLOCK` traces place the first stop at bit
362 for the zlib member and bit 426 for the gzip member. The larger fixtures
reach the full 32 KiB history window. Both zlib 1.2.11 and zlib-ng 1.3.2 pass
16 Source runs and 56 restart comparisons, including 40 non-byte-aligned
points and 40 full-window points per reference. The scoped Zig regression
also checks pending sink delivery, preset dictionary resolution, cumulative
coordinates across members, and wrapper footer failures after a block pause.
[Source block checkpoints](../formats/deflate-source-decode.md#save-a-payload-block-restart-point)

## Detected member restart and Brotli probe admission

- The ordinary auto-detecting Deflate Source decoder reports zlib and gzip
  member stops with a format-tagged, delivered checkpoint. Both libz 1.2.11
  and zlib-ng 1.3.2 pass two cases per wrapper and two mixed-suffix controls
  through `run-deflate-wrapped-source-decode-diff`. The trace compares each
  member's cumulative offsets and output, including an empty member. It
  also checks restoration through both constructors and the selected
  wrapper's treatment of a trailing member of the other format.
  [Detected member checkpoints](../formats/deflate-source-decode.md#resume-an-automatically-detected-member)
- Brotli accepts an extended static-dictionary probe budget through
  one-shot and reusable calls that route to explicit ordinary chunking.
  A 16,709-byte input with a 16 KiB target has a 325-byte tail. With the
  legacy ratio preset, a budget of 64 changes the wire from 93 to 83 bytes
  and selects four static-dictionary copies in the tail. The q7 control
  and the ratio case match their chunked and incremental wires. The
  libbrotli v1.2.0 release independently decodes both Vort wires, and
  Vort decodes its q7 stream flushed at the same plaintext boundary.
  [Block-length contract](../formats/brotli-block-length.md)

## Zstd Source single-use prefix

`ZstdSourceSinkDecoder` now accepts RAW and full prefixes. The binding
applies to one admitted data or skippable element and survives callback
and output-budget retries on that element. The libzstd 1.6.0 comparison
creates an ID-less, checksummed frame with a referenced RAW prefix.
The prefix-dependent frame has 22 bytes and expands to 1,024 bytes.
The control encoded without a prefix has 1,038 bytes. Direct and verified
publication each pass three streaming cases. They check the data and
skippable boundaries, rejection of the next dependent frame without a
prefix, and successful decode after another binding.
[Source prefix contract](../formats/zstd-source-output.md#bind-a-prefix-for-one-source-element)

## Zstd Source dictionary catalog rotation

The callback decoder can replace a persistent catalog or supply one
dictionary for a cached frame header. The libzstd 1.6.0 full-dictionary
fixture rotates four frames across two dictionary IDs. Its reference
trace has 12 element boundaries. Vort checks persistent replacement and
single-frame provision with both ordinary and verified output. These
paths cover 24 element boundaries and eight dictionary requests. The
Source callback refuses reads through each already accepted frame header
after a request. The tests verify that a temporary dictionary is released
after its frame and subsequent frames use the persistent binding.
[Source dictionary catalog contract](../formats/zstd-source-output.md#switch-a-source-dictionary-catalog)

## Block-header pauses, structural skips and Brotli Source dictionaries

- Deflate Source now pauses at the end of stored, fixed and dynamic
  headers, after the sink acknowledges preceding blocks. The system
  zlib 1.2.11 and zlib-ng 1.3.2 comparisons each match 960 `Z_TREES`
  stops in 200 Source runs. The Source cases include raw, zlib, gzip and
  both automatic wrapper choices. [Block-header contract](../formats/deflate-source-decode.md#pause-after-a-payload-block-header)
- Zstd Source can structurally skip an admitted frame before it opens.
  Counts distinguish the skipped frame from decoded frames and charge a
  frame credit across checkpoint restore. In the libzstd 1.6.0 dictionary
  rotation, ordinary and verified Source skip four frames in total.
  The test source allows only block-header reads during each skip and
  subsequent frames match the reference plaintext.
  [Structural skip contract](../formats/zstd-source-output.md#skip-an-unopened-data-frame)
- The Brotli Source reference driver now exercises q5 prepared RAW
  dictionaries followed by q11 RAW dictionaries in reversed order. The
  libbrotli v1.2.0 decoder validates both streams' flush, metadata and
  final output. The source uses wide offsets and retries a short metadata
  write. Dictionary-free and reversed-order controls exercise the
  dependency on the bound history.
  [Source encode reference driver](../../tools/br/source_encode_interop.zig)

The [three-codec decode matrix](decode/current-baseline-20261212/README.md)
and [callback baseline](decode/zstd-source-sink-20261212/README.md) describe
their own measured revisions. The functionality checks above contain no
new timing measurements.

## Zstd Source header previews

Ordinary and verified Source sinks now let the caller inspect the next wire
header and skip a data frame before opening it. The native, x86 and WASI
regressions cover standard, magicless, legacy and skippable headers, quota
refusals, a failed block-header scan, observer ordering and cached-header
reuse. The ReleaseFast differential compares 12 header reports with
`ZSTD_getFrameHeader` in libzstd 1.6.0 and forbids both payload reads during
the preview and header reads during the next pump.
[Source header contract](../formats/zstd-source-output.md#skip-an-unopened-data-frame)

## Brotli output quota recovery

Both callback decoders and their incremental counterparts can pause at an
unadmitted data meta-block. The recovery retains the wire length field and
checks the per-stream and cumulative plaintext budgets together. The scoped
regressions cover bytewise and prefetched input, a second stream with a
history-dependent block, and a sink refusal after admitting a stored block.
The reference driver resumes each data block at its exact quota. libbrotli
1.0.9 and 1.2.0 validate the three input fixtures, including the upstream
flush/metadata stream and Vort's mixed and final-block wires. Both Vort history
modes complete a combined 14 quota resumes per version with matching plaintext.
The 1.2.0 run also compares metadata callbacks with the reference.
[Brotli quota contract](../formats/brotli-source-decode.md#retry-an-output-quota-at-a-meta-block)

## Brotli verified Source publication

The two Brotli Source history modes stage one stream in caller-owned
plaintext scratch and begin sink writes after the structure, padding,
length pledges and trailing policy pass. The native, x86 and executed
WASI regressions cover invalid padding, truncation, strict trailing
data, both length pledges and output offset overflow. They also check
overlapping scratch replacement, late source failures, short sink writes
and a cumulative quota pause across consecutive streams.

The ReleaseFast reference driver uses libbrotli 1.0.9 and 1.2.0. For each
version it checks four resumed decodes of the 131,385-byte upstream and
Vort fixtures through both history modes, four strict trailing refusals
with zero sink calls, and two transitions using prefetched bytes. The
resumed output and stream boundaries match the reference.
[Verified Source contract](../formats/brotli-source-decode.md#publish-after-stream-validation)

## Upstream callback decoder corpus replay

The decoder source is `523a56a`. Each corpus runs through the public source
and sink APIs. Both the input and output offsets start above 4 GiB.

| Format | Pinned corpus and reference | Coverage |
| --- | --- | --- |
| Deflate | zlib-ng `a04670521df1c4274a23b7fc78478509838f74a2`, system zlib 1.2.11 and the zlib-ng compatibility library reporting 1.3.2.zlib-ng | Each reference passes 34 complete decodes and 130 truncated runs over 13 official raw, zlib and gzip fixtures. The two schedules compare the compressed extent and plaintext prefix. |
| Zstd | facebook/zstd `01b7154f1172432f8abe9b3bb9909e14a1176b7d`, libzstd 1.6.0 | Four valid and three invalid golden wires, 131,158 nonempty proper prefixes, early callback EOF and four concatenation cases. The three read sizes and both publication modes complete 787,038 Source runs. Interrupted verified frames preserve their last complete frame checkpoint and output prefix. |
| Brotli | google/brotli `558fc647cdaf391228d614ca85f711e02e4e583b`, libbrotli 1.0.9 and 1.2.0 | Each reference passes 90 complete and 216 cut replays over 45 compatibility wires and 108 distinct cut positions. Vort passes 180 complete and 432 cut runs in each publication mode across both history providers and read schedules. Verified cuts make zero sink calls. |

The Deflate corpus SHA-256 is
`3c1dc2e787c1c8eb9138a38e03150ed498f71d99082cdb4bc9c5aa2cf1fb19e3`.
The Brotli corpus SHA-256 is
`6e84c89253be782853fa4568a0e9c643766c794081346c4ae9c961cd46bf967b`.
Each digest covers the fixture names and the wire and plaintext hashes in
the driver's iteration order. The Zstd driver prints each wire SHA-256.
The libzstd shared library used here has SHA-256
`c76f4c4457df67a5e0c7bb6bb4f58b9857cf4f2cdd7925bfb9345daac4e6b83e`.
[Replay commands](../fuzzing.md#upstream-callback-decoder-corpora)

## Long history and dictionary-backed Source replay

- Deflate uses a 65,536-byte preset with DICTID `5831efc9` and an
  independently checked first match distance of 32,500 bytes. The verified
  zlib and auto-detect decoders refuse both a changed leading byte and a
  shortened preset with the same retained 32 KiB tail. System zlib 1.2.11 and
  zlib-ng reporting 1.3.2.zlib-ng each pass eight complete runs and eight each
  of checksum refusal, strict suffix refusal, I/O recovery and concatenated
  cut restoration. The linked producers generate 22/501-byte and 22/507-byte
  wires respectively, giving 2,084 and 2,108 truncated runs. Each truncation
  leaves the verified sink untouched.
  [Deflate replay](../fuzzing.md#deflate)
- The 4,250- and 4,133-byte Zstd wires use a 128 MiB window and a final
  128-byte match at distance 67,108,872. The second wire also begins with a
  128-byte standard dictionary match. libzstd 1.6.0 and 1.4.8 each confirm
  all 67,109,000 plaintext bytes. Direct and verified Source replay covers
  14 successful decodes, 60 truncation and early-EOF checks, four checksum
  rejections and four window rejections per reference. Both catalog
  recoveries proceed from a missing dictionary and a one-byte-short history
  buffer to the exact 134,217,870-byte history workspace. The already accepted
  frame header remains cached during recovery. The verified sink receives
  zero calls on truncation and checksum failure. At the cut one byte before
  the end of the first uncompressed block, libzstd has exposed 127 bytes.
  Vort publishes ordinary output at complete block boundaries.
  [Zstd replay](../fuzzing.md#zstd)
- Brotli tests both callback history providers at the exact observed
  backward distance and one byte below it. With libbrotli 1.2.0, the built-in
  case and Silesia `xml`, `reymont`, `x-ray` and `nci` pass 40 complete,
  40 final-byte cut and 40 short-history runs. The longest observed match
  distance is 4,194,249 bytes on `nci`. The RAW dictionary smoke and the full
  `xml` file also pass 16 complete and 64 truncated callback replays using
  a 32 KiB preset. The verified mode makes zero sink calls for each cut and
  history refusal. Both lanes bind their exact input wires in
  `upstream_brotli_source_json`.
  [Brotli real-file replay](../fuzzing.md#wide-standard-brotli-streams)

## Brotli Large Window Source transition (December 13)

libbrotli 1.2.0 generates a 300-byte generic quality-five stream with a
25-bit window and 17,826,105 bytes of plaintext. An independent upstream
decoder trace and the Vort summary both confirm that the second compressed
meta-block copies 256 bytes from distance 17,825,849. The wire SHA-256 is
`702a42497651704c7f61d53346ec636f11850ab4f4307b765f2a3f3f8b713254`.

Both history providers and publication modes cover bytewise and uneven
callbacks. The run passes eight complete decodes and 16 truncated decodes,
with the latter split between the one-byte header cut and the final-byte
cut. It checks eight refusals each for a history ring one byte short, a
24-bit window cap, and disabled Large Window opt-in. Verified refusals
produce zero sink calls. In the chained replay, both publication modes
switch from a small caller ring to the exact far-history ring and back,
retaining prefetched input and advancing absolute offsets.
[Callback replay command](../fuzzing.md#upstream-callback-decoder-corpora)
