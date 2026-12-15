# Split Huffman short-copy fallthrough

The fixed 16-byte inline copy reaches **1.082565x** production throughput
across four targets and **1.010318x** the Generic bulk-tail candidate. Both
SAO lifecycles fall short of the **1.20x** repair threshold. The outlined
candidate also falls short and loses throughput against bulk-tail. Both
candidates remain experimental.

## Outlined long-literal candidate

The outlined variant removes the shared-copy prototype's unconditional
jump between the short literal store and match execution. Against the
previous Generic bulk-tail candidate in the same throughput windows,
it is **0.992932x** at four-target geometric mean, with conditional 95%
interval **[0.989161, 0.994838]**. Its X-ray control clears the 0.98 floor
against current production at **0.981950x**. Both SAO rows miss the 1.20x
repair threshold. The variant remains experimental.

| Frozen wire and public lifecycle | Outlined / current | Bulk / current | Outlined / bulk |
| --- | ---: | ---: | ---: |
| SAO full L3 cold | 1.135497 | 1.153563 | 0.984339 |
| SAO full L3 prepared | 1.139192 | 1.151084 | 0.989669 |
| Dickens 1 MiB L3 prepared | 0.997927 | 0.998498 | 0.999429 |
| Mozilla full L3 prepared | 1.003384 | 1.005023 | 0.998369 |
| NCI 64 KiB L19 cold | 0.998573 | 0.998341 | 1.000233 |
| X-ray 64 KiB L3 prepared | 0.981950 | 0.998816 | 0.983114 |
| XML 64 KiB L19 cold | 0.986080 | 0.994316 | 0.991717 |

Outlined/current target GM is 1.066810x with conditional interval
[1.063485, 1.069194]. All seven rows qualify. Ten windows and all
540 children are preserved, including three rejected SMT windows.

## Changed work and code layout

The [shared admission overlay](../zstd-split-copy-proof-20261216/README.md)
remains the source starting point. It had introduced a high-frequency
unconditional jump after the short-literal store. The new helper
keeps that store inline and sends lengths above 16 to an out-of-line
bulk copier with pointer and length arguments. The 16-byte match store
and the original long/overlap match code stay in the executor.
The successful path commits both logical cursors after the padded
stores. The boundary proofs and literal-before-match order are shared
with the original split executors. Failure still enters the original
cold path with untouched backing and cursors. Medium and strict
paths retain their source policy.

The final Wide literal store at `0x12b8e61` leads through two address
instructions to the match-length compare at `0x12b8e6c`. The long
literal branch calls the helper at `0x12b8ed0`. Relative to the earlier
shared-copy executable, the Wide and Dense wildcopy symbols shrink
from 2,264 to 1,994 bytes and from 2,159 to 2,070 bytes, respectively.
The separate helper is 116 bytes.

Debugger counts on the exact measured executable classify return PCs
inside the Wide or Dense wildcopy function. Counts are per decode,
including the usual priming accounting in prepared runs.

| Original condition | Wide helper entries | Dense helper entries |
| --- | ---: | ---: |
| SAO full L3 cold | 60,636 | 30,765 |
| X-ray 64 KiB L3 prepared | 511 | 0 |
| Dickens 1 MiB L3 prepared | 82 | 35 |

Independent opening-thread PMU observations compare the outlined
candidate directly with bulk. Across two eligible cores per SAO
lifecycle, instructions increase by 0.14%, branches by 1.42% and
cycles by 0.59–0.91%. X-ray has one eligible PMU core, CPU13. That
comparison records +0.49% instructions, +3.96% branches and +2.77%
cycles. All exact event groups have equal enabled and running time.
The PMU totals cover the entire decode batch. The debugger counts apply
to the outlined helper alone.

## Inlined long literals and fixed-size short copy

Inlining the long-literal copier removes its call while preserving
short-path fallthrough. In the declaration-only control, LLVM lowered
the short vector copy to six source loads, six destination stores and
additional stack traffic. That executable serves as a codegen control.

Changing the short copy to a fixed 16-byte `@memcpy` restores one
`vmovups` load and one `vmovups` store. The Wide instructions at
`0x12b8dea` through `0x12b8df9` are `vmovups`, `vmovups`, `mov`, `sub`,
`cmp`. The long-literal copier is fully inlined. Both tested variants
retain the shared admission proof, cursor publication and match
execution.

| Frozen wire and public lifecycle | Inline / current | Bulk / current | Inline / bulk | Inline / libzstd |
| --- | ---: | ---: | ---: | ---: |
| SAO full L3 cold | 1.162738 | 1.145607 | 1.014953 | 0.761220 |
| SAO full L3 prepared | 1.163169 | 1.152248 | 1.009477 | 0.762662 |
| Dickens 1 MiB L3 prepared | 1.005700 | 0.999502 | 1.006202 | 0.862735 |
| Mozilla full L3 prepared | 1.009769 | 0.999120 | 1.010659 | 0.801041 |
| NCI 64 KiB L19 cold | 0.996489 | 0.993537 | 1.002971 | 0.636087 |
| X-ray 64 KiB L3 prepared | 0.985696 | 0.993245 | 0.992400 | 0.882410 |
| XML 64 KiB L19 cold | 0.985420 | 0.998677 | 0.986725 | 0.778855 |

All seven conditions qualify. The 13 windows contain 702 children,
including six rejected SMT windows. The four-target conditional 95%
interval is **[1.079764, 1.085280]** against production and
**[1.007382, 1.013564]** against bulk-tail. The corresponding control
GMs are 0.989188x and 0.994009x. The libzstd ratios come from each
role's paired reference timings on the same wire and API lifecycle.

In the independent PMU pass, two cores qualify for each condition.
Relative to bulk-tail, inline retires 1.37% fewer instructions and
0.45% more branches on both SAO lifecycles. Cycles drop 0.78–0.94% cold
and 1.21–1.43% prepared. X-ray retires 1.17–1.18% fewer instructions
and 2.97–2.98% more branches, with 0.70–1.47% more cycles. These are
whole decode-batch deltas. The residual SAO gap warrants profiling
the measured inline ELF before another copy-layout change.

## Validation and reproduction

For each candidate, the shared admission differential, original
Dense/Wide route control and Generic bulk-tail contract each pass
13/13 in ReleaseSafe. Both ReleaseFast probes build with 11/11 steps
and pass 144 frozen wire and API conditions with full output checks,
byte count, input preservation and guards. The full 144-condition
throughput confirmation and full-library acceptance suite are outside
this rejected experiment.

Production and Generic bulk-tail comparators are the previous exact
measured ELFs. The archive proves no tracked decoder source, tool or
build-input differences between `6f58d7db00e111ef3d30c90e026273f27704b60c`
and `513862e4428e198080c80b4b8645c3edf245ecc6`. Both candidates apply
the previous shared-copy overlay at the latter revision and change only
`wildcopy_sequence.zig` relative to the overlay. All timed roles use
i7-10700K, Zig 0.16.0 ReleaseFast, x86_64-linux-gnu skylake+pku+sgx,
one codec thread, the frozen original Silesia wires and the pinned
default-ASM libzstd 1.6.0 reference.

Each window repeats all six three-role permutations, three fresh
children per role and two warmup plus six measured native/reference
pairs per child. Least combined native/reference elapsed time selects
the draw. CPU choices 11,2,13,4,6 qualify in order at no more than 1%
sibling activity. The interval conditions on these windows and draws.

```sh
sha256sum -c SHA256SUMS
tmp=$(mktemp -d)
tar -xf raw.tar.xz -C "$tmp"
taskset -c 0 python3 -B "$tmp/verify.py"
```

The archive replays 23 throughput windows, 1,242 timing child reports
and 288 public correctness receipts. It checks identities, SMT selection,
ratios, intervals, layout, debugger counts and both PMU passes. The
archive includes the exact overlays and executables. The adjacent frozen
manifest identifies the original corpus payloads by checksum.
