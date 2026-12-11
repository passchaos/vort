# Zstd frame decode window limit

`FrameDecodeOptions.max_window_size` (root: `ZstdFrameDecodeOptions`) places an
exact byte limit on every data frame's advertised window. The unlimited
(default) setting preserves the legacy decode policy. This is separate from
`max_output_len` and `max_total_working_memory`: even a frame that generates
little plaintext can declare a large window. In single-segment frames the
window is the content size, so a zero cap admits an empty single segment.

The one-shot size/allocate/into/append routes, prefix wrappers and reusable
`NativeFrameDecoder` apply the same policy as incremental and random-access
source decoding. Standard, magicless and legacy frames are supported. A
legacy frame of 0.4 to 0.7 declares a window and is checked like a standard
frame; the legacy formats before 0.4 declare none and are admitted under
any cap. A complete header with a larger window returns `OutputLimitExceeded`
before resolving that frame's dictionary or processing its first block. A
truncated or invalid header is still a wire error. Standard skippable frames
do not declare a window and do not count toward the limit. The cap applies to
every data frame in a concatenated operation, not just the first.

The four chunk facades accept the same options. Their root names are
`zstdDecodeFrameChunksAllocWithOptions`, `zstdDecodeFrameChunksIntoWithOptions`,
`zstdDecodeFrameChunksAppendWithOptions`, and `zstdDecodedFrameChunksSizeWithOptions`.
The reusable decoder also applies its configured cap to its chunk methods.
For a finite cap, these methods walk frame and block headers in the original
slices before coalescing into caller-owned `compressed_scratch`. The scan
bounds body and checksum ranges without reading them. A legacy frame is
walked through its own three-byte block headers to its end mark, so it takes
a frame-count slot and does not stop validation of the elements behind it.
A window refusal leaves scratch, decoder state, and output untouched. It can
therefore precede a scratch-size error or dictionary/entropy errors that
would be discovered during full decoding. Successful chunk calls still use
caller scratch for contiguous compressed input; keep it disjoint from the
chunks, dictionaries and output. Unlimited calls bypass the extra scan.

Explicit reusable `*WithOptions` calls use the options provided for that
call; normal reusable methods use the configured limit. Existing prefix
rules remain: a direct decode consumes a pending prefix when the call begins,
while size queries and chunk refusals before the decoder call do not consume
it. Options-less APIs continue to use the unlimited policy. For indexed
range reads, see the separate [seekable window control](zstd-seekable-window-limit.md).

Use `zig build check-zstd-source-reverse` to execute native, Linux x86 and
WASI window admission regressions alongside the source decoder contracts. An
independent libzstd 1.4.8 streaming probe rejected a 2,048-byte declaration
under a 1,024-byte window cap before producing output, and accepted it at an
exact 2,048-byte cap. Vort's option is in bytes, not log2 units.

## Incremental admission retry

Set `NativeIncrementalFrameDecoder.Options.retry_frame_admission_limits` to
retain a complete header when admission returns `OutputLimitExceeded` for
the window, combined frame count, declared content size or skippable payload
quota. This includes known-size v0.7 data frames and skippable headers. A
paused decoder reports `snapshot().frame_admission_paused` and preserves
prior output, progress, buffered bytes and dictionary selection.
`snapshot().frame_admission_offset` gives the refused element's absolute
start. The existing `error_input_offset` is the accepted-byte count, which
can extend past that header when the decoder already holds lookahead.
`step` and `finish` return `OutputLimitExceeded` while paused and consume
zero additional input. The default admission behavior is terminal on error.

`Options.max_skippable_bytes` bounds the sum of declared payload lengths of
skippable frames in an incremental logical stream. The decoder checks this
limit before delivering a start event or copying that frame's payload.
The quota is independent of output and capture sizes. An empty frame uses no
byte credit and still counts toward `max_frames`. Both quotas survive
`nextStream`. A reset starts new counters.

Call `retryFrameAdmission(.{ .max_window_size = new_limit })` to rearm the
header. Optional overrides also cover `max_frames`, `max_output_len`,
`max_decoded_buffer_len` and `max_skippable_bytes`. Omitted limits stay
unchanged. Incompatible workspaces, invalid options, or a byte cap below
the already completed plaintext or skippable byte count leave the pause
and previous limits intact.
The next `step` rechecks the header using only input not already reported as
accepted, which can be empty if prevalidated lookahead retained the suffix.
There is no need to replay a header or any other accepted bytes. A dictionary
request after retry uses the ordinary `provideDictionary` contract. A
block-stream decoder with insufficient compressed workspace can use
[`retryFrameAdmissionWithCompressedBlockWorkspace`](zstd-compressed-workspace.md#replacing-the-workspace-on-admission-retry)
to move accepted bytes and change the limits together. When both caller
workspaces need to grow, `retryFrameAdmissionWithWorkspaces` replaces them
and the limits atomically.

A frame that still exceeds a header admission limit can pause again.
Unknown-size payload limits, heap failures and malformed frames remain
terminal errors. Reset discards the pause with the rest of the frame.

The full-dictionary differential checks the same stream of four dictionary
frames and two skippable frames through libzstd 1.6.0's multi-DDict streaming
API, using one- and 23-byte compressed fragments. Vort's two incremental
policies pause before the second marker under the frame and byte quotas,
then resume, recover the next dictionary request and reproduce the reference
plaintext. The additional skippable-byte quota and header retry are Vort
policies.

## CLI

The five native Zstd decode and size commands accept `--max-window-size=BYTES`
(or `--max-window-size BYTES`) after their required arguments. The optional
`max_output` positional argument still works and can appear before or after
the window option. For example:

```sh
vort decode-zstd-native-file-to data.zst data.out --max-window-size=8388608
vort size-zstd-native-file data.zst 1048576 --max-window-size 8388608
```

The cap checks decode admission, not the CLI's separate input-file read limit.
On `OutputLimitExceeded` with a window option, stderr reports
`zstd_decode_limit_exceeded` and the configured window and output limits. It
does not infer which of the two limits caused the refusal. The `file-to`
command finishes decoding before opening the output file, so refusals and
other decode errors leave existing destinations intact and do not create a
new one. Omitting the option keeps the legacy decode and size paths.

`zig build test-zstd-decode-window-cli` runs the same black-box cases against
the native CLI and the shared dispatcher in an actual wasm32-wasi process.
