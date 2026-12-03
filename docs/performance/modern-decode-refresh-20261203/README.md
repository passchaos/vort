# Current-source matched decode baseline, 2026-12-03

This development-host measurement fixes Vort at
`0ab52d379c009f75a39b5f28f54524b63a1dde67`. It repeats the
[2026-11-25 epoch](../modern-decode-refresh-20261125/README.md) on the same
frozen wires, reference binaries, host and command line. It is a profiling
baseline, not a performance acceptance gate, an encoding comparison, or a claim
of industry leadership. No codec source changed in this evidence increment.

## Results

All 72 fixed cold conditions per codec are included. Throughput is computed
from all measured pairs with equal weight per corpus row. Confidence intervals
resample measured pairs within each row and AB/BA stratum; they do not cover
other hosts, corpora, power policies, or the process-stable reference modes
described below.

| Matched cold API | Vort MiB/s | Reference MiB/s | Vort / reference | Fixed-row 95% CI |
| --- | ---: | ---: | ---: | ---: |
| Raw Deflate / libdeflate 1.26 | 870.23 | 1,269.63 | **68.54%** | 68.43%–68.65% |
| Zstd / libzstd 1.6.0 | 1,097.11 | 1,386.19 | **79.15%** | 78.96%–79.33% |
| Brotli / libbrotli 1.2.0 | 385.93 | 471.74 | **81.81%** | 81.65%–81.97% |

| Cold throughput ratio | 64 KiB | 1 MiB | Full file |
| --- | ---: | ---: | ---: |
| Raw Deflate | 65.72% | 70.23% | 69.77% |
| Zstd | 80.20% | 78.01% | 79.24% |
| Brotli | 80.82% | 86.36% | 78.45% |

Zstd's matched prepared pair (`NativeFrameDecoder.decodeIntoSlice` and a
retained `ZSTD_DCtx`) reached **80.54%** (95% CI 80.38%–80.70%) on its
additional 72 rows. The Deflate prepared label applies only to the retained
reference decompressor: Vort still calls its one-shot facade, and the
**68.33%** ratio is not a matched prepared comparison. This probe has no
matched prepared Brotli route.

The weakest cold rows are `reymont` 64 KiB L6 for Deflate (**60.36%**),
`mozilla` 1 MiB L3 for Zstd (**60.16%**), and full `mozilla` q11 for Brotli
(**48.69%**). The ordering of the aggregate gaps is unchanged: Deflate is the
largest (1.46x), then Zstd (1.26x), then Brotli (1.22x).

### Memory scope

Cold whole-child RSS medians were 7,992 KiB (Deflate), 8,568 KiB (Zstd), and
10,538 KiB (Brotli) across their respective size matrices. The maxima were
240,504, 239,480 and 243,072 KiB. Each child runs **both** sides: this records
probe/process scale including buffers, loaded libraries, and validation, not
codec-only heap or a Vort/reference memory ratio. Per-side RSS requires an
isolated memory experiment.

## Comparison with the 2026-11-25 epoch

Seventy-two commits separate the two measured revisions. The only change under
a decode directory is `f31181f2`, which adds `src/cpu_features.zig` and routes
`src/zstd/sequence/match_copy.zig` to `rep movsb` at runtime. No Brotli or
Deflate decode source changed.

| Matched cold ratio | 2026-11-25 | 2026-12-03 | Shift | Stable rows only |
| --- | ---: | ---: | ---: | ---: |
| Raw Deflate | 68.75% | 68.54% | −0.30% | 68.75% → 68.54% (72) |
| Zstd | 79.02% | 79.15% | +0.17% | 79.02% → 79.06% (71) |
| Brotli | 83.15% | 81.81% | −1.61% | 81.07% → 81.26% (67) |

Both participants ran about 1.8% slower in absolute terms on 2026-12-03
(Vort 0.98x, references 0.98x–1.00x), so ratios are the comparable quantity.
Deflate and Zstd reproduce within 0.3% with every size group inside ±1%.

Brotli does not reproduce from its headline alone. Ten of the 360 rows move by
more than 5% between epochs, and in the five Brotli cold rows the Vort side is
stable within 5% while the **libbrotli reference side switches between two
process-stable timing modes**:

| Row | Vort 12-03 / 11-25 | Reference 12-03 / 11-25 | Ratio 11-25 | Ratio 12-03 |
| --- | ---: | ---: | ---: | ---: |
| `dickens` 1 MiB q6 | 1.04x | 0.43x | 203.77% | 84.84% |
| `osdb` 1 MiB q6 | 1.02x | 0.46x | 224.46% | 100.09% |
| `dickens` 64 KiB q11 | 1.02x | 1.81x | 81.62% | 145.22% |
| `reymont` full q11 | 1.04x | 0.81x | 91.36% | 77.94% |
| `x-ray` 64 KiB q6 | 0.95x | 0.90x | 63.24% | 59.94% |

All six measured pairs within each child agree, so this is not transient
interference; the mode is fixed per child process and differs between
processes. The [stack-aliasing investigation](../decode-stack-aliasing-20261203/README.md)
identified the cause: the kernel's sub-page stack randomization occasionally
places a hot decode load's stack slot at the page offset of a store issued
every iteration, and the load then blocks on store forwarding for the process's
whole life. The fixed-row intervals cannot see it, and the 2026-11-25 Brotli
headline was lifted by two reference-slow rows just as the 2026-12-03 headline
is lifted by one. Excluding those five rows, the two epochs agree within 0.2%
at about **81%**, which is the better statement of the stable Brotli gap.
Three Zstd prepared rows also move by more than 20% (`mr` full L19, `samba`
1 MiB L3, `webster` 1 MiB L3) in both directions, without moving the 72-row
prepared aggregate (81.00% → 80.54%).

This single-child matrix is superseded as the current baseline by the
[three-child refresh](../modern-decode-refresh-20261203-children/README.md),
whose harness keeps the least delayed of three fresh children per row.

## Measurement contract and provenance

- 12 complete Silesia files plus their 64 KiB and 1 MiB prefixes; two producer
  levels per codec (Deflate L6/L9, Zstd L3/L19, Brotli q6/q11). The 216 encoded
  fixtures and 36 plain buffers are the same frozen bytes as in the
  [original epoch](../modern-decode-current-20261111/README.md). All lengths
  and hashes, including full local corpus files, were checked before timing.
- 360 isolated rows: 216 matched cold, 72 matched Zstd prepared, 72 Deflate
  reference-only prepared. Each has two warmup and six measured AB/BA pairs.
  Batches use 100, 20, and 1 iterations at 64 KiB, 1 MiB and full size. No
  samples were trimmed. One-shot state creation inside each selected API is
  timed; file I/O, library loading, allocations of caller buffers, and full
  final output validation are outside the timed batches.
- Output lengths are checked every iteration, full plaintext and guard bytes
  every batch. Exact compressed consumption is checked on both Deflate APIs;
  the chosen Zstd and Brotli one-shot APIs do not expose it.
- Intel i7-10700K, single-threaded children pinned to logical CPU 15 (SMT
  sibling 7), Linux 6.8.0-79-generic, Zig 0.16.0 ReleaseFast,
  `x86_64-linux-gnu`, `skylake+pku+sgx`. `intel_pstate`, `powersave`, turbo
  enabled. Compilation completed before sampling. Unlike the 2026-11-25 epoch,
  **no host snapshots bracket this run**; the manifest's environment record is
  the only host-state provenance.
- The same five reference library binaries and build provenance are preserved
  in the original archive; the new manifest binds their relocated absolute
  paths and checked hashes. Actual loaded library closures are recorded per
  row. Vort source-registry SHA-256:
  `cf3f211fa4eef6b8dadb566d67f71b89390809957ec5d80050a093032eb1923d`.
  Measured executable SHA-256:
  `c89e8c39ca9f539bfb3204ad36eef38c626462a8c081e69274a4f572b911ddd5`.

The timing runner completed all 360 rows in 203.9 s and wrote the summary and
CSV with exit status 0.

## Artifacts and reproduction

`manifest.json.gz`, `probe.gz`, `raw-rows.tar.gz`, `summary.json`,
`matrix.csv.gz`, `matrix.log.gz` and `build.log.gz` preserve the original bytes
for each listed artifact. The raw archive retains every row JSON, RSS sidecar and
stderr file (all empty). Probe stdout is retained as structured JSON within
those rows, not byte-for-byte stdout text. `aggregate.json` is derived by
`verify.py` from all measured pairs; `prepare.py` and `verify.py` are
byte-identical to the 2026-11-25 copies. The full corpus and wires are not
stored in Git.

Offline validation (from the measured revision's harness):

```sh
epoch=docs/performance/modern-decode-refresh-20261203
(cd "$epoch" && sha256sum -c SHA256SUMS)
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$PWD/tools/decode" \
  python3 "$epoch/verify.py" "$epoch"
```

To reproduce the timings, use the measured source revision, recover the
verified frozen fixtures (or reproduce them from the original epoch), and
bind them to the archived executable or a fresh ReleaseFast build:

```sh
epoch="$PWD/docs/performance/modern-decode-refresh-20261203"
original="$PWD/docs/performance/modern-decode-current-20261111"
scratch=$(mktemp -d)
git worktree add --detach "$scratch/source" 0ab52d379c009f75a39b5f28f54524b63a1dde67
cd "$scratch/source"
mkdir -p "$scratch/references" "$scratch/matrix"
tar -xzf "$original/reference-libraries.tar.gz" -C "$scratch/references"
gzip -dc "$epoch/probe.gz" > "$scratch/probe"
chmod +x "$scratch/probe"
# Build instead with: zig build -j6 -Dtarget=x86_64-linux-gnu \
#   -Dcpu=skylake+pku+sgx -Doptimize=ReleaseFast build-decode-compare
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$PWD/tools/decode" \
  python3 "$epoch/prepare.py" --template "$original/manifest.json" \
  --references "$scratch/references" --fixtures "$frozen_fixture_dir" \
  --corpus "$silesia_dir" --probe "$scratch/probe" --output "$scratch/matrix"
env -u LD_LIBRARY_PATH PYTHONDONTWRITEBYTECODE=1 taskset -c 0,15 \
  python3 tools/decode/matrix.py --probe "$scratch/probe" \
  --references "$scratch/matrix/references.json" --corpus "$silesia_dir" \
  --out-dir "$scratch/matrix" --cpu 15 --target-cpu skylake+pku+sgx \
  --sizes 65536,1048576,full --lifecycles cold,prepared --rounds 6 --warmup 2 \
  --bootstrap 2000 --iterations-64k 100 --iterations-1m 20 --iterations-full 1
```
