# Two-window confirmation for outlined Zstd Medium

The outlined candidate meets the declared target and aggregate control
thresholds. It improves NCI 64 KiB L19 by **20.34%** cold and **22.41%**
prepared. The complete 144-row GM is **1.002486x** production with a
conditional 95% interval of **[1.001742, 1.003262]**. The candidate is
eligible for production verification. This package changes only the
benchmark record.

| NCI 64 KiB L19 | Candidate / production | Production / libzstd | Candidate / libzstd |
| --- | ---: | ---: | ---: |
| Cold | 1.203449 | 0.636914 | 0.768279 |
| Prepared | 1.224065 | 0.745877 | 0.924404 |

Target GM is **1.213713x**, conditional 95% interval
**[1.211598, 1.215491]**. All 142 aggregate controls reach 0.98x.
Dickens 64 KiB L3 prepared is the lowest at **0.980436x**. Thirteen
controls have one selected window below 0.98x. The lowest such
window, NCI 1 MiB L3 cold on CPU2, is 0.965252x. Its two-window
aggregate is 0.991384x. The raw result records all thirteen.

All four controls below the floor in the preceding full matrix
reach it in the independent repeat.

| Condition | First matrix | Pass 1 | Pass 2 | Two-window GM |
| --- | ---: | ---: | ---: | ---: |
| MR full L19 cold | 0.979534 | 0.994811 | 0.997755 | 0.996282 |
| NCI 64 KiB L3 cold | 0.968231 | 0.994001 | 0.981410 | 0.987686 |
| Webster 64 KiB L3 prepared | 0.978323 | 1.010545 | 0.992315 | 1.001389 |
| X-ray full L3 prepared | 0.977942 | 1.012586 | 0.991519 | 1.001997 |

The first matrix stays recorded with its original result. This
campaign retains 429 attempted windows and 2,574 children, including
141 windows rejected by the SMT rule. All 144 rows have two selected
windows on distinct physical cores, for 288 qualifying windows.

## Throughput against libzstd 1.6.0

| Scope | Rows | Production / libzstd | Candidate / libzstd |
| --- | ---: | ---: | ---: |
| Complete matrix | 144 | 82.8203% | 83.0252% |
| Cold | 72 | 81.6932% | 81.9699% |
| Prepared | 72 | 83.9630% | 84.0941% |
| 64 KiB | 48 | 85.4700% | 85.9893% |
| 1 MiB | 48 | 81.2793% | 81.3361% |
| Full file | 48 | 81.7742% | 81.8281% |

The production baseline needs **20.74% more throughput** to reach
parity on the complete matrix. Libzstd leads on all 144 rows for both
Vort images. SAO full L3 remains the candidate's largest gap at
65.46% cold and 64.60% prepared. Production Mozilla 1 MiB L3 reaches
71.56% cold and 71.27% prepared.

## Matched measurement

This repeats the outlined candidate comparison on the original 72 Silesia
wires. The matrix covers 12 files, three sizes (64 KiB, 1 MiB, full file),
two encoding levels (3 and 19) and two public API lifecycles. Cold pairs
`decodeFrameInto` with `ZSTD_decompress`. Prepared pairs the retained
`NativeFrameDecoder.decodeIntoSlice` with `ZSTD_decompressDCtx` on a
retained DCtx. Both implementations write to caller-owned guarded buffers.
Every batch validates the decoded size, bytes, destination guards and
unchanged input. The fixture manifest and individual receipts record
compressed and plaintext sizes and SHA256s. This development-host
comparison measures whole-buffer wall time. Allocation and RSS are
outside its scope.

Each window alternates three fresh children per role. A child measures
two warmup pairs and six recorded native/reference pairs, alternating
which implementation runs first. The child with the smallest combined
Vort and libzstd elapsed time is selected independently for each role.
An attempted window qualifies at at most 1% SMT-sibling activity. Both
passes use CPU order 11, 2, 13, 4, 6 and select the first qualifier.
The second pass reverses row order and the starting role, and excludes
the first selected physical core and its sibling for that row. Each
pass has one additional attempt epoch for rows without a qualifier.
Every qualified window contributes regardless of its measured ratio.

Each row aggregates its two selected window ratios by geometric mean.
Overall and lifecycle summaries weight rows equally. Conditional 95%
intervals resample paired log times 2,000 times within the selected
windows and children using seed `0x20261216`. The two NCI L19 targets
each require at least 1.20x, target GM at least 1.03x with an interval
excluding parity, and every aggregate control must reach 0.98x.

## Identity and offline replay

The two Vort executable files are byte-identical to those from the
[first complete campaign](../zstd-medium-packed-short-copy-20261216/README.md#current-source-confirmation).
They come from clean production base `69b3e03030ac01a2f72dcee434d0bc237a897561`
and its outlined candidate overlay. The comparison uses Zig 0.16.0
ReleaseFast, `x86_64-linux-gnu` with `skylake+pku+sgx`, Intel Core
i7-10700K and one codec thread. This run reuses the earlier builds and
144-condition public tests. It verifies the candidate source inventory,
ELF identity, pinned dynamic library and fixture hashes before and after
timing. The recorded build-input diff from the base to main at launch
contains only `src/lz4/fast_parser.zig`.

| Role | SHA256 |
| --- | --- |
| Production | `46425d05842e26cbfb416d9d58fcf8e2f933767e0bf9af3f2e51c5d43c64ac5f` |
| Outlined candidate | `562f0cab36852ae74dbfd1e664fbf3e3553dc61c73eca78c9455aa6b279be86e` |
| libzstd 1.6.0, default ASM | `8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b` |

The raw archive includes the original launch terminal receipts, frozen
plan, source and fixture inventories, three ELF images, prior selection
and every accepted or rejected timing window. Offline replay extracts
the archive to a fresh directory and verifies its member inventory and
hashes. It then verifies the child commands and stdout hashes, checks
the raw report contracts, and reconstructs each timing window, child
selection, qualifier, interval and decision. Fixture identities use the
frozen manifest and reports in replay. The fixture payloads remain in
the corpus and are hash-checked during a live run.

```sh
sha256sum -c SHA256SUMS
taskset -c 0 python3 -B archive.py replay . --scratch /dev/shm
```
