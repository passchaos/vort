# Zstd direct output for incremental encoding

`ZstdNativeIncrementalFrameEncoder.stepDirect(input, output, directive)`
writes the frame header and complete blocks directly into the caller's
fixed destination slice. A final block and its optional checksum publish as
one unit. The destination belongs to the current call. A caller may advance
within one buffer, provide a new buffer, or change the capacity on retry.
`stepStableInputDirect(available_len, output, directive)` accepts input
from a bound [stable input allocation](zstd-stable-input.md).

When a complete output unit exceeds the remaining capacity, the call
returns `OutputTooSmall`. Use `stepDirectDetailed` or
`stepStableInputDirectDetailed` to recover both progress counters.
Keep `output[0..progress.output_written]` and treat the rest as scratch.
Resume with the unread input suffix and a destination large enough for the
next unit. With stable input, pass the same available prefix length to
retry. If all offered input has been accepted, retry with an empty input
slice and the same directive. A final block whose checksum exceeds the
capacity contributes zero output progress. Earlier committed units still
count. The codec allocator owns matching and entropy scratch, so genuine
heap failures retain their ordinary error classification.

```zig
var encoder = try vort.ZstdNativeIncrementalFrameEncoder.initExactSize(
    allocator, .{ .content_checksum = true }, plain.len,
);
defer encoder.deinit();
const progress = try encoder.stepDirect(plain, destination, .end);
const wire = destination[0..progress.progress.output_written];
```

For a single end request, `encodedNativeFrameBoundWithOptions` gives a
destination capacity when there are no earlier flushes. For smaller
destinations, drive the detailed API and append each published output
prefix to the consumer's stream. A decoder can see a flushed prefix
only once the application delivers its wire bytes.

Both input paths use the same frame policies and dictionary validation
as the copied-output API. Input, bound stable input, dictionaries, heap
observers and encoder-owned storage must be disjoint from writable output.
Drain any queued wire before switching to a direct step. Skippable frames
with a streamed body use `stepSkippable`, which already writes directly
to caller output.

libzstd's `ZSTD_c_stableOutBuffer` also writes blocks directly and returns
a destination error when space runs out. It checks the remaining output
size across calls. Vort tracks committed units within each call and
admits a replacement destination for retry.
[libzstd stable-output parameter and implementation](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/compress/zstd_compress.c#L6232)

```sh
zig build -j2 test-zstd-direct-output test-zstd-direct-output-wasm
zig build -j2 run-zstd-source-sink-diff -- --libzstd /path/to/libzstd.so.1.6.0
```
