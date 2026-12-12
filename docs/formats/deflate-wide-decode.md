# Wide incremental Deflate decode counters

Raw stored, raw full-block, zlib and gzip incremental decoders use
`core.StreamCount` for cumulative byte counts, output limits, exact output
pledges and absolute stream/member offsets. The raw full-block decoder is also
used by `Deflate64.IncrementalDecoder`, including its extended copy lengths and
64 KiB window.

`StreamCount` is `u64` on 32-bit targets and retains the original `usize` type
on 64-bit targets. Logical streams can therefore exceed 4 GiB on x86 and WASI
without requiring one buffer of that size. One-shot slice lengths remain
bounded by the platform's `usize`; they are separate from cumulative stream
lengths.

## Local and absolute coordinates

`core.Progress`, current input/output indices, block lengths, match distances,
history indices and bounded scratch capacities remain `usize`. A single call
still consumes and writes only its supplied buffers. Public counters,
snapshot offsets, error offsets, member counts and `memberEndOffset()` are
wide. Exact semantic block-start/completion statistics and their getters are
wide and checked too. `trailingPrefix()` distinguishes an accepted tail byte from
the last completed member.

Semantic generation positions are local to at most two bounded windows. They
remain `usize`; available output is first bounded by the physical window before
the wide remainder is narrowed. Counter-edge calls can continue through the
compact decoder, including buffered EOB and exact footer boundaries. Tests
verify the retained history with an actual subsequent back-reference, allowing
the semantic window to rebase its physical position.

ZIP's Deflate64 adapter converts its local optional expected size into the
shared counter type explicitly. Tests that collect a complete small fixture
likewise check a wide offset before using it as an array index. These
conversions do not impose a smaller cumulative decoder limit.

## Overflow and completion

Actual cumulative advances use checked addition. Input overflow is refused
before the failing byte/batch is accepted; output overflow is refused before
the selected token or copy span changes caller storage or history. Previously
completed work remains reflected in progress and diagnostics. At the largest
representable count, an already buffered EOB may still complete normally.

Configured smaller output limits retain their existing error or resumable
`stop_at_output_limit` behavior. Raw final stored blocks now enforce exact
output completion as fixed and semantic blocks already did. Gzip ISIZE keeps
its required modulo-2^32 representation; widening the logical output count
does not change the wire field or checksum rules.

## Stop after a block header

`stepToBlockHeaderEnd(input, output)` advances through the next complete
DEFLATE block header. It stops before decoding that block's payload. For a
stored block it checks LEN/NLEN, for a fixed block it reads BFINAL and BTYPE,
and for a dynamic block it validates the code trees. An empty block has its
own header stop. Ordinary input and output waits can occur along the way.

At the header stop the step reports `need_input`. Check `atBlockHeaderEnd()`
or `blockHeaderEndPosition()` to identify it. The position gives the absolute
compressed byte and bit offset and the cumulative plaintext delivered so far.
Resume from the step's reported input progress because the decoder may have
retained bits from an accepted byte. Call the same method to reach the next
header or use ordinary `step` to continue decoding.

Raw Deflate, Deflate64, the stored-only decoder, zlib, gzip and automatic
zlib/gzip detection expose these methods. Gzip and automatic detection also
offer `stepToBlockHeaderEndWithHeaderEvents` for member-header observation.
`run-deflate-checkpoint-interop` compares the bit and output coordinates
with zlib's `Z_TREES` returns marked by bit 8 of `data_type`, including
split input, small output spans and empty output calls.
[zlib-ng block header handling](https://github.com/zlib-ng/zlib-ng/blob/a04670521df1c4274a23b7fc78478509838f74a2/inflate.c#L729-L777)

## Inspect the active payload unit

Set `Options.track_symbol_positions` when initializing an incremental raw
Deflate, Deflate64, stored-only, zlib, gzip or auto-detecting decoder. Then
call `decodeMark()` after a step. A `.stored` mark reports the position of
the next payload byte and the number of bytes remaining in the stored block.
A `.symbol` mark reports the compressed byte and bit position and the decoded
offset at the start of the active literal or length/distance pair, followed
by the number of bits consumed for that code and the number of plaintext
bytes delivered so far. Input lookahead stays in the bit reservoir.

Tracking uses the compact decoder's per-code cursor, including when a symbol
spans calls. A pending match preserves its start position as the decoded count
advances. Coordinates in zlib, gzip and auto-detected streams are cumulative
across member boundaries. A null result indicates that there is no active
payload mark. The same wide position representation is used for block
checkpoints.

`run-deflate-decode-mark-interop` compares the locations and emitted lengths
with zlib's `inflateMark` under output backpressure.
[zlib-ng mark encoding](https://github.com/zlib-ng/zlib-ng/blob/a04670521df1c4274a23b7fc78478509838f74a2/inflate.c#L1454)

## Stop at a sync point

`atSyncPoint()` follows zlib's `inflateSyncPoint` state query. The decoder
has accepted a stored-block header and its byte alignment, and the first
LEN/NLEN byte is still unread. A raw decoder also requires an empty bit
reservoir. This state can occur on any stored block, including a final or
nonempty block.

`stepToSyncPoint(input, output)` stops at that state, an ordinary input or
output wait, or stream completion. At the sync point it returns
`need_input` and leaves supplied LEN/NLEN bytes in the caller's input.
Check `atSyncPoint()` to identify the intentional stop. A call made at an
existing point returns zero progress. `syncPointPosition()` exposes the
absolute compressed byte offset of the first length byte and the
cumulative delivered plaintext count. Call ordinary `step` to resume.
For a protocol that omits its empty sync-flush block's four LEN/NLEN bytes,
the caller can supply `00 00 ff ff` through that same entry point.

The methods are available on raw Deflate, the stored-only decoder,
Deflate64, zlib, gzip and automatic zlib/gzip detection. Gzip and automatic
detection also have `stepToSyncPointWithHeaderEvents`. These calls keep
ordinary history, output limits, checksums and member accounting.

`run-deflate-params-interop` checks all byte splits up to and through LEN/NLEN
on zlib-generated raw, zlib and gzip wires, using both `Z_SYNC_FLUSH` and
`Z_FULL_FLUSH`. It also checks the active stop with the full input supplied.
The contract is exercised against zlib 1.2.11 and zlib-ng 1.3.2 built from
`a04670521df1c4274a23b7fc78478509838f74a2`.
[zlib-ng state check](https://github.com/zlib-ng/zlib-ng/blob/a04670521df1c4274a23b7fc78478509838f74a2/inflate.c#L1369-L1387)

## Recover at a full-flush point

The raw full-block and Deflate64 decoders, zlib, gzip, and the auto-detecting
zlib/gzip decoder expose `syncToFullFlush(input)`. For wrappers, call it after
entering the active DEFLATE payload. After a failed step, start at the accepted
input offset reported by `diagnostics().frame_input_read`. Continue calling
the recovery method with the unread suffix until it returns `found = true`.
The result's `input_read` counts only newly accepted bytes. A wholly buffered
marker can be found with zero input consumed, and buffered bytes after the
marker are kept for decoding the next block.

Once found, call `step` with the unaccepted suffix. History is cleared and the
cumulative input/output counts and configured output limits are preserved.
Raw and Deflate64 callers using `allow_trailing_data` can use
`copyTrailingInput` to recover any previously accepted bytes beyond the
final block. Those bytes precede the unread suffix from the input slice.
The wrapper still parses its footer and applies its configured Adler-32,
CRC-32 and ISIZE checks. Callers recovering from unavailable plaintext can opt
out of those checks for the affected operation. The marker is a byte pattern
that can also occur in damaged data, so use this operation with independently
encoded suffixes and deliberate full-flush points.

The native and WASI tests exercise markers wholly inside the bit reservoir,
markers split between the reservoir and multiple input calls, and ownership of
bytes already accepted past the recovered final block. The
`run-deflate-params-interop` gate compares the split-marker fixture with zlib's
`inflateSync`, and can run against a zlib-ng compatibility build.
The shared fixture passed with zlib 1.2.11 and zlib-ng 1.3.2 at
`a04670521df1c4274a23b7fc78478509838f74a2`. With the marker immediately after
the invalid fixed code, zlib-ng had accepted its first zero byte at the decode
error and its subsequent scan returned `Z_DATA_ERROR`. Vort recovers that
fixture from its reservoir.

### Recover a callback source

After `pump` reports a payload data error, call `syncToFullFlush(source, sink)`
on the raw Deflate, Deflate64, zlib, gzip or auto-detecting Source decoder.
The call first delivers plaintext produced before the error, then scans the
bit reservoir, buffered input and the remaining configured source range.
It reports the absolute `marker_end_offset` and `next_output_offset`. The
compressed offset can precede the accepted input count when the reservoir
already contains bytes from the next block. Call `pump` with the same range
and sink to continue. History is cleared at the marker, and output counts
and limits carry across recovery.

Retry a callback failure through `syncToFullFlush`. Any acknowledged output
and any matched portion of the marker carry across calls. Exhausting the
range without a marker returns `TruncatedFrame`. Until recovery succeeds,
ordinary pumps continue reporting the original payload error. Header,
footer and output limit errors cannot enter this scan.

Recovered output is provisional. Wrapped decoders parse their footer with
the configured checksum and size checks. The verified member Source APIs
require a complete verified member before publication.

```sh
zig build -j2 test-deflate-source-decode test-deflate-source-decode-wasm
zig build -j2 run-deflate-params-interop
```

## Validation

```sh
zig build -j4 test-deflate-wide-decode
zig build -j4 test-deflate-wide-decode -Dtarget=x86-linux
zig build -j4 test-deflate-wide-decode-wasm
zig build -j4 run-deflate-wide-decode-diff
zig build -j4 run-deflate-wide-decode-long-diff
zig test src/deflate.zig -lc
zig test src/deflate.zig -lc -target x86-linux
zig test src/deflate64.zig -target x86-linux
zig build -j8 check
```

The bounded contracts first replay small valid stored prefixes, then construct
equivalent large repeated-prefix state with independently computed Adler/CRC
and ring contents. Every suffix byte is physically decoded. Cases include
stored/fixed/dynamic, semantic and compact paths, Deflate64, dictionaries,
concatenated and empty members, member counts crossing 2^32, tail handoff,
sync/reset and synthetic counter-maximum refusal transactions. These same
contracts execute on native, x86 and wasm32-wasi.

The long driver separately processes real streams without counter seeding,
sparse plaintext files or full decoded collections. Zig 0.16.0 ReleaseFast
native and x86 probes use at most 64 KiB per input/output transfer. Python's
libz 1.2.11 generates and independently decodes the reference streams, checking
every output byte and CRC. The complete twelve-case campaign passes:

| Source and decoder | Actual compressed input | Actual decoded output |
| --- | ---: | ---: |
| Generated stored, raw stored/full | 4,295,295,003 | 4,294,967,313 |
| libz compressed raw, compact/semantic | 4,174,508 | 4,294,967,313 |
| libz compressed zlib | 4,174,514 | 4,294,967,313 |
| libz compressed gzip | 4,174,526 | 4,294,967,313 |

Each row runs on both native and 32-bit x86; raw compact and semantic are
separate cases. All output CRC values are `473974062`. The semantic run
actually completes 953 blocks. Both stored APIs cross the cumulative input
and output boundary; compressed fixtures cross the output boundary with
ordinary small files. The JSON report under
`zig-out/deflate-wide-decode-long/report.json` records actual commands,
versions, artifact/config/fixture hashes, transfer counts and reference
receipts. Decoder-owned heap peak is reported as unavailable because these
decoders have no allocator measurement hook; caller history/workspace sizes
are recorded separately.

Native and x86 complete Deflate suites each pass 654 tests; the x86 Deflate64
suite passes 118. Existing relaxed-wrapper, dictionary-resume, parameter,
Python zlib and system gzip checks remain relevant independent regressions.
This increment concerns the decoder family. Incremental encoder totals,
rolling-match positions and PNG long zero-run counters still require the
separate wide-encoder increment.

The complete x86 ZIP codec run records 2,375 passes, one platform skip and one
failure in the existing LZMA large-dictionary memory-threshold assertion. The
same assertion fails at baseline commit `4ea9d80b` in an isolated source
checkout. It is not a passed gate. Focused x86 ZIP incremental entry decoding
passes 118 tests, and the all-method owned entry test passes 93; the changed
Deflate64 size adapter is covered by those calls. LZMA code and tests are not
changed by this decoder increment.
