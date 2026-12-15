# SAO short-match source loads after inline literal copy

Guarded early loading reaches **0.981402x** the measured inline copy on
four targets, with a conditional 95% interval of **[0.979595, 0.984974]**.
The candidate falls short of both SAO repair thresholds and remains
experimental. Precise loads explain where early access is legal and the
paired screen measures the cost of adding that schedule.

## Cycle samples on the measured binaries

The [fixed 16-byte inline copy](../zstd-short-copy-layout-20261216/README.md)
and its exact production control were profiled on the original SAO full
L3 wire. Both roles qualify together on CPU11 for both public lifecycles.
Each process records 100 decodes per batch, two warmup pairs and six
measured pairs with the pinned default-ASM libzstd 1.6.0 reference.
Whole-process `cycles:u` samples use 997 Hz and LBR. Separate DSO totals
preserve codec, harness and reference work. The table uses only self
periods of sized Vort symbols beginning with `zstd.`.

| Sampled self symbol | Current cold | Current prepared | Inline cold | Inline prepared |
| --- | ---: | ---: | ---: | ---: |
| Four-stream Huffman reservoir | 30.01% | 30.17% | 33.85% | 35.69% |
| Wide sequence executor | 23.55% | 23.48% | 26.26% | 25.41% |
| Dense sequence executor | 11.22% | 11.24% | 12.97% | 12.72% |
| Checked Generic sequence reader | 16.74% | 17.01% | 0.19% | 0.15% |
| Generic split executor | 3.41% | 3.29% | 8.81% bulk owner | 8.34% bulk owner |

The four processes yield 53,754 samples. The 53,611 samples inside either
exact Vort or reference DSO map through preceding executable MMAP2
records and ELF PT_LOAD offsets. The replay checks Vort IPs against
linked instruction starts and instruction bytes, and saves the original
inline DWARF stack for each address. A separate reference bucket holds
zero-sized functions and PLT addresses. The percentages describe each
symbol's own samples, with its callees counted at their sampled IPs.

Wide short-match loads/stores are at `0x12b8e03/0x12b8e09` and Dense
at `0x12b9cb4/0x12b9cba` in the measured inline ELF. The two stores
alone carry 5.35% and 5.03% of Zstd symbol periods. The cycle event can
skid from a load to a dependent store. The following capture uses
precise retired-load IPs to assess the source operand directly.

## Precise retirement and legal early reads

Two further inline profiles use `cpu/mem-loads,ldlat=30/uP` at 499 Hz
with data addresses, weight and interrupt-time registers. The original
probe and reference still verify full output and guards. Both draws
qualify on CPU11. No records are lost. In the cold draw, one 0.396 ms
startup throttle interval finishes before the first target load sample.
The prepared draw has zero throttle records. This user-mode epoch
supersedes a local setup run that included kernel sampling.

Let `C` be the old output cursor, `L` the literal length and `D` the
resolved match offset. The whole 16-byte load ends at or before `C`
exactly when `D >= L + 16`. The existing executor admission also proves
that the source starts within the current frame. In each accepted
precise record the reported data address equals the saved output base
plus the source index. The literal length comes from the difference
between the old literal destination pointer and the match destination.
The Wide register supplies an independent check of that length.

| Public API | Exact Wide and Dense short loads | Source entirely in prior output | With prior source and L > 16 | L3 hits |
| --- | ---: | ---: | ---: | ---: |
| SAO cold | 955 | 948 (99.27%) | 296 | 622 |
| SAO prepared | 987 | 978 (99.09%) | 309 | 653 |

These counts concern latency-filtered observations at two instruction
addresses. They establish geometry for the sampled loads. Dynamic branch
frequency and the amount of latency reusable by a new schedule need
separate evidence.

## Guarded early-load implementation

The candidate keeps the existing admission, then brings forward the
16-byte source load when the match length is at most 16 and the source
ends at or before the old cursor. It writes literals before the match
store. A source touching the current literal range uses the original
literal-first load. Long matches retain the original forward copier.
The differential adds 54 cases across literal lengths 0, 1, 15, 16,
17 and 33, surrounding the `D = L + 16` boundary and keeping the whole
backing as the oracle.

The measured executable loads history at `0x12b8dfd` and `0x12b9d97`.
On the short-literal arms it stores literals at `0x12b8e12` and
`0x12b9dac`, then joins to the match stores at `0x12b8e42` and
`0x12b9dd9`. Wide grows from 2,083 to 2,283 bytes and Dense grows
from 2,084 to 2,324 bytes. The guarded path and join add control flow.
Both focused ReleaseSafe tests and the ReleaseFast probe passed.
All 144 frozen public byte, size, guard and input checks passed.

## Matched end-to-end screen

| Frozen condition | Preload / production | Inline / production | Preload / inline |
| --- | ---: | ---: | ---: |
| SAO full L3 cold | 1.145784 | 1.158829 | 0.988743 |
| SAO full L3 prepared | 1.135073 | 1.156287 | 0.981654 |
| Dickens 1 MiB L3 prepared | 0.974085 | 1.000144 | 0.973945 |
| Mozilla full L3 prepared | 0.996805 | 1.015776 | 0.981324 |
| NCI 64 KiB L19 cold | 1.003058 | 0.997383 | 1.005690 |
| X-ray 64 KiB L3 prepared | 0.999718 | 0.988908 | 1.010932 |
| XML 64 KiB L19 cold | 0.996600 | 0.987185 | 1.009538 |

All seven rows qualify across 15 windows and 810 children. The archive
keeps all eight rejected SMT windows. Six three-role permutations use
three independent children per role and two warmup plus six measured
native/reference pairs per child. Each permutation selects the child
with minimum combined time. Each row takes the first window at or below
1% sibling activity in CPU order 11, 2, 13, 4, 6. The 2,000-resample
interval conditions on the observed windows and selected children.

Preload/production target GM is 1.060067x, conditional 95% interval
[1.057677, 1.063706]. All designated controls meet 0.98x, while the Dickens
target drops to 0.974085x and both SAO rows miss 1.20x. The early-loading
layout stays out of the full144 throughput screen and full-library
acceptance gate. SAO throughput is 0.755700x/0.747371x libzstd in the
two selected windows.

## Whole decode-batch counters

| Preload versus inline | Instructions per byte | Branches per byte | Cycles per byte |
| --- | ---: | ---: | ---: |
| SAO cold | +1.01% | +2.05–2.06% | +0.31–1.04% |
| SAO prepared | +1.01% | +2.05–2.06% | +0.99–1.35% |
| Dickens prepared | +2.26% | +5.84% | +2.35–2.91% |
| X-ray prepared | +0.66% | +2.12–2.13% | −1.23% to −0.27% |

Each range spans two qualified cores in a separate opening-thread PMU
pass. All event groups have equal enabled and running time. Twelve
windows retain the three probes, including four SMT rejections. The
counts show more executed instructions and branches for every row and
more cycles on both SAO lifecycles and Dickens. The code and counters
leave the cost of individual branches unresolved.

On the inline comparator, the four-stream reservoir's refill source
lines carry 8.69% and 9.27% of all Zstd symbol self periods. Measure
refill frequency and useful bits per load on the original width-9/10
streams before changing the Huffman batch schedule. This provides a
larger remaining work item than another identical copy reorder.

## Identity and offline replay

The archive binds the production ELF `cca50e52…`, inline ELF
`e414fe33…`, preload ELF `e27af18e…`, pinned default-ASM reference
`8e36d14e…` and the original frozen Silesia manifest. The candidate
starts at `513862e4428e198080c80b4b8645c3edf245ecc6` with the exact inline
candidate overlay. The two changed overlay files are the copier and
its differential test. All probes use Zig 0.16.0 ReleaseFast,
x86_64-linux-gnu skylake+pku+sgx, i7-10700K and one codec thread.
Tool commands, failure receipts, exact assembly, full ELF images
and original raw profiles are preserved.

```sh
sha256sum -c SHA256SUMS
tmp=$(mktemp -d)
tar -xf raw.tar.xz -C "$tmp"
taskset -c 0 python3 -B "$tmp/verify.py"
```
