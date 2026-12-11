# Raw Deflate callback decoding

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
Format and output-limit failures are sticky for the decoder. Its snapshot
reports compressed bytes accepted by Inflate, decoded bytes, committed sink
bytes, and the sizes of the buffered input and pending output. After success,
`pump` returns the same result without calling either callback.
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

```sh
zig build -j2 test-deflate-source-decode test-deflate-borrowed-output
zig build -j2 test-deflate-source-decode-wasm test-deflate-borrowed-output-wasm
zig build -j2 run-deflate-source-decode-diff
zig build -j2 -Dzlib-ng-root="$HOME/Work/zlib-ng" run-deflate-source-decode-diff
```
