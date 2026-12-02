# Default-path repair diagnostic, 2026-12-02

Raw records behind [the repair note](../default-path-repair-20261202.md).
Baseline is the frozen d5d9d8aa length-check probe; candidate is this
worktree's Deflate source built with the same recipe (ReleaseFast,
`x86_64-linux-gnu`, `skylake+pku+sgx`, `-lc`). CPU 2 affinity, one codec
thread, 100 complete owning stream lifecycles per child, interleaved AB/BA.

- `rows-3pair/`: all 54 original rows, three paired rounds. `summary.json`
  holds each row's paired geometric mean and the three pair ratios; the
  `v10-b-*`/`v10-c-*` files are the original per-child probe JSON.
- `outliers-8pair/`: eight paired rounds on the three rows whose three-pair
  GM fell below 0.98 because of one slow child. `summary.json` recomputes
  each row from the raw child ns.

Every baseline/candidate initial wire is byte-identical (the runner aborts on
any SHA mismatch). Opaque rows carry an allocator artifact of the probe and
are not throughput evidence; see the note. No retry, outlier removal or
budget change was applied.
