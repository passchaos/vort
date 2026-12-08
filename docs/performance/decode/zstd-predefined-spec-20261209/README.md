# Rejected: Zstd predefined zeroing only, 2026-12-09

Campaign for removing only the accidental 12 KiB all-predefined spec zeroing.
The `mozilla` 1 MiB L3 row improved to 1.4697 (-8.6%) with neutral groups
(64 KiB +0.06%, 1 MiB -0.35%, full -0.03%). Superseded by the retained
snapshot-skip variant; see
[`../../zstd-block-state-20261209.md`](../../zstd-block-state-20261209.md).

`summary.json`, `matrix.csv` and `manifest.json.gz` keep the statistics, rows
and provenance; fixtures were regenerated and are not committed.
