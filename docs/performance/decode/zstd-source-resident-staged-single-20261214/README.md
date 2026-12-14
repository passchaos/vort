# Single-stream Huffman in resident Zstd staging

The trial starts from `b650736` and admits resident single-stream
Huffman and treeless literal blocks into the fused independent
staging path. The candidate uses the existing single-stream
Huffman decoder and existing workspace sizes. Rejected or failed
trials preserve the checked callback replay path.

Both Vort probes use the same frozen Silesia compressed bytes,
retained workspaces, and 64 KiB I/O. libzstd 1.6.0 receives the
same input residency as Vort. The probes use one i7-10700K thread
and Zig 0.16.0 ReleaseFast for `skylake+pku+sgx`. Each row has
four AB and four BA outer pairs.

| Resident target | Trial / baseline | Fewer Vort source reads per file |
| --- | ---: | ---: |
| `mozilla` L19 | 1.01646x | 7,582 |
| `samba` L19 | 1.05025x | 3,765 |
| `xml` L19 | 1.03557x | 487 |

The three targets reach 1.03400x [1.02846, 1.03943] and 57.66%
of libzstd. The co-timed reference reaches 1.00251x. The ordinary
staging controls both clear 0.98x on their initial runs.

| Control requiring a repeat | Initial | Independent repeat | Repeat co-timed libzstd |
| --- | ---: | ---: | ---: |
| Resident staging, `nci` L19 | 0.95299x | 1.01536x | 1.01232x |
| Resident history, `mozilla` L19 | 0.96933x | 1.00558x | 0.99462x |

All five controls clear 0.98x by final point estimate. The target
and control screen covers eight distinct wires and geometries.
The baseline `b650736` has [separate cross-lifecycle regressions](../zstd-source-resident-staged-split-20261214/controls/README.md).
The current result applies to the incremental single-stream trial.
[Paired estimates](aggregate.json)

The Debug suite passes 133/133 tests. The new test verifies a
single-stream Huffman block followed by a treeless block. Both
borrow the compressed payload without calling the input reader
for the entropy streams. An injected source failure during replay
takes precedence over a malformed Huffman marker and publishes
zero plaintext. The ReleaseFast probe builds successfully.

```sh
epoch=docs/performance/decode/zstd-source-resident-staged-single-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
