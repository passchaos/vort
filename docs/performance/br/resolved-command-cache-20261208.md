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
| 1 | 4,004,757,216 | 3,580,110,082 | 1.1186 |
| 2 | 4,040,778,236 | 3,589,531,750 | 1.1257 |
| 3 | 4,015,409,176 | 3,566,218,140 | 1.1260 |

Geometric mean speedup is about **1.123x** (12.3% faster) on this row.

## Validation status

- Focused `Brotli q8 prepared distance pair extends beyond 64 KiB` passes.
- The full Brotli suite and the `br shared split planning` resource sweep
  were started but not completed in this session; the split sweep was stopped
  after 28 minutes. The full gate and the frozen 36-row level ladder remain
  pending.
- This is a one-row ReleaseFast screen on a Core i7-10700K, not the formal
  72-row acceptance matrix. q10/q11 rows are not measured here.

## Raw evidence

- `/tmp/vort-br-q8-xml-20261208.perf`: perf data.
- `/tmp/vort-br-q8-graph-20261208.txt`: call graph report.
- `/tmp/vort-ab-baseline-*.csv`, `/tmp/vort-ab-candidate-*.csv`: interleaved
  XML rows.
- `/tmp/vort-ab-cases-b.csv`, `/tmp/vort-ab-cases-c.csv`: built-in case
  identity rows.
