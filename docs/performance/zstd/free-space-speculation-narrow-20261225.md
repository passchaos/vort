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
