# Zstd Generic bulk and staged Huffman composition

SAO full L3 reaches **1.159083x** cold and **1.180518x** prepared
against the common baseline. The two-row geometric mean is
**1.169751x**, conditional 95% interval **[1.164133, 1.183303]**.
Relative to Generic alone, the Huffman additions reach **1.021465x**
target GM, conditional interval **[1.013719, 1.034238]**. Every
control clears the 0.98x floor. The two SAO rows fall below the
1.20x repair threshold, so the combined candidate stays experimental.

| Frozen condition | Generic / baseline | Combined / Generic | Combined / baseline | Combined / libzstd |
| --- | ---: | ---: | ---: | ---: |
| SAO full L3 cold | 1.135911 | 1.020399 | 1.159083 | 0.767605 |
| SAO full L3 prepared | 1.154505 | 1.022531 | 1.180518 | 0.775626 |
| Dickens 1 MiB L3 prepared | 0.997649 | 1.008972 | 1.006599 | 0.862611 |
| Mozilla full L3 prepared | 1.005363 | 0.999116 | 1.004475 | 0.792239 |
| NCI 64 KiB L19 cold | 1.000386 | 0.991545 | 0.991928 | 0.757199 |
| X-ray 64 KiB L3 prepared | 0.999851 | 1.057675 | 1.057517 | 0.927895 |
| XML 64 KiB L19 cold | 0.988678 | 1.001210 | 0.989874 | 0.789611 |

## Source and verification

The three images share rebased Medium `242a27be` on `ea9a6ab`.
Generic applies the [archived bulk-tail
patch](../zstd-generic-bulk-tail-20261216/README.md) to that base.
Combined adds the width-9 and width-10 CompleteTables to the
[isolated cursor](../zstd-huf-cursor-only-20261216/README.md) in
private Dense, Wide and Generic staging, including the Generic
bulk owner. The pre-Repeat admission proof and checked Generic tail
remain those of the bulk patch. Compact, both Medium owners, Source
and direct-output calls use the stock Huffman owner. The combined
role uses the existing X2 choice, stream markers and checked suffix.

The Generic ReleaseSafe contract passes 13/13 on its own and in
the combination. The combined cursor and split filters pass 14/14
and 13/13. The cursor check compares the narrow and Complete11 table
entries, successful literal bytes, precise errors, guards and
unchanged input. Each ReleaseFast image builds in 11/11 steps and
passes all 144 public wire and lifecycle conditions. Debugger counts
show 115 Generic bulk entries per SAO decode in both candidates.
The combined image enters the width-9 and width-10 cursor bodies
228 and 76 times per SAO decode. NCI enters neither candidate body.

The published-main and rebased-Medium ReleaseFast builds each match
the load segments and addresses of their respective earlier
[Medium timing images](../zstd-medium-two-window-20261216/README.md)
after masking ELF section-directory fields. Their on-disk ELF
hashes differ. The rebased Medium full-library gate was running
when this experiment completed.

## Matched timing and replay

Host is i7-10700K with Zig 0.16.0 ReleaseFast, x86_64-linux-gnu
skylake+pku+sgx, one codec thread and pinned default-ASM libzstd 1.6.0.
The 36 plaintexts and 72 original compressed fixtures were regenerated
and matched their frozen byte lengths and hashes. Only the path prefix
was relocated. The archive includes the original and relocated
manifests, the generation recipe and checksum receipts.

Two passes use distinct physical cores per test condition. Each
attempted window rotates the three roles so each starts once
in three draws. Pass two reverses role and condition order.
The nine children per window each run two warmups and six timed
native/reference pairs. Selection minimizes combined elapsed
time independently per role. The first window with at most
1% SMT sibling activity qualifies. Intervals condition on
the qualified windows and selected children.

The archive preserves **27 attempted windows and 243 children**,
including 13 rejected windows. All 14 qualified windows replay.
The isolation record verifies the owned gate processes resumed
with their original start times after the screen.

## Remaining costs in the combined image

Separate `cycles:u` samples at 997 Hz use the exact combined
probe SHA256 from the throughput plan. The first eligible
window is CPU13 for cold and CPU2 for prepared, with two and
one preceding SMT rejections respectively. The profiles use
80 decodes per paired batch and retain all raw attempts.

| Function or region | Cold share | Prepared share |
| --- | ---: | ---: |
| Wide executor | 28.23% | 27.05% |
| Width-9 cursor | 27.69% | 28.29% |
| Dense executor | 13.21% | 13.26% |
| Generic bulk | 8.56% | 8.91% |

The denominator is the summed sample periods for symbols
starting with `zstd.` in the combined Vort image, with 5,322
cold and 5,342 prepared samples in that set. Inside Wide,
innermost line attribution places 25.19% cold and 23.18%
prepared in field-group and transition-group code. About 37%
of Wide periods have no usable source line. The remaining
source-line groups count identified periods against the full
Wide denominator. Throughput changes require separate matched
measurement. Study the Wide field and transition bounds on
these frozen wires before choosing a new kernel.

```sh
sha256sum -c SHA256SUMS
scratch=$(mktemp -d /tmp/vort-sao-composition-replay.XXXXXXXX)
tar -C "$scratch" -xf raw.tar.xz
(cd "$scratch" && sha256sum -c SHA256SUMS)
taskset -c 0 python3 -B "$scratch/composition.py" replay
python3 -B "$scratch/profile-summary.py" "$scratch/profiles" | cmp - "$scratch/profiles/summary.json"
```
