# Zstd per-block sequence-state cost, 2026-12-09

The December 8 plateau note asked for a structural Zstd decoder change instead
of more local executor edits. A profile of the weakest row (`mozilla` 1 MiB
L3) pointed at per-block entropy-state handling rather than the sequence loop:
the dense executor's self time was already below libzstd's block decoder, while
Vort paid repeated 12 KiB table zeroing and copies per compressed block.

## Evidence

- `objdump` of `parseSequenceModeSpecInto` showed a
  `memset(spec, 0, 0x3030)` (12,336 bytes, the three 512-entry FSE arrays) on
  the all-predefined branch, caused by a struct literal with undefined entry
  arrays.
- The same fixture's profile attributed 5.15% of all samples to that memset,
  and another ~3.5% to `previous_tables` snapshots and cache copies.
- The frame loop already peeks the next block's mode byte
  (`nextBlockMayUsePreviousSequenceTables`) and sets `retain_sequence_tables`,
  but most executors ignored that flag and always snapshotted the resolved
  tables.

## Landed change

Commit `3ab0b87`:

- initialize the all-predefined spec field-wise so the FSE entry arrays stay
  uninitialized (predefined modes never read them);
- snapshot `previous_tables` only when `retain_sequence_tables` is set;
  repeat offsets are still committed unconditionally because the next block
  may use them without any repeat-mode table.

Measured on the [216-row cold campaign](decode/zstd-retain-skip-20261209/README.md):
Zstd 1 MiB group 1.2322 -> 1.2236 (-0.70%, CI excludes parity), 64 KiB
1.1836 -> 1.1906, full 1.2202 -> 1.2190; control groups within 0.2% at group
level. The `mozilla` 1 MiB L3 row drops 1.6103 -> 1.4171 (-12.0%). Untouched
control rows move -1.7%..+4.9% across campaigns, so only group-level and
large-row effects are claimed.

## Rejected variants

Both variants below are preserved as campaigns; their `summary.json`,
`matrix.csv` and `manifest.json.gz` are kept, fixtures are regenerated.

### Full per-block state change

Adding in-place repeat resolution, an all-repeat snapshot skip and a selective
`tables()` copy on top of the landed change (campaign
`decode/zstd-block-state-20261208`, native CPU build, cold+prepared rows) gave
`mozilla` 1 MiB L3 1.6103 -> 1.4164 (-12.0%), but the cold groups regressed:
64 KiB 1.1836 -> 1.2053 (+1.83%), 1 MiB 1.2322 -> 1.2388 (+0.53%), full
1.2202 -> 1.2256 (+0.44%). The extra copies removed were small, and the added
branches/code in the executor tails cost more on the rows that were not
block-overhead-bound. Rejected.

### Predefined zeroing only

Removing only the all-predefined memset (campaign
`decode/zstd-predefined-spec-20261209`, same skylake build as the baseline)
gave `mozilla` 1 MiB L3 1.6103 -> 1.4697 (-8.6%) with group effects
64 KiB +0.06%, 1 MiB -0.35%, full -0.03%. This proved the memset was the main
row-level win and led to the retained snapshot skip on top.

## Correctness incident

The first snapshot-guard implementation guarded the whole
`if (continuation.retainsState())` block, so repeat offsets were dropped when
the table snapshot was skipped. The matrix aborted with `OutputMismatch` at
output byte 155,663 on `mozilla` 1 MiB L3 cold; the reproducer showed the
first match of the third block copying from a stale repeat-offset choice. The
landed code keeps the offset commit outside the table guard. Any future change
that skips table work must keep repeat-offset state unconditional.

## Next

The remaining Zstd gap is not per-block state: every-row costs are FSE table
construction (`normalized_counts.parse`, `buildMapped`,
`buildAssumeValid`) and the literal loop. The next experiment should target
one of those with a group-level gate, not another block-tail branch.
