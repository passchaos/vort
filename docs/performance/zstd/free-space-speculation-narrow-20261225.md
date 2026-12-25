# Narrow free-space speculation: measured, regression on the primary row, withdrawn

On 2026-12-25 the verified free-space executor
(`executeIntoFreeSpace`, commit `8e619a89`) was wired into the block-stream stage
and measured. The wiring is **withdrawn**; the executor itself stays because it is
tested and is the building block for the full version.

## What was wired

The owned path takes its first decision from the block preflight. A speculative
attempt was inserted in front of it: when the live history still fits before the
window (`items.len + block_max <= window`), the block is generated with
`executeIntoFreeSpace` into the unused capacity after live history, its literal
bytes going to a `direct_block_scratch` of one maximum block. On success the
existing `owned_window` stage publishes the bytes exactly as before, so history
bookkeeping and slice release are unchanged; on any decline the free region is
left dirty but unpublished and the checked preflight runs unchanged.

That admission rule was deliberately the cheapest one available: it needs no
retained slack, no compaction and no change to any memory contract. Its cost is
coverage.

## Measurement

Candidate/base time on the same rows and protocol as the registered screens, warm
context, 120 frames per sample, five repetitions, medians compared. Less than 1.0
is faster.

| Row | Candidate/base |
|---|---:|
| Dickens 1 MiB, owned 4096/4096 | 1.0185 |
| Dickens 1 MiB, stable full destination | 0.9991 |
| OpenOffice 1 MiB, owned 4096/4096 | 0.9619 |

All runs decoded every frame byte-correct, so this is a performance rejection, not
a correctness one.

## Why it does not pay

With a 4 KiB window the rule admits only the first block of each frame, because
the second block already has 4 KiB of live history. Dickens therefore pays the
added branch and call on fifteen of sixteen blocks to win on one, and loses 1.9%.
OpenOffice has more headroom early in its blocks and gained 3.8%, which is why the
result is mixed rather than uniformly negative.

This reproduces, with the corrected executor, the same coverage limit that sank the
earlier single-pass prototype: **removing the preflight for the first block only
does not move the profile**, because the preflight's cost is spread over every
block.

## Update: full coverage is blocked by the storage shape, not by capacity

A second wiring added retained slack (`capacity = min(2*window, window + block_max)`)
and a linearising compaction before generating, which is what
`docs/performance/zstd/slack-history-attempt-20261225.md` proposed. It does not
compile against the current history for a structural reason worth recording:

- Once the logical window first fills, `owned_history.append` switches to a real
  ring (`history_workspace.Binding` with `head = oldest`). Live history is then two
  physical spans, not a contiguous suffix, so `items[0..live]` is not a valid
  match source and there is nothing linear to compact.
- Its pre-wrap branch asserts `oldest == 0` and appends into
  `items.len + bytes.len <= limit`. Retained slack makes `items.len` exceed the
  window, which that branch does not model.
- The `owned_window` stage branches on `items.len == window` to decide whether to
  grow `items.len` or advance `direct_history_start`. A third state
  (`items.len > window`, slack in use) has no handling.

So slack is not an extra `ensureTotalCapacity` call: it changes the history
representation itself, and every one of `append`, the stage, and the reported
working-memory numbers depends on the present two-state model. That is precisely
the change that failed five and then seven tests in the two earlier attempts, and
it needs to be done as a single coherent rewrite with those tests as the target —
not as an admission tweak layered on the current ring.

The speculative wiring is therefore withdrawn again, and the tested executor
(`8e619a89`) remains the only landed part of this thread.

## Two more rejected micro-variants, measured the same way

| Variant | Dickens owned | Dickens stable | OpenOffice owned |
|---|---:|---:|---:|
| narrow speculation (above) | 1.0185 | 0.9991 | 0.9619 |
| `readStreamingModeSequence` forced inline | 0.9885 | 1.0165 | 1.0046 |

Inlining the per-sequence reader into the owned loop helps Dickens owned by 1.2%
but costs the stable row 1.65% and OpenOffice 0.5%, so it is not a keeper either;
the loop is already well formed and forcing the inline mostly moves layout.

Skipping the preflight's depth tracking when history still has free space after
live bytes was also evaluated and dropped before implementation: the flag has to
be `comptime` for the per-sequence branch to disappear, which duplicates the block
setup into two instantiations, and the saved work is one `@max` and one saturating
subtraction per sequence — below the layout noise measured on these rows.

## What full coverage needs

Admission has to hold for every block, which requires free space after the live
history even when the ring is full. That means reserving `window + block_max`
capacity and either

- compacting the live suffix before each append (bounded by the window, cheap at
  4 KiB and unacceptable at multi-megabyte windows), or
- writing at `(start + live) % capacity` in a slack ring so matches may wrap and
  must be seeded from up to two spans.

Either way the change touches `reserveDirectOutputHistory`, the exact-budget
contracts and the reported working-memory numbers, which is what made the two
earlier structural attempts fail five and seven tests. That is the next unit of
work, and it must be measured with full coverage rather than the first block.
