# Deflate callback encoding

`RawDeflateSourceEncoder`, `ZlibSourceEncoder` and `GzipSourceEncoder` drive
their best-strategy incremental encoders with `ByteSource` and `ByteSink`.
Provide a nonempty input scratch slice. Encoded spans are lent directly
from the encoder's pending storage through short writes and retries.

```zig
var scratch: [4096]u8 = undefined;
var encoder = try vort.GzipSourceEncoder.init(allocator, .{
    .expected_input_len = source.len,
    .output_offset = destination_offset,
}, &scratch);
defer encoder.deinit();

try encoder.writeSource(source, .{}, sink);
const result = try encoder.finish(sink);
try sink.finish(result.next_output_offset);
```

`writeSource` accepts a plaintext range into the open stream. A null range
length uses the rest of the source. Codec options, working-memory policies
and gzip header metadata are configured via `Options.encode`. Raw Deflate
and zlib accept a preset through `Options.dictionary`.

`flush` applies sync flush. `fullFlush` also resets match history, so a raw
decoder started at that output boundary can read subsequent data. In a
wrapper stream the checksum continues over all accepted plaintext.
`flushWithMode` additionally exposes block and partial flush for
bit-oriented boundaries. `finish` delivers the final block and any wrapper
footer. The caller commits the destination length separately.

## Export the current match history

`retainedHistoryLen()` queries the required capacity. `copyHistory(output)`
copies that suffix in chronological order and returns the filled slice.
The methods are available on the fixed and best incremental encoders for
Raw Deflate, zlib and gzip, and on their best-strategy callback adapters.

The suffix combines the retained preset or previously encoded bytes with
plaintext accepted into the current block. For callback encoding, the
boundary is `snapshot().stream_input`. Unaccepted bytes still in input
scratch are outside the history. The format caps the result at 32 KiB for
Raw Deflate and gzip, and at the declared window for zlib. The compression
preset can search a smaller part of the retained window.

The export takes no heap allocation and leaves stream progress and pending
wire untouched. A short destination returns `OutputTooSmall`. The written
prefix must be disjoint from the encoder, retained storage, preset, gzip
header metadata, heap observers and callback scratch.

A block, partial or sync flush preserves history. A committed full flush
starts an empty match segment, including when it reuses the previous sync
marker. The resulting wire still follows the normal delivery and retry
rules. Gzip starts each new member with empty history. Raw Deflate and zlib
can seed an independent stream with the exported bytes as a preset.
For a handoff coordinated with a decoder, first flush and deliver all
accepted bytes so the decoder can reach the same plaintext boundary.
[zlib-ng dictionary export](https://github.com/zlib-ng/zlib-ng/blob/a04670521df1c4274a23b7fc78478509838f74a2/deflate.c#L497)

The native and WASI contracts check window suffixes, flush and retry
boundaries, and aliased destinations. The interop probe compares exported
bytes with `deflateGetDictionary`. It seeds a fresh raw encoder with the
export and decodes its stream with the independently captured reference
dictionary. When the reference returns a shorter suffix after a window slide,
the probe checks every overlapping byte and compares Vort's full suffix
with the input.

```sh
zig build -j2 test-deflate-encoder-history test-deflate-encoder-history-wasm
zig build -j2 run-deflate-encoder-history-diff
zig build -j2 run-deflate-encoder-history-diff -Dzlib-ng-root="$HOME/Work/zlib-ng"
```

## Change compression parameters in an open stream

`setParams(params, sink)` selects the compression level and strategy for
subsequent input. It can apply a compatible change immediately. When the
codec ends an old-parameter block, the adapter delivers its ready bytes
before completing the call. The bit stream, match history and wrapper
checksum carry through the change.

If the sink fails during that delivery, retry `setParams` with the same
parameter values. `snapshot().active_params` shows the previous selection
and `snapshot().pending_params` shows the requested selection until all
ready bytes from the transition are acknowledged. Then the adapter accepts
new input. The parameter boundary uses block semantics. Call `flush` for
a byte-aligned prefix. [zlib-ng `deflateParams` implementation](https://github.com/zlib-ng/zlib-ng/blob/a04670521df1c4274a23b7fc78478509838f74a2/deflate.c#L627)

## Reuse, limits and retry

After `finish`, `nextStream(options, expected_input_len, dictionary)` reuses
the workspace for an independent stream or gzip member. Pass a null pledge
for the next stream when its plaintext length is open. Each successful
`finish` returns the cumulative output offset where the next stream begins.

For a protocol that carries its Raw Deflate window across streams, use
`RawDeflateSourceEncoder.nextStreamKeepHistory(options, expected_input_len)`
after `finish`. Cumulative callback offsets continue across the transition.
The peer must keep its delivered history at the same boundary.
[Paired source decoding](deflate-source-decode.md#continue-a-raw-stream-with-history)

Retry a read or write failure with the same operation, source identity,
selected range and destination mapping. Pending wire is acknowledged before
the next source read or codec step. Keep scratch, dictionary and header
borrows, profiles, and callback backing storage independent and valid
through the operation. `snapshot` separates consumed plaintext, produced
wire, and acknowledged sink bytes. Counts and offsets use 64 bits on all
targets. The output cap applies across stream reuse. Pledged-length
refusals are checked before running an oversized write or an early finish.

The underlying incremental best encoders also expose `pendingOutputLen`
and `takeOutput(limit)`. A zero limit takes the next contiguous span in
wire order. Consume it before the next mutating call, then step again to
acknowledge a flush or finish. [zlib-ng flush and finish contract](https://github.com/zlib-ng/zlib-ng/blob/a04670521df1c4274a23b7fc78478509838f74a2/zlib.h.in#L297)

```sh
zig build -j2 test-deflate-source-encode test-deflate-source-encode-wasm
zig build -j2 test-deflate-source-params test-deflate-source-params-wasm
zig build -j2 test-deflate-source-keep-history test-deflate-source-keep-history-wasm
zig build -j2 -Dtarget=x86-linux test-deflate-source-encode
zig build -j2 run-deflate-wrapped-source-decode-diff
```
