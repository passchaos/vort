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
