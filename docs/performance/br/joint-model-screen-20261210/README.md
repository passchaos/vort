# Joint literal model screening, 2026-12-10

No production model change is retained. These candidates were built in an
isolated worktree at `f71ae5a` while the main worktree's existing validation
remained frozen. The [fixed-plan diagnostic](../wide-split-command-rewrite-20261209/README.md)
supplies the same pinned libbrotli 1.2.0 inputs, commands and reference literal
plans. Compilation elsewhere on the host was active, so this is deterministic
size evidence only; no encode throughput or memory improvement is claimed.

## Experiments

The first two candidates are independent. `similarity` includes the empty
cluster change, and `temporal16` includes both preceding changes. Every patch
is a complete diff against `f71ae5a`, so patches must not be stacked.

| Candidate | Rows | New / baseline public size | Improved / same / worse |
| --- | ---: | ---: | --- |
| Remove the one-bit floor from context-mode selection | 14 | 1.001178 | 0 / 12 / 2 |
| Exclude empty clusters from assignment | 14 | 0.998623 | 4 / 10 / 0 |
| Add histogram-similarity initialization | 14 | 0.998349 | 6 / 8 / 0 |
| Raise temporal budget to 16 types / 2 iterations | 14 | 0.987469 | 6 / 6 / 2 |
| Same temporal candidate, complete size matrix | 72 | **0.997591** | **8 / 60 / 4** |

The 14-row screen covers `x-ray` at 4/16/64 KiB, `mozilla` at 16/64 KiB,
and `mr`/`dickens` at 64 KiB, each at q10/q11. The complete matrix covers
all twelve Silesia files at 4/16/64 KiB and both qualities. Ratios give each
row equal geometric weight; sizes are exact and do not need a timing interval.

### Mode entropy

Replace `populationCostQ8` with `entropyCostQ8` only when selecting each
temporal type's context mode. A Brotli singleton tree has zero payload bits,
so the one-bit-per-symbol floor seemed over-conservative. In the actual
pipeline the change loses: `x-ray` 4 KiB grows 2,658 -> 2,680 bytes at both
qualities. On fixed reference blocks, `mr` 64 KiB q10 grows 14,059 -> 14,897.
The local entropy objective alone is not an adequate replacement. Rejected.

### Empty clusters

The generic histogram model charges an empty tree two bits for any missing
symbol. After a reassignment empties a cluster, that low price can attract
contexts during the next iteration. This candidate assigns empty clusters
the maximum u16 price instead. Grouped assignment widens products to u64,
so the sentinel does not narrow the arithmetic.

Public `x-ray` 4 KiB moves 2,658 -> 2,651 and 64 KiB 39,217 -> 38,943;
the other screen rows stay unchanged. This is a useful direction but only
0.14% aggregate size improvement on the selected rows. It is not adopted
without broader benefit and speed/resource validation.

### Similarity initialization

Add a deterministic weighted farthest-first seed alongside the existing
ordered/interleaved seeds. The first center is the largest context histogram;
later centers maximize excess cross-entropy over each context's own entropy.
Each center retains its own nonempty context, including duplicate
distributions. Refinement and exact tree/map scoring remain the existing code.
The additional bounded scratch is included in the candidate's admission sum.

This improves `mr` 64 KiB by another 29 bytes (15,159 -> 15,130) at both
qualities, but the selected-row aggregate remains only 0.17%. The extra work
has not established a worthwhile end-to-end tradeoff. Not adopted.

### More temporal choices

Raise the ordinary adaptive literal splitter from eight types / one Viterbi
pass to sixteen types / two passes, and allow sixteen types in joint-context
planning. On top of the preceding candidate:

- `x-ray` 16 KiB: 10,511 -> **10,138** bytes (3.55% smaller).
- `x-ray` 64 KiB: 39,217 -> **37,570** bytes (4.20% smaller).
- `x-ray` 4 KiB: 2,658 -> 2,632 bytes.
- `mr` 64 KiB: 15,159 -> 15,168 bytes.
- The full matrix also exposes `ooffice` 16 KiB: 5,925 -> 5,941 bytes.

The complete matrix improves only 0.24%, with the two regressions occurring
at both qualities. Increasing the budget replaces the old temporal plan, so
the old complete-wire candidate is lost. The next design should retain both
plans and count them before emitting a winner, with explicit quality policy
and workspace keys. This screen does not justify replacing the default or
special-casing a corpus name.

## Evidence and validation scope

`rows.json.gz` retains all probe JSON, command lines, input and wire hashes,
baseline/candidate outputs and independent reference-decode records. There
are 55 independently decoded rewritten wires per 14-row screen and 357 in
the full screen. The diagnostic checks every semantic command and accounts
for every wire bit. Its ordinary Vort result is also decoded and inspected;
the stored foreign-decode records cover the emitted rewrite variants.

All variants use `zig build -j1 build-br-command-rewrite-probe
-Doptimize=ReleaseFast -Dcpu=skylake+pku+sgx` and CPU 15 on the i7-10700K.
Exact executable and patch hashes are retained. Raw binaries/fixtures remain
outside Git and can be regenerated using the preceding diagnostic's method.
The original main-worktree source was not modified by these experiments.

These are rejected or deferred prototypes, not accepted optimized kernels.
No full performance matrix, allocator-failure campaign or architecture gate
is claimed for them. The committed wide-distance/split feature has its own
separate validation record.
