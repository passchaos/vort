# Physical input fields in the prepared Zstd Medium decoder

The physical-word variant reaches **0.873400x** original packed NCI
target throughput, with conditional 95% interval **[0.872655, 0.875139]**.
The original packed probe reaches **1.183021x** frozen production in
the same windows. The physical-word variant remains experimental.

## Candidate and contract

The [NCI cycle profile](../zstd-huf-bit-cursors-20261216/README.md)
attributes 75.94% of production Zstd symbol self periods to Medium.
Field reads and FSE indexing contribute 21.55% of the same denominator.
The [original packed Medium](../zstd-medium-packed-symbol-pilot-20261215/README.md)
already gives a stronger baseline for that executor. The trial changes
its field extraction in one place and keeps the rest of its prepared
path, table layout and copy implementation.

The grouped read takes the same eight input bytes at the same
alignment. It leaves those bytes in their physical positions,
initializes an in-word cursor from the padding and reads each field
by decrementing the cursor and masking. A zero-width field masks
to zero even when the initial cursor is 64. The shared transition
helper uses the same order and field widths. The 56-bit group check
and the 64-bit physical-input check still run before the loan.
Packed commits the same total bit count before the offset resolver
and copies. The original ungrouped reader, tail, retained state and
error order still apply.

The source index matches 3,316 unchanged entries out of the 3,317-entry
packed snapshot. The prepared executor is the one changed entry. The
physical-word module adds the extraction and its differential test.
The test enumerates all eight input address alignments, remaining bit
positions and first widths 0–32, with zero-width fields and a full
56-bit group. It checks both the existing destructive group and
the ordinary bit reader. The packed real and error tests pass
15/15 in ReleaseSafe, and the named field comparison passes 1/1
as a standalone module test. The probe builds with 11/11 steps and all 144
frozen public byte, length, input and guard conditions pass.
GDB counts one new Medium-kernel call per NCI cold or prepared
decode. SAO cold and XML cold have zero calls.

## Emitted code

| Whole packed kernel | Bytes | Instructions | Conditional jumps | Explicit stack references | SHLX | SHRX | BZHI |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Original | 2,920 | 680 | 63 | 142 | 4 | 6 | 3 |
| Physical input | 2,855 | 680 | 57 | 140 | 0 | 6 | 7 |

Both kernels start at the same linked address. The emission shows
the expected removal of the alignment shift and destructive
shifts. The physical candidate emits SHRX and BZHI for each of
the extra-field and joined-transition reads. The original
zero-width branches let the packed path skip some of that work.
These counts describe the two complete emitted functions.

## Matched throughput

| Frozen case | Physical / production | Packed / production | Physical / packed | Physical / libzstd |
| --- | ---: | ---: | ---: | ---: |
| NCI 64 KiB L19 cold | 1.033962 | 1.179861 | 0.876342 | 0.656334 |
| NCI 64 KiB L19 prepared | 1.032540 | 1.186190 | 0.870468 | 0.765802 |
| SAO full L3 cold | 1.003380 | 0.998989 | 1.004396 | 0.653122 |
| SAO full L3 prepared | 1.008718 | 1.013139 | 0.995636 | 0.654911 |
| Dickens 1 MiB L3 prepared | 1.003292 | 1.007368 | 0.995954 | 0.856338 |
| Mozilla full L3 prepared | 1.001682 | 1.001780 | 0.999902 | 0.792526 |
| X-ray 64 KiB L3 prepared | 0.998609 | 0.997032 | 1.001582 | 0.889185 |
| XML 64 KiB L19 cold | 0.994633 | 0.997415 | 0.997210 | 0.783684 |

All eight rows qualify across eleven windows and 594 children. Three
XML windows fail the 1% SMT sibling cap and remain archived. Each
window runs six three-role permutations, three fresh children per role,
and two warmups plus six measured pairs per child. Minimum combined
Vort/reference time selects the child for each role and permutation.
CPU order is 11, 2, 13, 4, 6. Intervals use 2,000 resamples conditional
on the observed windows and child selections. Physical/production
target GM is 1.033251x with interval [1.032152, 1.034999]. Both NCI
rows stay below the 1.20x repair criterion.

## Dynamic work in the NCI loop

The independent decode-batch counters compare production, packed and
physical probes. Ten windows include four SMT rejections. Two cores
qualify per condition and every selected counter group reports equal
enabled and running time. The table gives physical/packed deltas per
output byte.

| Frozen condition | Instructions | Retired branches | Cycles |
| --- | ---: | ---: | ---: |
| NCI cold | +3.14% | −3.10% | +14.43% to +14.89% |
| NCI prepared | +3.62% | −3.49% | +14.64% to +16.11% |
| SAO prepared | within 0.01% | within 0.01% | −0.14% to −0.06% |

A GDB census measures zero-width fields on the original packed NCI
cold wire. It stops once at the first field-width test for each grouped
record and reads the three live width registers before control splits.
The address and the tests of those same operands are checked against
the executable. The counts below are per decoded frame.

| Extra field | Zero bits | Grouped sequences | Share |
| --- | ---: | ---: | ---: |
| OF | 626 | 1,339 | 46.75% |
| ML | 700 | 1,339 | 52.28% |
| LL | 1,318 | 1,339 | 98.43% |

The original kernel skips extraction on **2,644 of 4,017** grouped
extra fields. The first census put a breakpoint on each field's visible
test. LLVM sends earlier zero-width paths to other copies of later
tests, so those three denominators differ. The archive preserves the
first receipts and the corrected common-entry count. These data show
how much work the original branches skip. The total cycle difference
also includes the change to the cursor and its dependency chain.

Keep the original packed zero-width skips in the next comparison.
The [Medium-only short-copy trial](../zstd-native-short-wildcopy-20261214/medium/README.md)
measured 1.01734x and 1.01883x on NCI with ordered 17–48 byte match
copies. A direct packed/combined comparison can measure how those
copies interact with the prepared packed kernel.

## Identity and replay

The candidate probe SHA256 is
`1bd49c504ee7ddaca37b1bd379c8ecb360efd1a2dc06ceaae48c71733444c0c9`.
The original packed executable is `d6a3e2c8…`, built from the source
snapshot at `1c0625b`. The candidate starts from that same snapshot.
The production comparator is the newer frozen `cca50e52…` image.
All use the same fixed input wires and public decode contracts with
the default-ASM libzstd 1.6.0 reference. The compiler is Zig 0.16.0
ReleaseFast, x86_64-linux-gnu skylake+pku+sgx, on a single i7-10700K
codec thread. Replay checks the exact sources, ELF bytes, PMU words,
debugger observations and matched timing receipts.

```sh
sha256sum -c SHA256SUMS
tmp=$(mktemp -d)
tar -xf raw.tar.xz -C "$tmp"
taskset -c 0 python3 -B "$tmp/verify.py"
```
