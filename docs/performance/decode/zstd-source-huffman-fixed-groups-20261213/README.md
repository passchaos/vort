# Zstd Source fixed Huffman bit groups

These experiments keep the current Sequence Cursor and Source callback
ordering and change work inside literal copies. Their common baseline
is production `f73eda4`, with the optimized wrapping loop. The probe
rebuilt from `f44d8d8` has the same source, build and tool tree and the
archived ReleaseFast executable hash. [Prior Huffman experiments](../zstd-source-huffman-screen-20261213/README.md)
[Production comparison and identity](../zstd-source-contiguous-match-20261213/README.md#validation)

The short-run candidate handles requests of two through five symbols
that end strictly inside a Huffman stream. It uses a single existing
reverse resident-group load, looks up the symbols, writes only those
bytes, and commits the bit count once. The checked cursor retains
refills, exact stream ends, and malformed-input handling. The candidate
retains the currently compiled sequence-loop size and instruction
counts in all three output paths. The compiled literal-copy symbol
grows from 3,929 to 4,293 bytes. The earlier cache experiment kept a
word across calls. This candidate has no cross-call cache or metadata.

Across eight traced wire cases, two- through five-symbol runs account
for 7.68%–50.05% of nonempty Huffman literal runs. Those counts include
requests at page and stream boundaries. The actual fast branch
additionally requires a complete resident word and enough symbols
before the stream end.

## Short-run candidate

| Plaintext | Qualified cases | Baseline MiB/s | Candidate MiB/s | Ratio and paired 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Full file | 24 | 465.37 | 468.63 | 1.00700x [1.00257, 1.01151] |
| 1 MiB | 24 | 488.49 | 494.31 | 1.01190x [1.00798, 1.01605] |
| 64 KiB | 24 | 456.97 | 465.27 | 1.01815x [1.01654, 1.01974] |

The 72-case gain is 1.24% geomean. Five rows measure below 0.98x, with
`mozilla` 64 KiB L3 the weakest at 0.96273x. All 72 conditions
complete on CPU 2 with sibling 10. The probe retains six discarded
isolation attempts. The paired candidate is archived.

## Repeated resident groups

The second candidate uses at most five symbols from each resident
word for any literal-copy request. It commits the exact bit count
after that group. It replaces the per-run sentinel reservoir and
uses the existing checked symbol on an unproven word or short
source page. The literal cursor still transitions streams at the
same output boundary.

| Plaintext | Qualified cases | Baseline MiB/s | Candidate MiB/s | Ratio and paired 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Full file | 24 | 458.89 | 461.23 | 1.00511x [0.99948, 1.01093] |
| 1 MiB | 24 | 488.69 | 492.32 | 1.00743x [1.00527, 1.00961] |
| 64 KiB | 24 | 456.07 | 460.72 | 1.01019x [1.00773, 1.01262] |

The 72-case gain is 0.76% geomean. Six rows measure below 0.98x.
The weakest is full-file `mr` L3 at 0.93179x. All conditions complete
on CPU 7 with sibling 15, with six discarded isolation attempts.
The full-file interval crosses parity. Both candidates end at the
ordinary Source screen, with exact patches kept in the archive.

## Validation and replay

Each candidate passes 13 ReleaseSafe Huffman tests and the 520-test
Source and history gate on native, i386 and WASI. The focused tests
exercise short runs from two to five symbols using the existing slice
oracle, as well as a run that ends exactly at a four-stream boundary.
An injected callback failure during the next stream's initialization
preserves the completed output prefix and supports retry. Every
qualified probe compares exact output, input consumption, guard
bytes, callbacks, and retained workspace across child roles.

Each experiment pairs baseline and candidate on the same frozen
Silesia L3/L19 frames with retained workspaces and ordinary memory-
backed Source and sink callbacks capped at 64 KiB. The single-thread
ReleaseFast build uses Zig 0.16.0, `x86_64-linux-gnu` and
`skylake+pku+sgx` on i7-10700K. The pinned stream reference is
libzstd 1.6.0 at `01b7154f1172432f8abe9b3bb9909e14a1176b7d`, built
with GCC 11.4.0 and `-O3 -DNDEBUG -march=skylake`. Each six-row batch
uses the first complete window with SMT sibling activity no higher
than 1%. Intervals condition on the frozen corpus and sampled outer
pairs. The archive contains compressed sizes, input hashes, retained
bytes, whole-process peak RSS, commands, and rejected ledgers.

The paired results show modest end-to-end gains from both lookup changes. A higher-impact experiment can combine
bulk four-stream literal decoding with a sequence loop that consumes
contiguous literals and history. The resident adapter already measures
the block-input portion of that design. Measure an independently
compiled fused executor first, then validate ordinary Source read and
write ordering and short-workspace fallback before considering adoption.
[Resident input comparison](../zstd-source-resident-wrapper-20261213/README.md)
[Instruction-count comparison](../zstd-source-sequence-page-bounds-20261213/README.md#per-side-hardware-counters)

Run from a checkout with the recorded benchmark helpers.

```sh
epoch=docs/performance/decode/zstd-source-huffman-fixed-groups-20261213
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay-all.sh"
python3 "$copy/combine.py" | cmp - "$epoch/aggregate.json"
```
