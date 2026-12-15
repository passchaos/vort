# Zstd caller-buffer baseline against default ASM, December 15

The complete 144-row matrix measures Vort at **82.82%** of default
ASM-enabled libzstd 1.6.0 throughput on the recorded development host.
Cold decoding reaches **81.76%** and retained-context decoding **83.91%**.
This package establishes a matched reference baseline; no production
optimization is adopted and the industry-best decoder objective remains active.

| Lifecycle | Rows | Vort GM MiB/s | libzstd GM MiB/s | Vort / libzstd GM | Conditional throughput CI95 |
| --- | ---: | ---: | ---: | ---: | --- |
| All | 144 | 1,197.97 | 1,446.40 | 0.828242 | [0.827410, 0.829166] |
| Cold | 72 | 1,182.16 | 1,445.95 | 0.817561 | [0.816621, 0.818934] |
| Prepared | 72 | 1,214.00 | 1,446.85 | 0.839062 | [0.837519, 0.840328] |

All 144 selected-row point estimates are below the reference in this
campaign. The strongest is `xml` 64 KiB L19 prepared at 0.949854x.
Matching the overall reference GM requires about 20.74% Vort speedup
relative to its measured baseline.

Each row contributes equally. Rates use decoded bytes and the selected
child's batch median time. The GM of median-time ratios and the paired
log-bootstrap center are separate statistics. The bootstrap resamples
within each fixed row and AB/BA order, uses 2,000 resamples and seeds
`0x20261215 + {0,1,2}` for all/cold/prepared, and inverts the time interval
endpoints to obtain throughput intervals. Its uncertainty conditions on
the recorded rows and selected children; it excludes host-to-host or
child-selection uncertainty.

## Source, reference and lifecycle

The manifest records main `e782f348c2c7344c2b3adf8b923954e42e55ee4d`, with
production source identical to epoch
`8e9f46beab8d882ebae7aa49990653bcabe65f70`. All 3,314 source/tools/build
fingerprints are frozen. The unmodified probe SHA256 is
`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`.

The reference comes from upstream revision
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`, built with upstream Make,
`ZSTD_NO_ASM=0`, GCC 11.4.0, `-O3 -DNDEBUG -march=skylake -fPIC`,
legacy disabled and the default runtime dispatcher. Its library SHA256 is
`8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b`
and BuildID is `8024fa7600a46cb0828b945b686d039db29233d1`.
The [reference preparation](../zstd-parser-proven-fse-20261215/asm-reference-preparation/)
retains the build and static dispatch proof.

Both implementations decode the same compressed wire into caller buffers.
Cold timing uses `decodeFrameInto` and `ZSTD_decompress`; prepared timing
uses `NativeFrameDecoder.decodeIntoSlice` and `ZSTD_decompressDCtx`, with
retained contexts primed before sampling. The original 72 wires are borrowed
without recompression: 12 Silesia files, each at 64 KiB, 1 MiB and full size,
producer levels 3 and 19, with both lifecycles. The frozen manifest records
every decoded/compressed size, checksum, path and producer identity.

Vort uses Zig 0.16.0 LLVM ReleaseFast, `x86_64-linux-gnu`,
`skylake+pku+sgx`. The host is an i7-10700K with Linux 6.8.0-79,
`intel_pstate`, the recorded `powersave` governor and turbo enabled.
Each codec runs on one thread. No builds run during the serial campaign;
analysis uses CPU 0. These are development-host observations and do not
establish dedicated-host acceptance or general performance leadership.

## Complete sampling and preserved qualification failures

Every window runs three fresh isolated children. Each child retains two
warmup pairs and six interleaved measured AB/BA pairs, with 100/20/1
decodes per side for 64 KiB/1 MiB/full. It verifies output length on every
iteration and full decoded bytes, guards and unchanged inputs per batch.
The window selects the child with the lowest combined measured Vort and
reference time. It does not select by ratio or RSS.

Windows try the fixed CPU order `11,2,13,4,6`, whose siblings are
`3,10,5,12,14`. Qualification uses original eight-field sibling tick
intervals and busy fraction at most 0.01, stopping at the first qualified
CPU. All accepted and rejected windows and all children remain in raw.

The first epoch attempted every row, qualified 141, and exited **2** with
204 windows and 612 children. The three missing rows were
`mr/full/L3/cold`, `mr/full/L19/cold` and `nci/1MiB/L19/prepared`;
each exhausted the five CPU attempts because of SMT activity. There were
no codec failures. Its ten `first-pass/` snapshots and original `run.exit`
remain unchanged.

One plan was frozen before a completion epoch. It permitted only those
three missing rows, retaining the original algorithm, thresholds and
CPU order. All three qualified on CPU 11 in one new window each, and the
completion runner exited **0**. The final union has **144 qualified rows,
207 windows, 621 children and 63 rejected SMT windows**. All 141 original
qualified selections remain unchanged. No further sampling or retries
are performed. The archive includes both original and completion commands,
stdout/stderr, terminal receipts, selections and preservation records.

RSS measures the whole isolated child, including both codecs, shared
libraries, validation and buffers. It cannot attribute peak memory to
one codec.

## Weak paths and the next bounded investigation

The weakest cold row is `nci` 64 KiB L19 at **0.631104x**. Its 65,536 decoded
bytes occupy 3,884 compressed bytes, with batch medians of 2,229,640 ns
for Vort and 1,407,134 ns for the reference across 100 decodes on CPU 11.
The weakest prepared row is full `sao` L3 at **0.658947x**: 7,251,944
decoded bytes, 5,527,504 compressed bytes, and one-decode medians of
10,417,601.5 ns and 6,864,651 ns on CPU 13. The original weak-row records
preserve additional dimensions and times.

A separate fixed full-SAO L3 runtime sample observes 1,967 library samples
in `HUF_decompress4X1_usingDTable_internal_fast_asm_loop`, out of 5,525
library and 14,125 all-DSO samples. Its command, report, decoded sample
stream and original perf data are preserved. This proves ASM X1 execution
for that recorded draw. It does not infer dispatch across all 144 rows or
assign causal throughput gains to sample periods.

The recorded next hypothesis is **unimplemented**: a whole-five ASM control
owning the original four independent input guards, twenty count-high
lookups/stores, refill and backedge. It retains original five/eight
checkpoints, store/refill order, final Reader publication, complete error
backing, portable/Source/X2 behavior and the four independent stream bounds.
It does not reuse the reference's global input lower bound.

Its predeclared codegen limits remain five/eight loop stack references
at most 11/17, complete operation at most 75, conditional branches at most
21, five-loop output-base stack loads at most one and no batch-loop calls.
The scope includes initialization, prologues, driver, guards, refill,
handoff and publication; failure means `REJECT_NO_TIMING`.
Any subsequent performance adoption still requires the full 144 rows,
whole and target GM at least 1.03 with CI excluding parity, both SAO
cold/retained rows at least 1.20, and every row at least 0.98.

Earlier CMake reference measurements explicitly disabled ASM. The old
fast-C and this default-ASM campaign have distinct library identities and
samples. Dividing their ratios does not establish an incremental Vort gain.

## Independent replay

`raw.tar.xz` contains 3,357 members, including 3,356 indexed producer files,
with 16,528,310 uncompressed bytes. Its SHA256 is
`2dd92ab4da0bc3bc7e1ed58ca8e83576bcd99e26f135284f7fe6305b020804d4`.
`preservation.json` binds every indexed member. Packing verifies all 110
protected input/probe/library files and source fingerprints, then checks
that every producer file retains its original hash after archiving.
No ELF, object, shared library or cache is bundled.

The package-local replay needs only Python and the archive bytes. It checks
the manifest, source/reference identities, all children and original
commands, CPU ticks, first-qualified selection, both epochs, preserved
first-pass bytes, medians, bootstrap statistics and fixed-SAO runtime
scope. It performs no build, probe execution or new measurement.

```sh
cd docs/performance/decode/zstd-default-asm-baseline-20261215
sha256sum -c SHA256SUMS
python3 -I -B replay.py --check replay-result.json
python3 -I -B replay.py --negative-tests --check negative-replay-result.json
```

The published results and independent CLI receipts are recorded in
`replay-result.json`, `negative-tests.json`, `negative-replay-result.json`
and `independent-verification.json`. `verification.json` summarizes the
publication checks. `pack.py` documents the original producer packing
procedure and depends on its preserved local producer paths; offline replay
does not depend on those paths or the original working tree.
