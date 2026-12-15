# Fixed 16-byte Huffman window for private four-stream staging

The fixed twelve-symbol loop reaches **0.999210x** inline target GM,
with conditional 95% interval **[0.998946, 1.004441]**. SAO is 1.159090x
and 1.162841x against frozen production, below the 1.20x repair floor.
XML reaches 0.978185x production. The candidate remains experimental.

## Geometry and source changes

The prior [refill budget study](../zstd-huf-refill-budget-20261216/README.md)
found that a variable batch reduced refill count and added ten conditional
jumps to the loop. This trial uses a fixed twelve symbols at both widths 9
and 10. Both decode six symbols in the first 64-bit view, reconstruct the
high word from the retained lower view, and decode six more. Sharing one
batch size avoids a second complete loop for width 9.

Initial alignment can leave seven pad bits. The largest batch consumes
120 real bits, so the logical byte cursor retreats at most fifteen
bytes. Every input load stays inside its own stream. The shortest output
lane controls all four position advances. The bridge retains bit zero
of the initial high word. Clearing the shifted marker and restoring that
bit with the lower suffix leaves the true next prefix before inserting
the second marker. Complete lookup entries repeat their shorter-code
suffixes. The shared tail checks the real reader position and end marker.

This X1 path accepts width 9 and 10 only when all four input ranges and
the regenerated output admit a full first window. Its destinations are
private literal scratch owned by sequence execution. The direct public
output and Source paths retain the original five-symbol reader. Input
selection, X2, and checked tails follow the variable trial's policies.

Replaying the [sealed code-length trace](../zstd-huf-refill-budget-20261216/README.md)
with the tested geometry gives the following budget. Stock counts are
bulk eight-byte refills. Fixed-window counts cover input loads inside
the bulk loop. Initial and tail work outside those loops is excluded.

| Wire and tree width | Stock 8-byte refills | Fixed 16-byte windows | Fixed input bytes |
| --- | ---: | ---: | ---: |
| SAO full L3, width 9 | 802,520 | 333,396 | 5,334,336 |
| SAO full L3, width 10 | 85,144 | 35,140 | 562,240 |
| X-ray 64 KiB L3, width 10 | 11,404 | 4,744 | 75,904 |

SAO width-9/10 window bytes fall from **7,101,312 to 5,896,576**.
ReleaseFast lowers each window to two 8-byte reads. Projected bulk input
load instructions fall from 887,664 to 737,072 for those streams.

## Measured machine code and correctness

The 2,919-byte stock function has identical linked code bytes in the
inline and fixed-window images. The experimental helper is 2,509 bytes.
Its input loads occur at the four address pairs in `shape.json`. The
load pairs have matching base and index and displacements of −16 and
−8 bytes. The loop contains eight SHLD instructions. Five conditional
jumps cover iteration and input bounds. Its 446 instructions and 47
explicit stack references cover 12 symbols per lane, compared with
180 instructions and 14 stack references for the 5-symbol loop.
Normalized by output, the static stack-reference count rises by 39.9%.

The first compile identified a narrow shift-constant type. The fixed
build passes the 14/14 ReleaseSafe window contract, the 13/13 split
contract and the 11-step ReleaseFast probe build. The bridge tests
cover all eight bit alignments and each valid first-half length.
The stream tests compare exact output, write guards and error types
against the stock decoder. All 144 frozen public cases pass byte,
length, input and guard checks.

Debugger observations use the same ELF as throughput timing. Each SAO
decode enters 304 times. X-ray, NCI and XML enter once each and Dickens
has zero entries. The simulated window counts use original source
positions and read budgets. The debugger counts function entries.

## Matched public decode throughput

| Frozen condition | Fixed / production | Inline / production | Fixed / inline | Fixed / libzstd |
| --- | ---: | ---: | ---: | ---: |
| SAO full L3 cold | 1.159090 | 1.162793 | 0.996815 | 0.759227 |
| SAO full L3 prepared | 1.162841 | 1.160885 | 1.001686 | 0.757394 |
| Dickens 1 MiB L3 prepared | 1.003592 | 1.005882 | 0.997723 | 0.861895 |
| Mozilla full L3 prepared | 1.011304 | 1.010675 | 1.000622 | 0.799946 |
| NCI 64 KiB L19 cold | 1.019591 | 1.000396 | 1.019187 | 0.650527 |
| X-ray 64 KiB L3 prepared | 0.996884 | 0.997090 | 0.999793 | 0.883738 |
| XML 64 KiB L19 cold | 0.978185 | 0.976694 | 1.001527 | 0.768556 |

All seven conditions qualify across 11 windows. The archive retains
all 594 children and four rejected windows. Each window uses six
three-role permutations with three fresh children per role. Each
child runs two warmups and six measured Vort/reference pairs. The
least combined Vort/reference time selects the child for each role
and permutation. The first window with no more than 1% sibling
activity qualifies in CPU order 11, 2, 13, 4, 6. The 2,000-resample
interval conditions on those windows and child selections. Throughput
screening ends at seven rows after the SAO and XML gate failures.

## Four-role decode-batch counters

The separate PMU pass includes the production, inline, fixed and prior
variable probes in each of seven windows. Two cores qualify per row
and one X-ray window exceeds the SMT cap. All selected event groups
have equal enabled and running time. The hardware counts cover Vort's
whole decode batch and are normalized by output bytes.

| Frozen row | Fixed / inline instruction change | Fixed / inline branch change | Fixed / inline cycle change | Fixed / variable cycle change |
| --- | ---: | ---: | ---: | ---: |
| SAO cold | +1.12% | −5.03% | +0.75% to +0.76% | −1.64% to −1.18% |
| SAO prepared | +1.12% | −5.04% to −5.03% | −0.002% to +0.24% | −2.13% to −1.92% |
| X-ray prepared | +2.17% to +2.18% | −15.44% to −15.43% | −0.71% to −0.68% | +3.39% to +3.56% |

The fixed layout lowers SAO branch counts by 13.85–13.86% against
the variable batch on the same cores. It recovers SAO cycles against
that candidate. The measured inline probe remains the throughput
comparison for the seven-row screen.

## Simpler first half

The compiled window initially aligns both 64-bit words. A separate
model uses five symbols in the first view. At widths 9 and 10 those
symbols and the pad bits consume at most 57 positions, so the first
view needs only the high word shifted by its padding. The bridge can
retain the unshifted lower view and use the total shift after the
first five codes. Width 9 then allows seven codes in the second view
and width 10 allows six. Both use a fixed count within the block.

The width-specific model gives **371,728** SAO width-9/10 windows,
just **0.87%** more than the measured twelve-symbol schedule. A
uniform 5+6 would need 401,976. This isolates the next candidate to
initial alignment and register lifetimes. The model measures byte
geometry, with instruction scheduling and throughput left to the
next executable comparison.

## Identity and replay

The fixed-window ELF SHA256 is
`47c35b80780cadf869e2190a6efe63f61e77fc4975c29b808e5c280a5d7a344d`.
The archive keeps the production, inline, same-round fixed and previous
variable probes. All load the pinned default-ASM libzstd 1.6.0 and use
Zig 0.16.0 ReleaseFast, x86_64-linux-gnu skylake+pku+sgx, i7-10700K and
one codec thread. Source overlays start at the prior private-staging
worktree base. Original-wire hashes and the two sealed code-length
traces bind the geometry. Replay uses the saved traces and receipts.

```sh
sha256sum -c SHA256SUMS
tmp=$(mktemp -d)
tar -xf raw.tar.xz -C "$tmp"
taskset -c 0 python3 -B "$tmp/verify.py"
```
