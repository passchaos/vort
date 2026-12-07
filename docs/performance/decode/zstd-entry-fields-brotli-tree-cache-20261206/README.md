# Zstd entry field loads and the Brotli packed-tree cache, 2026-12-06

Two decoder increments measured together against the same baseline probe.
The Zstd rows show the first increment and the Brotli rows the second;
Deflate is the control.

| Change | Commit | What it does |
| --- | --- | --- |
| Zstd entry field loads | `5fe3d7c47` | The dense-Huffman sequence loop reads `base`, `next_state`, `additional_bits` and `state_bits` from the table entry instead of shifting them out of one word. |
| Brotli packed-tree cache | `7393a7336` | Eight slots per tree family keep expanded packed command and distance trees, and the active tree is reached through one pointer. A single-symbol code no longer zeroes a whole tree, and a literal lookup is cleared only for long codes or an incomplete code. |

## Method

- Baseline probe from `edb7ebc30`, whose decode source equals `c11a07df4`.
  Candidate probe from the working tree of `7393a7336`. Both built with
  `zig build build-decode-compare -Doptimize=ReleaseFast -Dcpu=skylake+pku+sgx`.
  Probe SHA-256: baseline `0923749fa9eccb9dd9215e37a45ba14acfbcc11f0a40eb629b6eb8837c05d63a`,
  candidate `674177a216ab91398bc64e1f8d9eb5decbaf211c01a3b90920dec991a158e777`.
- `tools/decode/matrix.py --lifecycles cold --cpu 15`: twelve Silesia files at
  64 KiB, 1 MiB and full size, levels 3 and 19 for Zstd and qualities 6 and
  11 for Brotli, three fresh children per row with the least delayed child
  kept, six rounds after two warmup rounds.
- Two runs per probe between 09:10 and 10:01 on 2026-12-06, after every
  other job on the host had stopped. Each row keeps the faster run of each
  probe. The baseline runs preceded the candidate runs, so the reference
  column is reported as a drift check.
- References are the December 3 builds: libdeflate 1.26, libzstd 1.6.0 and
  libbrotli 1.2.0. Host: Core i7-10700K, `powersave` governor, development
  host. This is an observational baseline, not a dedicated-host acceptance.

## Results

Vort time of the baseline divided by Vort time of the candidate, over the
72 cold rows of each codec. The interval is a 95% row-wise interval on the
logarithm of the row ratios.

| Codec | Rows | Vort speedup | 95% interval | Reference drift | Vort / reference before | Vort / reference after |
| --- | ---: | ---: | --- | ---: | ---: | ---: |
| Zstd | 72 | **1.0409** | 1.0334 to 1.0484 | 0.9991 | 79.00% | **82.30%** |
| Brotli | 72 | **1.0148** | 1.0060 to 1.0237 | 1.0021 | 82.13% | **83.17%** |
| Deflate (control) | 72 | 1.0004 | 0.9974 to 1.0034 | 0.9999 | 87.70% | 87.74% |

Strongest and weakest rows:

| Codec and row | Speedup | Reference drift | Baseline | Candidate |
| --- | ---: | ---: | ---: | ---: |
| Brotli `mozilla` full q11 | **1.316** | 0.996 | 238.11 ms | 180.96 ms |
| Brotli `xml` 64 KiB q11 | 1.119 | 1.006 | 7.09 ms | 6.33 ms |
| Brotli `nci` 64 KiB q11 | 1.090 | 1.014 | 6.21 ms | 5.70 ms |
| Brotli `samba` full q11 | 1.059 | 1.001 | 46.67 ms | 44.08 ms |
| Brotli `ooffice` full q6 | 0.982 | 0.992 | 26.10 ms | 26.56 ms |
| Zstd `dickens` 1 MiB L19 | **1.102** | 1.014 | 21.46 ms | 19.48 ms |
| Zstd `ooffice` 64 KiB L19 | 1.094 | 1.010 | 9.39 ms | 8.58 ms |
| Zstd `nci` 64 KiB L3 | 1.089 | 0.999 | 2.59 ms | 2.38 ms |
| Zstd `sao` 64 KiB L3 | 0.977 | 0.979 | 6.70 ms | 6.86 ms |

The Brotli increment is a cliff repair: full `mozilla` q11 was the weakest
Brotli row at 1.847x libbrotli and now decodes 31.6% faster. Its geometric
mean over all 72 rows is 1.48%.

## Instruction counts

Per decode, measured with `perf stat` on probes built with `-mcpu=native`.

| Fixture | Baseline | Candidate |
| --- | ---: | ---: |
| Zstd `mozilla` 1 MiB L3 (15,465 sequences) | 4.554M | 4.327M |
| Zstd `mozilla` 1 MiB L19 | 5.147M | 4.988M |
| Zstd `dickens` 1 MiB L3 (107,143 sequences) | 19.20M | 17.85M |
| Brotli `mozilla` full q11 | 2.747G | 1.861G |
| Brotli `samba` full q11 | 521.0M | 491.2M |
| Brotli `dickens` full q11 | 218.4M | 220.6M |
| Brotli `xml` 64 KiB q11 | 684.7K | 630.8K |
| Brotli `nci` 64 KiB q11 | 609.9K | 572.6K |

## What the measurements established

- **The medium Zstd executor keeps the word form.** With the entry form in
  both executors, `nci` 64 KiB L19 retired 0.8% more instructions and 206
  more branch misses per decode and ran 4.6% slower in an interleaved
  re-measurement (2.195 to 2.297 ms per 100 decodes). With the word form
  restored there, the same row measures 2.166 to 2.181 ms against a
  reference that moved from 1.465 to 1.480 ms.
- **New header fields go after the existing ones.** The first cache layout
  replaced the active-tree fields in place, which moved every later field
  of the compressed header. `xml` 1 MiB q11 and `nci` full q11 then ran 2%
  to 5% slower although their hit path was unchanged. With the caches
  appended after the last field, an interleaved comparison of the pointer
  cache alone gives `xml` 1 MiB q11 0.991, `nci` full q11 0.997, `dickens`
  full q11 0.997, `samba` full q11 0.956 and `mozilla` full q11 0.748 of
  the baseline time.
- **A pointer beats a copy on a switch.** Copying the cached tree into the
  active slot leaves the hit path identical to the baseline and reaches
  0.765x instructions on `mozilla` full q11, but measured 1.222x there
  against 1.337x for the pointer form in the same interleaved session.
- **The inline tier is checked first.** With the cache checked first, an
  inline-tier stream paid one more compare per command and `xml` 1 MiB q11
  ran 3.4% slower; checking the inline tier first brings that row to 0.7%
  slower than the baseline, within the drift of its reference.
- **A literal lookup needs its clear only sometimes.** `PackedLookup(10)`
  cleared 2 KiB before filling. Clearing only for codes longer than the
  lookup, or when the fill leaves a slot empty, saves 7.9% of the
  instructions on `xml` 64 KiB q11. Clearing never, with a second fill on
  the rare miss, cost 1% to 2% on q6 rows and was not kept.
- **Splitting the Zstd sequence loop is not worth it.** Moving the loop
  into its own function and adding a call-free fast loop removed 1% to 3%
  of the instructions and adds about 300 lines to a 50,608-line file.

## Rows below 0.98

- Zstd `sao` 64 KiB L3 is 0.977 while its reference is 0.979. An interleaved
  re-measurement gives 0.982 for Vort against 0.988 for the reference.
- The Deflate control has three rows at 0.975 to 0.981 (`mozilla` 64 KiB L9,
  `xml` 64 KiB L6, `osdb` 64 KiB L6) with references at 0.965 to 0.986. The
  candidate does not change Deflate's decode path.
- No Brotli row is below 0.98; the lowest is `ooffice` full q6 at 0.982 with
  its reference at 0.992.

## Gate

The full gate on `7393a7336` passes: **426/426 steps, 6167/6169 tests, 2 skipped** (`zig build -j12 test check check-wasm -Doptimize=ReleaseSafe --summary all`, 10:04 to 12:45 on 2026-12-06; `full-gate.log.gz`). The log carries the two known `failed command` lines, from `source_reverse_wasm_gate.js` and from a nested `vort-tests --listen=-`; the Build Summary is authoritative.

## Differential fuzz

`zig build run-codec-differential-fuzz -Doptimize=ReleaseSafe -- --seed=0x6a09e667 --deep`
passes on the same source in ReleaseSafe against the system references
(zlib 1.2.11, zstd 1.4.8, libbrotli 1.2.0): 14,684 generated wires round-trip,
decode to the exact size and interoperate with the references; of 411,180
truncation cuts 404,308 are rejected by both sides and 6,872 accepted by
both, with no one-sided truncation verdict among the 396,100 cuts checked
against a reference; of 466,014 mutations 382,449 are rejected and 12,511
are accepted by one side only, which the harness records as a protocol
observation and not as an output mismatch. All 13,828 mutated or truncated
inputs that a reference accepts decode to the reference's output
(`fuzz-all.log.gz`).

## Files

- `summary.json`: every row with baseline and candidate medians for Vort and
  the reference, and the aggregates above.
- `matrix-base-1.csv.gz`, `matrix-base-2.csv.gz`,
  `matrix-candidate-1.csv.gz`, `matrix-candidate-2.csv.gz`: the four cold
  matrices.
- `manifest-base.json.gz`, `manifest-candidate.json.gz`: probe, reference,
  fixture and environment records of one run per probe.
- `full-gate.log.gz`: the full gate on `7393a7336`.
- `fuzz-all.log.gz`: the deep differential fuzz of all codecs on the same
  source.
- `SHA256SUMS`.
