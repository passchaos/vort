# Zstd shared split Huffman copy admission

Sharing literal, history and output-capacity admission between Dense and
Wide adds **0.59%** target throughput over the Generic bulk-tail candidate
in the same windows. SAO cold changes by **−0.35%** and prepared by
**+0.30%** over that candidate. The combined X-ray control falls to
**0.962346x** production, below the 0.98 floor. SAO remains below the
1.20x repair gate. The working-tree variant stays experimental.

| Original wire and public lifecycle | Combined / current | Bulk / current | Combined / bulk |
| --- | ---: | ---: | ---: |
| SAO full L3 cold | 1.143314 | 1.147378 | 0.996458 |
| SAO full L3 prepared | 1.149485 | 1.146014 | 1.003028 |
| Dickens 1 MiB L3 prepared | 1.019398 | 1.002253 | 1.017107 |
| Mozilla full L3 prepared | 1.011885 | 1.004630 | 1.007222 |
| NCI 64 KiB L19 cold | 1.004809 | 0.993240 | 1.011647 |
| X-ray 64 KiB L3 prepared | 0.962346 | 1.003666 | 0.958831 |
| XML 64 KiB L19 cold | 1.014950 | 1.008425 | 1.006471 |

Combined/current target geomean is 1.079036x with a conditional 95%
interval of [1.075976, 1.081403]. Combined/bulk target geomean is
1.005926x with interval [1.003496, 1.010007]. All seven rows qualify.
The archive retains nine windows and 486 children, including the two
rejected SMT windows.

## Actual changed work

Wide previously checked the short literal case and retried common
geometry for the long case. Dense already shared the admission. The
new private inline helper proves the literal extent, minimum distance,
rounded match capacity and available history once. It then selects the
original short or bulk literal copier and the corresponding match copier.
The code retains the order of literal and match stores, full write
footprints and cold error handling. A decline leaves both cursors and
the backing unchanged. Medium, strict copy and byte reader policy remain
at their original source paths.

Reproducing the exact production symbol with GDB on the original SAO
wire records **60,648 second literal-length checks per decode**, including
60,636 long attempts and 12 failed short attempts. All observed long
attempts enter the old long copy. The original condition for length 16
does not occur at the second check on this wire. On the final
ReleaseFast candidate, the common geometry precedes a single
long-versus-short choice. The Wide wildcopy symbol is 2,264 bytes, down
from 2,506. The Dense wildcopy symbol is 2,159 bytes, down from 2,204.

The new layout jumps around the long literal copier after the short
literal store. GDB counts **172,296** visits to that unconditional
jump per SAO decode on the final candidate. In the original Wide body,
the corresponding short literal store falls through to its own match
choice. The shorter shared layout therefore removes the duplicate
check while introducing an extra control-flow transfer on a more
frequent path.

A separate PMU pass repeats two eligible cores per SAO lifecycle,
with all control and scheduling records retained. Combined versus bulk
retires **0.43% more instructions** and **1.79–1.80% more branches**.
Counted cycles rise 0.16–0.63% across those four comparisons. These
are opening-thread public decode batches with equal PMU enabled and
running time. Their branch event counts retired branches.

## Validation

The shared-admission differential exercises full backing, both cursors,
literal immutability, declines without stores, chained copies and
reachable capacity, history and length boundaries. The original
short/long Wide helpers form its oracle. The final new contract and
the existing Dense/Wide and Generic bulk-tail controls pass 13/13 each
with ReleaseSafe. The initial 12-test build did not discover the
submodule contract. The archive keeps that receipt and the final test
uses an explicit root entry. ReleaseFast builds with 11/11 steps. The
combined probe validates all **144 original wire/lifecycle cases**,
including full output, exact length, inputs and guards.

## FSE follow-up census

A separate debugger pass counts original generic mapped-table builder
entries and normalized inputs using the unmodified production probe.
It checks the emitted symbol addresses and reads the slice length at
entry before any argument changes. Results are per complete decoder
invocation, including the usual priming accounting in prepared runs.

| Original wire | Mapped builds | Normalized values at entry |
| --- | ---: | ---: |
| SAO full L3, both lifecycles | 57 | 1,076 |
| Dickens 1 MiB L3 prepared | 24 | 623 |
| Mozilla full L3 prepared | 1,397 | 41,080 |

The separate Small32 mapped helper has zero entries in these runs.
SAO has 918 original compressed sequence tables, so repeated validation
inside this fallback concerns 57 of them. Dickens executes the fallback
on all 24 original tables. These are counts for locating work. They do
not attribute cycles to validation or justify a global builder rewrite.

## Identity and replay

The candidate applies the exact
[Generic bulk-tail overlay](../zstd-generic-bulk-tail-20261216/README.md)
to `e3477e57112b30e5a165478252c9d04dcc871850` before adding the shared
helper. Its independent comparator is the previous measured bulk ELF.
The production comparator matches the tracked decoder source, tool and
build inputs at this revision. The empty source diff records that
identity. The reference uses pinned libzstd 1.6.0 with default assembly.

All candidates use one codec thread, i7-10700K, Zig 0.16.0 ReleaseFast,
x86_64-linux-gnu skylake+pku+sgx and unchanged Silesia wires. Each screen
window runs all six role permutations, three fresh children per role,
two warmups and six measured pairs per child. The least combined
native/reference duration selects each draw. The first CPU on
11,2,13,4,6 with at most 1% sibling activity qualifies. Intervals condition
on these windows and draws. The full144 timing confirmation, full-library
acceptance gate and allocation/RSS/stack measurements are outside this
failed performance screen.

```sh
sha256sum -c SHA256SUMS
tmp=$(mktemp -d)
tar -xf raw.tar.xz -C "$tmp"
taskset -c 0 python3 -B "$tmp/verify.py"
```

The archive includes all probe and reference identities, independently
recomputed selection and intervals from child reports, decoder checks,
source patch, exact assembly and diagnostic logs. The original corpus
payloads are outside the archive.
