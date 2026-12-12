# Deflate callback decoding

## Raw streams

`RawDeflateSourceDecoder` and `Deflate64SourceDecoder` decode one raw stream
from a `ByteSource` to a `ByteSink`. The caller owns the 32 KiB Deflate or
64 KiB Deflate64 history ring and a nonempty compressed-input scratch slice.
The decoder borrows output directly from the history ring while writing to the
sink. It needs no allocator or separate plaintext buffer.

```zig
var history: [32 * 1024]u8 = undefined;
var input_scratch: [4096]u8 = undefined;
var decoder = try vort.RawDeflateSourceDecoder.init(.{
    .input_offset = raw_payload_offset,
    .input_len = raw_payload_len,
    .output_offset = destination_offset,
    .max_output_len = output_limit,
}, &history, &input_scratch);
const result = try decoder.pump(source, sink);
// Use next_input_offset to read a trailer or the next stream.
// Supply next_output_offset to sink.finish when committing the enclosing file.
```

The input range starts at `input_offset` and extends for `input_len` bytes,
or to the source end when the length is null. A successful result reports
the compressed bytes belonging to the raw stream, the bytes delivered to
the sink, and both next absolute offsets. `next_input_offset` includes the
last stream byte even when it ends with unused bits. Unused whole bytes in
decoder lookahead and unread scratch are available at their original source
offsets. The caller can reuse both scratch slices to initialize the next
decoder.

The source and sink honor their individual callback size limits and advance
by each actual short read or write. `SourceReadFailed` and `SinkWriteFailed`
allow another call to `pump` with the same stable source and destination.
Retry starts at the failed absolute offset and drains any retained output
before advancing Inflate. A callback's successful return counts its committed
bytes. A zero-byte read before stream completion yields `TruncatedFrame`.
Format and output-limit failures are sticky across ordinary pumps. For a
payload data error, explicitly call `syncToFullFlush(source, sink)` to
search the remaining input and resume at a marker.
[Callback full-flush recovery](deflate-wide-decode.md#recover-a-callback-source)

The snapshot reports compressed bytes accepted by Inflate, decoded bytes,
committed sink bytes, and the sizes of buffered input and pending output.
After success, `pump` returns the same result without calling either callback.
The decoded count includes bytes generated before a codec error in the final
decoder step. The sink count reflects completed writes.

Keep the history and input scratch disjoint and alive through each retry. The
callbacks borrow disjoint backing data and leave decoder state and scratch
untouched. `initWithDictionary` copies the preset history during admission.
`max_output_len` bounds the stream's decoded bytes independently of the
destination offset. An optional `expected_output_len` must match on success.

The raw incremental Deflate and Deflate64 decoders also expose
`stepBorrowed(input, limit)`. It returns a contiguous span of newly decoded
history, together with the usual local progress and status. Read the span
before the next mutating decoder call. A regular history-backed decoder can
switch between copied and borrowed output. If a semantic block is already
active, use `drainSemanticToCompact` to return to the compact decoder before
requesting a borrow.

### Pause at a raw block boundary

`pumpToBlockBoundary(source, sink)` on Raw Deflate and Deflate64 delivers plaintext through the next
nonfinal block. It returns `.block_boundary` with the exact compressed
bit position and decoded offset relative to this raw stream. A final
block produces `.done` with the usual stream result. Accepted lookahead
and unread scratch bytes stay with the decoder.

Retry the boundary operation with the same source range and sink after a
short-write failure. The decoder reports the paused position once its
preceding plaintext has been acknowledged. An ordinary `pump` returns
`InvalidStreamState` while that boundary is pending. Call `appendDictionary(bytes)`
before decoding any following block to extend history at that position.
You can also append before the first pump. The source and sink offsets
keep counting compressed bytes and decoded plaintext.
[Encoding the matching boundary](deflate-dictionary-borrows.md#encoding-a-dictionary-insertion)

### Continue a raw stream with history

After a successful `pump`, call
`RawDeflateSourceDecoder.nextStreamKeepHistory(options)` to start another
range with the delivered sliding window. Use the previous result's
`next_input_offset` and `next_output_offset` for adjacent streams. The next
`pump` reads its declared range at that offset, including any bytes the
previous call prefetched past its logical end. Per-range counts and output
limits start fresh. The encoder and decoder must agree to carry history.
[Paired source encoding](deflate-source-encode.md#reuse-limits-and-retry)

## Zlib and gzip streams

`ZlibSourceDecoder` and `GzipSourceDecoder` use the same caller history,
input scratch, source and sink. Their `decode` options select the existing
incremental wrapper policies for headers, output limits, checksums and member
counts. The borrowed wrapper steps update Adler-32 or CRC-32 and ISIZE from the
history slices. A successful `pump` includes verification of the footer under
those options. Bytes written before a later checksum failure remain in the
sink, and `snapshot().output_written` reports those committed bytes.
The ordinary zlib, gzip and auto-detecting wrappers support explicit payload
recovery and apply the configured checks once the footer is reached.
[Callback full-flush recovery](deflate-wide-decode.md#recover-a-callback-source)

By default one member is decoded and the returned input offset points at its
suffix. Enable `decode.allow_concatenated` for multiple members. The decoder
validates the declared source range at EOF, preserves rejected header probe
bytes at their original source offsets, and counts any gzip zero padding
accepted under `allow_trailing_zero_padding`. Select strict suffix handling
with `decode.allow_trailing_data = false`.

```zig
var decoder = try vort.GzipSourceDecoder.init(.{
    .input_offset = gzip_offset,
    .input_len = gzip_available,
    .decode = .{ .allow_concatenated = true, .allow_trailing_data = true },
}, &history, &input_scratch);
const result = try decoder.pump(source, sink);
```

A zlib decoder can pause with `NeedDictionary`. Read `requiredDictionaryId()`,
call `provideDictionary` with the matching preset, and call `pump` again. The
decoder retains input fetched after DICTID. A dictionary mismatch leaves that
request pending. To use a registered raw or prepared dictionary or a dictionary
set, configure a fresh `ZlibIncrementalDecoder` and adopt it with
`ZlibSourceDecoder.initFromDecoder`.

`ZlibOrGzipSourceDecoder` selects the wrapper from the first two bytes,
including when they arrive in separate reads. Its `decodeSnapshot().format`
reports the selected format. With concatenation enabled, subsequent members
use the selected wrapper. A different wrapper remains available at
`next_input_offset` when trailing data is allowed. Zlib dictionary requests
can be resolved on the same decoder. A fresh `ZlibOrGzipIncrementalDecoder`
with a configured dictionary or dictionary set can also be adopted.

`GzipSourceDecoder.pumpWithHeaderEvents` and
`ZlibOrGzipSourceDecoder.pumpWithHeaderEvents` accept a synchronous
[gzip header observer](gzip-header-events.md) for the duration of each call.
The observer receives the member index, fixed header, borrowed extra, filename
and comment slices, and a completion event after header validation.
Offsets are relative to the source range start. Add the configured
`input_offset` for absolute source offsets. Field slices are valid only
during their callback, and callbacks must leave decoder and scratch storage
untouched.

```zig
const result = try decoder.pumpWithHeaderEvents(source, sink, .{
    .context = &collector,
    .on_event = Collector.onHeaderEvent,
});
```

Pass an observer again when retrying after a source or sink failure. Previously
delivered events remain delivered, and ordinary `pump` advances past events
silently. Pending plaintext is drained before accepting the following
member's header. A completed call returns its saved result on later calls.
Only gzip members produce events, including when using auto detection.

The source differential checks 1-byte and 7-byte reads against
`inflateGetHeader` and `Z_BLOCK` in zlib 1.2.11 and zlib-ng 1.3.2.
Both confirm the optional-field fixture at byte 29. A flipped FHCRC byte
produces a header error before completion or plaintext publication.

### Save a payload block restart point

`ZlibSourceDecoder`, `GzipSourceDecoder` and `ZlibOrGzipSourceDecoder` expose
`pumpToBlockBoundary(source, sink, observer)`. It returns `.block_boundary`
after the sink acknowledges the plaintext through the next nonfinal block.
The optional observer receives gzip header events. Offsets are relative to
the configured input and output ranges, including bytes from preceding
members. A boundary can be partway through a byte, and accepted compressed
input can extend beyond it. The last block in each member is followed by
ordinary footer checking and the configured concatenation policy.

Use `captureBlockRestart(history_output)` at the boundary to save the
position, distance limits and history suffix in caller storage. The point can
restart an incremental raw Deflate decoder. For a non-byte-aligned position,
read the byte at the saved offset and pass it to `restartAtBlockBoundary`
as the initial byte. Raw replay starts inside the member and does not validate
that member's wrapper footer. Continue the original Source decoder to verify
the wrapper. The saved history contains only the active member's window.

Retry a short-write failure by calling `pumpToBlockBoundary` again with the
same source and sink. Until the sink acknowledges the block, member and
ordinary pumps return `InvalidStreamState` for the pending boundary. After
the block report, use any pump method to continue.

`run-deflate-checkpoint-interop` compares these points against libz
`inflate(Z_BLOCK)`. It also tests the saved window with `inflatePrime` and
`inflateSetDictionary` and verifies the resumed plaintext.
[zlib-ng random-access sample](https://github.com/zlib-ng/zlib-ng/blob/a04670521df1c4274a23b7fc78478509838f74a2/utils/zran.c#L201-L235)

### Pause after a payload block header

Call `pumpToBlockHeaderEnd(source, sink)` on Raw Deflate or Deflate64. On
zlib, gzip, and auto-detecting Source decoders, call
`pumpToBlockHeaderEnd(source, sink, observer)`. Pass `null` to omit gzip
member-header events.

The `.block_header` result reports the exact compressed bit position before
the next block's payload and the number of plaintext bytes acknowledged by
the sink. Both coordinates are relative to the configured ranges. The
decoder pauses after the three fixed-block header bits, the validated
stored LEN/NLEN pair, or the complete dynamic Huffman trees. Every block can
produce a pause, including empty and final blocks. Lookahead stays in the
decoder and may include payload bits or the start of another block.

Call the method again to reach the following header or `.done`. In wrapped
streams, advancing follows the selected footer, concatenation, and trailing
data policies. Any pump method can continue after a reported pause. After a
callback error, retry with the same method, source, and sink. Once a header is
pending sink acknowledgement, a different pump method returns
`InvalidStreamState` until the header has been reported. Use
`pumpToBlockBoundary` for dictionary insertion or saving a raw restart point.

`run-deflate-checkpoint-interop` compares the positions and delivered
plaintext against libz `inflate(Z_TREES)` with bytewise and wider reads and
short writes. The native and WASI Source tests exercise resuming an empty
dynamic block from the decoder's reservoir at the end of the input and
reaching a later fixed header without a source read.
[zlib-ng test fixtures](https://github.com/zlib-ng/zlib-ng/blob/a04670521df1c4274a23b7fc78478509838f74a2/test/infcover.c#L619-L628)

### Resuming concatenated zlib at a member boundary

On a `ZlibSourceDecoder` with `decode.allow_concatenated = true`, call
`pumpToMemberBoundary(source, sink, null)` to stop after the next member's
Adler-32 footer has passed the configured checksum policy and the sink has
accepted that member's plaintext. Empty members also produce a boundary.
Prefetched bytes remain in scratch for the next call. At the end of the
sequence, the same method returns `.done` after applying the suffix policy.
Retry source and sink failures with the same method to receive the boundary.

Save the `ZlibSourceMemberCheckpoint` from `.member_boundary` and pass it as
`.checkpoint` to a fresh `ZlibSourceDecoder`. Keep the original input range,
destination base and decode policies. The first read and write start at the
saved `input_read` and `output_written` relative to those bases. The member
and output limits count the saved prefix. History and scratch can be replaced.
Use a checkpoint from a trusted decoder for the same stream.

Each new member starts with independent history. For subsequent DICTID
requests, call `provideDictionary` and continue at the retained position.
To reuse a preset, prepared preset or dictionary set, initialize a fresh
`ZlibIncrementalDecoder` with that configuration and adopt it with
`ZlibSourceDecoder.initFromDecoderAtCheckpoint(range, incremental, scratch,
checkpoint)`. The checkpoint contains counters. The new decoder holds the
dictionary configuration.

Sink writes occur while the member is decoding. Keep the previous checkpoint
if a later footer fails. Before restarting that member, make its destination
suffix writable from the saved output offset. Automatic wrapper detection
continues to report gzip member boundaries.

The source differential compares three zlib members with upstream `inflate`
at `Z_STREAM_END`. It checks exact input and output positions, the later
member's DICTID, and a trailing CMF byte with bytewise and wider reads. It
also exercises in-place continuation and both ways to reconstruct the decoder.
[zlib-ng footer handling](https://github.com/zlib-ng/zlib-ng/blob/a04670521df1c4274a23b7fc78478509838f74a2/inflate.c#L1120)

### Delivering zlib plaintext after member verification

`ZlibVerifiedSourceDecoder` stages one member in caller-owned scratch. The
sink first sees its plaintext after the Adler-32 check succeeds. Initialization
rejects `ignore_adler`. Single-member mode also checks the configured suffix
policy before publication. In concatenated mode, a later invalid member
leaves earlier acknowledged members committed.

```zig
var decoder = try vort.ZlibVerifiedSourceDecoder.init(.{
    .input_len = zlib_size,
    .decode = .{ .allow_concatenated = true },
}, &history, &input_scratch, member_scratch);
const result = try decoder.pump(source, sink);
try sink.finish(result.next_output_offset);
```

Size the stage for the largest decoded member. When `pump` returns
`OutputTooSmall`, read `snapshot().required_member_scratch_len`, grow the
stage with `replaceMemberScratch`, and retry the same decoder. Each hint is
the capacity needed for the next decoded span. A read failure keeps staged
bytes. A sink failure keeps the checksum-verified member and resumes at the
first unacknowledged byte before the next input read. `checkpoint()` advances
only after the entire verified member is acknowledged in concatenated mode.

Handle `NeedDictionary` with `requiredDictionaryId` and `provideDictionary`.
For an existing preset, prepared preset, or dictionary set, use
`initFromDecoder` or `initFromDecoderAtCheckpoint` with a fresh configured
`ZlibIncrementalDecoder`. Restore a trusted checkpoint for the same input
range, output base and acknowledged sink prefix. Keep retained dictionary
bytes and set descriptors disjoint from stage, history, input scratch and
decoder state.

### Resuming concatenated gzip at a member boundary

With `decode.allow_concatenated`, `pumpToMemberBoundary(source, sink, observer)`
returns `.member_boundary` as soon as the decoder checks a gzip member footer
under the selected checksum policy and the sink has accepted all of that
member's plaintext. Pass `null` to omit header events. This call leaves any
prefetched bytes in scratch and emits the next header's events only when the
caller continues. It returns `.done` with the ordinary result after checking
EOF or the configured suffix policy. Auto detection only pauses for gzip.

Save the `GzipSourceMemberCheckpoint` carried by `.member_boundary` and pass it
as `.checkpoint` when initializing a fresh gzip or automatic decoder. Reuse
the original source range (`input_offset`, `input_len`), destination mapping
(`output_offset`), decode policies and already-committed sink prefix. The
first read starts at `input_offset + checkpoint.input_read`. The first new
write starts at `output_offset + checkpoint.output_written`. Member and output
limits include the saved prefix, and subsequent header events use the
original member indices and relative offsets. The checkpoint contains only
counters, so scratch and history can be replaced. Use checkpoints obtained
from a trusted decoder for the same stream.

Keep the previous checkpoint until a later call returns another one. A sink
can accept bytes from a member before its footer fails. When retrying that
member with a fresh decoder, make its destination suffix writable again so
decoding can commit those bytes from the saved output offset. Existing
`pump` and `pumpWithHeaderEvents` can also continue from a paused or restored
decoder.

The differential compares each boundary with `Z_STREAM_END` after CRC and
ISIZE validation in zlib and zlib-ng, using direct and auto-detected gzip
with bytewise and wider reads. Each member starts with independent DEFLATE
history, matching `inflateReset`. [zlib-ng footer handling](https://github.com/zlib-ng/zlib-ng/blob/a04670521df1c4274a23b7fc78478509838f74a2/inflate.c#L1120) · [zlib-ng reset](https://github.com/zlib-ng/zlib-ng/blob/a04670521df1c4274a23b7fc78478509838f74a2/inflate.c#L95)

### Delivering gzip plaintext after member verification

`GzipVerifiedSourceDecoder` stages a member in caller-owned scratch and
begins writing it only after its CRC-32 and ISIZE checks pass. It uses the
same source range, offset and output limit options as `GzipSourceDecoder`.
Both footer checks must be enabled. In concatenated mode, each member is
delivered after its own footer. In single-member mode, delivery also waits
for the configured trailing-data policy to be satisfied.

```zig
var decoder = try vort.GzipVerifiedSourceDecoder.init(.{
    .input_offset = gzip_offset,
    .input_len = gzip_available,
    .decode = .{ .allow_concatenated = true },
}, &history, &input_scratch, member_scratch);
const result = try decoder.pump(source, sink);
try sink.finish(result.next_output_offset);
```

Size scratch for the largest decoded member. Gzip declares ISIZE in the
footer, modulo 2^32, so decoding can encounter scratch exhaustion before
that size is known. `OutputTooSmall` is retryable. The snapshot's
`required_member_scratch_len` is the capacity needed for the next decoded
span. `replaceMemberScratch` copies the already staged prefix into live
replacement storage. Retry on the same decoder with the same source and
sink. An empty member needs no staging space. Keep stage, history, input
scratch, decoder and callback storage disjoint.

A source failure preserves staged plaintext. A sink failure preserves the
verified span and resumes at the first unacknowledged sink byte before any
further reads. `checkpoint()` advances after the sink acknowledges an entire
verified member in concatenated mode. Pass that checkpoint to a fresh decoder
using the original ranges to replay a partially delivered member from its
start. A malformed or truncated member publishes no plaintext of its own.
Earlier members remain committed if the stream later fails an overall size
or suffix check. Header observers see provisional events while decoding.

### Resume an automatically detected member

`ZlibOrGzipSourceDecoder.pumpToDetectedMemberBoundary(source, sink, observer)`
reports the next zlib or gzip footer with `decode.allow_concatenated = true`.
It delivers this member's output before reporting the boundary. Empty members
also produce a result. The optional observer handles gzip headers while the
method reads the member. Buffered input stays with the decoder for the next
call. Retry interrupted reads or writes with the same callback backing.

The `.member_boundary` result and `detectedMemberCheckpoint()` expose a
`ZlibOrGzipSourceMemberCheckpoint` with the detected format, relative input
and output counts, member offset, member size and cumulative member count.
The checkpoint corresponds to a delivered footer under the configured
checksum policy. As with ordinary streaming output, the sink may receive
plaintext before a later footer check fails.

To resume with new scratch and history, call
`initAtDetectedMemberCheckpoint(options, history, input_scratch, checkpoint)`
with the original input range and destination base. Leave the gzip checkpoint
field in `options` empty. To adopt a fresh incremental decoder with configured
zlib dictionaries, use `initFromDecoderAtDetectedMemberCheckpoint` with
the same range. Both resume at the saved offsets and count the saved prefix
against the cumulative output and member limits. The saved format governs
later members and the configured trailing data rules. The gzip checkpoint API
`pumpToMemberBoundary` and its checkpoint type remain available.

### Delivering automatically detected zlib or gzip members after verification

Use `ZlibOrGzipVerifiedSourceDecoder` when the wrapper is unknown. It selects
the wrapper from the first two bytes and uses caller-owned member scratch
to stage plaintext. It waits for Adler-32 on zlib or CRC-32 and ISIZE on gzip
before delivering a member. Initialization rejects any checksum bypass.
`decodeSnapshot().format` exposes the selected wrapper.

With `decode.allow_concatenated = true`, each `pumpToMemberBoundary` result
reports a checkpoint that includes the wrapper format and the acknowledged
input and output counters. Restore it with `Options.checkpoint` in the
original source range and destination mapping, or use
`initFromDecoderAtCheckpoint` with a fresh `ZlibOrGzipIncrementalDecoder`
carrying the dictionary configuration. The resumed decoder uses the saved
format and begins at the following member. A different wrapper at that
position is handled by the configured trailing-data policy.

Use `replaceMemberScratch` to grow the stage and `provideDictionary` for
pending zlib DICTIDs. Retry sink failures with the same decoder to
continue publishing from the first unacknowledged byte. Optional gzip
header events are emitted while decoding, ahead of footer validation.

`ZlibIncrementalDecoder.stepBorrowed` and `GzipIncrementalDecoder.stepBorrowed`
return the first nonempty output span with `.need_output`. Use the slice before
the next decoder call, which can advance through the footer and begin a new
member. The automatic incremental decoder offers the same borrowed step.
Gzip and automatic detection also expose `stepBorrowedWithHeaderEvents`.

```sh
zig build -j2 test-deflate-source-decode test-deflate-borrowed-output
zig build -j2 test-deflate-source-decode-wasm test-deflate-borrowed-output-wasm
zig build -j2 run-deflate-source-decode-diff
zig build -j2 -Dzlib-ng-root="$HOME/Work/zlib-ng" run-deflate-source-decode-diff
zig build -j2 test-deflate-wrapped-source-decode test-deflate-wrapped-source-decode-wasm
zig build -j2 test-deflate-auto-source-decode test-deflate-auto-source-decode-wasm
zig build -j2 test-deflate-source-header-events test-deflate-source-header-events-wasm
zig build -j2 test-deflate-source-member-checkpoint test-deflate-source-member-checkpoint-wasm
zig build -j2 test-deflate-source-verified test-deflate-source-verified-wasm
zig build -j2 test-deflate-zlib-source-verified test-deflate-zlib-source-verified-wasm
zig build -j2 test-deflate-auto-source-verified test-deflate-auto-source-verified-wasm
zig build -j2 run-deflate-wrapped-source-decode-diff
zig build -j2 -Dzlib-ng-root="$HOME/Work/zlib-ng" run-deflate-wrapped-source-decode-diff
```
