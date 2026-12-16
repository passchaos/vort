# Zstd Wide nonterminal loop with zero ML extra bits

The Wide specialization reaches **0.996561x** target GM against the
unmodified [Generic/Huffman composition](../zstd-sao-composition-20261216/README.md),
conditional 95% interval **[0.993422, 1.011052]**. X-ray reaches
**0.971384x** against the composition and misses the control floor.
SAO remains below the 1.20x repair gate against the common baseline.
The Wide candidate stays experimental.

| Frozen condition | Composition / baseline | Wide / composition | Wide / baseline |
| --- | ---: | ---: | ---: |
| SAO full L3 cold | 1.186039 | 0.993510 | 1.178341 |
| SAO full L3 prepared | 1.193239 | 0.999621 | 1.192786 |
| Dickens 1 MiB L3 prepared | 1.010986 | 0.993403 | 1.004316 |
| Mozilla full L3 prepared | 0.995623 | 0.996098 | 0.991738 |
| NCI 64 KiB L19 cold | 0.994524 | 0.996482 | 0.991025 |
| X-ray 64 KiB L3 prepared | 1.050216 | 0.971384 | 1.020162 |
| XML 64 KiB L19 cold | 0.993971 | 1.008149 | 1.002071 |

The baseline and composition images are the exact published probes
from the previous matched screen on rebased Medium `242a27be`.
The new timing draw puts the unchanged composition at **1.189633x**
target GM. Its earlier screen gave 1.169751x. Only the ratios from
the current matched windows compare the Wide change to its predecessor.

## Census and source boundary

Two separate instrumented ReleaseFast probes agree on the shared
columns for all 144 original wire and lifecycle conditions. In each
SAO full L3 decode, all 109 Wide blocks use fresh parser-owned tables.
The sum of per-table maximum field widths ranges from 42 to 51 bits.
All 232,628 nonterminal sequences with at least 64 remaining bits
use zero ML extras. Every entry in each of the 109 active ML tables
has zero extra width. These blocks contain 93,440 total FSE table
entries. The remaining 316 sequences reach the physical tail.

Across the 72 cold wires, 35 enter Wide and 11 have a block that
meets the fresh-table, 56-bit and zero-ML proofs. The 272 eligible
blocks account for 1,971,206 of 6,664,766 Wide sequences.
The X-ray Wide block visits zero ML width in 1,645 of 1,647
physical nonterminal sequences, and its table contains a nonzero
entry. It declines the specialization.

The timed candidate checks the three complete tables once before
selecting a separate nonterminal loop. It loads one physical word,
reads the OF and LL extras and the three transitions, and advances
by the exact consumed width. The same private literal buffer,
local cursors and existing Wide tail carry through the two passes.
The fresh-table flag is captured before Repeat resolution. The
diagnostic proof uses the same active entries as the candidate.
GDB on the exact timed image verifies both machine-code return
sites of the table predicate. It sees 109 successful proofs per
SAO decode and zero successful proofs on X-ray.

The additional ReleaseSafe differential compares output, guards,
written progress, reader and FSE state, repcodes, and
retained frame state. It covers 63/64/65/66-bit cases, incomplete
fields, excess tail bits, partial output, invalid offsets and the
terminal check's priority over offset errors. A nonzero unvisited
ML entry rejects the table proof. Both focused suites pass 13/13.
All 144 public conditions pass on each of the three timed images.

## Code and sampling

Both Wide bodies together grow from 5,363 to 9,198 bytes. The new
table proof helper is 308 bytes. X-ray's result includes the compiled
fallback and changed image layout even though its proof declines.

The separate CPU11 `cycles:u` profiles use the exact candidate image
SHA256 and satisfy the 1% sibling activity threshold. Among samples
attributed to `zstd.` symbols, Wide accounts for 26.12% cold and
25.70% prepared by summed sample period. The proof helper accounts
for 1.03% and 0.68% respectively. These shares describe the observed
image. They do not assign the measured throughput change to one cause.

## Replay

The archive keeps 22 attempted windows, 198 timing children, eight
SMT rejections, the two independent census captures, hardware samples
and the exact three timing images. The second census plan is reconstructed
from the recorded command, immutable probe, manifest and patch after the
timing harness reused the staging plan filename. Replay validates every
child receipt against that identity. Gate isolation records verify that
the captured processes resumed after each timed operation.

```sh
sha256sum -c SHA256SUMS
scratch=$(mktemp -d /tmp/vort-wide-nonterminal-replay.XXXXXXXX)
tar -C "$scratch" -xf raw.tar.xz
(cd "$scratch" && sha256sum -c SHA256SUMS)
taskset -c 0 python3 -B "$scratch/census/first/census.py" --replay
taskset -c 0 python3 -B "$scratch/census/second/census.py" --replay
taskset -c 0 python3 -B "$scratch/wide.py" replay
python3 -B "$scratch/profile-summary.py" "$scratch/profiles" | cmp - "$scratch/profiles/summary.json"
```
