# Resolved command cache across writer passes, 2026-12-08

The q8 profile moved from the matcher to the adaptive split writer. The
writer resolves every command twice: once for frequency counting and once for
payload emission. Large plans retain that resolution for the second pass.

## Profile

`perf record` on `zig-out/bin/vort-br-planned-encode-bench` with the 5.3 MiB
XML file, `--planned-quality 8 --iterations 1`, ReleaseFast. Top self and
inclusive symbols:

| Symbol | Self | Inclusive |
| --- | ---: | ---: |
| `br.encodeCommandPlanWithAdaptiveSplitWrite` | 21.69% | 44.67% |
| `lz77.findBestHashMatchWithLayout` | 16.25% | 16.89% |
| `br.commandEntryForLengthsAndDistance` | 4.85% | 10.66% |
| `br.encoder.command_plan.PrefixAlphabetFor(704).recordFrequency` | 5.77% | 5.77% |
| `br.commandWireDistance` | 4.54% | 4.54% |
| `br.encoder.distance.encodeWithFormat` | 3.62% | 3.63% |
| `br.length.codeForValue` (two instantiations) | 3.55% + 3.36% | 6.91% |
| `br.decoder.distance_history.symbolForDistance` | 3.16% | 3.16% |
| `br.encoder.bit_writer.Writer.writeBits` | 2.43% | 2.43% |
| `br.chooseCommandAndDistanceSplitsAlloc` | 2.33% | 3.84% |

The adaptive writer's inclusive share is the dominant cost. Its command and
distance helpers are resolved in both the counting pass and the emission
pass. The existing stack `command_symbols` cache covers only plans of at most
128 commands; larger plans recompute the symbol, wire distance and recent
symbol in the second pass.

## Change

`ResolvedCommand` stores the symbol, wire distance and recent symbol for each
command. Plans larger than 128 commands allocate the array for the counting
pass and consume it during emission, skipping `commandWireDistance`,
`resolveHqCommand`, `recentDistanceSymbol` and
`commandEntryForLengthsAndDistance` there. Exact HQ commands keep the
recomputation path. Same-last plans also keep it: the plan is chosen after
the counting pass and rewrites the command symbol during emission.

The array is allocated in both the plain and prepared paths even when the
prepared cache hits. Only the counting pass fills it, and a hit leaves it
unused. This preserves the prepared-cache allocation-parity contract, which
compares the plain and cached writers' allocation sequences and fail-index
sweeps. The first version allocated only on a counting miss and failed
`Brotli prepared command distance context wire and resource parity`.

The cache is enabled only for writer inputs of at least 128 KiB. Without the
threshold, the 4/16/64 KiB ladder measured a 1.0120 geometric mean with one
0.9715 row, while the 1 MiB matrix measured 1.1145. The threshold keeps the
small single-block rows on the previous writer path and leaves the measured
1 MiB target rows on the cached path.

## Wire identity

Interleaved baseline/candidate runs on the same XML input, three pairs, all
outputs byte-identical (`vort_bytes`, `lazy_bytes`, `ratio_bytes`,
`reference_bytes` and the combined checksum match). The nine built-in bench
cases (`json`, `source`, `log`, `dictionary`, `mixed`, `uppercase`,
`incompressible`, `records_q8`, `source32k`) are also identical.

## Timing

Baseline and candidate, `--iterations 3`, XML 5.3 MiB q8, best interleaved
round per process:

| Pair | Baseline ns | Candidate ns | Speedup |
| --- | ---: | ---: | ---: |
| 1 | 4,020,259,286 | 3,557,822,455 | 1.1300 |
| 2 | 4,018,243,685 | 3,553,771,040 | 1.1307 |

Geometric mean speedup is about **1.130x** (13.0% faster) on this row. An
earlier three-pair screen before the allocation-parity fix measured
1.1186/1.1257/1.1260; the fix adds only an unused allocation on a prepared
hit, so the gain is stable.

### 1 MiB q8/q9 target matrix

Twelve Silesia 1 MiB prefixes at q8 and q9, 24 rows, baseline vs candidate,
`--iterations 1`, best interleaved round:

- Geometric mean speedup **1.1169** (11.7% faster).
- Weakest rows are `mozilla` q8 0.9837 and q9 0.9861; every row is at least
  0.9837, above the 0.98 control floor.
- Wire identity: all 24 rows have identical `vort/lazy/ratio/reference`
  bytes and combined checksums.

### 36-row control ladder

Twelve Silesia sources at 4/16/64 KiB, q8 and q9, 72 rows. The cache is
disabled for these single-block inputs by the 128 KiB threshold. Measured
geometric mean is 1.00385 with zero wire differences. The weakest
single-iteration row was 0.9429; three-iteration repeats of `nci` 16 KiB q9,
`x-ray` 64 KiB q9 and `dickens` 64 KiB q8 stayed in 0.9836-1.0203,
consistent with measurement noise on the unchanged path.

### q10/q11 non-regression subset

Four 1 MiB prefixes (`dickens`, `mozilla`, `xml`, `x-ray`) at q10 and q11,
8 rows: geometric mean 1.0988, weakest row 1.0093, zero wire changes.

## Validation status

- Focused `Brotli q8 prepared distance pair extends beyond 64 KiB` and
  `Brotli prepared command distance context wire and resource parity` pass.
- Full repository gate on `2e06154`: **426/426 steps, 6231/6233 tests (2
  skipped), exit 0**. The two `failed command` WASI diagnostics are known and
  non-fatal; the final exit is authoritative.
- The 1 MiB q8/q9 target matrix passes the 3% bar with no row below 0.98 and
  no wire change. The 36-row ladder is neutral because the cache is disabled
  below 128 KiB.
- q10/q11 1 MiB subset (`dickens`, `mozilla`, `xml`, `x-ray`; 8 rows):
  geometric mean 1.0988, weakest row 1.0093, zero wire changes.
- Measurements are from a Core i7-10700K ReleaseFast development host.

## Rejected explicit-distance extension

Caching the explicit distance encoding in `ResolvedCommand` as well, to
remove the emission-side `distance.encodeWithFormat`, was tried after the
accepted cache. On the 1 MiB XML q8 row the candidate/candidate speedup was
1.0133 and 0.9998 across two pairs, within noise, while the record grew from
8 to 16 bytes per command. The extension was reverted; the accepted cache
stores only the symbol, wire distance and recent symbol.

## Raw evidence

- `/tmp/vort-br-q8-xml-20261208.perf`: perf data.
- `/tmp/vort-br-q8-graph-20261208.txt`: call graph report.
- `/tmp/vort-ab-baseline-*.csv`, `/tmp/vort-ab-candidate-*.csv`: interleaved
  XML rows.
- `/tmp/vort-ab-cases-b.csv`, `/tmp/vort-ab-cases-c.csv`: built-in case
  identity rows.
