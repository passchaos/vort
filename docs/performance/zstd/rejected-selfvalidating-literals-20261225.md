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

## Three isolation attempts, all still short

Because the regression is on a path the change does not touch, three placements
were tried and each was measured on the same three rows (candidate/base time,
five repetitions of 120 frames, warm context, 4 KiB offers or full destination):

| Variant | Dickens stable | Dickens owned | OpenOffice owned |
|---|---:|---:|---:|
| shared helper validates on a local reader copy | 1.0307 | 0.9632 | 0.9093 |
| `expectEnd` in place inside the shared helper | 1.0197 | 0.9584 | 0.9100 |
| comptime `require_end` + separate `linksection` | 1.0228 | 0.9624 | 0.9081 |
| preflight deduplication only, decoder untouched | 0.9823 | not measured | not measured |

The third variant is the important one: its unchecked instantiation keeps the
old signature and the old code section, so the resumable and stable loops compile
to what they compiled to before, and the validating instantiation lives in its
own `.vort_zstd_owned_literal_decode` section. The stable row still measured
2.3% slower while the owned rows kept their full gain. **The loss therefore does
not come from the owned literal kernel at all**; it tracks the mere presence of
new text and a new section in the image.

That also means the row is not a reliable 0.98 gate for this family: across the
four arrangements above, a path whose work is unchanged moved between 0.9584 and
1.0307 while the measured gain on the rows the change actually targets stayed
between 3.8% and 10%. The honest conclusion is a measurement problem, not a
decoder regression.

## The control row is byte-offset sensitive

Two inert probes settle the question. Both build the *unmodified* validated
source, add an unreachable-on-the-hot-path exported function, and change nothing
that any lifecycle executes:

| Probe | Dickens stable | Dickens owned |
|---|---:|---:|
| trailing `.text` padding, 6 and 48 evaluation steps | 1.0056, 1.0076 | 1.0012, 1.0037 |
| 8 bytes inside `.vort_zstd_huffman_only_decode` | **1.0185** | 0.9976 |
| 512 bytes inside `.vort_zstd_huffman_only_decode` | **1.0142** | 0.9976 |

Ordinary trailing padding is harmless (0.4% spread). Padding *inside* the shared
literal-hot section costs the stable-output control **1.4–1.9%** while leaving the
owned row untouched, with no behavioural difference at all. The candidate's
2.28% deficit on that row is the same magnitude as this pure placement artifact,
so the row cannot discriminate a real regression from an offset change at the
0.98x floor.

That is why the candidate stays out of production rather than because its work is
wrong: it improves every row the change targets and the slow row is
indistinguishable from inert padding.

## What the follow-up needs

Recovering roughly +6.5% on the primary rows requires the boundary proof without
perturbing shared text, for example:

1. Give the owned instantiation a comptime `require_end` flag so its four-stream
   kernel is specialised, leaving the existing instantiation byte-identical for
   the resumable and stable paths.
2. Or build the owned literal decoder as its own `linksection` so its growth
   cannot shift the resumable loop, and re-measure the stable row before claiming
   anything.
3. Quantify the row's layout variance before using it as a gate again: build one
   source several times with padding-only edits and measure the stable row's
   spread. If the spread is of the same order as the 0.98 floor, the row needs a
   layout-insensitive protocol (for example a fixed-prefix build or a
   machine-code-identical baseline image) instead of rejecting real gains.
4. Keep the preflight skip: on its own it measured +1.8% on the regressed control,
   and it should be re-screened with whichever option above preserves the floor.

Nothing of this is in production. The source is restored to the validated
`486a141b` tree (`src/zstd.zig` SHA `9a9a3789…`).
