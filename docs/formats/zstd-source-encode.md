# Zstd callback encoding

`ZstdSourceEncoder` drives the native incremental Zstd encoder with
`ByteSource` and `ByteSink`. Supply a nonempty caller-owned input scratch
slice. Encoded blocks are lent directly from the encoder's pending storage
until the sink acknowledges them.

```zig
var scratch: [4096]u8 = undefined;
var encoder = try vort.ZstdSourceEncoder.init(allocator, .{
    .encode = .{ .include_content_size = true, .content_checksum = true },
    .expected_input_len = source.len,
    .output_offset = destination_offset,
}, &scratch);
defer encoder.deinit();

try encoder.writeSource(source, .{}, sink);
const result = try encoder.finish(sink);
try sink.finish(result.next_output_offset);
```

Each `writeSource` accepts a plaintext range into the current frame. A null
range length uses the remaining source bytes. `flush` publishes a decodable
prefix and keeps the frame open. `finish` closes the frame after all encoded
bytes have been acknowledged. It returns the same result on repeated calls.
Call `nextFrame(options, expected_input_len, dictionary)` after finishing to
reuse the workspace for another frame at the current destination offset.
`finish` leaves final sink length to the caller.

The default options write an unknown-size frame. To pledge a size, set both
`expected_input_len` and `encode.include_content_size = true`. An oversized
range or an early `finish` reports
`SizeMismatch` before invoking callbacks for that request. After an early
finish rejection, supply the remaining input and finish again. A preset
dictionary or frame-scoped prefix can be supplied in `Options.dictionary`
with the corresponding native encoder options.

Retry a failed read or write by repeating the same operation on the same
encoder. Keep the source identity, selected range, and acknowledged
destination bytes stable. The encoder drains pending wire before consuming
more source bytes. `snapshot` distinguishes bytes consumed by the codec,
encoded bytes taken from the codec, and bytes acknowledged by the sink.
The output limit applies cumulatively across frame reuse. Keep callback
storage and writable input scratch independent of encoder storage,
dictionaries, and profiles. The native encoder's configured working-memory
limit applies to its own allocations.

`ZstdNativeIncrementalFrameEncoder.takeOutput(limit)` is also available for
slice-based streaming. Zero takes all ready bytes. Consume the slice before
the next mutating call, and step again after draining to acknowledge a flush
or end. The borrowed bytes update the same counters as a copied step.

The reference differential uses libzstd's streaming decoder at the flush
boundary and at both frame ends. It checks exact extents, content sizes,
checksums, and retry offsets. [libzstd streaming contract](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/zstd.h#L734)

```sh
zig build -j2 test-zstd-source-encode test-zstd-source-encode-wasm
zig build -j2 -Dtarget=x86-linux test-zstd-source-encode
zig build -j2 run-zstd-source-sink-diff -- --libzstd /path/to/libzstd.so.1.6.0
```
