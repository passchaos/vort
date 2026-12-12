# Zstd stable input for incremental encoding

`ZstdNativeIncrementalFrameEncoder.bindStableInput(storage)` lends a fixed
allocation to a fresh data frame. The encoder reads each accepted block
and its sliding history directly from that allocation. The caller controls
which prefix is initialized through `stepStableInput(available_len, output,
directive)`.

Use `stepStableInputDirect` to combine this input binding with complete
wire blocks written directly into a fixed caller slice.
[Direct output](zstd-direct-output.md)

```zig
var encoder = try vort.ZstdNativeIncrementalFrameEncoder.initExactSize(
    allocator, .{ .content_checksum = true }, plain.len,
);
defer encoder.deinit();
try encoder.bindStableInput(plain);

while (true) {
    const step = try encoder.stepStableInput(plain.len, output, .end);
    try writer.writeAll(output[0..step.progress.output_written]);
    if (step.status == .done) break;
}
```

Keep the allocation live until frame completion or reset. Once the encoder
accepts bytes, keep that prefix immutable for the rest of the frame. Expose
additional initialized bytes by raising `available_len`. The currently
offered length must cover all accepted bytes and fit within the bound
allocation. Each result reports input progress for that call. The frame
input count is available in `snapshot().frame_input`.

Use `.@"continue"`, `.flush`, and `.end` as for the ordinary directive step.
`stepStableInputDetailed` reports progress after recoverable failures.
Output may use changing slices, and `takeOutput` lends ready wire between
steps. Keep writable output and profiles disjoint from the entire bound
input allocation, including capacity beyond the currently initialized
prefix. The allocation remains bound during short output and through the
last pending wire bytes. Frame completion or reset releases it.

Call `clearStableInput()` at an idle boundary to switch back to copied input.
Bind a new allocation after `nextFrame` when continuing with stable input.
Fresh stable encoding borrows the current block and the completed history
bytes. Search tables, codec scratch and pending wire remain under the
configured working-memory policy.

libzstd uses a fixed `ZSTD_inBuffer.src` and tracks the position supplied on
each call. Vort binds the allocation once and tracks the position internally.
The reference gate cross-decodes both streams and checks short output,
prefix growth, checksum and independent input-lifetime admission.
[libzstd stable input contract](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/zstd.h#L2136)

The paired Silesia benchmark records stable and copied input throughput and
encoder heap use for cold and reused serial encoders.
[Fixed-core benchmark](../performance/zstd/stable-input-20261212/README.md)

```sh
zig build -j2 test-zstd-stable-input test-zstd-stable-input-wasm
zig build -j2 -Dtarget=x86-linux test-zstd-stable-input
zig build -j2 run-zstd-source-sink-diff -- --libzstd /path/to/libzstd.so.1.6.0
```
