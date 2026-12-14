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

## Buffered and resident controls

The complete buffered matrix covers 96 conditions and the
resident matrix covers 24. The initial runs use one AB and one
BA process pair per condition. Every row below 0.98x is retimed
on a different physical core with four AB and four BA pairs.

| Control | Cases | Initial geometric mean | Initially below 0.98x |
| --- | ---: | ---: | ---: |
| Buffered history output, full file | 24 | 1.00946x | 4 |
| Buffered staged, full file | 24 | 1.03463x | 2 |
| Buffered staged, 1 MiB | 24 | 1.02594x | 1 |
| Buffered staged, 64 KiB | 24 | 0.99630x | 3 |
| Resident linear | 4 | 1.02466x | 0 |
| Resident wrapped | 20 | 1.00118x | 3 |

All 13 independent point estimates clear 0.98x. The weakest
buffered repeat is staged `dickens` full L3 at 0.99062x
[0.97989, 1.00090]. The weakest resident repeat is wrapped
`dickens` full L3 at 1.00226x [0.99578, 1.00811].
The resident wrapped group reaches 71.48% of libzstd under its
matched lifecycle, and buffered history output reaches 70.11%.
[Initial rows and retimed results](control-disposition.json)

The buffered campaign moves from CPU 5 to CPU 7 after eight
rejected windows. It retains 78 qualified cases on CPU 7 before
another saturated batch, then transfers the last 18 cases to a
different physical core. The retiming keeps the first two
qualified buffered controls and moves the other eight to a new
core. Both profiles retain rejected windows and the exact order
of accepted rows.

The normalized instruction listings match for the fused sequence
bodies, staged and history buffered dispatch bodies, resident
dispatch bodies, and `memcpyFast`. Load addresses differ. The
archive records the exact binaries, normalization command and
offsets. Defined Zstd code symbols grow from 236,771 to
245,465 bytes (+3.67%) in the measured probe.
[Executable sections and symbol totals](control-section-sizes.json)

## Match lengths on the remaining weak rows

The native sequence-copy diagnostic reads the same frozen wires
without timing the decode. All 18 `ooffice`, `sao`, and `x-ray`
inputs retain their original compressed sizes and SHA-256 values.

| Full-file Silesia wire | Sequences | 3–15-byte matches | Overlapping matches | Match bytes in 32-byte vector candidates |
| --- | ---: | ---: | ---: | ---: |
| `ooffice` L19 | 761,282 | 94.22% | 0.36% | 8.88% |
| `sao` L3 | 429,839 | 100.00% | 0.00% | 0.00% |
| `x-ray` L3 | 635,531 | 100.00% | 0.18% | 0.00% |

This count places the larger opportunity in the short-match and
literal/sequence paths. The earlier exact short-match patch regressed
end-to-end throughput. A new copy experiment should measure an
integrated short-match loop that can prove its source span and output
slack, with exact boundary and overlapping routes.
[Frozen geometry](frozen-sequence-geometry.json) · [Previous short-match experiment](../zstd-source-short-staged-matches-20261213/README.md)

## Staged short-vector experiment

A separate trial, `06f9b25`, uses a single 16-byte move for
a short match whose source vector is initialized inside staging
and whose destination fits the admitted ceiling. The 98-test
ReleaseSafe Source gate covers output guards, the exact ceiling,
and overlapping matches that follow the vector store.

Eight ordinary staged conditions average 1.02733x relative to
the whole-sequence-page candidate, with identical measured
workspace sizes. Full-file `ooffice` L19 improves to 1.05968x
[1.05197, 1.06940]. Full-file `nci` L19 is the weakest at
0.99838x [0.98046, 1.01631]. The trial remains experimental
with its geometric mean below 1.03x.
[Exact screen](short-vector-screen.json)

## Validation and replay

The trial passes 97/97 ReleaseSafe Zstd Source tests, and the
ReleaseFast timing probe builds in 11/11 steps. The source
is unchanged between the measured trial and rebased revision
`8813a0e`. The ReleaseSafe Source gate reports 126 tests each
on native and i386, and the WASI runner reports 126 successful
tests. The libzstd Source/sink differential passes all 11
build steps. The rebase at `795c88b` passes all 572
repository steps, with 6,532 tests passed and two skipped. The
same WASI binary runs directly with 126 tests passing, and
the published revision passes the ReleaseSafe Source gate.
The release archive retains the initial tmpfs write failure
and the successful disk-backed rerun.
[Build receipts](release-validation.json)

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
tar -xJf "$vort_epoch/control-raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
cmp "$vort_copy/aggregate.json" "$vort_epoch/aggregate.json"
python3 "$vort_copy/control-disposition.py" "$vort_copy/aggregate.json" |
  cmp - "$vort_epoch/control-disposition.json"
python3 "$vort_copy/next-shapes/replay.py" |
  cmp - "$vort_epoch/frozen-sequence-geometry.json"
python3 "$vort_copy/short-vector/run-ab.py" --replay \
  --out-dir "$vort_copy/short-vector/staged-screen"
cmp "$vort_copy/short-vector/screen-summary.json" "$vort_epoch/short-vector-screen.json"
```
