# Zstd Source staged and complete-page sequence pilots

Both candidates use the measured `795c142` linear executable as the
baseline. The staged candidate extends the block-local sequence loop
to staged output. It computes the admitted output ceiling once and
shares exact match execution with the resumable path. The resident
candidate selects a full sequence page and non-optional table views
once for a block. It uses the existing checked reader for wide fields
and the tail while keeping the same source reads.
[Linear production baseline](../zstd-source-linear-init-20261213/README.md)

## Measured screens

| Candidate and group | Rows | Baseline MiB/s | Candidate MiB/s | Candidate / baseline | Paired 95% interval | Candidate / libzstd 1.6.0 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Staged, default full file | 24 | 391.48 | 466.47 | **1.19154x** | [1.18805, 1.19530] | 0.41101x |
| Staged, default 1 MiB | 24 | 408.67 | 493.34 | **1.20718x** | [1.20381, 1.21065] | 0.38374x |
| Staged, default 64 KiB | 24 | 379.66 | 458.15 | **1.20673x** | [1.20443, 1.20910] | 0.34559x |
| Resident page, history-backed full file | 24 | 492.91 | 502.89 | 1.02025x | [1.01705, 1.02341] | 0.45183x |
| Resident page, history-backed 1 MiB | 24 | 529.20 | 541.56 | 1.02336x | [1.02102, 1.02573] | 0.42564x |
| Resident page, history-backed 64 KiB | 24 | 457.66 | 466.15 | 1.01856x | [1.01674, 1.02041] | 0.35303x |

Every staged row improves, with the smallest gain at 1.06775x on
64 KiB `x-ray` L3. The default full-file group's reference-relative
ratio rises from 0.34459x to 0.41101x in that comparison. The resident
candidate's lowest row is 0.99073x on 1 MiB `ooffice` L3. Each resident
group stays below 3% improvement. The staged pilot is the priority
for broader adoption checks. Its preflight binds 72 independent
history-backed control conditions covering linear and wrapped output.
[Raw estimates and isolation receipts](aggregate.json)

Both comparisons use identical capacities, the frozen Silesia
L3 and L19 streams and 64 KiB Source and sink callback caps.
They use warmed retained contexts on one logical core of an i7-10700K
with Zig 0.16.0 ReleaseFast for `x86_64-linux-gnu` and
`skylake+pku+sgx`. Each child verifies exact output, consumption
and callback counts. The staged campaign uses CPU 6 and retains five
rejected batches. The resident campaign uses CPU 15 and retains three
rejected batches. Each chooses the first eligible attempt at most 1%
SMT sibling activity for each of the 12 fixed batches. The archive
records RSS, compressed sizes, reference identity, executable SHA-256
and the exact source patches.

## Validation and replay

The staged prototype passes 520 Source and history tests across native,
i386 and WASI, plus the pinned libzstd source-to-sink differential.
The resident prototype passes 522 tests in the same gate. Its added
coverage compares full-range and paged groups at every marker position
and verifies the full-range and short-page selection boundaries.
The source patches and both completed screens are preserved for the
next comparison.

Run from a Vort checkout containing the recorded `tools/decode` helpers.

```sh
vort_epoch=docs/performance/decode/zstd-source-staged-resident-pilots-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay-followups.sh"
```
