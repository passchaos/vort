# Zstd Source decode phases and whole resident sequence pages

## Current decoder profiles

The Vort probe is a clean Zig 0.16.0 ReleaseFast build of
`402f551` for `x86_64-linux-gnu` with `skylake+pku+sgx`.
The decoder and benchmark sources match those at the staged-release
commit `663880a`. The previous direct-read trial is the exact
`1ed3304` timed executable. Both load the pinned libzstd 1.6.0,
source `01b7154f1172432f8abe9b3bb9909e14a1176b7d`, built with GCC
11.4.0 and `-O3 -DNDEBUG -march=skylake`.

Each condition runs twice on one i7-10700K thread with 64 KiB
read and write callback caps and the same frozen Silesia frame.
Each process alternates Vort and the reference and verifies
plaintext, guards and progress outside the timed batches. Profiling
covers both implementations, two warmup and four measured pairs.
Linux `perf` samples `cycles:u` with Intel LBR at 1,999 Hz.
Eighteen windows qualify at at most 1% sibling activity and
three rejected windows remain in the archive.

The percentages are hardware period shares of the complete paired
probe process. The denominator includes libzstd, input, output,
verification and unattributed PCs. Inline source and LBR callers
distinguish Vort's sequence, Huffman and copy paths. The pinned
reference's fused block code remains one measured symbol group.
A debug build from the same reference source differs in `.text`
and supplies no address mappings for the pinned binary.

| Vort build and case | Sequence decode | Match copy | Huffman |
| --- | ---: | ---: | ---: |
| Main buffered `x-ray` L3 | 18.35–18.79% | 7.64–8.63% | 30.79–31.04% |
| Direct-read trial buffered `x-ray` L3 | 13.60–13.65% | 14.16–15.70% | 12.48–12.97% |
| Main ordinary `x-ray` L3 | 18.18–18.42% | 7.65–8.11% | 31.45–31.72% |
| Main buffered `sao` L3 | 12.83–13.20% | 13.90–14.43% | 15.66–16.32% |
| Main buffered `ooffice` L19 | 24.36–24.69% | 22.96–23.31% | 3.27–3.40% |
| Main ordinary history output `ooffice` L19 | 34.98–35.09% | 12.75–12.87% | 10.52–10.92% |
| Main buffered `xml` L19 | 19.04–20.40% | 19.74–20.31% | 2.87–3.14% |

The samples place more than 10.5 billion weighted periods in the
ordinary history `ooffice` L19 sequence loop in each qualified
process. The prior frozen-wire census finds that every sequence
payload in the 24 full-file conditions fits a 64 KiB sequence page.
[Sequence page census](../zstd-source-sequence-page-bounds-20261213/README.md)

## Whole-page trial

The fresh block executor already loads a reverse page to initialize
the sequence reader. At the block boundary, the trial borrows that
page as a slice when it contains the entire sequence stream and
all three prepared tables are eligible for the resident FSE reader.
It borrows only bytes already read. The slice reader uses local FSE
states and repeat offsets, then publishes the cursor on successful
completion of the sequence loop. The block validates its literal
tail and output before publishing history and frame state.
Partial pages and unsupported tables use the existing paged cursor.
The resumable compressed-block executor retains per-sequence retry.

The test reuses exact slice oracles for four real fixtures. It
uses seven-byte reads, a page sized to the exact wire extent, a
one-byte-short rejection where the minimum page permits it,
guards on both ends, and a source that fails any read after
initialization. The whole-page runner does not issue a refill.

## Whole-decode results

The trial is `b7e31df`. Both probes use the same 64 KiB literal
and sequence pages and decode the same frozen wires. The complete
ordinary matrix uses one AB and one BA child pair per condition.
The focused rows use four AB and four BA pairs.

| Ordinary input and output mode | Cases | Trial / main | Weakest | Trial / libzstd |
| --- | ---: | ---: | ---: | ---: |
| Full file, history as output | 24 | 1.34249x | 1.13384x | 60.57% |
| Full file, staged | 24 | 1.28348x | 1.16132x | 52.46% |
| 1 MiB, staged | 24 | 1.27599x | 1.11695x | 48.81% |
| 64 KiB, staged | 24 | 1.29038x | 1.06379x | 44.28% |

The focused ordinary history `ooffice` L19 result is 1.33599x
[1.31986, 1.35188], and ordinary staged is 1.31677x
[1.30555, 1.32842]. The focused buffered `x-ray` L3 result is
1.17317x [1.16568, 1.18198]. Its large blocks enter the ordinary
executor when they exceed the released fused staging route's
admission limit. The four focused buffered cases range from
1.00199x to 1.17317x, with a 1.05108x geometric mean.
[Qualified rows and matched workspaces](aggregate.json)

The ordinary full-file run keeps its 24 qualified history-output
cases and moves the 24 staged cases to another physical core after
eight over-limit windows. The buffered screen recovers its last
two cases on a different core. The small-buffer driver publishes
all 48 verified rows and completes an independent offline replay.
The initial timing launch used unsupported page flags and exited
before sampling. The fixed-page probes then ran without those flags.
The small-buffer supervisor exits with a syntax error after the timing
driver publishes the result because the launcher was edited in
place during the run. The raw ledger retains the supervisor receipt.

## Validation and replay

The trial passes 97/97 ReleaseSafe Zstd Source tests, and the
ReleaseFast timing probe builds in 11/11 steps. The larger
buffered and resident controls and full release validation are
tracked separately from these completed target measurements.

The phase archive retains the physical sample PCs, weights, LBR
and inline source maps. The timing archive retains commands,
retained workspaces, child wall times and RSS, rejected windows,
and the candidate patch. Run from a Vort checkout root.

```sh
vort_epoch=docs/performance/decode/zstd-source-current-stages-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/phase-raw.tar.xz" -C "$vort_copy"
tar -xJf "$vort_epoch/timing-raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
cmp "$vort_copy/aggregate.json" "$vort_epoch/aggregate.json"
```
