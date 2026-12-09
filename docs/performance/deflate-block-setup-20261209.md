# Deflate per-block setup profile, 2026-12-09

A first profile of the weakest Deflate row (`mr` 64 KiB L6, 80.4% of
libdeflate 1.26) to choose the next Deflate experiment. This is a code study
observation, not a new matrix campaign.

## Method

- Fixture: `mr` first 64 KiB, raw deflate level 6 from Python zlib, verified
  by round trip.
- Probe: `vort-decode-compare --codec deflate --lifecycle cold`, reference
  libdeflate 1.26, logical CPU 15, `perf record -e cycles:u`.
- Host: Core i7-10700K, `powersave`; development-host observation.

## Findings

Self time over the whole process (both codecs plus probe validation):

| Symbol | Share |
| --- | ---: |
| `deflate.semantic.fast_block.decodeBlock` | 42.36% |
| `deflate_decompress_bmi2` (libdeflate) | 39.77% |
| `deflate.decodeRawAutoWithDictionaryFromReader` | 5.90% |
| `compiler_rt.memset` | 2.20% |
| `build_decode_table` (libdeflate) | 1.02% |
| `huffman.HuffmanTable(30).init` | 0.36% |

The annotation of `decodeRawAutoWithDictionaryFromReader` shows dynamic
code-length parsing instructions (bit extraction, length histogram updates)
and inlined table initialization. libdeflate's own header parsing is inlined
into `deflate_decompress_bmi2`, so the two sides are not directly separable;
the Vort-specific setup surface is the wrapper plus the table init and memset.

## Candidate

Reduce the per-block dynamic-header and decode-table construction cost. The
64 KiB rows pay it once per frame; 1 MiB and full rows pay it per dynamic
block. Any change must keep the exact wire output, pass the Deflate
differential and compatibility tests, and be measured on the 216-row matrix
with the usual control floor.

No code change accompanies this note.

## Follow-up: the comparison is not directly separable

libdeflate's dynamic-header parsing is inlined into `deflate_decompress_bmi2`,
so its 1.02% `build_decode_table` share is only the table build, not the whole
setup. Re-reading the wrapper shows the Vort-specific dead work is smaller
than the raw shares suggest: the distance Huffman table is built twice on the
fast path (once for `DynamicDistanceDecoder`, once as the semantic table), but
that duplicate is about 1.3 KiB of work per block, roughly 0.1% of a 64 KiB
decode. The rest of the wrapper share is the code-length decode, which
libdeflate also pays. Treat the Deflate setup as largely irreducible until a
different header/table structure is designed; do not expect a three-percent
group gain from deleting the duplicate build alone.
