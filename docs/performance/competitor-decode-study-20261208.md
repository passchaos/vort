# Competitor decode implementation study, 2026-12-08

A source-level comparison against the local best implementations, tied to
the [2026-12-08 cold matrix](decode/current-baseline-20261208/README.md):
Deflate 87.71% of libdeflate 1.26, Zstd 82.49% of libzstd 1.6.0, Brotli
83.39% of libbrotli 1.2.0 over 72 rows each.

Local checkouts: `~/Work/brotli` (v1.2.0-169), `~/Work/zstd`
(v1.4.7-3067), `~/Work/libdeflate` (c7e5386), `~/Work/zlib-ng` (a046705).
This is a code study, not a new measurement; every candidate below still
needs the 216-row cold matrix and the full gate.

## Brotli

The reference splits the literal work by context shape:

- `c/dec/decode.c:438-530`: `PreloadSymbol` peeks the next Huffman entry's
  packed `bits`/`value` into registers; `ReadPreloadedSymbol` consumes the
  current entry and preloads the next in the same iteration.
  `BrotliCopyPreloadedSymbolsToU8` first derives a safe symbol count from the
  input guard (`(guard_in - next_in) * 8 / 15 - 4`) and then runs a literal
  loop with no per-symbol input check.
- `c/dec/decode.c:2058-2120`: the trivial-literal-context path batches a
  whole insert run with that loop. The context-dependent path cannot preload
  because the next tree depends on the current literal.

Vort already separates the same two shapes in
`src/br.zig:20654 processExternalLiteralLookupCompressedPayload` and hoists
block switches per run, but each literal still calls
`decodeValueFast10` (`src/huffman.zig:962`) with a per-symbol bit-availability
check. It has neither the preload pipeline nor the guard-derived safe run.

Candidate: add a preload pipeline and a safe-run count to the
context-independent path only; keep the context-dependent code byte-identical.
Target: the Brotli 64 KiB q6 group (81.18% of libbrotli).

## Zstd

- `lib/decompress/zstd_decompress_block.c:1530-1570`: the sequence loops are
  explicitly aligned (`.p2align 6/5/4`) because loop placement between the
  DSB and MITE caused about 10% swings on Coffee Lake. `ZSTD_execSequence`
  (1009) uses a 32-byte wildcopy with a separate split-literal-buffer path;
  `ZSTD_decodeSequence` (1237) keeps the FSE states compact.
- Vort landed the entry-field loads (4.09%); every later local executor
  change was neutral or worse. The remaining 17.5% gap is register- and
  out-of-order-overlap-bound.

Candidate: test a dedicated aligned hot-loop section for the dense executor
(the Brotli code already uses `code_sections` for placement), measured on
the Zstd 1 MiB group (81.13%). If alignment is neutral, the next structural
step is a compact sequence-state representation, as recorded in the plateau
note.

## Deflate

- libdeflate `lib/decompress_template.h:337-600`: a fastloop with precomputed
  safe input/output bounds, branchless refill, the next litlen entry
  preloaded before each iteration, up to two extra fast literals per
  iteration under precise `CAN_CONSUME_AND_THEN_PRELOAD` accounting, and an
  unconditional five-word wildcopy for offset >= word plus an RLE path for
  offset 1.
- zlib-ng `inffast_tpl.h`: 8-byte refill, safe bounds and `chunkcopy_safe`;
  libdeflate remains the faster reference on this host.
- Vort `src/deflate/semantic/fast_block.zig` already implements stride runs:
  it loads a whole run of table entries at a stride before any of them is
  known, then keeps the run when every entry is a stride literal. That is
  competitive with the reference's two-extra-literal batching. The remaining
  12.3% gap is about seven instructions per token and the
  literal-versus-length dispatch branch, which libdeflate also pays.

Candidate: no further local loop edit is justified by this study; the next
Deflate gain needs a different copy shape or block/decoder structure,
measured on the `mr` 64 KiB L6 row (80.4%).

## Cross-cutting observations

- All three references use a safe-region fast loop with a checked slow tail;
  Vort uses the same pattern.
- The reference comments show that hot-loop placement and alignment can move
  whole-codec results on some CPUs; Vort's `code_sections` mechanism can test
  this without changing wire behavior.
- None of the candidate techniques changes the wire. Each one must pass the
  216-row cold matrix, the control floor, and the full repository gate.

## Rejected: context-independent preload pipeline

The reference-style preload (`preloadPacked`/`consumePacked` in the
context-independent literal path) was implemented and measured on the 64 KiB
cold matrix. The Brotli group regressed from **1.23377** to **1.25952** time
ratio (81.05% to 79.40% throughput; both 95% intervals exclude parity). The
compiler already schedules the per-symbol lookup well; the explicit pipeline
adds register pressure and a redundant peek after the last symbol. The change
was reverted. The safe-run count without the preload remains a separate,
untested candidate.

## Rejected: context-independent safe-run

The safe-run count without the preload (skip `hasDecodedBits` for
`remaining_bits / 10` leading symbols, then fall back to the checked path)
was implemented and measured on the same 64 KiB cold matrix. The Brotli
group regressed from **1.23671** to **1.26288** time ratio (80.86% to 79.18%
throughput; both intervals exclude parity). The per-symbol staged-bits check
is cheap; the safe-count computation and its branch cost more than they save,
and the loop remains serial-chain bound. The change was reverted.

## Rejected: separately compiled context-independent run

Extracting the context-independent literal run into a `noinline` function,
leaving the context-dependent code in the caller, regressed the Brotli 64 KiB
group from **1.23671** to **1.26935** time ratio (80.86% to 78.78%; both
intervals exclude parity). The call overhead and the layout change cost more
than the isolated compilation saves. The change was reverted. The weakest
single row moved from 1.59234 to 1.58030, but the group geometric mean
regressed.

## Ranked next experiments

1. Zstd compact sequence-state representation (1 MiB group). The existing
   decoder already places several helpers in aligned sections, so another
   alignment-only test is not justified.
2. Deflate copy-shape or dispatch structure change (`mr` 64 KiB L6).
3. Brotli context-dependent literal loop structural split with a measured
   serial-chain shortening, not another layout-only change.

## 2026-12-09 profile: Brotli q6 64 KiB setup

A fresh profile of `nci` 64 KiB q6 cold decode (probe built from the current
source, `perf record -e cycles:u`, logical CPU 15) shows:

| Symbol | Share |
| --- | ---: |
| `br.processExternalLiteralLookupCompressedPayload` | 37.75% |
| `ProcessCommands` (libbrotli) | 29.79% |
| `compiler_rt.memset` | 4.08% |
| `readPrefixCodeRuntimeInto` (three instantiations) | 4.30% |
| `BrotliBuildHuffmanTable` / `ReadHuffmanCode` (libbrotli) | 2.50% |
| `prepareAuxiliaryTailLookups` | 0.99% |

The annotation attributes 2.46% of the memset to `readMinimalCompressedHeaderInto`
in 3,472-byte blocks, and 0.63% to `prepareAuxiliaryTailLookups`. Vort's
per-meta-block prefix-code setup plus zeroing is therefore roughly double the
reference's table build on this row, while the literal loop remains the
dominant cost. This profile selected reducing per-meta-block tree setup/zeroing
(without changing the literal loop layout) as the next Brotli decode candidate.
The follow-up below records its implementation and measurement.

### Follow-up, 2026-12-09

The block-switch reset is now implemented in `e46076c` and measured in the
[216-row cold campaign](decode/br-block-switch-reset-20261209/README.md).
It removes about 10.4 KiB of table zeroing per meta-block. The Brotli 64 KiB
time ratio moves from 1.2333 to 1.2180; the other size groups remain within
0.2%. This is an incremental development-host observation below the default
3% optimization gate. The reported confidence intervals describe the
Vort/reference ratio, not an interleaved before/after effect for this patch.

The [Deflate setup follow-up](deflate-block-setup-20261209.md) also narrows
the earlier hypothesis: reference header parsing is inlined into its main
decoder, so comparing Vort's entire wrapper with the reference's table-builder
symbol overstates the difference. The duplicate distance-table build accounts
for roughly 0.1% of a 64 KiB decode. Deleting it alone cannot close the gap.

The [next-wave targets](decode/next-wave-20261209.md) quantify the remaining
distance and define the next source-level experiment. Neither these profile
shares nor the small cross-campaign movements establish performance leadership.
