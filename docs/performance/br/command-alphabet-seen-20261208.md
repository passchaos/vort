# Command alphabet seen bitmap, 2026-12-08

`PrefixAlphabetFor(704).recordFrequency` scanned the active symbol list for
every command, O(commands x alphabet). The q8 counting pass uses that path
whenever the command stream is not split; the distance split still leaves
commands unsplit. The byte alphabet already used a 256-bit seen mask, so the
704-symbol command alphabet was the remaining linear scan.

## Change

- `PrefixAlphabetFor(capacity)` gains `Seen` (`(capacity + 63) / 64` u64
  words) and `recordFrequencySeen`. It appends new symbols in first-seen
  order and increments the same frequencies as `recordFrequency`.
- The main writer clears one `command_seen` mask per plan and records the
  command symbol through the bitmap. The other prepared paths keep the
  linear method for now.

## Results

- 1 MiB XML q8, candidate vs cache-only: **1.0881** and **1.1027** across
  two pairs.
- 1 MiB q8/q9 matrix, twelve Silesia files, 24 rows, vs the pre-cache
  baseline: geometric mean **1.1775**. Every row is at least 0.9852 after
  repeating the one 0.9780 single-iteration outlier (`mozilla` q8) with
  three iterations: 0.9923, 0.9886, 0.9852. Zero wire differences.
- 36-row 4/16/64 KiB q8/q9 matrix vs baseline: geometric mean **1.01297**,
  weakest row 0.9832, zero wire differences. The resolved command cache is
  disabled below 128 KiB, so this is the seen bitmap's standalone small-row
  result.
- Full repository gate on `ae186bb`: **426/426 steps, 6231/6233 tests (2
  skipped), exit 0**. The two `failed command` WASI diagnostics are known and
  non-fatal; the final exit is authoritative.

## Method

The matrices use the same public planned encode bench and Silesia corpus as
the resolved command cache note: `--iterations 1`, best interleaved round,
Core i7-10700K ReleaseFast development host. The 1 MiB matrix rows are
`<file>_1m_q8/q9`; the controls are `<file>_4096/16384/65536_q8/q9`.

## Raw evidence

- `/tmp/vort-c4c6-4-*.csv`, `/tmp/vort-c4c6-6-*.csv`: cache-only vs seen
  candidate on 1 MiB XML q8.
- `/tmp/vort-br-ladder-1m-seen/`: 1 MiB matrix.
- `/tmp/vort-br-ladder-seen/`: 36-row control matrix.
- `/tmp/vort-moz-b-*.csv`, `/tmp/vort-moz-c-*.csv`: three-iteration mozilla
  1 MiB q8 repeat.
