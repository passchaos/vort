# Prepared Zstd Medium with ordered short matches

The combination passes the frozen eight-row screen. NCI reaches
**1.202646x** production cold and **1.225168x** prepared, with a target
GM of **1.213855x** and conditional interval **[1.213464, 1.216773]**.
All six controls meet 0.98x. This qualifies the candidate for the
current-source confirmation.

## Change and observed path

The [Medium-only 17–48 byte helper](../zstd-native-short-wildcopy-20261214/medium/README.md)
is applied to the [original packed executor](../zstd-medium-packed-symbol-pilot-20261215/README.md).
Only the latter's admitted matches longer than 16 invoke the new helper.
It uses two ordered 16-byte loads and stores for 17–32 bytes and three
for 33–48. Each load follows its preceding store so that an overlapping
source sees the initialized output prefix. Larger matches use the
original loop. The decoder keeps the caller's existing distance and
rounded-capacity proof, exact logical progress, repeat state order and
cold error and suffix behavior.

The original isolated and chained differential tests pass with the
entire backing and out-of-range guards checked. The 15/15 packed
Medium ReleaseSafe contracts and 11/11 probe build pass. All 144
original public wire/lifecycle cases pass decoded byte, written count,
input and guard verification. GDB counts the exact prepared entry
once per NCI decode and zero on SAO cold and XML cold. On NCI cold
it sees **313 two-vector and 292 three-vector copies per decode**.

The admitted-copy helper increases the whole emitted packed kernel
from 2,920 to 2,978 bytes at the same linked entry. Its static
instruction count grows from 680 to 693 and explicit stack references
from 142 to 143. The actual short loads and stores are present in
alternating order in the disassembly.

## Matched timing
| Frozen case | Combined / production | Packed / production | Combined / packed | Combined / libzstd |
| --- | ---: | ---: | ---: | ---: |
| nci 65536 19 cold | 1.202646 | 1.176315 | 1.022384 | 0.763168 |
| nci 65536 19 prepared | 1.225168 | 1.187905 | 1.031369 | 0.911699 |
| sao full 3 cold | 1.003476 | 0.994161 | 1.009370 | 0.657667 |
| sao full 3 prepared | 0.999617 | 1.000906 | 0.998713 | 0.652403 |
| dickens 1048576 3 prepared | 0.998582 | 1.002963 | 0.995632 | 0.857465 |
| mozilla full 3 prepared | 1.000143 | 1.001949 | 0.998198 | 0.788728 |
| x-ray 65536 3 prepared | 0.992989 | 1.000244 | 0.992747 | 0.887248 |
| xml 65536 19 cold | 0.994628 | 1.000251 | 0.994378 | 0.786851 |

The screen uses **eleven windows and 594 children** after three SMT rejections.
Each window runs all six role permutations, three fresh children per
role, and two warmups plus six paired measurements per child. The chosen
child minimizes combined Vort/reference elapsed time per role and
permutation. The first window at ≤1% sibling activity qualifies in CPU
order 11, 2, 13, 4, 6. The 2,000-resample interval conditions on those
windows and selections. Combined/packed target GM is **1.026867x** with
interval **[1.026113, 1.029018]**.

The independent PMU pass uses six qualifying windows, two from each
condition. Relative to packed, the combination retires **3.10%** fewer
NCI cold instructions and **3.58%** fewer prepared instructions.
Cycles per output byte fall **2.07–2.91%** cold and **3.11–3.99%**
prepared. SAO prepared counter changes stay within 0.14%.

## Provenance and replay

The combined image SHA256 is
`65db161a145747b38688e0a703c2836686d1a09c4e6dae15622efdcfae827e79`.
It starts at the original packed base `1c0625b`. The original packed
image is `d6a3e2c8…` and frozen production is `cca50e52…`. All use
Zig 0.16.0 ReleaseFast, x86_64-linux-gnu skylake+pku+sgx, i7-10700K
and one codec thread. The library is pinned default-ASM libzstd 1.6.0
and the wire and plaintext hashes are identical in all roles. The
archive seals only this initial fixed screen. The current-source
confirmation has an independent source and probe boundary.

```sh
sha256sum -c SHA256SUMS
tmp=$(mktemp -d)
tar -xf raw.tar.xz -C "$tmp"
taskset -c 0 python3 -B "$tmp/verify.py"
```

## Current-source confirmation

Both sides rebuild from main `69b3e03` with the same Zig target. The
candidate brings over the prepared Medium executor and short-copy
helper. The existing Dense executor keeps its source and dispatch.
The Medium fallback shares the existing strict cold-copy behavior,
and the prepared entry participates in the sequence-path observer.
Both current-source candidates pass the 15/15 Medium ReleaseSafe tests,
11/11 probe build steps and all 144 public correctness cases.

The first current-source layout puts the Medium selection inline at
the caller. It reaches 1.205494x/1.228099x on the two NCI rows and
0.979393x on SAO prepared, ending at the eight-row confirmation.
The second version moves just this selector into the existing Medium
text section and qualifies in all eight initial rows. Both candidates
move the byte-identical four-stream Huffman reservoir from `0x12b2480`
to `0x12b2680`. The records establish the linked layout and the
separately measured timing results.

| Current-source result | Ratio to rebuilt production |
| --- | ---: |
| NCI 64 KiB L19 cold | 1.203847 |
| NCI 64 KiB L19 prepared | 1.205175 |
| NCI target GM | 1.204511 |
| Complete 144-row GM | 1.000910 |

The outlined candidate reaches **82.9263%** of default-ASM libzstd
1.6.0 on the complete matrix. Rebuilt production reaches **82.8359%**.
The conditional 95% interval for the overall throughput ratio is
**[1.000112, 1.002390]**. Four qualified control rows fall below
0.98x, so the combination remains experimental.

| Below-floor control | Combined / production | Medium dispatches per frame | Prepared entries per frame |
| --- | ---: | ---: | ---: |
| MR full L19 cold | 0.979534 | 49 | 26 |
| NCI 64 KiB L3 cold | 0.968231 | 0 | 0 |
| Webster 64 KiB L3 prepared | 0.978323 | 0 | 0 |
| X-ray full L3 prepared | 0.977942 | 0 | 0 |

Separate GDB runs check both entry addresses on all four controls.
MR exercises the new executor. Three rows execute neither changed
entry. Investigate caller and link placement for the inactive rows
and measure the Medium costs on MR independently.

The current-source confirmation interleaves three fresh children
per role per window, reversing the order in the second pair. Each
child measures six pairs following two warmups. It applies the
original least-combined-time selection and first-qualified 1% SMT
cap. Only a missing row can receive the separate completion attempt.
The first layout retains 15 windows and 90 children. The outlined
layout retains **215 windows and 1,290 children** and has all 144
qualifiers. Ratios use selected medians and intervals use paired
log resampling from the same qualified windows.

`confirmation.tar.xz` contains both current-source epochs, exact
source records and ELF images. Its independent replay rebuilds the
scope decisions, correctness receipts, window selection, and GDB
counts.

```sh
tmp=$(mktemp -d)
tar -xf confirmation.tar.xz -C "$tmp"
taskset -c 0 python3 -B "$tmp/verify-confirmation.py"
```
