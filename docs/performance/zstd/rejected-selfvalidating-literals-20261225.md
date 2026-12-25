# Self-validating literals and preflight deduplication: rejected on one control

On 2026-12-25 a candidate removed the duplicated Huffman literal verification from
the incremental block preflight by moving symbol-boundary validation into the
decode that consumes the same section. It produced the largest uniform gain of
any candidate this session and is still **rejected and withdrawn**, because one
registered control regressed by about 3%.

## What made it legitimate this time

The earlier attempt skipped `validateHuffmanLiteralsConsumed` outright, which
lost strictness on the owned-window executor. Reading the reference-shaped fast
path showed why that was fixable:

- `src/zstd/literals/huffman_x2.zig:157` and `:186` already call
  `cursor.expectEnd()` on every one of the four literal streams, and map a
  failure to `.truncated`/`.corrupt`, which the caller turns into
  `error.TruncatedFrame`/`error.CorruptFrame`. The x2 and wide-x2 kernels
  therefore already prove exact consumption.
- Only the x1 fallback (`decodeCompleteFourStreamHuffman`) and the single-stream
  shapes lacked that proof.

The candidate added `expectEnd` to the x1 four-stream tail and made the owned
literal decoder check `end == dest.len` plus `validateHuffmanLiteralsConsumed`
for the remaining shapes, then skipped the preflight verification when an
incremental sequence cursor was requested. Strictness was preserved for every
shape: x2 by its own check, x1 by the new tail check, one-stream by an explicit
check.

## Registered result, paired against the frozen second candidate

Base: `window-width-external-02` image
`958a7be7e81e00a505d9e188280bdc5c80f83af92b1e7bf1b5de0f4fedda7003`.
Candidate: `selfcheck-literals-04`, image
`c4c6a4d1b78d553ef52e683151ec34441575c40c27ca9074161afe5f866a3480`.
Zig 0.16.0 ReleaseFast, `skylake+pku+sgx`, CPU 7 with SMT 15, 96 qualified
triplets and 1,728 measured frames in 94.1 seconds, 12 retained rejections.

| Group | Geomean | Paired bootstrap 95% CI |
|---|---:|---|
| all 16 rows | 1.036350x | [1.032012x, 1.040482x] |
| four primary targets | 1.065102x | [1.055875x, 1.074467x] |
| twelve controls | 1.026939x | [1.022225x, 1.031814x] |

Per-row gains reached 1.10322x (OpenOffice 1 MiB owned) and 1.07386x
(OpenOffice 1 MiB cold). Fifteen rows improved or stayed neutral. One control
failed the 0.98x floor:

| Row | Case | Lifecycle | Candidate/base |
|---|---|---|---:|
| 5 | Dickens 1 MiB | stable/warm, 4096 in / full out | 0.97245x |

## Independent confirmation and root cause

A separate high-power run of that exact row (stable output, full destination,
seven repetitions of 120 frames) measured `1.0299x` candidate time, confirming a
**persistent ~3% regression**, not sampling noise.

Isolating the cause:

- Preflight deduplication **alone** (no decoder change) measured **0.9823x** on
  that row, i.e. 1.8% *faster*. The skip itself helps the stable path.
- Adding the in-decoder validation moved it to ~1.03x slower, both when the
  four-stream tail wrote back through the reader array and when it validated on
  a local copy.

The stable path does not use the owned-window executor or
`decodeWindowHuffman`, and its status and byte assertions are unchanged, so this
is a **code-layout sensitivity** in a shared decoder rather than additional work
on that path: text grew, and the tight `writeBlockSequences` loop shifted. The
repository has rejected layout-perturbed micro-optimisations before for exactly
this reason, and the registered non-regression floor applies regardless of the
mechanism.

## What the follow-up needs

Recovering roughly +6.5% on the primary rows requires the boundary proof without
perturbing shared text, for example:

1. Give the owned instantiation a comptime `require_end` flag so its four-stream
   kernel is specialised, leaving the existing instantiation byte-identical for
   the resumable and stable paths.
2. Or build the owned literal decoder as its own `linksection` so its growth
   cannot shift the resumable loop, and re-measure the stable row before claiming
   anything.
3. Keep the preflight skip: it alone measured +1.8% on the regressed control and
   should be re-screened together with whichever option above preserves the floor.

Nothing of this is in production. The source is restored to the validated
`486a141b` tree (`src/zstd.zig` SHA `9a9a3789…`).
