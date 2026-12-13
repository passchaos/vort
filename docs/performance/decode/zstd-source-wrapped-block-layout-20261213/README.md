# Zstd Source wrapped compressed block layout

The source change is `71cf043`. The wrapped frame path uses a local output
cursor and a block-relative output ceiling. A bound violation uses the
existing validator to keep the error order. Literal refills, wrapped
matches, entropy completion and final publication retain their contracts.
The frame executor discards the temporary block executor on a source
retry, so the wrapped loop can defer publishing its progress until the
entire block validates.
[Previous sequence experiment](../zstd-source-wrap-sequences-20261213/README.md)

Two code layouts run against `b42546c`. The first moves the sequence loop
alone into its own executable section. The adopted layout moves the whole
wrapped compressed-block executor and keeps its sequence loop inline.
Both continue to use the shared compressed-block preparation and validation
code. The staging and linear executor methods build separate specializations.

## Matched throughput

| 24 full-file Source conditions | Baseline MiB/s | Candidate MiB/s | Candidate / baseline | Paired 95% interval | Candidate / libzstd 1.6.0 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Separate sequence loop | 430.61 | 459.92 | 1.06807x | [1.06388, 1.07219] | 0.41100x |
| Separate block with inline loop | 438.63 | **485.29** | **1.10638x** | [1.10101, 1.11149] | **0.42578x** |

The 20 frames admitted to wrapping improve 1.08030x with the separate
loop and 1.13439x with the inline loop. The four linear-history frames
in the adopted primary run initially average 0.97638x. Their matched
reference averages 0.96855x relative to its baseline trials. Independent
repeats cover all three linear-history rows below 0.98x. The fourth,
`ooffice` L19, is 1.01086x in the original measurement. The raw primary
ratios are retained in the aggregate.

The two campaigns use the same frozen Silesia L3 and L19 frames, 64 KiB
Source and sink callback caps, and two additional maximum blocks of
history on both sides. They run single-threaded on an i7-10700K using
Zig 0.16.0 ReleaseFast for `x86_64-linux-gnu` and `skylake+pku+sgx`.
Both Vort and the pinned libzstd 1.6.0 reference use warmed contexts.
The reference source revision is
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`. The archive binds wire
lengths and digests, callback counts, exact decoded bytes and workspace
capacities. Process peak RSS in the adopted primary run is 1.00015x
across the 24 conditions and both outer orders. Each child includes
fixture buffers and both decoder implementations.
[Aggregate and controls](aggregate.json)

## Controls and independent repeats

| Control | Rows per layout | Separate loop | Inline loop |
| --- | ---: | ---: | ---: |
| Default Source, full file | 24 | 1.00564x | 1.00085x |
| History as output, 1 MiB | 24 | 0.99935x | 1.00210x |
| History as output, 64 KiB | 24 | 0.99672x | 1.00023x |

The control groups use identical history capacities. Their paired
intervals and original low rows are in the aggregate. Each campaign
repeats every initial row below 0.98x and the unresolved default
`dickens` L19 from the earlier pilot. Each repeat uses four AB and four
BA process pairs on a different physical core. All six point estimates
for the separate loop reach 0.98x after the independent repeat. All ten
for the inline loop also reach 0.98x.

For the inline loop, the default `dickens` L19 moves from 0.99708x to
1.03875x on repeat. The weakest repeated row is full-file `xml` L19
with history as output. It moves from 0.95485x to 0.98565x, with repeat
interval [0.97543, 0.99464]. The point estimate clears the floor and
the interval still includes ratios below 0.98x.

The main and control batches for the separate loop run on CPU 15,
and those for the inline loop run on CPU 10. Each batch keeps the first
complete attempt with SMT sibling activity at most 1% and no observed
competing build or test. The inline loop retains one rejected primary
attempt, four rejected control attempts and ten rejected repeat attempts.
The separate loop retains 15 rejected control attempts and the eight
attempts from a CPU 9 repeat campaign stopped by sibling activity. Its
complete repeat campaign runs on CPU 2. The inline loop repeats use CPU 9.
[Isolation receipts and repeats](aggregate.json)

## Code layout

The earlier inline pilot moved the byte-identical 470-byte `memcpyFast`
to an entry at page offset `0xf60`. Its large-copy target at offset
`+0xa0` started on the next page. The separate-loop ELF places the
entry at offset `0x320`. The separate-block ELF places it at offset
`0xc60`. Both targets now share the entry's page. The latter keeps the
baseline default compressed executor address and size. The wrapped
block's independent section contains 8,950 bytes, the same size as the
wrapped executor body in the previous inline pilot. Both layouts still
move shared ELF code or data. The benchmarks establish throughput for
these complete binaries and leave the specific layout cause open.

The committed-source rebuild has identical ELF program headers and
allocated sections, at the same load addresses, as the timed probe.
The file hashes differ, with one differing load-segment byte in the
ELF section-header-table offset. The caller-buffer comparison binary
is byte-identical to the previous version.

## Remaining measured coverage

A census cross-checks all 7,153 blocks against the pinned libzstd,
including wire edges, exact output length and digest, literal extents
and sequence-table descriptions. The weakest reference-relative
rows are `ooffice` L19 at 33.36% and `sao` L19 at 34.66%. They route
99.46% and 98.41% of sequences through linear history. Their other
sequences use the staged tail. Both therefore motivate testing the
same local-cursor loop with contiguous matches on the linear route.

All 6,999 sequence-bearing blocks fit the 64 KiB sequence page in
this benchmark. The largest sequence payload is 58,138 bytes, and
99.90% of sequences resolve to all-FSE tables. This coverage supports
a separate experiment selecting a fully resident reader once per
block. The two weak rows issue 6,014 and 6,079 Source reads compared
with 40 and 77 in libzstd. About 76% of the Source reads in each row
come from byte-granular sequence table descriptions. These are coverage
and callback counts. The isolated census does not time those stages.
The raw archive includes the script, exact per-block records and its
independent replay receipt.

## Validation and replay

Both layout candidates pass the 520-test native, i386 and WASI Source
and history gate. The wrapped literal tests cover a partial refill
followed by a source failure or truncation, retry and checksum
completion, and quota versus malformed literal precedence at exact
history capacity and at capacity minus one.

Post-rebase native verification covers all 6,268 root test indices.
Debug passes 6,264 with two skips. Focused ReleaseSafe builds pass the
two delegated Brotli resource cases. Two auxiliary native artifacts
pass seven additional tests. The three post-rebase libzstd differential
runs each pass 11 build steps.
The combined `check check-wasm` gate passes all 568 steps and 240 tests.

Run from a Vort checkout containing the recorded `tools/decode` helpers.

```sh
vort_epoch=docs/performance/decode/zstd-source-wrapped-block-layout-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay-layout.sh"
python3 "$vort_copy/validation/native-coverage.py" "$vort_copy/validation" |
    cmp - "$vort_copy/validation/native-coverage.json"
```
