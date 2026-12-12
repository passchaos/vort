# Brotli callback decoding

`BrotliSourceDecoder` and `BrotliCopySourceDecoder` decode one stream from a
`ByteSource` to a `ByteSink`. Both use the symbol-progressive decoder and
deliver plain bytes to the sink directly from its history ring. The caller
provides a nonempty input scratch slice. The first decoder allocates history
and oversized entropy header storage as needed under its working-memory caps.
The second uses caller-owned history and optional compressed-header scratch.

```zig
var input_scratch: [4096]u8 = undefined;
var decoder = try vort.BrotliSourceDecoder.init(.{
    .input_offset = stream_offset,
    .input_len = available_bytes,
    .output_offset = destination_offset,
    .decode = .{
        .allow_trailing_data = true,
        .max_output_len = output_limit,
        .max_working_memory = memory_limit,
    },
}, allocator, &input_scratch);
defer decoder.deinit();

const result = try decoder.pump(source, sink);
try sink.finish(result.next_output_offset);
```

Pass a history slice in place of the allocator to initialize
`BrotliCopySourceDecoder`. Size the slice for the stream's match distances.
Both types offer `initInto` for decoder state placed in caller-provided storage.
Both variants accept their corresponding incremental decoder options for output
limits, Large Window decoding, and metadata capture and observation. Configure
the shared dictionary through those options or use `attachRawDictionary` and
`attachSerializedDictionary` before the decoder accepts input. Source scratch,
dictionary storage, codec state, history, and writable capture buffers must
remain disjoint. Callbacks keep their backing data stable and use independent
mutable state.

The default `decode` accepts a suffix. `next_input_offset` points to its first
byte, even if a read callback prefetched it or the bit reservoir accepted
it. A null `input_len` admits the rest of the source. Set
`decode.allow_trailing_data = false` to require the stream to fill the declared
range. Setting `decode` explicitly uses the incremental options' defaults for
its omitted fields, including strict trailing data. Ordinary decoding can
deliver the complete first stream before returning `TrailingData` in strict
mode.

Retry a failed callback by calling `pump` with the same stable source and sink.
The decoder drains any pending history span before it reads or decodes more.
Callbacks honor their maximum request sizes and commit the byte count they
return. A zero-byte read inside the declared range yields `TruncatedFrame`.
Format errors and budget errors without a recovery API are sticky. The
caller-history decoder can recover from compressed-header storage exhaustion with
`replaceCompressedHeaderScratch` and a subsequent call to `pump`.

`snapshot()` reports accepted compressed bytes including reservoir lookahead,
codec output, committed sink bytes, unconsumed scratch and pending sink bytes.
On error, the codec output can include bytes from a failed step which never
reached the sink. `decodeSnapshot()` exposes the underlying codec counters,
including owned working memory or caller entropy-header capacity. A completed
`pump` returns the same result on subsequent calls without invoking callbacks.

## Publish after stream validation

Both decoders expose `initVerified(options, storage, input_scratch, stream_scratch)`
and the in-place form `initVerifiedInto`. They stage plaintext in caller-owned
scratch in a single pass. Sink writes begin after the stream passes structural
and final padding checks, any exact compressed and decoded length pledges,
and the selected trailing-data policy. A validation failure leaves the sink
untouched for that stream. Metadata capture and observers run during parsing.

```zig
var decoder = try vort.BrotliCopySourceDecoder.initVerified(
    options, history, input_scratch, stream_scratch,
);
defer decoder.deinit();
const result = try decoder.pump(source, sink);
try sink.finish(result.next_output_offset);
```

Size the staging scratch for the stream's plaintext. An empty stream can use
an empty slice. A short slice yields `OutputTooSmall`.
`requiredStreamScratchLen()` reports the exact decoded pledge when present,
or the capacity needed to stage the next retained history span. It may take
more than one extension to fit an unpledged stream. Call
`replaceStreamScratch` to move or grow the scratch before validation
completes, then continue with the same source. Replacement preserves the
staged prefix and supports overlapping old and new scratch. A slice shorter
than the staged prefix yields `OutputTooSmall` and preserves the old scratch.
Keep the scratch disjoint from the decoder, history, input page, header
scratch, capture buffers, dictionaries, profiles, and source and sink backing.

Retry a failed sink write with the same sink. The decoder continues from the
last acknowledged byte and drains the verified scratch without additional
reads from the source. `snapshot().output_written` counts acknowledged bytes
and `pending_output` counts only verified bytes ready for delivery.
`nextStream` becomes available after delivery completes and retains the
staging scratch along with any prefetched input. `pumpNextMetaBlock` returns
`InvalidStreamState` in verified mode.

## Reuse the decoder for another stream

After `pump` or `pumpNextMetaBlock` returns a completed result, call
`nextStream(decode_options)` to process the next independent stream with the
same source and destination mapping. It starts at the preceding result's
`next_input_offset` and `next_output_offset`, within the original source
range. It retains the decoder allocations, input scratch and bytes already
read beyond the boundary. Supply `allow_trailing_data = true` on streams
followed by another stream in the range. Use strict trailing policy for the
final stream when it must end at the declared source limit.

Each pump result reports local byte counts for that stream and absolute next
offsets. `snapshot().buffered_input` includes unconsumed carried input.
`decodeSnapshot().total_compressed` counts completed compressed stream bytes
once, and includes accepted bytes while a stream is in progress. The next
stream uses its own window, output pledge, metadata and dictionary options.
Install any dynamic dictionary attachments before it accepts input. The
operation-wide output and owned working-memory limits can only tighten in
`nextStream`.
An invalid transition leaves the previous completed result available.

`BrotliCopySourceDecoder.nextStreamWithHistory(decode_options, history)`
binds a caller-owned ring for the next stream in either publication mode.
The new ring starts with empty history and may overlap the retired ring.
The decoder carries forward prefetched input and cumulative offsets. Use
this transition to grow the ring for a stream with a larger window, or to
release that capacity for later streams. The replacement must be disjoint
from input scratch, verified staging scratch and the next stream's other
borrows. A refused replacement keeps the previous completed result and
the buffered input available.

Both history modes take a per-stream `max_compressed_len` and
`expected_compressed_len` in their decode options. These bound the bytes the
codec accepts. Any additional source bytes already in scratch remain
available at the next stream boundary. [Compressed input policy](brotli-prefix-decode.md#bound-the-incremental-prefix)

## Retry an output quota at a meta-block

Set `.decode.retry_output_limits = true` to suspend decoding when an output
pledge or a data meta-block's declared length exceeds `max_output_len` or
`max_total_output_len`. The decoder retains the declared length at the pause
before parsing the block body, growing its history for the block, or delivering
its output. Earlier bytes fetched by the source remain available in scratch or
the bit reservoir. Both pumps return `OutputLimitExceeded` while suspended,
with no additional source reads, sink writes, or metadata callbacks.

`outputLimitFailure()` reports the minimum `required_output_len` for the
current stream and `required_total_output_len` for the operation, including
completed streams. `retryOutputLimits` applies the supplied caps together.
Omit a cap to keep its current value. An insufficient proposal returns
`OutputLimitExceeded` and preserves the pause and both caps. A successful
proposal clears the pause and retains the new caps for the rest of the stream
and the next transition. Continue with the same decoder and callbacks. An
ordinary `pump` or `pumpNextMetaBlock` can resume at the retained length.

```zig
const needed = decoder.outputLimitFailure().?;
try decoder.retryOutputLimits(.{
    .max_output_len = needed.required_output_len,
    .max_total_output_len = needed.required_total_output_len,
});
const result = try decoder.pump(source, sink);
```

The incremental copy and owned decoders expose the same option and methods.
When a copying `step` reaches the refusal after committing part of its input
or output, use `diagnostics().last_step_progress` from that call to advance
the caller's buffers. History limits, metadata quotas, compressed input caps
and stream size checks still apply during resume.

## Pause at a meta-block

Both source decoders expose `pumpNextMetaBlock(source, sink)`. A
`.meta_block` result is returned after the sink acknowledges all plaintext
through that block. The report gives the block kind, its final flag, and
the compressed byte and bit offsets and decoded byte offset relative to
the current stream. Other source APIs continue to report absolute offsets
and count accepted bytes, including prefetched input.

Compressed, uncompressed and metadata meta-blocks each produce one report.
Metadata observers and capture buffers receive the metadata body before
its report. Empty metadata has no sink writes and still produces a report.
The empty final marker and final padding are consumed as part of stream
completion. A final data or metadata block's report gives the location
before padding. Resume until `.done` to validate padding and trailing
data and obtain the usual final result.

When a sink write fails, retry `pumpNextMetaBlock` with the same source and
sink. The decoder finishes the pending span before reporting the block.
An ordinary `pump` during a pending boundary returns `InvalidStreamState`.
After a report, either pump can resume using prefetched scratch bytes or
bits already held by the decoder. The callback may fetch beyond the
reported position. The codec stops before parsing any following meta-block
or invoking its metadata observer.

The underlying progressive and owned incremental decoders also expose
`stepBorrowedToMetaBlock`. Its `block_boundary` flag distinguishes the
pause from a request for more input. `metaBlockBoundary()` retrieves the
position from that step.

The libbrotli differential checks its flush-prefix output, complete
plaintext and metadata. libbrotli's streaming API advances from its internal
meta-block end state without returning that position to the caller.
[libbrotli meta-block completion](https://github.com/google/brotli/blob/558fc647cdaf391228d614ca85f711e02e4e583b/c/dec/decode.c#L2895)

The differential uses `BrotliDecoderDecompressStream` with
`BrotliDecoderTakeOutput`. libbrotli 1.0.9 and 1.2.0 each decoded streams
produced by both encoders. The 131,385-byte fixture crosses two 64 KiB
history windows and includes metadata. Both Vort history modes were checked
with bytewise and uneven callbacks, including source and sink retries and
prefetched suffix bytes.
[`BrotliDecoderTakeOutput` implementation](https://github.com/google/brotli/blob/v1.2.0/c/dec/decode.c)

```sh
zig build -j2 test-br-source-decode test-br-source-decode-wasm
zig build -j2 test-br-verified-source-decode test-br-verified-source-decode-wasm
zig build -j2 test-br-source-next-decode-stream test-br-source-next-decode-stream-wasm
zig build -j2 test-br-copy-compressed-input test-br-copy-compressed-input-wasm
zig build -j2 test-br-source-meta-block test-br-source-meta-block-wasm
zig build -j2 -Dtarget=x86-linux test-br-source-decode
zig build -j2 run-br-source-decode-diff
```
