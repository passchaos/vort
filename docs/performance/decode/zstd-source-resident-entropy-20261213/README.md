# Zstd resident single-stream literals and FSE preparation

Two independent candidates start from the same production
checkout at `018c839`. The first admits one-stream Huffman
literals in the resident block trial, using the existing
single-stream decoder. The second uses the existing slice
normalized-count parser for resident sequence descriptions.
The ordinary block executor retains its callback reader and
handles a rejected speculative trial.
[Production resident executor](../zstd-source-resident-phases-20261213/README.md)

## Corpus and qualification

The two 24-row comparisons use frozen full-file Silesia L3
and L19 frames, matching the compressed and plaintext hashes.
Both Vort probes receive the same immutable backing and
retain the same workspace capacity. The pinned libzstd
1.6.0 reference also receives resident input. Each child
checks plaintext and output bounds. Timed processes alternate
Vort and libzstd, and each comparison uses AB and BA process
order.

The host is an i7-10700K. Vort binaries are built from the
same checkout with Zig 0.16.0 ReleaseFast, x86_64-linux-gnu
and `skylake+pku+sgx`. The probe keeps retained workspaces and
64 KiB maximum I/O requests. The single-stream matrix uses
CPU 2 and sibling 10, with two windows rejected above 1%
sibling activity. The table retains the first qualified
attempt for each batch. The FSE matrix uses CPU 11 and sibling
3, with zero rejected windows. The owned older validation
groups are resumed after each measurement.

The checked block inventory finds sequence-bearing
single-stream Huffman blocks covering 12.78% of decoded
`xml` L19 bytes, 11.43% of `samba` L19, and 4.04% of
`mozilla` L19, excluding resolved RLE sequence tables. These
are format-level coverage counts. The timed aggregate also
records actual reads avoided in each decoded row.

## Paired results

| Candidate and history | Rows | Baseline MiB/s | Candidate MiB/s | Candidate / baseline, paired 95% interval | Below 0.98x |
| --- | ---: | ---: | ---: | ---: | ---: |
| Single stream, linear | 4 | 804.90 | 806.97 | 1.00258x [0.98971, 1.01536] | 1 |
| Single stream, wrapped | 20 | 817.37 | 819.28 | 1.00235x [0.99730, 1.00754] | 2 |
| Slice FSE, linear | 4 | 809.71 | 794.47 | 0.98118x [0.96809, 0.99272] | 2 |
| Slice FSE, wrapped | 20 | 822.47 | 814.72 | 0.99058x [0.98522, 0.99578] | 3 |

The first single-stream matrix improves `xml` L19 by 6.16%,
`mozilla` L19 by 2.91%, and `samba` L19 by 2.81%. Its
weakest row is wrapped `mr` L3 at 0.94425x. The slice FSE
comparison preserves all measured external callback counts.
Its weakest row is wrapped `mr` L19 at 0.89793x.
[Complete timings, retained bytes, and exact callback counts](aggregate.json)

## Independent single-stream repeat

The six-row repeat uses CPU 1 and sibling 9, four AB and four
BA process pairs per condition, and zero rejected windows.
It covers all three low estimates and three conditions with
substantial single-stream coverage.

| Condition | First ratio | Repeat ratio | Repeat paired 95% interval | Read calls |
| --- | ---: | ---: | ---: | ---: |
| Linear `sao` L19 | 0.96576x | 0.99309x | [0.98003, 1.00845] | 372 → 372 |
| Linear `xml` L19 | 1.06160x | 1.03972x | [1.03316, 1.04626] | 566 → 117 |
| Wrapped `mozilla` L19 | 1.02912x | 1.01263x | [1.00239, 1.02274] | 9,917 → 2,335 |
| Wrapped `mr` L3 | 0.94425x | 1.00329x | [0.99499, 1.01253] | 119 → 80 |
| Wrapped `samba` L19 | 1.02815x | 1.04500x | [1.03673, 1.05269] | 4,291 → 526 |
| Wrapped `sao` L3 | 0.96907x | 1.00844x | [1.00373, 1.01346] | 309 → 309 |

All repeat controls clear the 0.98x point-estimate floor.
The full single-stream matrix remains below the 3% adoption
threshold, and the slice FSE matrix regresses in both groups.
Both variants remain experimental.
[Independent timing evidence](aggregate.json)

## Correctness

The single-stream version passes 96/96 ReleaseSafe Zstd
Source tests. The added witness checks a pledged linear
frame, a wrapped frame with a reused Huffman tree, sink
backpressure and output bounds. A failed Huffman trial
exercises the ordinary sequence callback's error priority.
The FSE version passes 95/95 tests. Its differential checks
compare all 64 combinations of the three wire table modes,
the exact reverse-stream boundary, table values, and each
truncated prefix.

## Replay

The archive includes the current-source baseline build,
the two patches and build receipts, the per-block inventory,
and all qualified and rejected timing windows. Run from the
Vort checkout root.

```sh
vort_epoch=docs/performance/decode/zstd-source-resident-entropy-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
cmp "$vort_copy/aggregate.json" "$vort_epoch/aggregate.json"
```

Apply `candidate/candidate-source.patch` or
`fse/candidate-source.patch` to `018c839` to rebuild.
