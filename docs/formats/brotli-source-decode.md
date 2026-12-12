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
its omitted fields, including strict trailing data. Strict mode can deliver
the complete first stream before returning `TrailingData`.

Retry a failed callback by calling `pump` with the same stable source and sink.
The decoder drains any pending history span before it reads or decodes more.
Callbacks honor their maximum request sizes and commit the byte count they
return. A zero-byte read inside the declared range yields `TruncatedFrame`.
Format and budget errors are sticky. The caller-history decoder can recover
from compressed-header storage exhaustion with
`replaceCompressedHeaderScratch` and a subsequent call to `pump`.

`snapshot()` reports accepted compressed bytes including reservoir lookahead,
codec output, committed sink bytes, unconsumed scratch and pending sink bytes.
On error, the codec output can include bytes from a failed step which never
reached the sink. `decodeSnapshot()` exposes the underlying codec counters,
including owned working memory or caller entropy-header capacity. A completed
`pump` returns the same result on subsequent calls without invoking callbacks.

The differential uses `BrotliDecoderDecompressStream` with
`BrotliDecoderTakeOutput`. libbrotli 1.0.9 and 1.2.0 each decoded streams
produced by both encoders. The 131,385-byte fixture crosses two 64 KiB
history windows and includes metadata. Both Vort history modes were checked
with bytewise and uneven callbacks, including source and sink retries and
prefetched suffix bytes.
[`BrotliDecoderTakeOutput` implementation](https://github.com/google/brotli/blob/v1.2.0/c/dec/decode.c)

```sh
zig build -j2 test-br-source-decode test-br-source-decode-wasm
zig build -j2 -Dtarget=x86-linux test-br-source-decode
zig build -j2 run-br-source-decode-diff
```
