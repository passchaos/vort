# Rejected: full Zstd per-block state change, 2026-12-08

Campaign for the in-place repeat resolution, all-repeat snapshot skip and
selective table snapshot variant built with the native CPU target and
cold+prepared rows. The `mozilla` 1 MiB L3 row improved to 1.4164, but the
cold groups regressed (64 KiB +1.83%, 1 MiB +0.53%, full +0.44%). Rejected;
see [`../../zstd-block-state-20261209.md`](../../zstd-block-state-20261209.md).

`summary.json`, `matrix.csv` and `manifest.json.gz` keep the statistics, rows
and provenance; fixtures were regenerated and are not committed.
