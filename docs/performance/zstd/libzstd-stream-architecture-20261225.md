# Learning from libzstd's streaming decoder

This is an implementation study, not a throughput or leadership claim. The local
reference checkout `/home/passchaos/Work/zstd` resolves to
`01b7154f1172432f8abe9b3bb9909e14a1176b7d` (libzstd 1.6.0). The cited code was
read locally and the key storage, generation and checksum invariants were
independently checked on 2026-12-25.

## Dataflow rather than isolated instructions

- `lib/decompress/zstd_decompress.c:2056-2080`: ordinary buffered streaming
  regenerates a complete block into retained `outBuff`, checks the result,
  then switches to `flush`. Stable-output mode instead writes directly into
  the caller's unchanged destination. Generation and output delivery are
  separate; small caller offers do not require another sequence decode.
- `zstd_decompress.c:1969-1984`: the retained output capacity is bounded by
  `min(frameContentSize, windowSize + 2*blockSize + 2*WILDCOPY_OVERLENGTH)`.
  One block of slack preserves the old window across wrap, and another lets
  split literals coexist with the external dictionary. This is not an exact-W
  ring, and its extra storage must not disappear from a fair memory comparison.
- `lib/decompress/zstd_decompress_block.c:79-123`: literal placement selects
  available destination space, an extra literal buffer, or a split between
  them. The streaming route must not overwrite still-needed external history.
  Keeping literals ahead of generated output permits a fused sequence/copy
  loop without a block-sized temporary stack allocation.
- `zstd_decompress_block.c:1231-1444`: sequence decoding loads prepared FSE
  entries, reads fields from a shared bit reservoir, specializes ordinary and
  repeat offsets, and does not advance FSE state after the last sequence.
  Refill policy and copy bounds are proven at a larger granularity than each
  individual field. Checked tails remain necessary.
- `zstd_decompress.c:1365-1409`: checksum updates occur after successful block
  regeneration, before buffered output flush; the footer remains a separate
  four-byte stage. Vort cannot blindly copy this timing: its public progress
  and checksum-prefix contracts also cover partially published output and
  late failures.

## What Vort can adopt, and what it must preserve

The current architecture candidate uses owned ring history, prepared sequence
state, a block-local writer/checksum span, literal-tail generation, a preflight
FSE-width proof and an outlined external-prefix copy. These changes borrow the
reference's prepared-table and generation/delivery separation principles.
They do not establish that Vort matches the reference's performance.

Vort's owned history capacity is currently capped at W. Its exact decoded-size
preflight reads the sequence stream and validates Huffman termination before
ordinary publication; the owned-window executor then reads them again. The
preflight also proves how much earlier history a block needs. Removing it from
a full ring without another storage or transaction proof can overwrite bytes
needed by a fallback. Copying speculative bytes into caller output and merely
hiding their progress would violate the output guard contract.

The next low-risk single-pass experiment should therefore be limited to an
already-allocated, **uninitialized suffix of a not-yet-full owned history**:

1. Borrow only the retained capacity; do not allocate to improve admission.
2. Decode literals into the tail of a bounded destination capacity and execute
   sequences once, retaining exact copy and end-of-stream checks.
3. Keep initialized history read-only. On any decline or decoding error,
   discard the dirty non-live suffix and run the existing checked preflight;
   this preserves original error selection and fallback history.
4. On success, apply exact block/frame/output quotas before publishing state.
   Reuse the existing owned-window delivery stage, advancing history, checksum
   and public output only as the caller accepts slices.
5. Preserve dictionary, bound/stable workspace exclusions, movable decoder
   state, returned-input ownership, reset and finish behavior. Verify touched
   stack and warm allocation events independently.

This admission is intentionally narrow. Cold capacity and full-ring blocks
retain the current path. General single-pass coverage would need an explicit
caller-owned staging contract or another independently validated storage
invariant; silently increasing default history to W+2B is not a free speedup.

## Validation scope

Every accepted optimization still needs current-source matched-lifecycle A/B,
raw samples, exact plaintext/guards, malformed input and quota checks, and
non-regression controls. The reference's simpler error/publication behavior is
not permission to weaken Vort's established contracts. No new single-pass
implementation or performance result is claimed by this study.
