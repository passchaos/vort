# Current-source matched decode baseline, 2026-12-03, three children per row

This development-host measurement fixes Vort at
`9fe7daebff605584b5892d23212abcf8e9defd91` (codec source unchanged from
`0ab52d37`) and measures the same probe binary, frozen wires, reference
binaries, host and command line as the
[single-child refresh](../modern-decode-refresh-20261203/README.md). It is the
current baseline. Every row now runs in three fresh child processes and keeps
the least delayed one, because about one child in 200 draws a stack offset that
makes one participant 1.3–2x slower for its whole life; see the
[stack-aliasing investigation](../decode-stack-aliasing-20261203/README.md).
It is a profiling baseline, not a performance acceptance gate, an encoding
comparison, or a claim of industry leadership. No codec source changed.

## Results

All 72 fixed cold conditions per codec are included. Throughput is computed
from all measured pairs of the selected child with equal weight per corpus
row. Confidence intervals resample measured pairs within each row and AB/BA
stratum; they do not cover other hosts, corpora, or power policies.

| Matched cold API | Vort MiB/s | Reference MiB/s | Vort / reference | Fixed-row 95% CI |
| --- | ---: | ---: | ---: | ---: |
| Raw Deflate / libdeflate 1.26 | 880.39 | 1,283.30 | **68.60%** | 68.50%–68.70% |
| Zstd / libzstd 1.6.0 | 1,107.83 | 1,401.96 | **79.02%** | 78.89%–79.15% |
| Brotli / libbrotli 1.2.0 | 388.62 | 478.91 | **81.15%** | 81.04%–81.25% |

| Cold throughput ratio | 64 KiB | 1 MiB | Full file |
| --- | ---: | ---: | ---: |
| Raw Deflate | 65.93% | 70.01% | 69.95% |
| Zstd | 80.25% | 78.00% | 78.82% |
| Brotli | 78.81% | 86.18% | 78.66% |

Zstd's matched prepared pair (`NativeFrameDecoder.decodeIntoSlice` and a
retained `ZSTD_DCtx`) reached **80.64%** (95% CI 80.51%–80.75%) on its
additional 72 rows. The Deflate prepared label applies only to the retained
reference decompressor: Vort still calls its one-shot facade, and the
**68.55%** ratio is not a matched prepared comparison. This probe has no
matched prepared Brotli route.

The weakest cold rows are `reymont` 64 KiB L6 for Deflate (**59.93%**),
`mozilla` 1 MiB L3 for Zstd (**60.13%**), and full `mozilla` q11 for Brotli
(**49.36%**). The aggregate gaps are Deflate 1.46x, Zstd 1.27x and Brotli
1.23x.

### Agreement with earlier epochs

| Matched cold ratio | 2026-11-25 | 2026-12-03 single child | 2026-12-03 three children |
| --- | ---: | ---: | ---: |
| Raw Deflate | 68.75% | 68.54% | 68.60% |
| Zstd | 79.02% | 79.15% | 79.02% |
| Brotli | 83.15% | 81.81% | 81.15% |

Deflate and Zstd reproduce within 0.2% across all three. Brotli settles at
**81.15%**, which matches the 81.07%–81.26% that the single-child comparison
gave after excluding its five reference-slow rows: the 2026-11-25 headline was
lifted by two such rows and the single-child 2026-12-03 headline by one. The
stable Brotli gap is about 1.23x, not 1.20x.

### Child selection

Five of the 1,080 children drew the slow stack and were rejected:

| Row | Largest / smallest child total time |
| --- | ---: |
| `brotli_dickens_65536_6_cold` | 1.605 |
| `brotli_dickens_1048576_11_cold` | 1.549 |
| `brotli_reymont_1048576_11_cold` | 1.497 |
| `zstd_mr_1048576_19_cold` | 1.193 |
| `zstd_nci_65536_19_prepared` | 1.182 |

The median row spread is 1.016 and the 95th percentile 1.072. A single-child
matrix would have carried all five rows; the earlier single-child run carried
`brotli_dickens_65536_11_cold` at 145.31%, which this run measures at 83.41%.
Three further rows move by 4–6% between the two runs, within the ordinary
spread of one-iteration full-size rows.

### Memory scope

Cold whole-child RSS medians were 7,992 KiB (Deflate), 8,568 KiB (Zstd), and
10,522 KiB (Brotli) across their respective size matrices. The maxima were
240,504, 239,480 and 242,976 KiB. Each child runs **both** sides: this records
probe/process scale including buffers, loaded libraries, and validation, not
codec-only heap or a Vort/reference memory ratio. Per-side RSS requires an
isolated memory experiment.

## Measurement contract and provenance

- 12 complete Silesia files plus their 64 KiB and 1 MiB prefixes; two producer
  levels per codec (Deflate L6/L9, Zstd L3/L19, Brotli q6/q11). The 216 encoded
  fixtures and 36 plain buffers are the same frozen bytes as in the
  [original epoch](../modern-decode-current-20261111/README.md). All lengths
  and hashes, including full local corpus files, were checked before timing.
- 360 isolated rows, each run in three fresh children: 216 matched cold, 72
  matched Zstd prepared, 72 Deflate reference-only prepared. Each child has two
  warmup and six measured AB/BA pairs. Batches use 100, 20, and 1 iterations at
  64 KiB, 1 MiB and full size. No samples were trimmed within a child. The
  child with the smallest combined measured batch time represents the row; all
  1,080 children are archived with their totals and the selection is
  re-verified offline. One-shot state creation inside each selected API is
  timed; file I/O, library loading, allocations of caller buffers, and full
  final output validation are outside the timed batches.
- Output lengths are checked every iteration, full plaintext and guard bytes
  every batch. Exact compressed consumption is checked on both Deflate APIs;
  the chosen Zstd and Brotli one-shot APIs do not expose it.
- Intel i7-10700K, single-threaded children pinned to logical CPU 15 (SMT
  sibling 7), Linux 6.8.0-79-generic, Zig 0.16.0 ReleaseFast,
  `x86_64-linux-gnu`, `skylake+pku+sgx`. `intel_pstate`, `powersave`, turbo
  enabled. Compilation completed before sampling. No host snapshots bracket
  this run; the manifest's environment record is the only host-state
  provenance.
- The same five reference library binaries and build provenance are preserved
  in the original archive; the manifest binds their relocated absolute paths
  and checked hashes. Actual loaded library closures are recorded per child.
  Vort source-registry SHA-256:
  `4e4dc0cde0bd14ae03ef255f76f311fb7e0d66b7a1010645a2d74d179d192e28`.
  Measured executable SHA-256:
  `c89e8c39ca9f539bfb3204ad36eef38c626462a8c081e69274a4f572b911ddd5`.

The timing runner completed all 360 rows in 508.8 s and wrote the summary and
CSV with exit status 0.

## Artifacts and reproduction

`manifest.json.gz`, `probe.gz`, `raw-rows.tar.gz`, `summary.json`,
`matrix.csv.gz`, `matrix.log.gz` and `build.log.gz` preserve the original bytes
for each listed artifact. The raw archive retains, for every row, the selected
child's report, RSS sidecar and stderr file, a `children.json` with every
child's report, and each child's RSS sidecar and stderr file (all empty). Probe
stdout is retained as structured JSON, not byte-for-byte stdout text.
`aggregate.json` is derived by `verify.py` from all selected measured pairs;
`prepare.py` records the child count in the manifest. The full corpus and
wires are not stored in Git.

Offline validation (from the measured revision's harness):

```sh
epoch=docs/performance/modern-decode-refresh-20261203-children
(cd "$epoch" && sha256sum -c SHA256SUMS)
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$PWD/tools/decode" \
  python3 "$epoch/verify.py" "$epoch"
```

To reproduce the timings, use the measured source revision, recover the
verified frozen fixtures (or reproduce them from the original epoch), and
bind them to the archived executable or a fresh ReleaseFast build:

```sh
epoch="$PWD/docs/performance/modern-decode-refresh-20261203-children"
original="$PWD/docs/performance/modern-decode-current-20261111"
scratch=$(mktemp -d)
git worktree add --detach "$scratch/source" 9fe7daebff605584b5892d23212abcf8e9defd91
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
  --bootstrap 2000 --iterations-64k 100 --iterations-1m 20 --iterations-full 1 \
  --children 3
```
