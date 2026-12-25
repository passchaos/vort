# Unfilled-history single-pass generation: rejected control regression

On 2026-12-25 a bounded single-pass executor was screened against the
already-measured owned-window architecture (the second completed matrix in
[`push-architecture-current-20261225`](push-architecture-current-20261225/README.md)).
The prototype is **rejected and withdrawn** from production. It is retained
because its measured result and its profile are useful for the next experiment.

## What it did

Following the reference's generation/delivery separation (see
[`libzstd-stream-architecture-20261225.md`](libzstd-stream-architecture-20261225.md)),
the prototype generated a compressed block once into an already allocated,
**non-live** suffix of the owned history ring, using available capacity rather
than a pre-computed exact size, and then reused the existing `owned_window`
stage to publish slices, advance progress, history and checksum only as the
caller accepted them.

Admission was deliberately narrow: no stable output, no bound history
workspace, no compressed workspace, no dictionary history, and only while the
history was still below the logical window with at least one full
maximum-block of unused capacity. Any decline, quota failure or entropy error
discarded the dirty suffix and re-ran the existing checked preflight, so
error selection and fallback history were unchanged.

## Registered result

Paired against the frozen second-candidate image
(`958a7be7e81e00a505d9e188280bdc5c80f83af92b1e7bf1b5de0f4fedda7003`,
`src/zstd.zig` SHA `9a9a3789…`), not against HEAD and not by multiplying epochs:

| Group | Geomean | Paired bootstrap 95% CI |
|---|---:|---|
| all 16 rows | 1.016676x | [1.012711x, 1.020334x] |
| four primary targets | 1.044076x | [1.037248x, 1.051027x] |
| twelve controls | 1.007704x | [1.003090x, 1.012022x] |

The primary group cleared the registered 1.03x threshold, but three controls
fell below the 0.98x non-regression floor, so the registered decision is
**fail**:

| Row | Case | Lifecycle | Candidate/base |
|---|---|---|---:|
| 5 | Dickens 1 MiB | stable/warm | 0.97639x |
| 10 | OpenOffice 1 MiB | bound/warm | 0.97049x |
| 11 | OpenOffice 1 MiB | stable/warm | 0.97122x |

The rows that gained were the ones the prototype actually admits
(Dickens 1 MiB 1.0455x, OpenOffice 1 MiB 1.1328x, MR 1.0536x, Mozilla 1.0462x,
Samba 1.0633x). Rows that exclude the new path still paid for its added branch
in the block-setup stage, which is the regression. Admission also covered only
the first block of a frame, because the exact-window ring fills immediately
afterwards; the measured gain is therefore far below the duplicate work that
the profile exposes.

## Acquisition honesty

The first acquisition period was externally interrupted after 106 attempts and
82 qualified triplets, before its isolation receipt could be written. The 14
missing `(row, visit=5)` slots were filled later against the **same frozen
image**, with an independent registration, ledger and monitor receipt. The
original 106 attempts and 3 rejections are unchanged; the combined matrix has
123 attempts, 96 qualified triplets and 1,728 measured frames.

Because the first period has no isolation receipt, `verified` is false in the
combined record and the registered gate stays closed for that reason as well.
This document does not claim the prototype passed anything.

## Profile: where the remaining gap actually is

A single-threaded `perf` profile of the shipped second candidate on Dickens
1 MiB at 4 KiB input/output (warm, 400 frames) attributed:

| Function | Share |
|---|---:|
| `decodeIntoOwnedWindow` (generation) | 35.5% |
| `parsedCompressedBlockDecodedSize` (preflight) | 21.7% |
| `__memmove_avx_unaligned_erms` (copies) | 16.1% |
| `writeBlockSequences` (fallback executor) | 4.7% |
| `huffman_count.countFour` (preflight literal verification) | 4.4% |
| `HuffmanLiteralCursor.readSymbol` | 2.2% |

The same harness measured 296 MiB/s for the candidate and 1,079 MiB/s for the
matched libzstd 1.6.0, so the remaining gap is roughly 3.6x in this lifecycle.

The dominant removable item is the preflight, about 26% including literal
verification: for blocks the owned-window executor then re-decodes, it reads the
sequence stream and validates Huffman termination twice. The prototype removed
that duplicate only for the first block of each frame. Extending it to a full
ring is **not** a matter of deleting the preflight: the contiguous executor
needs both an exact size and the deepest earlier byte the block references,
because a full ring would otherwise destroy history that a fallback still
needs. The next experiment must either

- prove a suffix-span source mapping for a full ring and carry every match
  through it (the reference instead keeps `windowSize + 2*blockSize` of slack),
  or
- stage generation in explicit caller-owned storage and publish only after
  admission, which preserves transactions but adds a declared workspace.

Neither is implemented or measured here, and no leadership claim follows from
this study.
