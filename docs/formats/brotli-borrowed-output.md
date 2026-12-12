# Brotli incremental borrowed output

`BrotliIncrementalStreamDecoder` and `BrotliIncrementalCopyStreamDecoder`
provide `stepBorrowed(input, limit)`. It produces at most one contiguous,
read-only slice of the history ring. Its length is
`result.progress.output_written`, and `result.progress.input_read` is the
accepted prefix of the supplied compressed input. Read or copy the slice
before the next mutating decoder call. A zero limit permits header, metadata
and end-of-stream processing without producing plaintext.

```zig
const piece = try decoder.stepBorrowed(remaining_input, 64 * 1024);
remaining_input = remaining_input[piece.progress.input_read..];
try writer.writeAll(piece.output);
```

Consume `piece.output` for every successful status, including `.done`.
On `.need_input`, advance to the next input chunk if the offered input was
fully consumed. On `.need_output`, consume the returned slice and step again
with the unconsumed input and a positive limit. The decoder may return a
smaller slice at a ring boundary or before admitting another data
meta-block. Once `.done` is reached, the ordinary `finish` and trailing-input
rules apply. `stepBorrowed` and `step` can be mixed in the same frame and share
the same cumulative counters. An error returns no slice. Diagnostics still
count bytes decoded before that failure, as with other incremental failures.
For an incremental prefix decoder with compressed input bounds, continue offering
the unread input while draining pending plaintext. The decoder applies the
remaining bound on each call. [Bounded prefix handoff](brotli-prefix-decode.md#bound-the-incremental-prefix)

History retains the same format and caller limits as the normal step.
The borrowed path generates directly into the ring, with no intermediate
plaintext buffer. For the owned decoder, history and compressed-header
scratch remain subject to `max_working_memory`, including both buffers if
growth requires a moving allocation. A data meta-block may reserve history
before plaintext production, including in a zero-limit poll. Metadata-only
streams can still use a zero-byte heap budget.

Keep the offered input, history and writable decoder storage independent
for the call. Dictionary bytes and external descriptors must stay independent
of the writable spans. Conflicts return `InvalidBlockPlan` before accepting
input or publishing output. Copy a borrowed slice to independent storage if
it must outlive the next mutation or seed a subsequent frame's dictionary.

## Reference behavior and regression

libbrotli 1.2.0's `BrotliDecoderTakeOutput` uses the ring write cursor to expose
output directly and advances its published-output counter. A 1,362-byte
stream produced with quality 6 and window bits 10 decoded to 154,856 bytes.
With zero caller output capacity, 17-byte input chunks and a 173-byte take
limit, libbrotli returned 979 borrowed slices. Before the Vort API was added,
the same input reached its first caller-output wait at compressed offset 19.
With the same chunk and slice limits, both Vort borrowed decoders returned
993 slices and matched all plaintext bytes. The owned decoder's requested
heap peaked at 1,008 bytes, its history capacity for this stream.
[libbrotli ring writer](https://github.com/google/brotli/blob/558fc647cdaf391228d614ca85f711e02e4e583b/c/dec/decode.c#L1336) · [libbrotli take-output entry point](https://github.com/google/brotli/blob/558fc647cdaf391228d614ca85f711e02e4e583b/c/dec/decode.c#L2941)

The fixture is `src/br/incremental/testdata/borrowed-output.br` with SHA-256
`c11c80a311e44b34b1e7d0436e225449fdff973832ac1c65bd3e2db7d5dbfbc2`.
Generate plaintext with Python 3.8+ and encode it with
`BrotliEncoderCompress(6, 10, BROTLI_MODE_GENERIC, ...)` at the pinned
libbrotli revision.

```python
from random import Random
rng = Random(7001)
plain = rng.randbytes(997) * 155 + rng.randbytes(321)
```

The regression compares the plaintext's SHA-256 and verifies each nonempty
view points into the active ring at the expected offset. The native and
WASI decode gates also exercise distance equal to history length, growth
across data meta-blocks, mode changes, RAW and static dictionaries, malformed
tails, continuation, and exact resource limits.

```sh
zig build -j2 test-br-decode test-br-decode-memory-wasm
```

## Encoder wire bytes

The stored, planned and static-dictionary incremental encoders provide
`pendingOutputLen()` and `takeOutput(limit)`. A call takes up to `limit`
bytes from the ready part of the encoder's pending buffer. Pass zero to take
all ready bytes. The slice is read-only and its lifetime ends at the next
mutating encoder call. The take advances the same byte counts as `step`.
Callers can alternate copying and taking bytes in the same stream.

```zig
const pushed = try encoder.step(input, &.{});
input = input[pushed.progress.input_read..];
const wire = try encoder.takeOutput(0);
try writer.writeAll(wire);
```

Offer the unconsumed input again when the step returns `.need_output`, after
consuming the ready bytes. A byte that still holds an incomplete sequence of
bits stays in the encoder until a subsequent step completes it. Taking bytes
does not allocate or run the codec.

For a flush or finish, drive `step("", &.{})` and take the ready bytes.
Consuming the last ready bytes can acknowledge a fully produced flush or finish.
If a header, padding, or final marker still needs to be generated, drive
`step` again. Inspect `snapshot().flush_requested` or `snapshot().done` to
observe completion. For streamed metadata, call `beginMetadata(len)` and
drive `stepMetadataBorrowed(body, limit)`. It returns one read-only wire span
at a time. Preceding data and header spans borrow encoder storage and consume
no body input. A body span borrows the original input and consumes its length.
Deliver every returned `output`, including on `need_input`. Keep the input
unchanged while using the span and consume it before the next mutating call.
`limit = 0` prepares wire without delivering bytes. Continue until
`snapshot().metadata_pending` clears. The same request can alternate with
`stepMetadata` and `takeOutput`.

`run-br-encoder-take-output-diff` checks flush prefixes and complete streams
against libbrotli's `BrotliEncoderTakeOutput`, with small takes and an
unrestricted take. Its mixed-operation cases also cross-decode plaintext and
metadata at the emitted boundaries. When the reference library exports
metadata callbacks, it independently checks the metadata lengths and bodies.
[libbrotli metadata workflow](https://github.com/google/brotli/blob/558fc647cdaf391228d614ca85f711e02e4e583b/c/enc/encode.c#L1561) · [libbrotli encoder output cursor](https://github.com/google/brotli/blob/558fc647cdaf391228d614ca85f711e02e4e583b/c/enc/encode.c#L1745)
