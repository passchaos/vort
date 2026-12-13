# Zstd Source contiguous-history sequence experiments

The default Source path stages compressed blocks and copies committed
output into its history ring. The history-backed path instead writes
into a contiguous reservation. It can use either the current prefix
or the previous run's retained suffix after a wrap. This screen
compares two modifications to the history-backed sequence loop. Both
keep the ordinary read callbacks and retained workspace sizes.
[Source output ownership](../../../formats/zstd-source-output.md)
[Instruction gap against libzstd](../zstd-source-sequence-page-bounds-20261213/README.md#per-side-hardware-counters)

## Fixed-width exact matches

For a contiguous non-overlapping 3–16-byte match, the candidate uses
the existing fixed-width kernels and limits stores to the decoded
span. Larger, overlapping and previous-run matches use the existing
exact forward copies. Both modes use the same bounds and publication
rules as production. The preceding one-vector trial overwrote the
scratch suffix after a short match. A later literal-read failure made
the extra writes observable to the existing Source sink block test.
The archive includes the discarded patch and failure receipt.

The traced 3–16-byte exact tier covers 93.22% of history-backed matches
on full-file `dickens` L3, 94.93% on full-file `ooffice` L19, 97.72%
on full-file `sao` L3 and 97.96% on full-file `x-ray` L3. It covers
20.49% on `nci` 64 KiB L19. The trace uses the pinned libzstd FSE table
builder and checks bitstream end, block output lengths, and the full
plaintext hash. These counts describe format eligibility.

| Equal-capacity history lane | Qualified cases | Baseline MiB/s | Candidate MiB/s | Ratio and paired 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Full file | 24/24 | 493.29 | 493.31 | 1.00004x [0.99530, 1.00454] |
| 1 MiB | 24/24 | 532.19 | 532.24 | 1.00011x [0.99725, 1.00308] |
| 64 KiB | 12/24 | 481.37 | 481.30 | 0.99986x [0.99738, 1.00231] |

Thirteen of the 60 qualified rows fall below 0.98x. The lowest is
full-file `nci` L19 at 0.92289x. Timing stops at batch 11 after all
eight windows exceed 1% SMT sibling activity. The full-file and
1 MiB groups are both complete. The patch stays in the archive
with 14 rejected windows. The candidate passes 92/92 focused
ReleaseSafe tests and 522/522 native, i386 and WASI Source/history
tests. The fixed-copy contracts also verify exact writes, a
one-byte offset boundary, and preservation of the previous live
suffix on a wrapping match.

## Absolute output cursor

The second candidate keeps one output position in history coordinates
throughout the sequence loop. The window and the reservation ceiling
are bound before entering it. A single unsigned distance test admits
the initialized current prefix. Previous-run matches continue through
the existing wrap handler. This candidate uses the production match
copies and passes 91/91 focused ReleaseSafe tests.

| Equal-capacity history lane | Cases | Baseline MiB/s | Candidate MiB/s | Ratio and paired 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Full file | 24 | 499.02 | 510.70 | 1.02340x [1.01952, 1.02721] |
| 1 MiB | 24 | 539.63 | 540.36 | 1.00136x [0.99933, 1.00325] |
| 64 KiB | 24 | 456.99 | 455.45 | 0.99662x [0.99466, 0.99878] |

The complete 72-case timing run retains five rejected windows. Six
points are below 0.98x, all in the two smaller groups. The 20 full-file
conditions admitted to the wrapping arena run at 1.02805x. The four
full-file linear conditions run at 1.00045x. These route counts
classify conditions by frame and arena admission; some linear
frames still finish through staging.

## Wrapped-history sequence loop

The follow-up uses the absolute position only for the wrapping arena.
It also uses the cursor's already-checked nonempty sequence entry and
adds the two format-bounded decoded lengths directly. The staged and
linear text sections retain the same normalized instruction streams
as production. The new loop still writes exact match bytes, preserves
the earlier sequence and literal error order, and uses the original
two-span match logic when the distance reaches into the previous run.

The fixed 20-row wrapped target passes all four isolation windows
on CPU 9 with SMT sibling 1. Throughput rises from **491.45 to
513.15 MiB/s**, a **1.04416x** change with paired interval
**[1.03989, 1.04822]**. The weakest row is full-file `sao` L3 at
1.00390x. The candidate reaches **45.68%** of pinned libzstd 1.6.0 in
the same comparison. All callback totals and retained capacities
match between Vort baseline and candidate for the qualified rows.

The 72 default controls complete on CPU 7 and the 48 linear controls
on CPU 2. Their geometric means are 0.99741x–1.00300x and
0.99480x–0.99738x respectively. An earlier default campaign on CPU 5
stops after eight sibling activity rejections in the first batch.
Nine initial controls below 0.98x and the historically sensitive
`dickens` full-file L19 each receive four AB and four BA independent
outer pairs on CPU 9. Full-file `osdb` L19 reaches 0.97761x on
that repeat and 0.99116x on CPU 6 with the same schedule. The combined
independent estimate is **0.98437x** and the estimate across the
original and repeat samples is **0.98302x**. The first low values
and both repeat windows remain in the archive.

On five wrapping L3 conditions with the standard matched probe,
candidate-process instruction counts drop by **1.47–2.89%** and cycles
by **1.07–4.68%**. The probe includes both decoders and validation.
Two ABBA runs per condition use the fixed userspace cycle/instruction
group on CPU 9. The earlier multiplexed sample is preserved and
excluded. These counts are a diagnostic for the complete probe. The
throughput result above is the per-Vort estimate.

## Validation

The ReleaseFast probe rebuilt from `f44d8d8` is byte-identical to
the timed wrapping candidate. Its SHA-256 is
`d72fb2b44b51335a3b2469f33cf46b2f1773bf10b055f8118715be6b15c13ce4`.
The final source adds a callback regression for matching exactly
one window back and rejecting one byte beyond the window even when
that byte is physically present in the reserved prefix. The Source
and history gate passes 520 tests across native, i386 and WASI.
The three ReleaseSafe libzstd 1.6.0 differential modes pass,
including 787,038 Source runs on upstream golden data and far
matches at a distance of 67,108,872 bytes.

The production patch is `f73eda4` on main. Native validation covers
all 6,268 root test indices. The Debug indexed run passes 6,264 and
records two target-specific skips. The two Brotli resource tests pass
through focused ReleaseSafe runs. The seven auxiliary native tests
pass. The separate `check check-wasm` run exits zero with 568/568
steps and 240/240 tests passing. The exact-source identity check
after integration covers the source, build, and tool trees.

## Method and replay

Each paired timing uses frozen Silesia L3/L19 frames, warmed retained
workspaces, real Source/sink calls with 64 KiB caps, and one logical
CPU on an i7-10700K. The Vort probe targets `x86_64-linux-gnu` and
`skylake+pku+sgx` using Zig 0.16.0 ReleaseFast. The pinned libzstd
1.6.0 references revision `01b7154f1172432f8abe9b3bb9909e14a1176b7d`,
GCC 11.4.0 and `-O3 -DNDEBUG -march=skylake`. The reports carry
retained bytes, whole-child peak RSS, file hashes, exact build and
measurement commands, and per-case compressed sizes. The paired
intervals condition on the frozen rows and sampled outer processes.

Run from a checkout with the recorded `tools/decode` helpers.

```sh
epoch=docs/performance/decode/zstd-source-contiguous-match-20261213
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay-all.sh"
python3 "$copy/combine.py" | cmp - "$epoch/aggregate.json"
```
