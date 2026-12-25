# Rejected: duplicate preflight removal and hand-rolled short copies

Two further candidates were measured on 2026-12-25 against the frozen
second-candidate image
(`958a7be7e81e00a505d9e188280bdc5c80f83af92b1e7bf1b5de0f4fedda7003`,
`src/zstd.zig` SHA `9a9a3789…`, committed as `486a141b`). Both were rejected;
neither is in production.

Measurement used the same public `NativeIncrementalFrameDecoder.step` bridge and
C timing harness as the registered screens, warm context, 4 KiB input and output
offers, five repeated blocks of 120 frames per image, median compared. "new/old"
below is candidate time divided by the frozen image's time, so less than 1.0 is
faster.

## Hand-rolled word copy instead of libc memmove — rejected, slower

The profile attributes 16.1% of the Dickens 1 MiB push loop to
`__memmove_avx_unaligned_erms`, and literal runs plus short matches are only a
few bytes wide, so the owned-window executor was changed to copy spans below 32
bytes with an exact 8/4/2/1-byte peel loop instead of calling libc.

| Row | new/old |
|---|---:|
| Dickens 1 MiB, owned/warm, 4096/4096 | 1.0557 |

The hand-rolled loop is **5.6% slower**. Zig already lowers the runtime-length
`@memmove` to a well-tuned AVX/ERMS routine, and the peel loop's extra branches
cost more than the PLT call it removes. Reverted; the window tests passed
21/21 in both directions, so this is purely a performance rejection.

## Skipping Huffman literal verification in the incremental preflight — rejected

`rleSequencesCompressedBlockDecodedSize` verified literal-stream symbol
boundaries with `validateHuffmanLiteralsConsumed` (the x86 fast counter is 4.4%
of the profile) even when the incremental caller only wanted the decoded size
and the executor would immediately decode the same literals again. Skipping it
when a sequence cursor was requested produced a large, uniform speedup:

| Row | new/old |
|---|---:|
| Dickens 1 MiB | 0.9627 |
| OpenOffice 1 MiB | 0.9102 |
| MR slice | 0.9733 |
| Mozilla slice | 1.0008 |

The change passed every focused suite: window 21/21, default block-stream 37/37,
incremental 270/270, plus the corruption, malformed and truncated filters
31/31, 38/38 and 13/13.

It is still **rejected**, because it does not only remove duplicate work: it
also removes a strictness property. `validateHuffmanLiteralsConsumed` checks
that every Huffman literal stream ends on a symbol boundary. The resumable
sequence executor re-checks that at block completion via `expectEnd`, but the
owned-window executor decodes exactly `regenerated_size` symbols through
`decodeCompleteFourStreamHuffman` and never requires each stream's bits to be
exhausted. Accepting the 4–9% would therefore turn some corrupted frames without
a content checksum from a reported error into silently wrong output, which is a
hard-constraint violation rather than a metric trade-off.

Legitimate ways to recover this gain keep the boundary check somewhere:

1. Have the four-stream and one-stream owned decoders report each stream's final
   bit position and require the residual to be padding-only, so the check is
   performed inside the decode that already runs.
2. Keep the counted preflight but make it cheaper than a second symbol walk, for
   example by folding the boundary test into the reservoir loop's exit state.
3. Only skip verification for sections whose kind carries no Huffman stream,
   which removes no measurable work.

None of these is implemented here. The next registered screen should be a single
candidate with the check preserved.
