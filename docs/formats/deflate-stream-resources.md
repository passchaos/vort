# Deflate stream resource and failure progress contracts

Raw Fixed/Best encoders and their zlib/gzip Fixed/Best wrappers accept
`max_total_working_memory` and `memory_profile` through the existing compression
options. Their payload and wire policies remain unchanged on successful runs.

| Encoder | Resource options |
| --- | --- |
| RawDeflateIncrementalFixedEncoder / RawDeflateIncrementalBestEncoder | `Options.compression` |
| ZlibIncrementalFixedEncoder / ZlibIncrementalBestEncoder | `Options.raw.compression` |
| GzipIncrementalFixedEncoder / GzipIncrementalBestEncoder | `Options.raw.compression` |

The cap covers requested heap in one stable stream owner: writer bytes, token
capacity, plain/history/pending buffers, three retained match-index buffers,
temporary parser/entropy work, wrapper pending storage and ledger control.
Spare capacity and simultaneous old/new storage during moving growth count.
Swapping writer and pending lists only moves ownership; it changes no charge.
Caller input/output, borrowed dictionaries/header metadata, inline state and
automatic stack storage are excluded. This is a heap contract, not a process
RSS or total-address-space limit.

The default allocator path creates no ledger allocation. A default step
records only its caller and the null policy; it scans no retained capacity,
binds no profile and creates no control state. First activation adopts all
existing retained capacity before publishing output or accepting input. The
owner remains stable across subsequent steps, reset and completed members.
Disabling a cap or observer retains the ledger until deinit so future
growth/free remains correctly accounted. `memorySnapshot()` returns the shared
ledger's live/peak/control/limit fields; it is unavailable with zero fields on
an untracked default owner.

An observer bound at first activation sees the same lifetime peak as the
ledger. An observer attached later sees live storage and subsequent allocation
events; its peak is not evidence for work before its binding. Its storage must
remain valid while bound and must not overlap the receiver, retained buffers,
caller input/output, dictionary or header metadata.

Only successful resource admission changes the active policy. A lowered cap
below occupied capacity returns `WorkingMemoryLimitExceeded` before pending
output drains, with zero progress. Raising it permits a new attempt. Physical
backing failure remains `OutOfMemory`; a rejected candidate cannot be silently
discarded to claim successful compression under a cap.

Wrappers expose both `options.raw.compression` and `raw.options.compression`.
Resource updates compare each tuple with its last admitted value. A change on
one side is adopted and synchronizes both copies; equal changes on both sides
are adopted; conflicting changes return `InvalidBlockPlan`. Clearing a field
to null is an explicit update. Compression parameter changes preserve the
resource tuple and do not clear a queued parameter boundary because only the
cap or observer changed.

Void reset/flush/finish calls retain their logical semantics and defer resource
admission to a fallible step. `nextStream` and gzip's fallible member-transition
methods validate the new policy before replacing options, pledges, checksum or
history. Completion/drain, cumulative counter, configuration and immutable
borrow checks precede transition admission.

`step()` keeps the existing `Error!StepResult` convenience interface.
`stepDetailed()` returns `Encoder.StepOutcome`, containing either `.result`
with the normal StepResult or `.failure` with `{ err, progress }`. Failure
progress describes the prefix already accepted from this call and delivered to
its caller output. Preserve those output bytes and only resend the unconsumed
input suffix. Admission failures have zero progress; a later allocator failure
can follow useful progress. Returning this value does not write diagnostic
metadata inside a receiver that might alias a rejected caller borrow.

Block rollback restores unpublished writer bytes, partial bits and the matcher's
logical position. Failed index work is invalidated and reseeded from unchanged
history, as with the existing planning-OOM recovery contract. This guarantees
valid content/checksum/consumption recovery; it does not promise that every
failed indexed run resumes with bit-identical match choices. Successful default,
profile-only and sufficiently capped runs retain their ordinary exact wires.

Wrappers bridge raw output in two ways. When the caller's window can take the
whole pending raw suffix, raw writes straight into caller storage. When the
window is smaller, one bounded raw step copies that suffix through stack
storage into the wrapper's own pending list, so one raw admission serves many
one-byte drains instead of re-entering admission per byte. The list reserves
its capacity before raw runs, so the transfer cannot fail after raw output;
the earlier fallible scratch-to-pending copy is gone either way. Batched bytes
are counted by the ordinary drain when they reach the caller, never before.
Every raw byte is therefore either delivered or retained, and `stepDetailed`
progress reports only what the caller actually received.

`clone(allocator)` copies independent payloads, inherits the actual/last-admitted
cap and detaches an independent source observer. `cloneWithMemoryPolicy` accepts
an explicit target cap/observer. Both use a new owner for an ordinary allocator,
clean partial target storage on failure and preserve the source. The public
allocator field stays the caller's original allocator. Explicitly passing a
tracked allocator shares its existing authority and aggregate observer, including
when source and clone use that same parent. Null child options inherit authority;
incompatible explicit fields are rejected rather than bypassing the parent cap.
Backing contexts and aggregate observers must outlive all of their leases.

These six encoders' `CloneError` is exactly
`error{ OutOfMemory, IntegerOverflow, InvalidBlockPlan, WorkingMemoryLimitExceeded }`.
Checked capacity accounting can reject integer overflow; invalid authority or
observer configuration is an InvalidBlockPlan; exceeding the admitted cap is
WorkingMemoryLimitExceeded; physical backing failure is OutOfMemory. Stored
encoder clone retains its allocator-only error set, and the existing public
decoder clone-storage error aliases keep their separate contract.

## Stored encoder retry

`RawDeflateIncrementalStoredEncoder` and `deflate64.IncrementalStoredEncoder`
also expose `stepDetailed`. A failed allocation reports plaintext already
accepted and wire bytes already delivered by that call. Retry with the
unconsumed suffix and keep the delivered bytes. A failed raw stored block or
flush restores its unpublished bytes and partial bit state, including bits
supplied with `primeBits`. The encoder can reuse capacity acquired before the
refusal. Recovered streams keep the same block boundaries when the caller
repeats the same flush and finish schedule.

```sh
zig build -j2 test-deflate-stored-failure-progress test-deflate-stored-failure-progress-wasm
zig build -j2 run-deflate-encoder-retry-diff
zig build -j2 -Dzlib-ng-root="$HOME/Work/zlib-ng" run-deflate-encoder-retry-diff
```

## Validation

Run the Fixed/Best stream resource contracts on native and WASI.

```sh
zig build -j2 test-deflate-stream-resources -Doptimize=ReleaseSafe
zig build -j2 test-deflate-stream-resources-wasm -Doptimize=ReleaseSafe
```

The gate exercises real capacities, moving growth, exact limits, warm refusal,
alias admission, clone authority and error progress. General `check-wasm`
compiles its artifact; only the explicit WASI gate executes the test runner.
