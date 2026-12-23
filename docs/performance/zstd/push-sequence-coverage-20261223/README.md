# Zstd push sequence capacity and history

The four warmed, checksum-on Dickens and Ooffice schedules with 4 KiB input and output offers decoded 1,824,184 explicit sequences. On the first read of each sequence, 1,819,972 (99.77%) could emit both literals and match before the output boundary. They account for 18,345,769 of 18,439,557 sequence bytes (99.49%). Only 561,390 sequences (30.77% of all sequences) also had their complete match source in the current output slice. A checked whole-sequence path would need direct access to retained history to cover most of the available work. Trailing literals and separate raw, RLE and literal-only blocks fall outside these counts. [Recomputed numerators and denominators](summary.json)

## How far back a block reads

A match can start before the current output offer and still be inside the current compressed block. In a separate observation of the same four schedules, 125,507 sequences (6.88%) reached into an earlier block. Of 13,387,518 matched bytes, 952,669 (7.12%) originated there. For each block, the observer took the largest positive difference between resolved match distance and bytes already produced in the block, including the current literal run. This gives the minimum preceding suffix needed by that block. The last column shows the largest individual sum of that suffix and the regenerated block length.

| Checked, warm owned push | Blocks with entirely block-local match sources | Maximum preceding suffix | Maximum suffix plus block |
| --- | ---: | ---: | ---: |
| Dickens 1 MiB | 15/16 | 12,952 B | 78,488 B |
| Dickens full | 148/156 | 31,167 B | 94,248 B |
| Ooffice 1 MiB | 1/16 | 245,628 B | 262,109 B |
| Ooffice full | 1/102 | 252,013 B | 369,087 B |
| Mozilla slice | 1/16 | 261,381 B | 392,453 B |
| Samba slice | 1/30 | 260,910 B | 391,982 B |

Dickens provides a case for testing block-local execution. Ooffice covers the cost of long-distance reads from retained history. A stage that copied the entire preceding suffix for every block would copy 18,507,251 bytes on Ooffice full. These are logical source distances and byte positions. Entropy tables and repeat offsets can still connect adjacent blocks with independent match sources. The original 22 schedules include owned, bound-history, stable-output and cold-context controls. The checksum-on/off pairs yielded identical block and slice counters. [Per-case history](summary.json)

## Can preflight retain a sequence plan?

A separate owned-literal observer recorded unused input-buffer capacity for each block. The bound uses warm owned schedules and counts every sequence-bearing block whose spare bytes cover all of its records. Across the 10 distinct wire/chunk schedules, it also sums the smaller of the block's sequence count and the number of records that fit in its spare bytes. Both quantities are available for each of the three record widths. [All 30 storage estimates](summary.json) · [Original literal experiment](../push-buffered-output-study-20261223/README.md)

| Wire and offers | Sequence blocks | Whole plans at 8 B | At 12 B | At 16 B |
| --- | ---: | ---: | ---: | ---: |
| Dickens full, 4/4 KiB | 156 | 0 | 0 | 0 |
| Ooffice full, 4/4 KiB | 102 | 80 | 74 | 68 |
| Samba slice, 32/8 KiB | 30 | 28 | 23 | 22 |

On Ooffice full the 8-byte plans cover 244,192 of 469,266 sequences (52.04%). Twelve-byte plans cover 195,703 (41.70%). On Samba the 8-byte estimate covers 84,096 of 88,583 (94.93%). MR and Reymont had no complete plans at any tested width. These capacity ceilings leave out alignment, headers, encoding limits and simultaneous literal-cache demand. A later experiment can use Ooffice and Samba to test plan reuse, and Dickens 4 KiB, MR and Reymont to measure fallback cost.

## One loop rearrangement

The fall-through candidate moved sequence acquisition before the existing literal and match actions in the same loop. The checked copy, history, checksum and resumable progress paths were retained. The original screen measured user-mode instructions and cycles across reset, decode and finish. Each row had two visits per implementation, three frames per visit, and reversed implementation and condition order in the second epoch. Per-row ratios divide the candidate median by the baseline median. Group ratios are geometric means with equal weight per row. The 88 visits contain 264 frames.

| Development screen | Rows | Instructions saved | Candidate/base cycles |
| --- | ---: | ---: | ---: |
| Warm owned, checksum on | 8 | 2.88% | 0.96313 |
| Warm owned, checksum off | 8 | 2.94% | 0.97886 |
| Other public controls | 6 | 2.60% | 1.01860 |

Neither target group reached this screen's preregistered 3% instruction reduction. The candidate stopped there. Control cycles increased 1.86% on this shared host. The experiment did not run a dedicated throughput campaign or implement a fused executor. A subsequent executor experiment needs to preserve output publication, partial-sequence resumption, exact error progress and caller-owned memory boundaries. [Per-group PMU ratios](summary.json)

## Source and machine identities

| Observation | Source or target source tree | Actual ELF SHA-256 prefix | Linked HUF object SHA-256 prefix |
| --- | --- | --- | --- |
| Ordinary comparison | `863e6b94`, tree `ff6b9e12` | `6bea97e5` | `4e123ac8` |
| First-read capacity | `ff00f7e3`, tree `633a7002`, with instrumentation | `456813fc` | `5c83414a` |
| Preceding history | projected tree `e6a71c9a` over `ffd540df`, with instrumentation | `c5ab83e8` | `4e123ac8` |
| Fall-through PMU | `ff00f7e3`, tree `633a7002`, with loop patch | `0c1b0972` | `4e123ac8` |
| Older owned-literal storage ledger | `f62f13bc`, tree `241bd493`, with literal trace instrumentation | `14516612` | `136af010` in the published trace-build receipt |

The ordinary library was originally built at `863e6b94`. Its uninstrumented `src/zstd.zig` SHA-256 matches the source-file identity recorded for the fall-through parent and history observer base. The original first-read and history studies shared the clockless driver `55820f6d`. The PMU study used a different driver, `8815eedd`, on registered logical CPU 5. Its per-frame records retain enabled/running times and counts. They contain no sampled CPU ID, sibling activity or independent host fingerprint. The count-only observations also lack a per-replay affinity record. The historical public baseline identifies an Intel Core i7-10700K, Zig 0.16.0 ReleaseFast, x86-64 Linux, target `skylake+pku+sgx`; its CPU 6/14 timing protocol belongs to that earlier benchmark. The three new build plans use ReleaseFast and that CPU target. All schedules reuse the 16 checksum-on/off wires and pinned upstream libzstd 1.6.0 from that public package. [Exact identities and source seals](identity.json) · [Historical build and host](../block-local-checksum-clock-20261223/README.md)

## Verify

Run from this directory in a checkout containing the published sibling studies. Python 3.9 or newer and the zstd CLI are required. Default verification also needs an x86-64 Linux host compatible with the archived build target and an executable scratch filesystem.

```sh
python3 -B verify.py
```

Verification reconstructs the two observers and the fall-through candidate from lossless differences, checks the actual ELF64 bytes of ten distinct machine objects, and recomputes all 22 rows of each coverage table, 30 capacity estimates and the PMU medians and groups from the 264 original frames. It restores the 16 checked/unchecked wires and eight plaintexts through the pinned public packages. It then runs the baseline, both observers and the fall-through candidate with clocks disabled. The 88 public comparisons check plaintext, guards and progress against the original observations, including all 25 sequence counters and 956 per-block records where applicable. No new hardware counters are collected. Use `--records-only` for offline arithmetic and machine identity recovery without native loading, `--siblings` to specify the public package directory and `--scratch` to select a parent for a fresh private directory. No original scratch path is required.

The record archive contains the producers' source scripts, original manifests, raw observations, PMU visits, tables, source overlay and candidate patch. Its archived scripts preserve historical path strings. The default verifier uses the shared published objects and local archives exclusively. Capacity and history use one shared clockless runner image. The producer-specific compressed image containers are represented by their original manifests and losslessly recovered uncompressed machine images. [Source and PMU records](records.tar.xz) · [Machine-image differences](images.tar.xz)

The prepublication manifest and original versions of the presentation files are preserved in [publication-originals.tar.xz](publication-originals.tar.xz). Extract it over a copy of this directory and run `sha256sum -c SHA256SUMS` to check the original delivery.
