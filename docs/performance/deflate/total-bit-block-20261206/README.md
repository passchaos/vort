# Total-bit Deflate block decoder with stride runs, 2026-12-06

This increment replaces the semantic loop on the one-shot dynamic-block
path of `src/deflate.zig` and measures it with the three-child harness
against the [copy-dispatch matrix](../copy-dispatch-20261204/README.md) on
`f115212e`, whose decoder differs from `2cf70ecb` only by that reorder. It
changes no wire bytes, no ratio and no public behavior.

## Change

`src/deflate/semantic/fast_block.zig` decodes a dynamic block from tables
whose entries carry the whole bit cost of a token, after libdeflate's
layout. An entry's low byte counts the codeword plus its extra bits, so one
shift consumes a length or distance and the extra bits come from the saved
bit buffer. The refill is branchless and counts whole bytes. The previous
semantic loop kept the codeword length, the extra-bit count and the base in
separate fields and shifted the buffer once per field.

Three further changes remove work per token:

- **Match copies** use one 16-byte load and store for every distance of at
  least 16, a 16-byte pattern expansion for overlapping short distances,
  and a broadcast for distance one. The old loop called byte loops for
  distances below 16.
- **Stride runs.** When one literal codeword length covers at least half of
  a block's codespace, the loop loads up to eight entries of a literal run
  at that stride before any of them is known. A run then costs one dependent
  table load instead of one per literal. A run that stops early hands its
  last entry to the general path, and a block whose runs keep stopping
  abandons the stride after 24 runs without a complete one.
- **Loop reserves** are 32 input bytes and 32 output bytes. Matches longer
  than 16 bytes check their own room near the output end, so the compact
  tail only decodes the last few tokens.

The semantic loop in `decoder.zig` stays unchanged as the reference for the
same tables. It keeps the RLE258, window, sink and dictionary paths. The
new path requires a complete literal/length tree, no dictionary and
non-overlapping input and output, like the loop it replaces.

## Results

Three-child matrix on `3168fcde`, probe
`8e78892146179bb691e8e16b195d76f2b0f0807215ac6a6af23a133b3523e387`,
against `f115212e`. `3168fcde` was rebased onto `80e1cb82e` as `1cf2e75b0`
before it was pushed; the two commits have the same decoder sources:

| Matched cold API | `f115212e` | This increment | Vort MiB/s |
| --- | ---: | ---: | ---: |
| Raw Deflate / libdeflate 1.26 | 70.29% | **82.57%** (CI 82.43%–82.70%) | 948.2 → 1,113.7 |
| Zstd / libzstd 1.6.0 | 79.14% | 79.11% | control |
| Brotli / libbrotli 1.2.0 | 82.12% | 82.12% | control |

| Deflate cold ratio | 64 KiB | 1 MiB | Full file |
| --- | ---: | ---: | ---: |
| `f115212e` | 68.23% | 71.52% | 71.18% |
| This increment | **77.67%** | **86.37%** | **83.96%** |

Vort batch time, new/old, geometric mean over the rows of each group:

| Codec | 64 KiB | 1 MiB | Full file |
| --- | ---: | ---: | ---: |
| Deflate | **0.8767** | **0.8276** | **0.8507** |
| Zstd | 1.0032 (all rows) | | |
| Brotli | 1.0015 (all rows) | | |

The two epochs ran on different days: reference times moved by up to 4.2%
on single rows and by 0.03%–0.15% per codec. Zstd and Brotli rows moved by
0.963x to 1.052x in Vort time, mostly together with their reference. An
interleaved re-measurement of the five control rows whose matched ratio
moved most gives 0.973x to 1.001x (`zstd/x-ray/full/3`, `zstd/nci/full/19`
prepared, `zstd/xml/full/19` prepared, `brotli/x-ray/65536/11` and
`brotli/dickens/full/11`), so no control row regresses.

- The largest gain is `mozilla` 1 MiB at L6 and L9: **76.8% → 115.2%** of
  libdeflate, Vort time 0.666x and 0.673x. Its blocks give 95% of the
  literals the same 8-bit codeword, so the stride run decodes seven
  literals per dependent load.
- The weakest Deflate row moves from `mr` 64 KiB L9 at 64.4% to `xml` 64 KiB
  L9 at **64.3%**. That row is 1.011x in the matrix and 0.983x in an
  interleaved re-measurement with `ab.py`, together with `xml` 64 KiB L6 at
  0.972x, `nci` 64 KiB L9 at 0.947x, `mozilla` 64 KiB L9 at 0.961x and `mr`
  64 KiB L9 at 0.850x. `xml` and `nci` are match-dominated with 5- and
  6-bit literal codewords, where no single length covers half of the
  codespace and the old loop's packed literal pairs were already effective.
- Every other Deflate row is faster; the slowest of them are `nci` 1 MiB L6
  at 0.951x and `mozilla` 64 KiB L9 at 0.978x.

The remaining gap is in the general path. On `mr` 64 KiB L9 it retires about
65 instructions per token against libdeflate's 47, with a literal and a
match alternating and 96% of the matches at most 16 bytes long at a
distance of at least 16. The dependent chain is the same as libdeflate's:
one table load for the literal, two for the match.

A later commit, `eb03c0afc`, fixes the loop's entry condition: an output
buffer shorter than its 32-byte reserve let the loop start at offset zero,
and one stride shape then stored past the end of the buffer. The
[follow-up package](../block-loop-split-20261206/README.md) records it with
the next increment.

## Validation

- New tests in `src/deflate/semantic/fast_block_tests.zig` check every
  codeword of deep trees against the tables, the stride choice, stride runs
  and their interruptions, every match copy kind, subtable literals,
  lengths and distances, the error contracts, and 320 encoded inputs across
  levels 1, 4, 6 and 9 with every smaller output size. Each crafted block
  is decoded by both loops and must produce the same output, the same bit
  position and the same error.
- The Deflate suite in ReleaseSafe passes **884/886** from a temporary test
  root; the two failures are the CRC dispatch linkage tests that need the
  kernel objects, as in earlier sessions (`test.log.gz`).
- `zig build run-fuzz-smoke` passes. `zig build run-codec-differential-fuzz
  -- --deep --seed=0x5eed1234` passes: 14,680 valid wires round-trip and
  interoperate with the system references, 408,566 truncation cuts are
  classified alike by Vort and the references, and 466,014 mutations
  produce no output mismatch.
- The package validates offline: 360 rows, 1,080 children, 2,160 selected
  measured pairs and all paired-child RSS sidecars.

## Artifacts and reproduction

`manifest.json.gz`, `probe.gz`, `raw-rows.tar.gz`, `summary.json`,
`matrix.csv.gz`, `matrix.log.gz` and `test.log.gz` preserve the original
bytes. `aggregate.json` is derived by `verify.py`; `prepare.py` records the
child count; `ab.py` is the interleaved A/B runner used for the screen.
Offline validation from the measured revision's harness:

```sh
epoch=docs/performance/deflate/total-bit-block-20261206
(cd "$epoch" && sha256sum -c SHA256SUMS)
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$PWD/tools/decode" python3 "$epoch/verify.py" "$epoch"
```

Host and contract are those of the baseline: Intel i7-10700K, Linux
6.8.0-79-generic, children pinned to logical CPU 15, Zig 0.16.0 ReleaseFast,
`skylake+pku+sgx`, three fresh children per row with the least-delayed rule.
