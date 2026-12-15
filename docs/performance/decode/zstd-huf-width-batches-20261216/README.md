# Zstd Huffman batches with a separate initial high word

The width-specific batches reach **1.004525x** inline target GM, with
conditional 95% interval **[1.001826, 1.008078]**. Both SAO lifecycles
improve by about 1.2–1.5% versus inline and both stay below the 1.20x
repair floor against frozen production. XML also falls below 0.98x
production. The candidate remains experimental.

## Bounds and output semantics

The [fixed-window predecessor](../zstd-huf-fixed-window-20261216/README.md)
decodes six symbols from each 64-bit view. It aligns both source words
before the first lookup. The width-specialized experiment decodes five
symbols in the first view and then either seven at width 9 or six at
width 10. The first five need at most 50 coded bits plus seven pad bits.
This fits in the initial high word above its sentinel, so its alignment
uses only that word. The unshifted lower view includes bit zero of the
high word. It restores the exact bridge using the initial padding plus
the bits consumed by those five symbols.

The rebuilt second view has 63 positions above its marker. Seven
width-9 or six width-10 codes fit. Complete-table entries replicate
unused suffix bits. The final cursor commits the combined shift once.
Four individual input bounds and the shortest output lane guard each
group. Width and the private-staging check dispatch before the loop.
The existing shared tail validates the final bit extent and end marker.
Scratch is discarded if a staged literal decode fails.

The same 15 preceding bytes and 16-byte window as the fixed predecessor
are required on entry. There are no new cross-stream loads. Direct
public output, Source, and other widths use the stock path. The
experiment selects its width once per staged block. Tests use the
same independent stock decoder for complete-output, truncation,
mutation and guard comparisons and verify the bridge and returned
cursor for all eight initial paddings and second-view shifts 0–63.

The sealed code-length trace predicts **371,728** SAO width-9/10
windows, against 368,536 in the two-six-symbol model. Both use the
original frozen input wires. The modeled **0.87%** increase costs
an additional 51,072 bulk input bytes. X-ray predicts 5,176 windows
against 4,744. These counts describe traversal geometry.

## Candidate binary and execution

| Public probe loop | Output symbols per lane | Instructions | Conditional branches | Explicit stack references | Variable SHLD/SHRD |
| --- | ---: | ---: | ---: | ---: | ---: |
| Inline stock | 5 | 180 | 5 | 14 | 0 |
| Prior fixed window | 12 | 446 | 5 | 47 | 4 |
| Width 9, 5+7 | 12 | 428 | 5 | 34 | 0 |
| Width 10, 5+6 | 11 | 404 | 5 | 34 | 0 |

The exact stock function has the same 2,919 linked bytes in the inline
and width-specialized images. The new helpers occupy 2,352 and 2,248
bytes, with four constant cross-word shifts in each hot loop. Each
16-byte read still lowers to two displacements, −16 and −8 from the
same input address within its own stream. The archive matches the
disassembled instruction bytes to both images. Static references
cover each emitted loop, separate from the PMU measurements.

On the measured executable, debugger receipts record 228 width-9 and
76 width-10 entries per SAO decode, for both public lifecycles. X-ray
enters width 10 once, NCI and XML enter width 9 once, and Dickens enters
neither. The two ReleaseSafe commands pass 14/14 and 13/13, the
ReleaseFast probe builds with 11/11 steps, and the original 144 public
wire/lifecycle conditions pass byte, length, input and guard checks.

## Matched public decode throughput

| Frozen case | Width / production | Inline / production | Width / inline | Production / libzstd | Width / libzstd |
| --- | ---: | ---: | ---: | ---: | ---: |
| SAO full L3 cold | 1.182865 | 1.165115 | 1.015235 | 0.648505 | 0.771937 |
| SAO full L3 prepared | 1.181065 | 1.166622 | 1.012380 | 0.655599 | 0.767954 |
| Dickens 1 MiB L3 prepared | 1.003911 | 1.012122 | 0.991887 | 0.850778 | 0.862818 |
| Mozilla full L3 prepared | 1.015544 | 1.016783 | 0.998781 | 0.790218 | 0.800089 |
| NCI 64 KiB L19 cold | 1.019557 | 0.993705 | 1.026016 | 0.637873 | 0.650197 |
| X-ray 64 KiB L3 prepared | 1.019311 | 0.997833 | 1.021525 | 0.883855 | 0.901368 |
| XML 64 KiB L19 cold | 0.974793 | 0.979765 | 0.994926 | 0.786736 | 0.770306 |

All seven rows qualify across 13 windows and 702 children, including
six rejected SMT windows. A window runs all six three-role permutations
with three fresh children per role. Each child runs two warmups and
six measured Vort/reference pairs. Minimum combined Vort/reference
time chooses the child for each role and permutation. The first
window with at most 1% sibling activity qualifies in CPU order
11, 2, 13, 4, 6. The 2,000-resample interval conditions on the observed
windows and selected children. Width/production target GM is 1.092448x
with interval [1.087161, 1.094248]. Screening ends at seven rows after
the SAO and XML gate failures.

The width-9 loop stores four first-phase shift counts and reloads
them after the second phase. These eight explicit stack references
use consecutive byte slots at `-0x4c(%rbp)` through `-0x49(%rbp)`.
The two groups also carry four six-bit masks each. Test a cursor
or count representation that shortens this lifetime in the next
comparison, keeping all four streams in flight.

## Four-role decode-batch counters

The independent PMU pass measures production, inline, the width-specific
trial and the prior fixed window in each attempt. Two cores qualify per
row within ten windows and four SMT rejections. Every selected event
group has equal enabled and running times. Counts cover the whole Vort
batch and are expressed per output byte.

| Condition | Width vs inline branches | Width vs inline cycles | Width vs fixed instructions | Width vs fixed cycles |
| --- | ---: | ---: | ---: | ---: |
| SAO cold | −5.00% | −1.08% to −0.83% | −1.23% | −1.40% to −1.07% |
| SAO prepared | −5.00% | −0.93% to −0.76% | −1.23% to −1.22% | −1.14% to −0.99% |
| X-ray prepared | −14.42% to −14.41% | −2.08% to −1.81% | −0.77% | −1.81% to −1.56% |

Relative to the fixed-window probe, retired branches rise about
0.03–0.04% on SAO and 1.19–1.20% on X-ray. The cycle and instruction
deltas support the new alignment on both rows. The performance screen
and PMU use independent windows.

## Identity and replay

The staged-width image SHA256 is
`bd1ba3cdf20fcc2b5a6824b5d8f71affd4b74d8d2ac2ed476d0a05b6cc1b3720`.
Exact production, inline, tested and prior fixed probes, along with
default-ASM libzstd 1.6.0, original fixture digests and API lifecycles,
are sealed with the raw sources and receipts. The probes use Zig 0.16.0
ReleaseFast, x86_64-linux-gnu skylake+pku+sgx, i7-10700K and one thread.
Replay uses the sealed symbol-length trace, linked code and saved
measurements. The experiment uses the original frozen input paths.

```sh
sha256sum -c SHA256SUMS
tmp=$(mktemp -d)
tar -xf raw.tar.xz -C "$tmp"
taskset -c 0 python3 -B "$tmp/verify.py"
```
