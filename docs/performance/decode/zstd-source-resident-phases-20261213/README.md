# Zstd Source resident decode phase samples

The raw-literal split removes most read callbacks on linear `sao`
L19, while throughput stays around half the resident libzstd
reference. This experiment samples the exact resident linear
baseline and raw-split executables from the preceding comparison.
Both Vort probes and the libzstd reference receive immutable input.
[Raw literal comparison](../zstd-source-resident-raw-20261213/README.md)

The capture binds both executable identities, the pinned loaded
libzstd 1.6.0, and the two original compressed and decoded digests
to the published benchmark manifest. It runs four paired batches
of 24 iterations in each process. The probes check the full output
and guard regions. Each case has baseline/candidate and
candidate/baseline process order. The host is an i7-10700K with
CPU 9 and sibling 1. The owned publication gate process groups
are suspended for capture and resumed on exit.

The Linux `perf` capture samples `cycles:u` at 2,999 Hz with Intel
LBR. It exports the hardware sample PC separately from the LBR chain.
The first LBR frame can be the target of a recent call, including the
entry of the fused sequence function. The replay matches PC and
chain views by nanosecond timestamp and period. It uses the sampled
PC and its inline source location for self attribution. The return
PC minus one supplies the caller location for shared copy functions.

## Phase attribution

The percentages below are shares of **sampled periods in the entire
paired probe process**, including Vort, libzstd, output delivery,
and verification. They are diagnostic CPU samples. The table keeps
read, table preparation, shared copying, and unattributed samples
separate in the aggregate.

| Qualified profile | Sequence decode | Match copy | Literal copy | Huffman | Table preparation |
| --- | ---: | ---: | ---: | ---: | ---: |
| Linear `sao` L19, baseline AB | 31.37% | 14.38% | 6.61% | 5.02% | 3.71% |
| Linear `sao` L19, raw split AB | 34.13% | 15.03% | 2.84% | 5.45% | 2.70% |
| Linear `sao` L19, raw split BA | 34.49% | 14.24% | 3.03% | 5.87% | 2.59% |
| Wrapped `sao` L3, raw split AB | 22.43% | 8.28% | 3.08% | 15.35% | 6.65% |
| Wrapped `sao` L3, raw split BA | 23.26% | 8.13% | 3.09% | 14.95% | 6.33% |

The linear baseline BA sample sees 2.98% sibling activity and
falls outside the 1% isolation limit. Its records remain in the
archive. The two complete wrapped pairs and the qualified linear
pair are available for build comparisons.
[Full phase distribution and isolation](aggregate.json)

Many sequence samples map to the instructions around the staged
repeat-offset copy and its commit. This motivates an independent
direct-reader experiment. The fused slice reader modifies its
block-local offsets in place because any error discards the
entire trial state. The paged cursor retains a staged copy and
commits it only on sequence success, preserving per-sequence retry.

## Block-local repeat offsets

The experiment changes only the slice sequence reader's offset
mutation. Both probes in its first 24-row matrix borrow immutable
input, and the pinned libzstd receives resident 64 KiB windows. It
starts from the previously measured raw-split build. It retains the
same workspaces, compressed wires, callback caps and byte-for-byte
output checks. This matrix ran on CPU 11 with sibling 3.

| History geometry | Rows | Raw split MiB/s | In-place offsets MiB/s | Candidate / baseline and paired 95% interval | Candidate / libzstd |
| --- | ---: | ---: | ---: | ---: | ---: |
| Linear | 4 | 595.33 | 802.31 | 1.34768x [1.33631, 1.35956] | 68.02% |
| Wrapped | 20 | 615.17 | 822.33 | 1.33676x [1.33067, 1.34339] | 70.90% |

All 24 conditions improve. The weakest linear condition is
`xml` L19 at 1.30860x, and the weakest wrapped condition is
`sao` L3 at 1.18345x. Linear `sao` L19 reaches 1.34213x.
The fused sequence executor's entry address remains `0x1358a40`.
Its compiled size falls from 4,269 to 2,866 bytes, and its static
instruction count from 969 to 666. This description applies
to the exact timed x86-64 binaries. ReleaseSafe passes 95/95
Zstd Source tests, including the ordinary paged cursor's rollback
and resident output validation.
[Exact matched rows and code shape](aggregate.json)

## Independent repeat

The repeat uses four AB and four BA process pairs per condition.
CPU 9 with sibling 1 qualifies the four linear files and wrapped
`sao` L3. The last `x-ray` L3 row exceeds the 1% sibling limit in
eight windows. Its attempted samples are preserved, and the
original five qualified rows are replayed from the incomplete
campaign's recorded batch ledger.

| Condition | Initial ratio | Independent repeat |
| --- | ---: | ---: |
| Linear `ooffice` L19 | 1.36395x | 1.34990x |
| Linear `reymont` L19 | 1.37703x | 1.38465x |
| Linear `sao` L19 | 1.34213x | 1.35422x |
| Linear `xml` L19 | 1.30860x | 1.23591x |
| Wrapped `sao` L3 | 1.18345x | 1.19857x |
| Wrapped `x-ray` L3 | See aggregate | 1.27627x |

The `x-ray` repeat uses CPU 4 with sibling 12 and qualifies on
its first window. Its paired interval is [1.26586, 1.28573].
[Qualified prefix, rejected windows, and replacement row](aggregate.json)

## Comparison with production

A 120-condition matrix compares the full resident candidate with
the source-equivalent `f44d8d8` build of `f73eda4`. The
decoder and probe sources on main at `c88eb35` match that
production baseline. The resident rows give the immutable backing
to the candidate. The reference libzstd uses memory-backed
callbacks on both sides. The ordinary groups use callbacks for
both Vort executables. CPU 4 with sibling 12 runs this comparison.

| Geometry and input | Rows | Production MiB/s | Candidate MiB/s | Candidate / production and paired 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Linear, resident candidate | 4 | 506.32 | 805.59 | 1.59106x [1.57357, 1.61266] |
| Wrapped, resident candidate | 20 | 518.94 | 819.10 | 1.57840x [1.57325, 1.58334] |
| Ordinary history output, full file | 24 | 518.56 | 515.81 | 0.99470x [0.99169, 0.99757] |
| Default full file | 24 | 468.60 | 468.26 | 0.99927x [0.99526, 1.00323] |
| Default 1 MiB | 24 | 494.01 | 493.72 | 0.99941x [0.99726, 1.00167] |
| Default 64 KiB | 24 | 455.21 | 458.76 | 1.00778x [1.00551, 1.01014] |

All 24 resident target conditions improve. Eleven of the 96
ordinary controls initially fall below 0.98x. The measurements
bind byte-identical output, exact retained allocation sizes,
callback counts, the CPU and target, and the pinned wire hashes.
[All 120 conditions](aggregate.json)

The first ordinary repeat qualifies `ooffice` L3 and `webster`
L19 on CPU 10 with sibling 2. Eight subsequent `xml` L3 windows
exceed the activity limit. The remaining nine rows qualify on
CPU 11 with sibling 3, with two discarded windows. The combined
eleven independent point estimates all reach 0.98x. The weakest
is default full-file `webster` L3 at 0.98393x with interval
[0.97548, 0.99179]. The replay retains the rejected windows and
verifies the two qualified rows from the original prefix.
[All ordinary control repeats](aggregate.json)

## Release validation

The current candidate's ReleaseFast caller-buffer probe has
identical program headers and all 49 allocated sections at the
same addresses as the previously measured dispatch probe. The
two differing loadable bytes are at ELF header offsets 40 and
41 in `e_shoff`. The previous eight caller-buffer controls
therefore cover the same loaded code and data.
[Caller-buffer evidence](../zstd-source-dispatch-layout-20261213/README.md#caller-buffer-controls)

The current candidate passes the native, i386, and WASI Source
gates with 16/16 build steps and 248/248 tests. The terminal log
is bound to the same source and patch digest as the timed probe.

The prior dispatch candidate finishes its default `check check-wasm`
command with exit 0 and 568/568 steps and 244/244 tests. Its
separate terminal log is in the measurement archive.

The resident decoder release commit is `f644ff7`. Verification
uses the repository's split gate, with the same source digest
as the measured probe and integrated code. The default
`check check-wasm` command exits zero with 568/568 steps and
248/248 tests. Native coverage accounts for all 6,272 root
indices. The Debug indexed run records 6,268 passes and two
configuration-dependent skips, and two delegated Brotli
resource cases pass in focused ReleaseSafe runs. The two other
native artifacts add seven passes. The pinned libzstd Source
differential passes all 11 steps. The integrated commit passes a
fresh 95/95 Source test run after rebasing. The combined default
command was still running when the split receipts completed.

## Replay

The archive retains the elapsed-time measurements, rejected
windows, candidate source and build records, the hardware sample
PCs and periods, LBR chains, and inline source maps. Offline
replay recomputes the phase attribution and the paired results
from the exported records. Run from a Vort checkout root.

```sh
vort_epoch=docs/performance/decode/zstd-source-resident-phases-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
cmp "$vort_copy/aggregate.json" "$vort_epoch/aggregate.json"
python3 "$vort_copy/split-validation/coverage.py" | cmp - "$vort_copy/split-validation/coverage.json"
```

The in-place offset patch applies at `c88eb35`. The resident
raw-split baseline was built at `1e1faea`. Live profiling needs
the executable paths and CPU PMU support recorded in the capture
commands.
