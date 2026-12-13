# Zstd Source Huffman experiments

The production default Source baseline remains 459.60 MiB/s versus
1,123.15 MiB/s for libzstd 1.6.0 on 24 full-file Silesia L3/L19 cases.
That pairing measures warmed retained Source and `ZSTD_decompressStream`
contexts with 64 KiB I/O caps. The three experimental patches below
remain in the evidence archive. [Production pairing and controls](../zstd-source-staged-production-20261213/README.md)

## Paired throughput

Each group contains the same 24 frozen wires at the indicated plaintext
size. Ratios compare each candidate to its separately paired
`7599828` baseline campaign. Brackets show the paired 95% intervals
conditional on the fixed rows and captured samples.

| Candidate and path | Full file | 1 MiB | 64 KiB | Rows below 0.98x |
| --- | ---: | ---: | ---: | ---: |
| Short-run reservoir, default | 1.02965x [1.02618, 1.03284] | 1.02579x [1.02348, 1.02808] | 1.03790x [1.03638, 1.03942] | 0/72 |
| Short-run reservoir, history | 0.98390x [0.98047, 0.98727] | 0.99662x [0.99444, 0.99882] | 0.99041x [0.98852, 0.99242] | 17/72 |
| Single execution loop, default | 0.99206x [0.98809, 0.99588] | 0.99776x [0.99509, 1.00049] | 1.00218x [1.00045, 1.00386] | 15/72 |
| Resident segment materialization, default | 0.98654x [0.98383, 0.98952] | 0.98793x [0.98535, 0.99053] | 0.99084x [0.98913, 0.99246] | 22/72 |

The first candidate keeps a 64-bit reservoir across runs of one to four
literals via a separate staged loop. The default matrix gains 3.11%
geomean, with its weakest row at 0.98988x. On history controls the
weakest row is full-file `osdb` L3 at 0.93783x. The second candidate
uses the same reservoir through a single staged loop and reaches
0.99732x overall. The third trial decodes a complete already-loaded
Huffman segment of at least 2 KiB into the existing page suffix and
adopts it only after a successful exact end check. It reaches 0.98843x
overall. Its weakest row is `sao` 64 KiB L3 at 0.91427x. The other two
candidates' default regressions ended their screens before history
controls. [Exact estimates and weak rows](aggregate.json)

The probes use Zig 0.16.0 ReleaseFast for `x86_64-linux-gnu` and
`skylake+pku+sgx` on an i7-10700K. The loaded libzstd is 1.6.0 at
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`, built with GCC 11.4.0
and `-O3 -DNDEBUG -march=skylake`. The timed adapters use memory-backed
input callbacks, a single logical CPU, matched 64 KiB I/O caps, and
equal workspace capacities between Vort baseline and candidate in each
row. The archive records compressed sizes and hashes, retained workspace
bytes per side, and peak RSS of each child including fixture and
validation buffers. Every probe validates exact output, source consumption
and callback counts. The history full-file control adds the same two
blocks to both history workspaces. The first qualified six-row window
per batch is used with an SMT sibling busy limit of 1%. The complete
campaigns use CPUs 15, 5, 15 and 10 in short-cache, single-loop, page
and history order. They retain 6, 2, 9 and 13 rejected attempts.
In the earlier CPU 13 history campaign, two batches qualified and the
third exceeded the sibling limit on all eight attempts. Its 12 qualified
rows and eight rejected windows are archived as an incomplete run.

## Profiling and libzstd comparison

These weighted user-cycle sample shares use samples whose instruction
pointer falls inside the baseline probe executable. The process runs
Vort and libzstd. The executable denominator includes adapters, checks
and validation, and leaves shared-library samples out. Attribution uses
DWARF inline frames and sampled callers for in-executable memcpy.
All three profiles report zero lost samples.

| Case | Sequence decode | Literal decode and copy | Matches and history | Callback adapters |
| --- | ---: | ---: | ---: | ---: |
| `dickens` 64 KiB L3 | 41.07% | 32.11% | 10.39% | 2.81% |
| `ooffice` full L19 | 40.51% | 18.16% | 23.36% | 4.66% |
| `sao` full L3 | 18.50% | 48.57% | 9.11% | 5.98% |

libzstd passes a complete compressed span directly to the block
decoder whenever the input buffer already contains it. For short
input, it assembles the span in its input buffer. The block decoder
decodes the literal section in bulk and then fuses FSE sequence decoding
with literal and match copying. Its Huffman implementation advances
four independent bitstreams together when the block uses four streams.
The current Vort Source decoder uses independent paged readers for
literal and sequence data, including a resident-group lookup per
sequence. These differences support testing a contiguous block path on
the same frozen input and output workspace.
[libzstd input admission](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress.c#L2272-L2316)
[libzstd block decoder](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress_block.c#L2169-L2203)
[libzstd fused sequence loop](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress_block.c#L1712-L1774)
[libzstd four-stream Huffman loop](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/huf_decompress.c#L1529)
[Vort Source sequence cursor](../../../../src/zstd/source/sequence_cursor.zig)

In the full-file block census, 6,788 of 7,003 compressed payloads fit
in 64 KiB and account for 93.42% of the compressed blocks' output.
Four-stream blocks account for 40,731,873 of 40,779,258 Huffman literal
bytes, or 99.88%. All 21,513 individual Huffman segments fit in one
64 KiB page alongside their own decoded bytes, and the 2 KiB cutoff
covers 72.58% of the Huffman literal bytes. These are size and format
counts. The single-segment pilot only works on its already-loaded page.

The next experiment can use a complete compressed span provided by an
explicitly stable buffer to measure bulk four-stream Huffman decode and
a block-local sequence reader. Admission should happen once per block
and keep scratch sizes and history ownership in the A/B contract.
Verify error precedence, exact output, staged publication, and Source
read and retry behavior before connecting any optimization to the
ordinary callback path. Receiver-side callback time and file I/O
should be measured separately from the block kernel.

## Validation and replay

Each candidate passed the 520-test native, i386 and WASI Source
reverse-reader and history-workspace gate and the 13-test ReleaseSafe
Source Huffman execution gate. The added checks exercise guarded
destinations, partial literal runs, and next-stream callback failure
and retry. The page pilot also checks exact capacity and a one-byte
shortfall. Validation covers these targeted gates and the frozen-wire
libzstd comparisons from the paired probe.

Run from a Vort checkout containing the recorded `tools/decode`
helpers. The replay checks all four complete campaigns and the
interrupted run, reconstructs the profiles from raw sampled stacks
and saved DWARF address mappings, and reproduces the aggregate.

```sh
epoch=docs/performance/decode/zstd-source-huffman-screen-20261213
(cd "$epoch" && sha256sum -c SHA256SUMS)
replay_dir=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$replay_dir"
python3 "$replay_dir/replay.py" | cmp - "$replay_dir/replay.log"
python3 "$replay_dir/short-cache/attribute-profile.py" "$replay_dir/short-cache" |
    cmp - "$replay_dir/short-cache/diagnostic/attribution.json"
python3 "$replay_dir/summarize.py" | cmp - "$epoch/aggregate.json"
```
