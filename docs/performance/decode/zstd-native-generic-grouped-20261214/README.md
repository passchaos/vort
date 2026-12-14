# Grouped all-FSE fields for native generic split Huffman

Experiment `b84477e` applies the guarded grouped reader to
the current generic split Huffman decoder. The block owner
checks the three resolved modes once. The grouped path retains
checked symbol lookup, field bounds and sequence progress on
failure. The same literal and match-copy paths handle the output.
Other sequence modes use the existing generic reader.

The baseline builds from `8e9f46b`. The candidate adds the
archived patch to that revision. The i7-10700K probes use one thread,
Zig 0.16.0 ReleaseFast for `skylake+pku+sgx`, pinned libzstd
1.6.0, and the same frozen caller-buffer fixtures. Each of
eight outer AB/BA pairs uses three children per probe and
selects the lowest combined decode time. Every child checks
the decoded plaintext and guards. The reported medians form
geometric mean ratios. Over-limit SMT windows are retained.

| Frozen workload | Candidate / baseline | Candidate / libzstd |
| --- | ---: | ---: |
| `sao` full L3 cold | 1.10436x | 74.72% |
| `sao` full L3 prepared | 1.10396x | 74.26% |
| `sao` 1 MiB L3 prepared | 1.10270x | 75.94% |
| `mozilla` full L3 prepared | 1.00547x | 80.20% |
| `nci` 64 KiB L19 cold | 0.99917x | 65.32% |
| `x-ray` 64 KiB L3 prepared | 0.99465x | 107.71% |

The three `sao` rows improve 10.37% at the geometric mean.
All three controls clear 0.98x. The experiment remains
focused on the generic split route pending the wider matrix.
[Validated results](aggregate.json)

The filtered ReleaseSafe suite passes 13/13 tests each on
native, i386 and WASI. The tests compare complete and partial
decode output, symbols, repeat offsets and bit positions with
the checked generic path. Private wide fields and errors use
the checked fallback. Both ReleaseFast probes build successfully.

```sh
epoch=docs/performance/decode/zstd-native-generic-grouped-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$PWD/tools/decode" \
  python3 "$epoch/verify.py" "$epoch/raw.tar.xz" --check "$epoch/aggregate.json"
```
