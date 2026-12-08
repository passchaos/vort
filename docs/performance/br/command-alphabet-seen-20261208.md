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
  command symbol through the bitmap. The prepared adaptive distance and
  prepared adaptive literal command scans use the same bitmap.

## Results

- 1 MiB XML q8, candidate vs cache-only: **1.0881** and **1.1027** across
  two pairs.
- Prepared-path extension on 1 MiB XML q8, candidate vs the main-writer-only
  candidate: **1.0089** and **1.0158**, identical wires.
- 1 MiB q8/q9 matrix, twelve Silesia files, 24 rows, vs the pre-cache
  baseline: geometric mean **1.1784**. Every row is at least 0.9947. Zero
  wire differences.
- 36-row 4/16/64 KiB q8/q9 matrix vs baseline: geometric mean **1.01456**,
  zero wire differences. The one 0.9792 single-iteration row repeated at
  0.9937-1.0295 over three iterations. The resolved command cache is disabled
  below 128 KiB, so this is the seen bitmap's standalone small-row result.
- Full-file subset (`xml`, `ooffice`, `reymont`, `x-ray`; q8/q9; 8 rows):
  geometric mean **1.1662**, weakest row 1.1214, zero wire differences.
- The final q8 profile no longer lists `recordFrequency`; the top remaining
  costs are the adaptive split writer (21.59% self) and the hash matcher
  (19.42% self).
- Full repository gate on the main-writer commit `ae186bb`: **426/426 steps,
  6231/6233 tests (2 skipped), exit 0**. The two `failed command` WASI
  diagnostics are known and non-fatal.
- Full repository gate on the prepared-path extension `7a6c92f`: **426/426
  steps, 6231/6233 tests (2 skipped), exit 0**.

## Rejected micro-optimization

A per-block pointer cache for the adaptive literal frequency table and
encoder was tried to remove the per-literal `split.types[...]` load and
two-dimensional indexing. The 1 MiB XML q8 A/B measured 1.0014 and 0.9876
against the accepted tree, within noise. The change was reverted; the
per-literal type load is already cheap and well predicted.

## Rejected matcher prefetch

A prefetch of the node after `next_candidate` in
`findBestHashMatchWithLayout` was tried to overlap the dependent chain load
with the vector match scan. The 1 MiB XML q8 A/B measured 0.9952 and 1.0021
against the accepted tree, within noise. The chain walk is not limited by
that prefetch; the change was reverted.

## Method

The matrices use the same public planned encode bench and Silesia corpus as
the resolved command cache note: `--iterations 1`, best interleaved round,
Core i7-10700K ReleaseFast development host. The 1 MiB matrix rows are
`<file>_1m_q8/q9`; the controls are `<file>_4096/16384/65536_q8/q9`.

## Raw evidence

- `/tmp/vort-c4c6-4-*.csv`, `/tmp/vort-c4c6-6-*.csv`: cache-only vs seen
  candidate on 1 MiB XML q8.
- `/tmp/vort-br-ladder-1m-seen/`: 1 MiB matrix for the main-writer change.
- `/tmp/vort-br-ladder-seen/`: 36-row control matrix for the main-writer
  change.
- `/tmp/vort-moz-b-*.csv`, `/tmp/vort-moz-c-*.csv`: three-iteration mozilla
  1 MiB q8 repeat.
- `/tmp/vort-c6c7-6-*.csv`, `/tmp/vort-c6c7-7-*.csv`: main-writer-only vs
  prepared-path extension.
- `/tmp/vort-br-ladder-1m-prepared/`, `/tmp/vort-br-ladder-prepared/`: final
  prepared-extension matrices.
- `/tmp/vort-wp-*.csv`: three-iteration weak-row repeats.
