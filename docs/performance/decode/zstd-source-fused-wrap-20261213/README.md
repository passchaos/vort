# Zstd Source fused wrapped-history block experiment

The candidate dispatches an independent compressed-block executor when
the caller explicitly offers immutable source bytes and the frame is
already using the wrapped history arena. It parses metadata from the
immutable backing, decodes the four Huffman streams together into the
existing literal page, and reads the sequence stream directly from the
compressed slice. The sequence loop consumes contiguous literals,
uses exact fixed-width copies for short literal runs, and appends
matches at an absolute history position. The previous-run suffix is
available through the existing wrap handler. Completed output uses the
existing checksum, history lease, and sink acknowledgement path.

The format census covers 4,954 eligible blocks among 6,801 blocks
in the 20 wrap-admitted files. They account for 367,802,597 of
398,500,542 output bytes, or 92.30%. Eligibility requires four Huffman
streams, nonzero sequence count, available non-RLE FSE tables, and
decoded literals that fit the existing 64 KiB page. These are wire
and capacity counts. Runtime checking can still decline a trial.
[Production wrapping loop](../zstd-source-contiguous-match-20261213/README.md#wrapped-history-sequence-loop)

## Matched wrapped throughput

| Test | Cases | Production Vort MiB/s | Fused Vort MiB/s | Fused / production |
| --- | ---: | ---: | ---: | ---: |
| Wrapped history, resident candidate | 20 | 514.56 | 595.84 | 1.15795x [1.15350, 1.16213] |

Both Vort builds use the same history capacity, window and two
maximum blocks, the same staging and entropy pages, and 64 KiB I/O
caps. Production is `f73eda4`; the timed production probe rebuild
from `f44d8d8` is bound in the manifest. The candidate receives
explicit immutable input and selects the fused path on eligible
blocks. The estimate covers both changes. All 20 rows improve.
The weakest is full-file `dickens` L19 at 1.03488x. CPU 14 with
sibling 6 supplies four qualified batches and six discarded windows.

For the 20 files, reported read requests drop from **373,356 to
69,081** and physical read bytes from **109,650,703 to 17,721,401**.
The 9,366 writes and their total bytes match. These are memory-backed
callback measurements.

## Equal input availability against libzstd

On the same 20 full-file wires, both implementations get
immutable input. Vort gets the full backing and libzstd receives
direct 64 KiB input windows. Output is delivered through the same
64 KiB sink cap. In this comparison Vort reaches **599.92 MiB/s**
and libzstd 1.6.0 reaches **1,153.17 MiB/s**, or **52.02%** of the
reference. Full-file `x-ray` L3 is lowest at 40.78% and
`nci` L19 is highest at 65.29%. The four batches qualify on the
first attempts on CPU 13 with sibling 5. The libzstd adapter
reports zero read callbacks. The Source callback remains available
for framing and for blocks handled by the existing executor.
[Per-row estimates](aggregate.json)

All timings use frozen Silesia L3/L19 wires, retained workspaces
and one thread on an i7-10700K. Vort uses Zig 0.16.0 ReleaseFast
for `x86_64-linux-gnu` with `skylake+pku+sgx`. The pinned libzstd
1.6.0 build uses GCC 11.4.0 with `-O3 -DNDEBUG -march=skylake` at
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`. Qualification limits
SMT sibling activity to 1%. Manifests and row records include the
wire sizes, hashes, CPU assignments, and exact commands. The probe
reports retained workspace bytes. Child RSS covers the benchmark
process, including its input and guarded comparison output buffers.

## Remaining gap

The coverage limit explains part of the wide spread across files.
In full-file `x-ray` L3, 53 of 66 blocks have more than 64 KiB of
decoded literals and therefore use the existing executor. These
blocks account for 6,946,816 of 8,474,240 output bytes. A separate
cycle profile of the measured executable has its largest self
weights in the ordinary literal-stream copy and wrapped compressed
block loop. The libzstd side includes samples in its four-stream
X2 Huffman C loop.

In `nci` full L19 all 256 blocks meet the wire and capacity
conditions. Its Vort decode makes 259 input callbacks totaling
778 bytes. The fused sequence loop is a leading sampled symbol
and throughput still reaches only 65.29% of libzstd. The loop
bounds the literal and output spans per sequence, dispatches
short literal copies by length, and delegates matches outside the
current contiguous prefix. libzstd uses a fixed 16-byte literal
copy and wide match copies when the proven end margins allow them.
The output-end and external-history cases have dedicated handlers.
[libzstd sequence executor](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress_block.c#L1009-L1104)
[libzstd Huffman dispatcher](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/huf_decompress.c#L1711-L1769)

The two profiles use `perf record` with `cycles:u` at 1,999 Hz
on CPU 13. They contain both implementations, output callbacks,
and the benchmark's setup and verification work. Shared copy
symbols aggregate samples across those phases. The profiles are
separate from the qualified timing campaign. In an earlier
resident prototype with staged output, four paired hardware-counter
rows retired 2.01–2.44 times as many instructions per output byte
and used 2.08–2.70 times as many cycles. Separate per-side counters
for the current candidate would quantify the remaining instruction
gap more directly. The next comparisons can isolate the literal
workspace limit on `x-ray` and the cost of the sequence loop on
`nci`.
[Earlier hardware-counter results](../zstd-source-sequence-page-bounds-20261213/README.md#per-side-hardware-counters)

## Ordinary callback controls

The existing staged, linear and wrapped callback executors retain
their instruction counts and text section sizes in the probe. The
new resident path has its own section. Whole-binary addresses and
parts of the generated instructions still change.

| Ordinary Source lane | Cases | Candidate / production | Lowest |
| --- | ---: | ---: | ---: |
| Full file | 24 | 0.99617x [0.99255, 0.99998] | 0.96423x |
| 1 MiB | 24 | 1.00497x [1.00219, 1.00768] | 0.97916x |
| 64 KiB | 24 | 0.99929x [0.99720, 1.00136] | 0.97424x |

The complete control campaign on CPU 15 retains six discarded
attempts. All callback and workspace totals match. Eight initial
estimates fall below 0.98x.

The eight rows were rerun on CPU 10 with sibling 2. Each row has
four AB and four BA outer trials. All eight windows qualified on
the first attempt, and all pooled point estimates reached 0.98x.

| Retry condition | Initial | Repeat | Paired 95% interval |
| --- | ---: | ---: | ---: |
| `reymont` 1 MiB L3 | 0.97928x | 0.99682x | [0.98894, 1.00390] |
| `webster` 1 MiB L3 | 0.97916x | 1.00672x | [1.00301, 1.01076] |
| `dickens` 64 KiB L3 | 0.97424x | 1.00277x | [0.99979, 1.00561] |
| `dickens` full L3 | 0.97628x | 0.99404x | [0.98651, 1.00139] |
| `nci` full L19 | 0.97720x | 0.98838x | [0.97814, 0.99879] |
| `nci` full L3 | 0.96423x | 0.99763x | [0.98981, 1.00555] |
| `ooffice` full L19 | 0.96806x | 1.00870x | [0.99841, 1.02015] |
| `osdb` full L3 | 0.97984x | 0.99382x | [0.97973, 1.00615] |

The intervals for `nci` full L19 and `osdb` full L3 include the
floor. The AB subset for `nci` full L19 was 0.97534x. The complete
matrix and independent repeats are retained with their trial orders.
[Exact estimates and wire hashes](aggregate.json)

## Validation and disposition

The fused contract build passed 14/14 tests. The native, i386,
and WASI history-workspace gates passed 54/54 build steps and 522/522
tests. The default libzstd Source sink differential passed 11/11
build steps on the existing callback paths. The targeted suite and
the frozen-wire comparisons exercise the new executor, including
wrapped output, exact and one-byte-short literal pages, callback and
sink retry, and a late Huffman error paired with an earlier sequence
callback failure. The benchmark checks complete output and guards
after every measured batch.

The candidate remains an experiment. A trial can write into an
uncommitted history reservation before it declines to the existing
executor. The current error-precedence fixture declines before
those writes and leaves the late-write case unverified. Production
adoption also needs a review of the immutable backing alias contract,
A/B controls with opt-in wrapping and linear output on ordinary
callbacks, and the repository-wide candidate gate.

## Replay

The archive contains the measured patch, build command and identity
record, the block census, raw sample ledgers including rejected
attempts, the two process-level profiles, and the validation logs.
Replay rebuilds the statistics from those records using the checked-in
benchmark helpers. Run it from the root of a Vort checkout.

```sh
vort_epoch=docs/performance/decode/zstd-source-fused-wrap-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay-all.sh"
cmp "$vort_copy/aggregate.json" "$vort_epoch/aggregate.json"
```

The measured source is the recorded patch on `406b005`. Run
`git apply --check "$vort_copy/candidate-source.patch"` from a
clean worktree at that revision to check the overlay. The archived
`*-command.json` files contain the original timing invocations.
Live timing also requires the frozen corpus and pinned libzstd
named in the manifests.
