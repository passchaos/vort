# Brotli callback encoding

`BrotliSourceEncoder`, `BrotliStoredSourceEncoder` and
`BrotliStaticDictionarySourceEncoder` drive their incremental encoders with
`ByteSource` and `ByteSink`. The caller supplies a nonempty input scratch
slice. Codec options and memory limits are set through `Options.encode`.
All three modes apply the encoder's working-memory budget and optional
profile. The profile covers codec-owned allocations. Input scratch belongs
to the caller.

```zig
var scratch: [4096]u8 = undefined;
var encoder = try vort.BrotliSourceEncoder.init(allocator, .{
    .encode = .{ .stream = .{ .quality = 5 }, .expected_input_len = plain_source.len },
    .output_offset = destination_offset,
}, &scratch);
defer encoder.deinit();

try encoder.writeSource(plain_source, .{}, sink);
try encoder.writeMetadata(metadata_source, .{}, sink);
const result = try encoder.finish(sink);
try sink.finish(result.next_output_offset);
```

`writeSource` accepts a plaintext range into the same stream. Supply an
explicit `.offset` and `.len` to select a subrange. A null length uses the
rest of that source. `writeMetadata` emits one metadata block of up to 16 MiB,
including an empty block for a zero-length range. Its header follows any buffered
plaintext, and its body is lent directly from input scratch to the sink.
`flush` publishes the accepted plaintext at a decodable boundary. `finish`
delivers the final wire bytes and returns the same result on repeated calls.
The caller commits the destination length separately through the sink.

After a source or sink error, retry the same operation on the same encoder.
Use the same source range, source identity and destination mapping. Each
successful callback commits the byte count it returns. Pending wire is
delivered before the next read or codec step, so an input-backed metadata
span stays valid through a short write. Keep callback resources and encoder
storage stable and disjoint from scratch. An unfinished operation keeps its
input and pending output until retried or the encoder is deinitialized.

The plaintext limit in `Options.encode.max_input_len` applies cumulatively.
The adapter checks a new plaintext range against the remaining quota before
reading it. Set `Options.encode.expected_input_len` to require an exact count
of plaintext bytes across `writeSource` calls. A range exceeding the pledge
returns `SizeMismatch` before any reads or writes. A range exceeding the hard
limit returns `OutputLimitExceeded`. An early `finish` returns `SizeMismatch`
and leaves the stream open for the missing plaintext. A pledge above the hard
limit returns `InvalidBlockPlan`. If `stream_offset` plus the pledge exceeds
the counter range, admission returns `IntegerOverflow`. A zero pledge permits
an empty plaintext stream with or without metadata.

The same option applies to the three incremental encoders and their current
stream part. Input offered to `step` is checked as a whole. Metadata and
plaintext preceding `stream_offset` are excluded. `reset` retains the pledge,
and `nextStream` uses the new options. Static-dictionary chunk APIs check the
complete input before writing or clearing reusable output. For valid input the
pledge leaves the Brotli wire identical. Upstream `BROTLI_PARAM_SIZE_HINT` is
an encoder estimate. [libbrotli size hint](https://github.com/google/brotli/blob/558fc647cdaf391228d614ca85f711e02e4e583b/c/include/brotli/encode.h#L208)

`Options.max_output_len` bounds delivered wire bytes, independent
of the absolute destination offset. On output exhaustion, the snapshot shows
the acknowledged prefix and pending bytes. `input_read` counts plaintext,
`metadata_read` counts bytes from explicit metadata source ranges, and
`output_written` counts sink acknowledgments. `encoded_output` includes
wire already returned by the encoder that may still be waiting for delivery.
Offsets and those cumulative counts are 64-bit on all targets.

## Reuse the encoder for another stream

After `finish` succeeds, pass the next stream's incremental options to
`nextStream`. The encoder retains its workspace and scratch, replaces the
codec options and applies the new plaintext pledge. With the default zero
`stream_offset`, each stream has its own header and final marker. Save each
`finish` result's `next_output_offset` to identify the separate streams in
the destination. The output base and `max_output_len` remain cumulative.

`snapshot().stream_input` and `stream_output_written` describe the current
stream. `stream_count` advances only after the sink accepts all final bytes.
A short final write must complete through `finish` before `nextStream` can
advance. Rejected options leave the completed stream available through
`finish`. New metadata, dictionary storage and profiles must be disjoint
from input scratch and the encoder state.

The adapter drives the same logical operations as `BrotliEncoderCompressStream`.
The reference CLI uses `PROCESS` for successive input, `EMIT_METADATA` for
its comment block and `FINISH` when input ends.
[libbrotli CLI loop](https://github.com/google/brotli/blob/558fc647cdaf391228d614ca85f711e02e4e583b/c/tools/brotli.c#L1360)

```sh
zig build -j2 test-br-source-encode test-br-source-encode-wasm
zig build -j2 test-br-input-pledge test-br-input-pledge-wasm
zig build -j2 test-br-source-next-stream test-br-source-next-stream-wasm
zig build -j2 -Dtarget=x86-linux test-br-source-encode
zig build -j2 run-br-encoder-take-output-diff
```
