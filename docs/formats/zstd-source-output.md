# Zstandard source decode output ownership

`decodeSourceFrameInto`, `decodeSourceStreamInto` and
`SourceStreamCursor.decodeInto` publish complete decoded blocks into caller
storage. Their entire offered destination must be separate from every slice
in `SourceFrameWorkspace`, including history, staging, both entropy pages
and the legacy decoder storage when provided.
Unused destination tails and unused workspace capacity participate in this
check. History and pages remain mutable during later blocks and frames, so
using them as output can corrupt previously published bytes even when the
frame checksum passes.

The frame and stream append forms apply the same check to the list's entire
allocated capacity, including its logical prefix and spare capacity, and to
the list descriptor. Validation precedes payload execution and growth. A
grown allocation is checked before publication. The allocating facades share
the append implementation.

The backing allocator must preserve still-borrowed dictionary and workspace
storage. A post-growth check prevents codec publication into a newly aliased
allocation; it cannot undo initialization or poisoning performed by the
allocator itself before returning that allocation.

Mutable output/workspace storage must also be separate from configured
dictionary content, full standard or legacy dictionary encoding, prepared entropy state
and dictionary-set descriptors. The complete configured catalog is admitted
at operation entry: an early frame must not overwrite a later frame's
dictionary or descriptor. Dictionaries may share immutable backing with one
another. Workspaces must be mutually disjoint, as required by frame executor
initialization.

A destructive alias returns `InvalidBlockPlan`. Entry rejection performs no
source callback, output allocation or payload write. A cursor retains its
pending frame, source offset and cumulative decoded count, and accepts a retry
with independent output/workspaces. The cursor object itself cannot overlap
those mutable slices or configured dictionary storage.

The lower-level frame executor checks every offered `drain` destination
against complete history, staging, page and dictionary storage, as well as the
frame state, history binding and executor object. Rejection leaves the block
lease and drain offset intact. An empty destination performs no copy and
retains the existing no-progress behavior.

The random-access `Source` has an opaque context and read callback. Its context
and backing bytes must remain independent of mutable output/workspaces and
stable for the complete operation. The facade cannot infer those ranges from
the callback. Existing partial-output behavior for source, format, output-size
and checksum errors remains block based. Use the verified stream mode below
when the destination must not expose an incomplete frame.

## Bound each block

`ZstdSourceFrameDecodeOptions`, `ZstdSourceStreamDecodeOptions` and
`ZstdSourceSeekableDecodeOptions` accept `max_block_size` from 1 byte through
128 KiB. The default is 128 KiB. The limit covers the declared Raw or RLE
output length, the declared compressed payload length, and the actual
regenerated size of a compressed block. A block header that exceeds the
format maximum returns `CorruptFrame`. A block that exceeds the caller's
limit returns `OutputLimitExceeded` before publishing that block. A declared
oversize is rejected after its header, before any payload read. A regenerated
oversize requires entropy decoding. The frame window and frame or stream
output limits apply independently.

For current frames, size `SourceFrameWorkspace.staging` to at least
`min(frame_block_max, max_block_size)`. The random-access seekable workspace
query uses this same bound. Legacy v0.1–v0.7 frames need
`max_block_size + 3` staging bytes for the block and its header. They keep a
separate legacy workspace for the versioned decoder and its internal
buffers. Window and dictionary history requirements still apply.

Format inspection, including `SourceStreamCursor.inspectPending`, enforces
the declared sizes while walking block headers. The regenerated size of a
compressed block is checked during decode. Cursor `skipData` keeps its
structural traversal behavior, since it needs no block workspace. Seekable
range reads apply the cap to all blocks of each intersecting frame, with the
same per-frame verified publication as usual. A mismatch with the seek
table's decoded size returns `SizeMismatch`.

libzstd 1.6.0 was checked with `ZSTD_d_maxBlockSize` in its streaming API.
One 19-byte compressed block generated from a 2 KiB repeated
`abracadabra!` sample, and a 2 KiB RLE block, each decoded at a 2 KiB cap
and were rejected at a 1 KiB cap with no output. The Vort regression
reuses the compressed wire and additionally checks payload reads, verified
publication, retry, reduced staging, and legacy checksum end marks.
[libzstd parameter](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/zstd.h#L2578) · [libzstd streaming sizing](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress.c#L2232)

## Resume an interrupted source stream

`decodeSourceStreamIntoWithProgress` takes the same source, destination,
workspace and options plus an optional checkpoint (`null` for a fresh stream).
Its `ZstdSourceStreamOutcome` distinguishes a complete result from failure.
Both report two local output lengths:

- `output_written`: all bytes actually drained into this invocation's
  destination, including a failed frame's published prefix. A short
  destination can contain part of an already decoded block.
- `complete_output_written`: the prefix from complete data frames only. A frame
  whose footer could not be read or whose checksum disagrees is incomplete,
  even if all its plaintext has already been written.

`progress.checkpoint` uses absolute compressed and decoded offsets, wide
cumulative data/skippable counts, skippable payload bytes and the stream
format. It advances only
past complete data frames or range-checked skippable frames. A failure also
reports the data-frame header, including its dictionary ID, when traversal
had admitted that header. A header read or admission failure has no such
metadata.

To retry after a transient read error, a dictionary refusal, or an admission
limit, retain only
`output[0..progress.complete_output_written]`. Invoke the same API with the
**original full source**, the checkpoint, and
`output[progress.complete_output_written..]` (or a new destination appended
after the retained prefix). It replays the interrupted frame from its start,
replacing the partial bytes. Frame count, total decoded and skippable payload
limits apply to the whole logical stream, including earlier checkpoint
counts. For `max_skippable_bytes`, a budget below the completed count returns
`OutputLimitExceeded` before any source callback. At an over-budget header
the checkpoint stays at the skippable frame's start. Raise the cap and resume
at that checkpoint to process the following elements without rereading the
completed prefix. A checkpoint at EOF with admissible limits returns zero
local output without a source callback.

The skippable quota tests resume a sparse stream whose declared payloads add
up to more than 4 GiB. The source only supplies the eight-byte headers.
The full-dictionary libzstd differential checks the same four dictionary
frames and two skippable frames through both source publication modes after
a quota refusal.

Use a trusted checkpoint returned for the same stable source. The API checks
the offset, format and cumulative policy bounds; it does not revalidate the
preceding bytes or authenticate the checkpoint. Validation follows the decode
options including `ignore_checksum`. The existing error-union and append
interfaces retain their block-publication semantics.

## Resume writes within a frame

`ZstdSourceSinkDecoder` decodes a configured source range to a `ByteSink`.
It uses the caller-owned `ZstdSourceFrameWorkspace` and retains the current
frame state in the decoder object. Each sink write borrows the decoded block
directly from its workspace. The decoder keeps the unwritten span until the
sink acknowledges it. Keep the decoder at its initialized address, with
stable source and sink backing, for the duration of the operation.

Set `history_as_output = true` when the sink backing is disjoint from all
mutable workspace slices. A current frame without a selected dictionary can
decode directly into the history buffer. If the known content size fits the
window, a block borrows the uncommitted tail when it can reserve a full block.
For a larger frame or one with unknown content size, provide history capacity
of at least `window_size + 2 * min(frame_block_size_max, max_block_size)`.
The decoder wraps before a full reservation would exceed that capacity and
keeps the visible suffix of the previous span for backward matches. With less
capacity it uses the supplied staging and history ring. An active block lease
stays valid through short writes and retry.

When the entire source is already in immutable memory, wrap the source in
`ResidentByteSource` and pass its `source()` view with
`history_as_output = true`. Eligible compressed blocks can borrow raw
literals and entropy input directly. Keep the wrapper, its callback context,
and its byte slice alive for every decoder call. The slice must describe the
same complete address space as the callback, including bytes before
`input_offset`. Keep the slice disjoint from mutable workspaces and the sink.
The decoder can skip payload reads for admitted blocks, so use an ordinary
`ByteSource` when the caller depends on observing those reads.

```zig
var resident: vort.ResidentByteSource = .{ .input = source, .bytes = compressed_bytes };
var decoder: vort.ZstdSourceSinkDecoder = undefined;
try decoder.init(resident.source(), workspace, .{ .history_as_output = true });
const result = try decoder.pump(sink);
try sink.finish(result.next_output_offset);
```

For a callback source that can serve arbitrary bounded subranges, wrap it
in `BlockReadByteSource`. With `history_as_output = true`, the decoder
can use idle staging to collect the compressed payload of an admitted
block before decoding it. The wrapper and its underlying source must
stay alive through every decoder call. Short reads still honor the
callback cap. If a payload read fails, the block stays pending for a
retry. A payload read error can surface before a payload format error
because the decoder reads the complete span first.

With independent staged output, the same wrapper enables whole-payload
reads when the sequence page can hold the compressed payload plus the
minimum reverse-reader page. The page prefix supports checked replay,
and the literal page remains available for decoded literals. Larger
payloads use paged reads.

```zig
var block_source: vort.BlockReadByteSource = .{ .input = source };
var decoder: vort.ZstdSourceSinkDecoder = undefined;
try decoder.init(block_source.source(), workspace, .{ .history_as_output = true });
const result = try decoder.pump(sink);
try sink.finish(result.next_output_offset);
```

```zig
var decoder: vort.ZstdSourceSinkDecoder = undefined;
try decoder.init(source, workspace, .{
    .input_offset = stream_offset,
    .input_len = available_bytes,
    .output_offset = destination_offset,
    .decode = .{ .total_decoded_max = output_limit },
});
const result = try decoder.pump(sink);
try sink.finish(result.next_output_offset);
```

Call `pump` again after `SinkWriteFailed` with the same destination. It will
finish the retained block before reading another block or its footer. If the
source returns `SourceReadFailed` or reports EOF inside the range, a retry begins
with the pending header, block or footer. Earlier committed blocks keep their
decoded history and acknowledged output. Read and write requests honor the
callback size limits, and `pump` leaves final sink length to the caller.

`snapshot().output_written` counts all acknowledged bytes. The
`complete_output_written` counter advances after the corresponding footer
passes the configured checks. Output from a checksum-failed frame remains in
the sink and its frame start remains in `snapshot().next_input_offset`.
Checksum and budget failures are sticky by default. A pending dictionary request can
be inspected with `requiredDictionaryId()` and resumed with `setDictionary`
and `pump`. Configured dictionary-set entries take precedence over the
fallback for nonzero IDs.

The range can contain standard current and legacy data frames and skippable
frames. Omit `skippable_observer` to advance across payload ranges without
reading them. Their bytes count toward the input span and quota. Magicless
decoding uses the existing stream format option. On success the result
reports both absolute end offsets, and re-polling returns it without
invoking callbacks.

The differential uses libzstd 1.6.0's `ZSTD_decompressStream`. Both encoders
produce three-block checksummed data frames. The comparison exercises
two interruptions in the second block, concatenation, skippable payloads,
and a corrupted checksum. [libzstd flush stage](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress.c#L2320)

```sh
zig build -j2 test-zstd-source-sink test-zstd-source-sink-wasm
zig build -j2 -Dtarget=x86-linux test-zstd-source-sink
zig build -j2 run-zstd-source-sink-diff -- --libzstd /path/to/libzstd.so.1.6.0
```

### Retry an output cap within a frame

Set `Options.retry_frame_output_limits` on `init` or `initVerified` to
pause if a decoded block would exceed `decode.frame_decoded_max` or
`decode.total_decoded_max`. The decoder can decode one block into its
existing workspace to determine the actual plaintext length, including
for compressed blocks. It retains that block and stops before handing
its bytes to the sink or verified frame scratch. Subsequent pumps return
`OutputLimitExceeded` without invoking the source or sink. The
`frameOutputFailure()` result gives the absolute frame and block offsets,
the retained block's decoded length, and the frame and stream decoded
lengths needed to admit it. The stream length includes any completed
prefix restored from a checkpoint.

Call `retryFrameOutput` with enough room for the whole retained block.
Omitted limits retain their current values. If either limit is too small,
the decoder returns `OutputLimitExceeded` and retains both current limits
and the pause. An accepted update applies to the current and subsequent
frames. The next pump can publish or stage the retained block without
rereading any compressed bytes. The decoder keeps its history, entropy
tables and checksum state, and the sink continues at its next acknowledged
offset. Keep the same decoder, workspaces and source and sink backing.

```zig
try decoder.retryFrameOutput(.{
    .frame_decoded_max = raised_frame_cap,
    .total_decoded_max = raised_stream_cap,
});
const result = try decoder.pump(sink);
```

The in-frame pause applies to standard and magicless modern frames with
no content size and to legacy v0.1 through v0.7 frames without an enforced
content size. Modern and v0.7 headers with an enforced content size use the
frame admission limits. Enable `retry_frame_admission_limits` to resume a
refused header. Size hints in v0.6 leave the body subject to the actual
decoded lengths. A serialized or regenerated block-size cap remains a block
error. The suspended block has no bytes ready for delivery, so
`snapshot().pending_output` is zero until the output cap is lifted.
`checkpoint()` still reports the last complete element. In verified mode,
a later scratch-capacity refusal can be resumed with `replaceFrameScratch`,
and frame checks still run before the first sink write.

```sh
zig build -j2 test-zstd-source-sink-quota-retry test-zstd-source-sink-quota-retry-wasm
```

## Skip an unopened data frame

At an element boundary, call `peekNextElementHeader()` to inspect a standard,
magicless, legacy or skippable header. A data report gives the absolute start
and first block offset, declared size and window when available, dictionary ID,
checksum flag, and format. A skippable report gives the absolute start and
payload offset, payload length, and ID. The reported legacy v0.6 content size
is a hint. The skippable payload's extent is checked when the element is
admitted. Peeking reads only the header and leaves the checkpoint, frame and
payload budgets, dictionary state, and observers untouched. Another peek or
the next pump reuses the header. `null` indicates the end of the source range.
An element in progress must finish before the decoder can peek again.

Call `ZstdSourceSinkDecoder.skipPendingData()` after peeking at a data frame
to advance without opening it. It also accepts a frame with a cached
`NeedDictionary` request or a retryable window, workspace or verified-scratch
refusal. The returned `FrameInfo` describes the frame and its exact compressed
end. Decoding can then continue in the same Source and sink range.

The operation uses the cached frame header. It walks block headers, checks
the encoded extents and includes the range of any footer. It reads no
block payload or checksum value. The skipped frame publishes no plaintext,
even in verified mode. If the scan fails, the previous checkpoint, output
offset and pending frame stay available. A scan retry can revisit block
headers within that frame. A peeked frame consumes its frame credit only
when the skip succeeds. If all credits are used, a skip of a peeked frame
returns `OutputLimitExceeded` before reading any block header.

`skipped_data_frames` in results, snapshots and checkpoints counts these
advances. `data_frames` counts decoded frames. Both use frame credits,
including after restart, and the output counters measure only delivered
bytes. An unadmitted frame cannot be skipped past the frame-count limit.
Skipping consumes a pending single-use prefix for the element and releases
any temporary dictionary supplied for it.

`run-zstd-source-sink-diff` compares the peeked fields and header offsets with
`ZSTD_getFrameHeader` from libzstd 1.6.0. Its source restricts reads to the
header during each first peek and forbids reading the header again during
subsequent peeks and decode.
[libzstd header parser](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress.c#L444)

## Switch a Source dictionary catalog

Use `setDictionarySet(catalog)` between elements to replace the persistent
catalog and any existing fallback or prefix. The decoder borrows the
descriptors and their dictionary storage until the next binding change.
An empty catalog clears the binding. If the current header has requested a
dictionary ID, the new catalog must include it. The next pump resumes from
the cached header and uses the new catalog for subsequent frames.

Use `provideDictionary(dictionary)` or `provideDictionarySet(catalog)` when
`requiredDictionaryId()` reports a request. These calls bind the matching
dictionary for that frame alone. The selected dictionary stays borrowed
through admission retries, block delivery and verified publication. For
`provideDictionarySet`, the catalog descriptors and unselected dictionaries
are needed only for the call. Later frames use the original persistent
binding.

Binding errors preserve the request, cached header and sink progress.
Persistent replacements check every entry and its borrows. Temporary
selection checks catalog IDs and the selected dictionary. Keep active
dictionary storage separate from replacement workspace and frame scratch.
The decoder checks these borrows when either buffer is replaced.

## Bind a prefix for one Source element

`ZstdSourceSinkDecoder.setPrefix(bytes)` borrows RAW history for the next
admitted element. `setPrefixWithDictionary(dictionary)` also accepts a full
dictionary and keeps its ID and entropy tables. To bind it at initialization,
set `Options.dictionary_usage = .prefix` and pass the dictionary in
`decode.dictionary` with no catalog. This works with `init` and
`initVerified`, including a restored checkpoint.

A prefix replaces the fallback and catalog. Between elements, empty prefix
bytes or `clearDictionary()` clear both. `setDictionary` installs a persistent
fallback and preserves a configured catalog. When a cached header requests a
nonzero dictionary ID, a matching full prefix can satisfy that request for one
frame. A refusal leaves the previous binding and source position available
for retry.

The prefix stays pending while a header or workspace admission can be
retried. A successfully opened data frame or an admitted skippable frame
selects it once, matching libzstd's streaming behavior between completed
elements. Keep the backing bytes immutable during the binding. Callback
failures, block output limits and verified sink retries retain the active
prefix. Successful completion or a sticky active-frame error releases it.
After a skippable element, bind a new prefix before decoding a following frame
that depends on one.

`prefixSnapshot()` reports the pending or active binding, its purpose and
setter eligibility. A Source checkpoint records completed stream coordinates.
When restoring it, supply the prefix required by the first element to decode.
[Prefix lifetime in the incremental codec](zstd-prefix-stable-output.md#prefix-binding)

## Observe skippable metadata

Set `Options.skippable_observer` on `init` or `initVerified` to consume
skippable metadata through the same synchronous `start` and `chunk` events
as incremental decoding. A start event follows header, quota and range
validation. It reports the absolute frame offset, the skippable ID and the
declared payload size. An empty frame emits just the start event. Nonempty
chunks carry payload-relative offsets and borrow their bytes for the duration
of the callback. Keep the observer's context independent of the workspaces
and decoder state. The caller's plaintext sink receives data frames.

The observer uses the idle data-frame staging buffer, or a small temporary
buffer when staging is empty. Reads honor the source's callback limit and
the declared payload range. If a read fails or returns zero inside the
payload, retry the same pump on the same decoder. The next read starts at
the first byte the observer has yet to receive. `snapshot().skippable_payload_read`
reports this progress. The public checkpoint and skippable counters advance
only after the entire payload has been delivered. Restoring a new decoder
from the previous checkpoint replays a partially observed frame, so reset
the corresponding partial observation when doing a checkpoint restart.

```sh
zig build -j2 test-zstd-source-sink-skippable-observer test-zstd-source-sink-skippable-observer-wasm
```

## Retry a refused frame header

Set `Options.retry_frame_admission_limits` to retain a header refused by
the total frame count or skippable payload quota. It also retains data
headers refused by a window or output limit or by an undersized workspace.
`frameAdmissionFailure()` reports the reason and absolute frame start.
Data headers report the advertised window and content size when known,
and the dictionary ID. A quota refusal reports `.quota`. Skippable
headers also report their ID and declared payload length.
While paused, pumps return the saved error without reading or writing.
The completed sink checkpoint remains available.

Call `retryFrameAdmission` with the limits that need to change. It accepts
window, per-frame output, total output and block limits, plus `max_frames`
and `max_skippable_bytes`. Use `retryFrameAdmissionWithWorkspace`
to replace the caller workspace at the same boundary. The replacement
can share parts of the previous workspace and must keep the new regions
disjoint from each other and all active borrows. Invalid replacement
options leave the pause intact. The completed output prefix still counts
against the total limit. Frame and skippable quotas include completed
elements and any restored checkpoint prefix. A data header that already
received a slot retains it through later window, dictionary and workspace
retries. The next pump attempts the retained header with the new settings
and can report a dictionary request or another refusal.

The total frame quota is checked before the skippable payload quota. When
both permit the element, the decoder validates the skippable range. It
advances past the payload directly unless an observer is configured. An
out-of-range cached payload produces a terminal error. A callback failure
while reading the header itself retains the usual source retry behavior.

Verified mode uses `replaceFrameScratch` for its publication scratch.
Corruption and errors while decoding the body keep their usual behavior.
[Incremental admission retry](zstd-frame-window-limit.md#incremental-admission-retry)

```sh
zig build -j2 test-zstd-source-sink-admission test-zstd-source-sink-admission-wasm
zig build -j2 test-zstd-source-sink-quota-retry test-zstd-source-sink-quota-retry-wasm
```

## Pause after a delivered block

`ZstdSourceSinkDecoder.pumpNextBlock(sink)` advances by one delivered data
block or one completed frame or skippable element. Its `.block` result
reports the absolute frame start, the compressed position just after the
block, the next absolute sink offset, the output length of this block,
and the cumulative decoded bytes and delivered block count within the frame.
An empty data block counts as a block. For a modern frame, `last_block`
comes from its block header. For a legacy frame, it is null because the
end marker is separate.

A short sink write delays the block result until the entire block is
acknowledged. Retry with the same source and destination after a callback
failure. The decoder keeps the remaining output and avoids reading the
next block or footer while the current block is pending.

The modern last block is reported before reading its optional checksum.
The later `.element` result covers the completed frame after configured
size and checksum checks. A skipped element also returns `.element`;
end of range returns null. The two results distinguish early delivery
from whole-frame verification, and `checkpoint()` advances with a
completed element. Applications can switch between `pumpNextBlock`,
`pumpNext` and `pump` at published boundaries.

`initVerified` uses whole-frame publication and rejects
`pumpNextBlock` with `InvalidStreamState`. Use its frame-level pumps
to keep plaintext unpublished until the checksum passes.
[libzstd bufferless block interface](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/zstd.h#L3095)

```sh
zig build -j2 test-zstd-source-sink-block test-zstd-source-sink-block-wasm
```

## Resume from a saved sink checkpoint

`ZstdSourceSinkDecoder.pumpNext` advances through one complete data frame or
skippable element. It returns the cumulative result at that boundary or
`null` when the range ends. After the sink makes the completed plaintext
durable, persist the fields returned by `checkpoint()`, together with the
source identity and original source range and sink mapping.

Restore the checkpoint in `Options.checkpoint` with the same stable source,
`input_offset`, `input_len`, format and `output_offset`. Both `init` and
`initVerified` accept this option. Supply fresh workspaces and any required
dictionaries. The resumed decoder starts reading at the checkpoint's
compressed offset and writing at `output_offset + checkpoint.decoded_len`.
Results and snapshots include the restored prefix in their cumulative counts.

```zig
var options = original_options;
options.checkpoint = saved_checkpoint;
var resumed: vort.ZstdSourceSinkDecoder = undefined;
try resumed.initVerified(source, workspace, frame_scratch, options);
const result = try resumed.pump(sink);
```

Use a checkpoint from the same trusted source. A partially written frame
remains outside the checkpoint, so a new decoder replays that frame and
overwrites any uncommitted suffix in the sink. The resumed budget includes
completed decoded bytes, data and skippable frame counts and the skippable
payload total. Initialization validates the checkpoint's range, format,
limits and output address before invoking callbacks. The checkpoint
retains offsets and counts, so earlier frames rely on the application's
persisted source, publication and verification policy.

The libzstd 1.6.0 differential restores a new decoder at three data-frame
boundaries, two skippable boundaries and EOF in both publication modes.

```sh
zig build -j2 test-zstd-source-sink-checkpoint test-zstd-source-sink-checkpoint-wasm
```

## Publish only complete, verified frames

`ZstdSourceSinkDecoder.initVerified` stages one decoded frame in
caller-provided scratch. The decoder starts writing that frame only after
checking its structure, declared size and any advertised checksum. Keep the
frame scratch disjoint from the decoder, block workspace, dictionaries,
source and sink backing. Checksum bypass returns `InvalidBlockPlan`.

```zig
var decoder: vort.ZstdSourceSinkDecoder = undefined;
try decoder.initVerified(source, workspace, frame_scratch, options);
const result = try decoder.pump(sink);
try sink.finish(result.next_output_offset);
```

If a write fails, another `pump` drains the verified scratch span before
reading the next element. `snapshot().pending_output` reports only bytes
ready for delivery. `output_written` advances on each acknowledged write.
`complete_output_written`, `data_frames` and the next input offset advance
when the frame's last byte is acknowledged. A checksum failure leaves the
failing frame's plaintext in scratch. Previously acknowledged frames stay
in the sink.

Size the scratch for the largest decoded frame. The decoder reports a known
size that exceeds scratch after reading its header. For an unknown size,
it can stop with a decoded block still retained in the block workspace.
Both paths return `OutputTooSmall`. Read `requiredFrameScratchLen()` for the
known size or the capacity needed for the next block, call
`replaceFrameScratch`, then call `pump` again. Replacement preserves the
staged prefix and accepts a larger view of the same backing buffer or a
disjoint buffer. Keep the original slice alive until replacement succeeds.
Hold a verified frame's scratch until its writes complete.
The codec allocates no memory. Empty frames can use empty frame scratch.
Transient source failures retain previously staged blocks and retry the
pending block or footer.

The libzstd 1.6.0 differential uses frames generated by both encoders,
including declared and unknown decoded sizes. It checks scratch growth,
two sink interruptions, a bad checksum and a short checksum footer.

```sh
zig build -j2 test-zstd-source-verified-sink test-zstd-source-verified-sink-wasm
zig build -j2 check-zstd-source-reverse
zig build -Doptimize=ReleaseFast run-zstd-source-sink-diff -- --libzstd /path/to/libzstd.so.1.6.0
```

### Publish into a caller buffer

`zstdDecodeVerifiedSourceStreamIntoWithProgress` adds a separate
`frame_scratch` argument before the options and checkpoint. The decoder
stages one complete frame in that caller-provided buffer and copies it into
the destination only after the frame's structure, size and any advertised
checksum are valid. No frame is reread for publication. Skippable payloads
are still not read, and the frame and total limits still apply on resume.

```zig
const outcome = vort.zstdDecodeVerifiedSourceStreamIntoWithProgress(
    source, output, workspace, frame_scratch, options, checkpoint,
);
```

Size `frame_scratch` for the largest decoded frame to be published, separate
from the destination, block workspace and dictionary storage. There is no
codec allocation. A known frame size exceeding the available destination or
scratch is rejected before its body is read; an unknown size can instead be
rejected during decode. Either refusal leaves the failing frame's destination
unchanged. Scratch contents on failure are unspecified. An empty frame can
complete without decoded-frame scratch space.

Checksum bypass (`ignore_checksum`) and overlapping buffers are rejected with
`InvalidBlockPlan` before source reads. `output_written` and
`complete_output_written` are always equal in this mode: both count only this
call's verified frames. A failure retains those frames and the checkpoint at
the next element for retry. Earlier elements are not reverified when a
checkpoint is supplied; this is validation of newly read frames, not
cryptographic authentication. Use the block-publication API to stream frames
that do not fit a decoded-frame buffer.

The [regression evidence](../performance/zstd-source-output-alias-20261111/README.md)
includes the frozen successful-but-corrupt counterexample, rejected aliases,
independent retries and native/x86/WASI validation.
