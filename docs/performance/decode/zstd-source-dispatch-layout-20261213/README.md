# Zstd Source frame dispatch and executor alignment

The resident capacity executor is the starting point for two
independent changes. The dispatch variant checks residency when
it initializes a wrapped frame and records the result in the frame
executor. Ordinary frames use their original wrapped block method.
An admitted resident compressed block tries the fused executor
and uses the ordinary compressed executor on a rejected trial.
Both share the existing history reservation and publication rules.

The alignment variant retains per-block residency dispatch and aligns
the staged compressed executor to 64 bytes. In the measured ELF the
three ordinary compressed executors return to the production entry
offsets modulo 64. Staged, linear, and wrapped entries are 0, 16, and
51 bytes into a 64-byte boundary. Both variants retain the production
size and static instruction count of each of these executor symbols.
At the block-dispatch level, the ordinary wrapper is 1,138 bytes
in production and in the dispatch variant, compared with 1,194 bytes
in the capacity and alignment binaries.
The shared `memcpyFast` has the same address in the alignment and
unmodified capacity binaries.
[Previous capacity and ordinary control campaign](../zstd-source-sequence-match-20261213/README.md)

## Focused screen

Four frozen full-file `x-ray` conditions compare each build with the
same production probe on CPU 11, with SMT sibling 3. Each condition
uses four AB and four BA process pairs, with two warmup and six
measured Vort/libzstd pairs inside each process. The three builds ran
sequentially on this core. Capacity has eight discarded isolation
windows. Dispatch and alignment qualify their four windows on the
first attempt.

| Condition | Capacity / production | Frame dispatch / production | Alignment / production |
| --- | ---: | ---: | ---: |
| L19 ordinary wrapped | 0.99902x | 1.01845x | 0.97985x |
| L19 ordinary default | 1.02053x | 0.99489x | 1.02530x |
| L3 resident wrapped | 1.53777x | 1.54757x | 1.53687x |
| L19 resident wrapped | 1.11399x | 1.08953x | 1.12990x |

For the ordinary wrapped L19 case, the intervals are
[0.98096, 1.01744] for capacity, [1.00539, 1.03280] for frame
dispatch, and [0.97087, 0.98756] for alignment. The earlier
capacity estimate was 0.97988x on CPU 6. This core estimates it at
0.99902x.
Restoring the three modulo-64 offsets leaves the alignment point
estimate below 0.98x. Frame dispatch gives the highest point
estimate on that control and is selected for the broader matrix.
These are comparisons of complete binaries. Frame dispatch also
moves code addresses.
[Screen results and static code addresses](aggregate.json)

The host is an Intel Core i7-10700K. The probes are single-threaded
Zig 0.16.0 ReleaseFast on `x86_64-linux-gnu` with `skylake+pku+sgx`.
The libzstd 1.6.0 revision is
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`, compiled with GCC 11.4.0
and `-O3 -DNDEBUG -march=skylake`. Both builds use ordinary
memory-backed reference input and 64 KiB callback caps. Within the
resident condition only the candidate uses the resident input option.
The production probe is the source-equivalent `f44d8d8` build of
`f73eda4`. Current main at `ccbb2c2` retains the same decoder and
probe sources.

## Full dispatch comparison

The frame dispatch binary ran all 116 conditions on CPU 13 with
SMT sibling 5. The matrix retains ten discarded isolation windows
under the 1% sibling activity limit. The reported rates are
geometric means over each cohort.

| Condition | Rows | Production MiB/s | Dispatch MiB/s | Dispatch / production and paired 95% interval | Below 0.98x |
| --- | ---: | ---: | ---: | ---: | ---: |
| Resident wrapped | 20 | 516.50 | 608.35 | 1.17783x [1.17271, 1.18289] | 0 |
| Ordinary callback, wrapped and linear | 24 | 517.39 | 512.88 | 0.99129x [0.98736, 0.99490] | 7 |
| Default full file | 24 | 465.06 | 465.04 | 0.99996x [0.99571, 1.00382] | 3 |
| Default 1 MiB | 24 | 492.74 | 492.47 | 0.99946x [0.99718, 1.00179] | 3 |
| Default 64 KiB | 24 | 456.84 | 457.90 | 1.00233x [1.00068, 1.00389] | 1 |

All twenty resident conditions improve, from `webster` L19 at
1.05384x to `x-ray` L3 at 1.52719x. The dispatch
probe reaches 53.49% of the libzstd memory-backed callback
reference in this cohort. The ordinary callback control bytes,
calls, and workspace sizes match. The weakest initial ordinary
row is wrapped `dickens` L19 at 0.95018x.
[Full results and callback counts](aggregate.json)

## Independent ordinary controls

All fourteen initial estimates below 0.98x were repeated on CPU 6
with SMT sibling 14, with four AB and four BA process pairs per
condition. Ten isolation windows were discarded. Every repeated
point estimate reaches 0.98x. The two intervals listed here still
include ratios below the threshold.

| Ordinary wrapped control | First matrix | Independent repeat | Paired 95% interval |
| --- | ---: | ---: | ---: |
| `x-ray` L19 | 0.97605x | 0.98121x | [0.96845, 0.99380] |
| `mr` L19 | 0.97535x | 0.98780x | [0.97264, 1.00310] |

The `x-ray` L19 AB and BA subsets are 0.96974x and 0.99282x.
The archive preserves both orders for all fourteen rows. The
frame dispatch variant is the candidate for production validation.
[Independent per-order results](aggregate.json)

## Correctness checks

Both experimental patches pass 15/15 focused ReleaseSafe tests.
They include callback failures, sink retry, literal staging reuse,
and a late failed trial in which the uncommitted reservation changes
while the acknowledged prefix remains intact. The benchmark compares
actual output against the frozen plaintext after every measured batch.
The evidence records exact wire size, digest, callback counts,
retained workspace bytes, and whole child RSS including verification
buffers.

The dispatch build also passes all 11 steps of the callback
differential with pinned libzstd. The archive binds the full
`test check check-wasm` command to the measured source digest.
Production validation still needs the terminal full gate.

The generic caller-buffer comparison probes both build successfully.
Their ELF program headers and load segment extents match, while
`.text` and several Zstd section payloads differ. The shared
Huffman refactor reaches this entry point, so the ELF comparison
motivates a separate timing campaign. The archive includes both
build logs and the section comparison.
[Verification evidence](aggregate.json)

## Caller-buffer controls

The two probes ran eight matched cold and prepared controls on CPU 5
with SMT sibling 13. Each condition interleaves production/candidate
A/B with same-production-binary A/A pairs. The campaign captured
216 qualified children, checked output and guards in each probe, and
recorded at most 0.571% sibling activity in any condition. The owned
full-gate process group was suspended during timing and resumed on
exit.

| Zstd input and lifecycle | A/B ratio | Paired 95% interval | A/A ratio |
| --- | ---: | ---: | ---: |
| `x-ray` full L3, cold | 1.01153x | [0.99838, 1.02044] | 0.99371x |
| `x-ray` full L3, prepared | 1.00690x | [0.99697, 1.01844] | 1.00812x |
| `x-ray` full L19, cold | 0.99463x | [0.98389, 1.00301] | 0.99275x |
| `x-ray` full L19, prepared | 1.01221x | [0.96558, 1.07900] | 0.97508x |
| `mozilla` 1 MiB L3, cold | 0.99324x | [0.98721, 0.99989] | 1.00396x |
| `mozilla` 1 MiB L3, prepared | 0.98843x | [0.97287, 1.00170] | 0.99347x |
| `nci` 64 KiB L19, cold | 0.98191x | [0.95205, 0.99888] | 0.99697x |
| `nci` 64 KiB L19, prepared | 1.00332x | [0.99523, 1.01147] | 0.99643x |

All eight A/B point estimates reach 0.98x. The confidence intervals
for `nci` L19 cold, `mozilla` L3 prepared, and `x-ray` L19 prepared
include ratios below 0.98x. The replay recomputes every pair from
the original child records.
[Caller-buffer results and uncertainty](aggregate.json)

## Replay

The bundle contains all measured patches, their exact binary
and source identities, the production build receipt, the ELF
layout records, and raw timing ledgers including discarded windows.
Run the offline replay from the repository root.

```sh
vort_epoch=docs/performance/decode/zstd-source-dispatch-layout-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
cmp "$vort_copy/aggregate.json" "$vort_epoch/aggregate.json"
```

The frame dispatch and alignment patches apply at `ccbb2c2`.
The capacity build originates at `f869f9a`. Live measurement
commands and pinned corpus hashes are preserved in the campaign
scripts and manifests.
