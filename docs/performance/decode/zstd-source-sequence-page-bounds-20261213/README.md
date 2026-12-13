# Zstd Source sequence page bounds

The candidate specializes group loading for the fresh frame executor.
A successful reverse read keeps the cursor inside the loaded page,
and its logical bit position only moves backward. Within that
invariant, a single lower-bound test proves that the eight-byte
sequence word is resident. The grouped field decoder retains the
56-bit limit and the existing checked tail and refill path. The
resumable executor keeps its checked lookup and can restore a cursor
after a failed read. The frame executor discards its fresh cursor on
any error and retains the existing block publication boundary.

In the 24 full-file frozen Silesia L3/L19 wires, all 6,999 compressed
blocks with sequences fit their complete reverse sequence stream in
the 64 KiB caller page used by the probe. The largest stream measures
58,138 bytes. Of 28,601,208 sequences, 28,593,288 use tables eligible
for grouped reads. The field width and the bitstream tail still
determine whether each individual group uses that path.
[Earlier block census and libzstd comparison](../zstd-source-huffman-screen-20261213/README.md)

## End-to-end results

| Plaintext | Cases | Baseline MiB/s | Candidate MiB/s | Candidate / baseline | Paired 95% interval |
| --- | ---: | ---: | ---: | ---: | ---: |
| Full file | 24 | 463.57 | 469.15 | 1.01202x | [1.00745, 1.01673] |
| 1 MiB | 24 | 492.98 | 497.02 | 1.00820x | [1.00510, 1.01132] |
| 64 KiB | 24 | 455.67 | 461.13 | 1.01198x | [1.00901, 1.01487] |

Each row compares the candidate to the measured `7599828` executable
using the same wire, ordinary memory-backed read callback, warmed
workspaces, output callback, 64 KiB I/O caps and workspace capacities.
The ReleaseFast Zig 0.16.0 binaries target `x86_64-linux-gnu` with
`skylake+pku+sgx`. Measurements run on CPU 4 of an i7-10700K with
sibling 12. Each six-row batch uses the first complete window at most
1% sibling busy. The raw evidence retains 11 rejected windows. The
intervals are conditional on the fixed corpus and sampled outer
pairs. Each report verifies exact output, input consumption and guard
bytes and records compressed size, callback totals and retained bytes.
The reference is pinned libzstd 1.6.0 at
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`.

Seven rows fall below 0.98x. The weakest is `nci` 1 MiB L3 at 0.96491x.
This first screen ends before the history-backed control campaign.
The candidate stays in the evidence archive. The 91/91 ReleaseSafe
Source tests and 520/520 native, i386 and WASI Source/history tests pass.
[Exact results](aggregate.json)

## Where the reference still gains time

The prior same-residency experiment directly supplied the pinned
libzstd with immutable input windows and gave Vort the same backing.
On the 24 full-file conditions Vort reached 513.88 MiB/s against
1,132.90 MiB/s for libzstd. Removing most input copies and decoding
four Huffman streams in bulk narrows one portion of the gap.
[Same-residency experiment](../zstd-source-resident-wrapper-20261213/README.md)

libzstd's fast path uses a contiguous output prefix, FSE state and a
64-bit reverse accumulator in the block loop. It copies short literal
runs with a fixed 16-byte operation and uses bounded wide copies for
matches. Output-end and external-history cases have separate handling.
Vort Source still admits every sequence against the block ceiling and
routes matches among staging, circular history and dictionary spans.
Ordinary staging also copies completed bytes into history. The
resident prototype changes the entropy input and bulk literal decoding
while reusing that match and publication loop.
[libzstd FSE sequence decode](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress_block.c#L1237-L1446)
[libzstd common copy path](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress_block.c#L1009-L1104)
[Vort Source sequence and staged match loop](../../../../src/zstd/source/compressed_block/execute.zig)

### Per-side hardware counters

The diagnostic build uses the resident adapter and adds grouped
opening-thread userspace PMU reads around each timed decoder batch.
The reference receives direct 64 KiB windows of the same input.
Hardware counters are read outside the measured decode intervals.
The guard and exact-output checks are also outside these intervals.
Each event group ran without multiplexing. These figures include the
Source and libzstd adapters, output callbacks, and timed decode work.
They measure the overall instruction gap and its effective IPC.
Earlier profiles provide the narrower code attribution.

| Case | Vort / libzstd instructions per output byte | Vort / libzstd cycles per output byte | Vort / libzstd branch misses per KiB |
| --- | ---: | ---: | ---: |
| `dickens` 64 KiB L3 | 34.29 / 15.45 | 10.67 / 4.14 | 68.41 / 3.49 |
| `ooffice` full L19 | 41.35 / 16.93 | 15.72 / 6.20 | 188.47 / 47.86 |
| `sao` full L3 | 28.57 / 14.24 | 10.71 / 5.16 | 66.85 / 30.62 |
| `x-ray` full L3 | 38.15 / 16.39 | 15.47 / 5.72 | 112.10 / 20.94 |

CPU 5 is used for both sides on the same i7-10700K with the pinned
libzstd 1.6.0. Each diagnostic takes the median of six measured
samples after two warmups. Samples alternate decoder order and use
64 iterations on the 64 KiB condition and four on the full files.
One event group measures branches and the other branch misses. The
table uses the branch-misses group. It reproduces the instruction
counts of the branches group within 0.00001 instructions per byte
on every row. These four diagnostic rows are independent of the
72-condition timing screen. [Raw ratios and counters](aggregate.json)

Across the four cases Vort retires 2.01–2.44 times the instructions
and takes 2.08–2.70 times the cycles. The implied cycles per
instruction ratio is 1.04–1.16x. The larger instruction count
supports prioritizing a fused Source sequence and output kernel
with a bounded contiguous history prefix and fixed-width copy
tiers. Keep the checked sequence and history paths for page
boundaries, short output space and dictionaries. Verify that an
admitted block keeps identical output publication and callback
semantics before measuring it against the production matrix.

## Replay

The package carries the exact build and source patch for the sequence
page experiment and the instrumented resident adapter. It also carries
the frozen manifest, rejected timing ledgers, raw PMU values with
kernel event IDs, and test logs. Run the offline replay from a
checkout with the pinned `tools/decode` helpers.

```sh
epoch=docs/performance/decode/zstd-source-sequence-page-bounds-20261213
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay-archive.sh"
python3 "$copy/combine.py" | cmp - "$epoch/aggregate.json"
```
