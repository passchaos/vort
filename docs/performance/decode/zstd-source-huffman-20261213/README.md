# Zstd Source Huffman runs from resident pages

The baseline is `636b673` and the candidate is `4acde14`. The
Source cursor bounds each copy to the active Huffman stream and reuses the
contiguous decoder's 64-bit reservoir inside the initialized input page.
Refills use the checked reader at page boundaries. Each stream transition
opens its own reverse reader.
The literal cursor commits the exact prefix before returning a read error.

## Matched results

| Callback read and write cap | Rows | Baseline MiB/s | Candidate MiB/s | libzstd 1.6.0 MiB/s | Candidate / baseline | Paired 95% interval | Candidate / libzstd |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 64 KiB | 72 | 232.67 | 260.13 | 1,236.08 | **1.11802x** | [1.11617, 1.11987] | 21.04% |
| 4 KiB | 12 | 254.37 | 290.62 | 1,335.55 | **1.14250x** | [1.13413, 1.14960] | 21.76% |

The 64 KiB median row gain is 1.06909x. The largest gain is
`x-ray` 64 KiB L3 at 1.89873x. Full-file `sao` L3 reaches
1.53519x. The weakest primary point estimate is full-file `dickens`
L19 at 0.97950x, with interval [0.94544, 1.00191]. A separate repeat
with four AB and four BA process pairs reaches 1.02356x with interval
[1.00151, 1.04521]. The original row remains in the primary aggregate.
`x-ray` 1 MiB L19 measures 0.98292x with interval [0.96881, 0.99605].
The widest gap to libzstd in the 64 KiB matrix is `mr` 1 MiB L19,
where Vort reaches 16.53% of reference throughput.

All 12 small-I/O controls and all eight caller-buffer controls clear
0.98x. The smallest point estimates are 0.99536x for Source `xml`
1 MiB L3 with 4 KiB caps and 0.99083x for cold Deflate `dickens` at L6.
The caller-buffer executables have identical program headers, all 49
allocated sections and all load segment bytes. The Source benchmark
executable's `.text` grows from 747,577 to 749,273 bytes.
[Recomputed statistics](aggregate.json)

## Measurement and validation

- Zig 0.16.0 ReleaseFast targets `x86_64-linux-gnu` and
  `skylake+pku+sgx`. Each timed child uses one thread on CPU 15 of the
  i7-10700K, with powersave and turbo enabled. The matrix records 98
  isolation checkpoints, zero competing builds or tests, and 0.4977%
  busy ticks on sibling CPU 7.
- Both builds decode the same frozen 12-file Silesia corpus at 64 KiB,
  1 MiB and full size with Zstd L3 and L19. Each Source condition retains
  two warmups and six pairs per child in both AB and BA process orders.
  Throughput uses uncompressed bytes and the geometric mean of elapsed
  times. The paired interval resamples inner pairs within the fixed
  process orders and corpus. The caller-buffer controls retain 432
  child reports, including A/A.
- Each measured batch checks plaintext, guard bytes and exact input
  counts. Replay checks callback counts, physical bytes read and retained
  capacities against the baseline. Peak RSS includes the reference
  decoder, fixtures, validation buffers and both sets of workspaces.
- The native, 32-bit x86 and actual WASI Source reverse and history
  suites pass 518 tests. Refill error coverage now checks prefix
  publication and retry with 9- and 31-byte entropy pages.
  libzstd 1.6.0 comparisons pass the golden suite with 131,158
  nonempty truncation prefixes and both 128 MiB window cases.
- Post-rebase `zig build -j8 check check-wasm --summary all` passes
  568 build steps and 238 tests. The native library suite accounts for
  all 6,267 Zig test indexes. Ten workers using the built Debug test
  binary record 6,263 passes and two skips. The last two Brotli resource
  contracts cover their allocation-failure sweeps in focused ReleaseSafe
  runs. Both auxiliary native suites pass in Debug and ReleaseSafe.

Candidate CPU samples still put literal copying and decoding at 53.65%
of self cycles for `x-ray` 64 KiB L3 and 30.34% for full `sao` L3.
The compressed-block executor accounts for 37.81% in `mozilla` 1 MiB
L19, where literal copying and decoding account for 7.85%. Each profile
also samples the reference and validation code. The profiles can guide
a follow-up on the Huffman lookup dependency chain and on per-sequence
work in the compressed-block executor.

## Replay

Run from a Vort checkout with the recorded `tools/decode` helpers. The
archive contains raw timing reports, file and executable identities,
isolated RSS, CPU samples, the original patch and validation logs.

```sh
vort_epoch=docs/performance/decode/zstd-source-huffman-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_replay_dir=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_replay_dir"
PYTHONDONTWRITEBYTECODE=1 python3 "$vort_epoch/replay.py" "$vort_replay_dir"
python3 "$vort_replay_dir/summarize-native-validation.py" "$vort_replay_dir"
```

To measure again, build `build-zstd-source-sink-compare build-decode-compare`
for each revision with the target flags above. Place the binaries below
`base/bin` and `candidate/bin` in a fresh measurement directory and
run the archived `measure.py --manifest` with the live frozen fixture
manifest. The archive keeps the independent weak-row replay driver and
the profile commands.
