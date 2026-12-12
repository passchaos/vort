# Brotli decode requested-heap contract

`br.DecodeOptions` (also `vort.BrotliDecodeOptions`) accepts
`max_total_working_memory: ?usize` and `memory_profile: ?*DecodeMemoryProfile`.
The profile type is exported as `br.DecodeMemoryProfile` and
`vort.BrotliDecodeMemoryProfile`. Both fields default to null. Existing default
wire validation, decoded bytes, stream boundaries and output limits are retained.
This is an opt-in functional resource contract; it establishes no throughput,
ratio or reference-implementation performance claim.

## Scope and ownership

The cap limits simultaneously live allocator-requested heap bytes for one whole
owned/full/prefix/exact/chunked decode, append, or allocating-summary call. It
includes owned output capacity, spare capacity, old/new allocations during
moving growth, allocating summary history, and the shared ledger's control
allocation. Full append also charges input and shared-dictionary backing snapshots when
those borrows alias any part of the destination allocation, including spare
capacity. RAW descriptors and the parsed serialized view use automatic storage;
aliased RAW bytes and serialized encoded bytes use the operation allocator.
Legacy full append uses the same protection when aliases are present. The
profile observes that same ledger, with `available`, `peak_requested_bytes`,
`live_requested_bytes`, and `limit` fields. Reset a reused profile when a new
independent peak is desired; observations otherwise preserve the maximum peak.

The cap excludes borrowed input and dictionaries, caller-provided into buffers,
compressed chunk-join scratch and summary history, automatic stack storage,
allocator bookkeeping, process RSS, and backing allocator remap transients.
Public preflight failures, including invalid dictionaries and insufficient
chunk-join scratch, report an available zero-heap observation without creating
metadata. Allocator-based children leave an inherited owner profile intact.

Brotli entropy/Huffman tables and their lookup arrays currently use automatic
storage, so they contribute no requested heap. A future heap workspace must use
the same operation allocator to remain inside this contract.

A successful owned return transfers its exact output allocation to the supplied
caller allocator. The caller frees it with that allocator, or calls the owned
prefix result's `deinit`. The operation profile returns to zero after transfer
and cleanup. If the caller allocator already belongs to an outer shared ledger,
the result stays charged to that outer ledger until the caller frees it.
Nested internal calls forward the format options and inherit the existing
allocator policy. Compatible explicit nested bindings are accepted; conflicting
limit/profile bindings return `InvalidBlockPlan` instead of replacing or silently
ignoring the outer policy. A zero-allocation child leaves the outer profile's
live bytes intact. The surviving owner starts each new error-classification
interval with its `Lease.beginOperation()`; forwarded/default child options do
not reset a parent's or sibling's earlier failure. This is the shared ledger's
existing coordinator contract.

Append adopts the entire caller-owned destination capacity before allocating
control state, history, an alias snapshot or decoded staging. All destination
growth shares that ledger. It releases the final destination capacity back to
the physical caller on success and error. A quota refusal publishes no appended
bytes and preserves the preexisting pointer, capacity and bytes. Existing
format-validation and append rollback behavior remains in the original decoder.
The preexisting capacity may itself exceed the cap: this rejects admission before
an allocator request, while the profile truthfully records that existing peak
and returns its live count to zero.

Chunked full/prefix append, caller-buffer into, and eager `StreamDecoder`
chunk constructors/resets validate the compressed join span before copying.
That written scratch span must be separate from the complete append allocation
(including spare capacity) or caller output slice. Overlap returns
`InvalidBlockPlan` with no scratch/output write or heap request. Chunk-length
overflow and insufficient join scratch retain precedence. Unused scratch past
the joined span may overlap output; exactly adjacent spans remain valid.
This check applies to default and explicit options, including cap zero and
inherited policies. Use independent compressed scratch to retry; ordinary
decode/limit/allocator validation then follows. Eager reset retains its existing
error diagnostics when join validation fails.

The [chunk-borrow and append-sizing contract](brotli-decode-borrows.md) extends
preflight to source/descriptor, dictionary, caller history and decoder-object
borrows. It also rejects impossible exact append lengths with explicit
`IntegerOverflow` before allocator or quota admission, while preserving
scalar format-error priority and inherited profiles.

## Zero-heap operations and failure precedence

Caller-buffer into APIs, fixed/caller-history size/summary APIs, probes and the
eager caller-buffer `StreamDecoder` retain their zero-requested-heap paths.
`max_total_working_memory = 0` and profile-only requests introduce no metadata
allocation there; profiles report an available zero peak and zero live count.
Valid empty owned streams, including preceding metadata and prefix tails, also
retain zero heap. Exact-size owned calls with an expected size of zero allocate
no control state before applying the existing size/error contract.

An allocating summary with a memory policy starts with fixed automatic
history. When it can resolve all literal and dictionary contexts, a zero-byte
budget suffices. If a context depends on discarded history, the summary
replays with a ring sized to the observed missing backward distance.
`StreamSummaryDiagnostics.suggested_history_bytes` reports that distance on
history exhaustion. A later copy may need a larger ring. The companion
`max_history_bytes` gives a sufficient capacity for the whole stream under
the same output limit and includes the decoded size bound once the parser
reaches the final data block. Each pass releases
its ring before the next allocation. Subsequent passes can reserve geometric
spare capacity within the window, output limit and available heap budget.
The ledger charges the control allocation and one live ring during replay.

With the default allocator policy, a large first and final compressed block
can still use the existing header-based history hint. If that allocation
fails, the fixed pass and distance-based replay remain available.

The [Silesia XML budget measurements](../performance/brotli-summary-history-budget-20261210.md)
cover two input sizes and both 22-bit and 24-bit reference windows.

Scalar dictionary validation, window codes, first meta-block headers, metadata
and empty-stream padding are read before metadata admission. Allocating summaries
retain parser phase/offset diagnostics, and fixed-history format failures precede
heap fallback. A rejecting backing allocator cannot mask these preflight errors.
A cap refusal is `WorkingMemoryLimitExceeded`; genuine backing allocator failure
is `OutOfMemory`. This error remains in `br.Error`; `core.Error` and other codec
error sets are unchanged. Decoded-output limits continue to use
`OutputLimitExceeded`, and full-stream tails remain `TrailingData` after the decode is admitted by its
output and working-memory policies. Prefix APIs
retain the validated first stream's `input_read`, including zero padding.

## Incremental option reuse

`IncrementalCopyStreamDecoder.Options.decode` and
`IncrementalStreamDecoder.Options.decode` accept the same two memory fields.
The copy decoder borrows history and scratch, so a zero cap is valid and its
profile reports zero requested heap. The owned decoder applies the lower of
`decode.max_total_working_memory` and `Options.max_working_memory` to its
retained history and any allocated compressed-header scratch. Its inline
accounting allocates no heap. Standalone profiles report the same live and peak
bytes as `workingMemoryBytes()` and `peakWorkingMemoryBytes()` for a fresh
operation. Profile peaks preserve earlier observations until the caller resets
the profile. `finish()` and both `step` and `stepBorrowed` observe the policy.

`nextFrame` retains the operation's memory caps and accepts tighter caps if
they cover retained capacity. It keeps the existing profile when a replacement
is omitted. A replacement receives the retained live bytes and operation peak,
and the previous standalone profile's live bytes return to zero. `reset`
starts a new operation with retained capacity and resets the decoder's internal
peak to that capacity. `resetWithOptions` releases the capacity before binding
the new policy. Decoder destruction clears the standalone profile's live bytes.

Keep each bound profile alive and separate from decoder storage, compressed
input, plaintext output, history, header scratch, metadata capture and preset
dictionaries. Overlap is rejected before input consumption or output writes.
Header scratch replacement and dictionary attachment also check the profile
before accepting the new borrow.
If the caller supplies an outer shared ledger allocator, explicit decode limits
and profiles must match that ledger. The outer ledger retains its profile and
accounts for the buffers; the decoder's own counters describe its own storage.
Quota refusal returns `WorkingMemoryLimitExceeded`. Physical allocation failure
returns `OutOfMemory`.

Without `expected_output_len`, the owned incremental decoder validates the
window without allocating history. It reserves history when it admits a data
meta-block, before any of that block's output, up to the advertised window,
reachable output and `max_history_len`. Fresh empty and metadata-only streams
need no history allocation, including Large Window streams; they can decode
with both `max_working_memory` and `max_history_len` set to zero. Compressed
header scratch remains a separate part of the working-memory budget.

History growth preserves all earlier bytes needed by subsequent meta-blocks.
The decoder can reserve geometric spare capacity within the frame's history
limit; moving growth charges old and new allocations simultaneously. An exact
output pledge still allows one upfront reservation. `reset` and `nextFrame`
retain existing capacity, while `resetWithOptions` releases it.

The owned incremental decoder's `max_history_len` may retain a smaller history
ring than the format window. A valid history reference beyond that ring reports
`OutputLimitExceeded`. Malformed zero distances, invalid static dictionary
addresses and compound dictionary overruns retain `InvalidMatch` even with a
history cap. The caller-history decoder reports `InvalidMatch` for an
undersized ring as before. Both decoders preserve actual failed-call progress
and sticky errors; reset and next-frame initialization clear the internal
history-capacity failure cause.

`BrotliIncrementalCopyStreamDecoder.nextFrameWithHistory(options, history)`
binds an empty caller-owned ring for the next independent frame and retains
the operation's cumulative counters and output cap.

If a valid backward copy exceeds the caller ring, the decoder returns
`InvalidMatch` with the `grow_history` diagnostic hint. If an owned ring
hits the configured history cap on a valid match, the decoder returns
`OutputLimitExceeded` with the `raise_history_limit` hint. Plaintext quota
refusals use `raise_output_limit`.

### Attaching RAW prefixes before input

`IncrementalCopyStreamDecoder` and the owned `IncrementalStreamDecoder`
provide `attachRawDictionary(prefix)`. Call it before the current frame
accepts compressed input, including after a zero-input poll or a successful
`nextFrame`. In the default order, repeated calls append borrowed prefix
bytes after configured RAW prefixes and before the serialized RAW tail.
The `.call_order` option appends after every preceding attachment.
Only the descriptors are copied; attaching allocates no heap and leaves
retained workspace, quotas and stream counters unchanged. An eligible empty
attachment is a no-op, unlike an explicit empty slot in the configured slice.

Prefix bytes must remain valid and unchanged for the frame. An attachment
overlapping decoder-owned or configured writable storage returns
`InvalidBlockPlan`. Excess prefixes or total RAW bytes return `CorruptFrame`;
length arithmetic overflow returns `IntegerOverflow`. A refusal keeps the prior
binding and consumes no slot. After accepting input, completing a frame, or
failing decoding, the method returns `InvalidStreamState`. Reset and next-frame
transitions discard these attachments; dictionary options retain their normal
lifetimes. See [serialized attachment](brotli-serialized-dictionary.md#attaching-before-stream-input)
for adding a parsed view at the same boundary.

## Validation

The upstream stream differential also covers unpledged owned and caller-history
Brotli decoding with a RAW dictionary after the advertised 65,520-byte history
has wrapped. It encodes a short flushed block, enough filler to wrap the ring,
and a dictionary-dependent tail. Substituting a different same-length RAW
attachment must change the tail while preserving the whole preceding prefix.
All three schedules check complete input, exact output and the history cap:

```sh
zig build -Doptimize=ReleaseFast run-br-stream-contract-diff -- \
  --brotli-lib-dir "$HOME/Work/brotli/build-vort"
```

Run the focused public contracts with:

```sh
zig build -j2 test-br-decode-memory -Doptimize=ReleaseFast
zig build -j2 test-br-decode-memory -Dtarget=x86-linux-musl -Doptimize=ReleaseFast
zig build -j2 test-br-decode-memory-wasm -Doptimize=ReleaseFast
zig build -j2 run-br-decode-memory-reference -Doptimize=ReleaseFast
zig build -j2 test-br-incremental-decode-memory test-br-incremental-decode-memory-wasm
zig build -j2 run-br-incremental-decode-memory-diff -- \
  --libbrotli-dir "$HOME/Work/brotli/build-vort"
```

The incremental differential runs the same plaintext through Vort and libbrotli
1.2.0 using small input and output slices. Each decoder is tested at its own
observed allocator peak and at one byte below it. The libbrotli callbacks
include its heap-allocated decoder state. Vort's progressive state is inline
and its caller-history route uses zero requested heap.

The independent backing allocator forces moving growth and compares its real
requested-byte peak with the profile. Exact measured peak `D` succeeds and
`D - 1` refuses, independently of instrumentation. Tests cover default/profile
output and boundary identity, stored/RLE/entropy/multiple meta-blocks, Large
Window, borrowed RAW and parsed serialized dictionaries, true OOM, aliases,
existing capacity, prefix tails, truncation, malformed input, and output
publication. The WASI gate executes the actual 32-bit Zig test artifact, including the
owned-history and stream lifecycle contracts, and writes
`zig-out/br-decode-memory-wasm.json` with artifact/source identities.
Reference verification records its concrete library versions and native/x86
receipts under `zig-out/br-decode-memory-reference/`.

The broader compression objective remains active. Reusable decoder-owned entropy
workspaces, stack accounting, additional hostile-stream coverage, and matched
lifecycle performance evidence remain separate next steps.
