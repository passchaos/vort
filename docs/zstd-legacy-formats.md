# Zstd legacy formats

The reference libzstd decodes frames of seven earlier Zstd formats, v0.1 to
v0.7, when it is built with `ZSTD_LEGACY_SUPPORT=1`. Its default builds
support v0.5 and later. Vort decodes the current format and all seven
earlier ones with its one-shot decode functions. This note records how to
obtain test vectors for the earlier formats, what the reference does with
them, and the state of Vort's support.

## Test vectors

The reference repository has release tags for every format except v0.2 and
v0.3. Each tag builds a command line tool that writes its own format:

| Format | Magic | Sources |
| --- | --- | --- |
| v0.1 | `0xFD2FB51E` | tags `v0.1.0`, `v0.1.1` |
| v0.2 | `0xFD2FB522` | commit `53fff6cd` |
| v0.3 | `0xFD2FB523` | commit `c3652157` |
| v0.4 | `0xFD2FB524` | tags `v0.4.3` to `v0.4.7` |
| v0.5 | `0xFD2FB525` | tags `v0.5.0`, `v0.5.1` |
| v0.6 | `0xFD2FB526` | tags `v0.6.0` to `v0.6.2` |
| v0.7 | `0xFD2FB527` | tags `v0.7.0` to `v0.7.5` |

The two commits are the last ones before the format changed. A checkout of
each source builds with `make zstdprogram` (`make zstdprograms` for
`v0.1.0`), and the tool compresses an input with `zstd -<level> -c input`.
The tool of 0.1 writes its magic number with the most significant byte
first, so a v0.1 frame starts with the bytes `FD 2F B5 1E` where the
frames of every later format start with the magic number the other way
round, such as `22 B5 2F FD` for v0.2. libzstd recognises both.
The tools accept levels 1 to 22, `--ultra`, `--no-check`, `-B<size>` to
split the input into blocks, and `-D` to compress with a dictionary that
`--train` builds.

A reference library with every legacy decoder comes from the same
checkout:

```sh
make -C lib libzstd.a ZSTD_LEGACY_SUPPORT=1
```

The library of the distribution (1.4.8 on Ubuntu 22.04) decodes v0.5 and
later only. The one-shot decoders of v0.1 to v0.5 also require an output
buffer larger than the compressed input, so a checker should allocate
more than the content size.

On December 6, 2026 this produced 815 frames from 18 releases and two
commits over five inputs, 504 more v0.7 frames over 42 inputs of 1 byte to
300 KB, 36 v0.7 frames compressed with a trained dictionary, and 18 frames
aimed at single decoder paths. libzstd 1.6.0 with full legacy support
decodes 807 of the first set. The other eight are v0.3 frames of a 64 KiB
text: the libzstd v0.3 decoder returns different content from the decoder
of the same commit, which round-trips its own frames.

## What the reference does with v0.7 frames

The v0.7 decoder in libzstd differs from the format document of the
release and from the current decoder in these ways:

- It does not check the checksum. The format stores 22 bits of XXH64 in
  the end mark, and the decoder ignores them.
- It does not compare the decoded size with the content size of the frame
  header.
- It reads 19 of the 22 bits of the block size, so a block header that
  sets the three highest bits decodes as if they were zero.
- A block that reuses the Huffman table of an earlier block fails when
  that table was loaded by the single-symbol decoder, which the
  single-stream literal form uses.
- It rejects any input after the end mark, so concatenated v0.7 frames do
  not decode.
- The state updates after the last sequence of a block may read past the
  end of the sequence stream, because the encoder does not write them.

Vort's decoder verifies the checksum and any declared content size, rejects block
sizes above 128 KiB, reuses any loaded table, reports the bytes it consumed
so that concatenated frames decode, and accepts the unread state updates.

A differential run on 20,160 single-byte corruptions and truncations of
the v0.7 frames found no frame that both decoders accept with different
output. Of the frames that only one accepts, libzstd alone accepts 3,852
with a wrong checksum, 41 with a wrong content size, 109 with an oversized
block header and 54 whose entropy streams are corrupt, where it returns
content without an error. Vort alone accepts none.

## What the reference does with v0.6 frames

The command line tool of zstd 0.6.2 writes a wrong content size into the
header of frames above 64 KiB. A two-byte size field holds the low sixteen
bits of the size of a larger input, so a frame of 131,072 bytes declares
65,536, and a frame above 128 KiB declares 131,072 whatever its size. The
tool decodes its own frames to the right content.

libzstd compares the decoded size of a legacy frame with the size in its
header and rejects these frames with "Data corruption detected". Its own
v0.6 decoder, called directly, decodes them. Vort takes the size of a v0.6
frame from its blocks and does not use the size in the header.

The v0.6 decoder in libzstd also reads 19 of the 22 bits of a block size,
ends a frame at any raw or compressed block of size zero, and rejects
blocks of one repeated byte, which the tool does not write.

A differential run on 9,120 single-byte corruptions and truncations of the
v0.6 frames found no frame that both decoders accept with different
output. libzstd alone rejects 1,042 whose decoded size differs from the
header, which includes every frame of the tool above 64 KiB. Vort alone
rejects 31: 28 with an oversized block header and 3 whose entropy streams
are corrupt.

## What the reference does with v0.5 frames

The v0.5 decoder in libzstd reads 19 of the 22 bits of a block size, ends
a frame at any raw or compressed block of size zero, rejects blocks of one
repeated byte and any input after the end mark, and does not compare the
decoded size with a header, because the header of a v0.5 frame has no
content size.

A differential run on 6,720 single-byte corruptions and truncations of the
v0.5 frames found no frame that both decoders accept with different
output. Vort alone accepts 30 that carry bytes after the end mark, which
it reports as unconsumed. libzstd alone accepts 181: 70 with an oversized
block header, 100 with a block that decodes to more than 128 KiB and 10
whose entropy streams are corrupt.

## What the reference does with v0.4 frames

The v0.4 decoder in libzstd has the same leniencies as the v0.5 decoder.
It also requires the sequence stream of a block to be consumed exactly,
which the decoders of the later formats do not, and Vort keeps that check.

A block starts with the offset 4 as the one to repeat and as the offset of
the sequence before the first one. A sequence with literals and offset
code zero repeats that offset, so such a first sequence copies from four
bytes back. An earlier Vort decoder started with the offset 1 here, and
the differential run below disagreed with the reference on eight frames
because of it. A note here blamed the copy of a match with offset one in
the reference, which a hand-built frame disproves: the reference and the
tool of 0.4.7 both decode five literals followed by a match of four bytes
at offset one to the literals followed by four copies of the last one.

A differential run on 7,440 single-byte corruptions and truncations of the
v0.4 frames found 2,469 frames that both decoders accept, and they agree
on all of them. Vort alone accepts 44, all of which carry bytes after the
end mark, which it reports as unconsumed. libzstd alone accepts 342: 191
whose magic number was changed to that of 0.7 and whose checksum Vort
verifies, 46 with an oversized block header, 93 with a block that decodes
to more than 128 KiB and 12 whose entropy streams are corrupt.

## What the reference does with v0.1, v0.2 and v0.3 frames

The decoders of v0.1 to v0.3 in libzstd read 19 of the 22 bits of a block
size, end a frame at any raw or compressed block of size zero, reject
blocks of one repeated byte and any input after the end mark, and require
the sequence stream of a block to be consumed exactly. Vort keeps the last
check and rejects a block size above 128 KiB and a block that decodes to
more than that, which keeps the block buffer of its streaming decoder
bounded.

The decoder of v0.1 places the literals of a block at the end of the
output buffer, so it fails when fewer than eight bytes of the output buffer
remain after the literals of a sequence. It also rejects a Huffman
literals section with an empty stream, which the encoder writes when the
section holds fewer than sixteen literals. Vort keeps the second rule and
needs no room after the output.

A frame of 0.1 or 0.2 can repeat the offset of the sequence before the
first one, which no sequence has set, when its first sequence has literals
and offset code zero. The reference copies such a match from its own
position and returns whatever the output buffer held. Vort rejects the
frame.

Differential runs on single-byte corruptions and truncations of the frames
found no frame that both decoders accept with different output:

| Format | Frames | Both accept | Both reject | Only libzstd | Only Vort |
| --- | --- | --- | --- | --- | --- |
| v0.1 | 983 | 418 | 546 | 21 | 3 |
| v0.2 | 4,022 | 1,621 | 2,310 | 96 | 20 |
| v0.3 | 4,019 | 1,654 | 2,274 | 98 | 21 |

The frames that only Vort accepts carry bytes after the end mark. Of those
that only libzstd accepts, 5, 15 and 15 have an oversized block header,
8, 44 and 14 have corrupt entropy streams, where it returns content
without an error, and 8, 37 and 69 hold a block that decodes to more than
128 KiB.

## What the reference does with legacy frames in its streaming decoder

The streaming decoder of libzstd accepts the frames of 0.4 and later and
reports "Version not supported" for the frames of 0.1 to 0.3. Its output
for a corrupt frame depends on the sizes of the input pieces. A block that
arrives in pieces is gathered in a buffer and decoded from there, and the
decoder, which reads past the end of the entropy streams of a corrupt
block, then takes other bytes than it takes from the source itself.

A differential run streamed the mutated frames of 0.4, 0.5 and 0.6 through
both decoders in pieces of random size. Where both accept a frame, the
output of Vort equals the output of the one-shot decoders. The streaming
decoder of libzstd returned other bytes for 195, 189 and 433 of these
frames, and other bytes again for other sizes of the pieces. Of the frames
that only one streaming decoder accepts, Vort alone
accepts 15, 17 and none, which libzstd fails for lack of room in its
output buffer or for bytes after the end mark. libzstd alone accepts 107,
116 and 93, each of which the one-shot decoder of Vort rejects as well.

## Format differences from the current format

A v0.7 frame keeps the block structure of the current format. These parts
differ:

- Block types: 0 compressed, 1 raw, 2 one repeated byte, 3 end mark. The
  current format numbers them 0 raw, 1 repeated, 2 compressed, 3 end.
- Literal types: 0 Huffman, 1 reuse of the earlier table, 2 raw, 3 one
  repeated byte. The current format numbers them 0 raw, 1 repeated,
  2 Huffman, 3 reuse.
- Sequence table modes: 0 predefined, 1 one symbol, 2 reuse, 3
  normalized counts. The current format numbers them 0 predefined, 1 one
  symbol, 2 normalized counts, 3 reuse.
- The frame header of a single-segment frame carries a one-byte content
  size when its size field would otherwise be empty.
- A Huffman table description has three forms: FSE-compressed weights, four
  bit weights for 1 to 114 symbols, and one repeated weight for a fixed
  count. The current format has the first form and one repeated weight.
- Offset codes 0 and 1 select repeat offsets by their own rule, and a
  literal length of zero swaps the first two.
- The checksum is 22 bits of XXH64 in the end mark, not 32 bits after it.
- A dictionary in the v0.7 format holds a Huffman table, the normalized
  counts of the offset, match length and literal length tables in that
  order, three repeat offsets and then the content. Its magic number is
  the one the current dictionary format kept, with another layout.

A v0.7 frame carries its Huffman table, sequence tables and repeat offsets
from one block to the next. A v0.6 frame differs from it in these parts:

- The frame header is a magic number, one byte with four bits of window
  logarithm, one reserved bit and a two-bit code for a content size of
  zero, one, two or eight bytes. It has no dictionary ID, no single-segment
  mode and no checksum.
- Every block starts with the repeat offsets 1, 1 and 1.
- The tables of a block do not carry over to the next block. Only the
  first block of a frame may reuse tables, those of its dictionary.
- A raw or compressed block of size zero ends the frame.
- A dictionary holds a magic number, the same tables as the v0.7 format
  and its content, without a dictionary ID and without repeat offsets.

A v0.5 frame differs from a v0.6 frame in its frame header and in the
coding of its sequences:

- The frame header is a magic number and one byte with four bits of window
  logarithm. It has no content size.
- The sequence tables have 64 literal length symbols, 128 match length
  symbols and 32 offset symbols. A table is either flat, so that each
  symbol takes the same number of bits, one repeated symbol, the table of
  the dictionary, or a list of normalized counts.
- A literal length of 63 or a match length of 127 continues in a separate
  table of long lengths that precedes the sequence stream.
- Matches are at least four bytes long. Offset code 0 repeats the offset of
  the earlier sequence, or the one before it when the literal length is
  zero.

A v0.4 frame differs from a v0.5 frame in the layout of a block:

- The type of the literals section is in the low two bits of its first
  byte. Huffman literals have a five-byte header with the sizes of the
  literals and of their stream, 19 bits each. Raw literals and one
  repeated literal have a three-byte header with a 22-bit size. No block
  reuses the Huffman table of an earlier block.
- The number of sequences occupies two bytes. The codes of the sequence
  tables are 1 for a flat table, 2 for one repeated symbol and anything
  else for normalized counts.
- Every symbol of a sequence is followed at once by the bits of its state
  update, those of the last sequence included, and the stream must be
  consumed exactly after the last sequence.
- A long length is one byte below 255, or 255 and three bytes.
- A dictionary is plain content.

A v0.2 or v0.3 frame differs from a v0.4 frame in its frame header and in
the offsets it repeats:

- The frame header is the magic number alone.
- The format has no dictionary.
- A block starts with the offset 1 to repeat and the offset 0 as the one
  of the sequence before the first one in v0.2, and with 4 for both in
  v0.3. Every sequence makes its own offset the one to repeat, where a
  sequence of 0.4 with literals and a new offset keeps the earlier one.

A v0.1 frame differs from a v0.2 frame in these parts:

- The magic number is written with the most significant byte first.
- The literals section starts with a block header of its own. Raw literals
  fill its body, a block of one repeated byte holds the byte alone and
  counts the literals in the header, and a compressed block holds a
  two-byte count of the literals, most significant byte first, followed by
  the Huffman table and its streams.
- The four Huffman streams take turns at every fourth symbol instead of
  each holding a quarter of the literals. The symbols that do not fill a
  round of sixteen follow in the first stream.
- Offset code `c` adds its bits to `1 << (c - 1)`, which agrees with the
  table of the later formats for the codes an encoder produces.

## State of Vort

`src/zstd/legacy/decoder.zig` decodes v0.1 to v0.7 frames: one frame into
one output buffer, with a dictionary in the format of the frame or plain
history, and a counting pass that measures the output without writing it.
It is a portable reference decoder. `src/zstd/legacy/entropy.zig` holds
the entropy coding the seven formats share. The frames in
`src/zstd/legacy/testdata` come from the `v0.1.1`, `v0.4.7`, `v0.5.1`,
`v0.6.2` and `v0.7.5` tools and from the two commits.

The public one-shot decode functions of the Zstd module decode v0.1 to
v0.7 frames wherever they accept frames of the current format, alone or in
sequence with frames of the current format and skippable frames. A
dictionary in the format of zstd 0.5, 0.6 or 0.7, which
`NativeDictionary.initFromLegacyDictionary` borrows, lends a frame of its
format its entropy tables, its repeat offsets and its content as history,
and a frame of 0.7 that names a dictionary needs the one of that ID. A
dictionary of the current format, or plain content, lends a legacy frame
its content as history only, and lends a frame of v0.1 to v0.3 nothing,
because those formats have no dictionary.

The options-based one-shot decode family applies `max_window_size` to a
legacy frame that declares a window, and resolves the dictionary a 0.7
frame names through `FrameDecodeOptions.dictionary_set` as the source
decoder does; the formats before 0.4 declare no window and a frame of 0.5
or 0.6 still takes the single `dictionary` option, because its header has
no ID. The chunk facades and the chunk methods of the reusable decoder walk
the block headers of a legacy frame in the original chunks before
coalescing, so a finite `max_frames` counts it and a later frame is still
validated without reading a payload.

A frame of 0.4 to 0.7 also rejects a match whose distance exceeds the window
its header declares once its output reaches that window; a dictionary's
content is additional history before then. The source and incremental
decoders apply the same rule through their history storage, including the
caller-history and stable-output modes. A header cut before its declared
length reports `TruncatedFrame`.

The incremental decoder streams legacy frames as it streams frames of the
current format: it retains one block of compressed input, decodes it into
a buffer of its own and takes the bytes before a match from the history of
the output, which the history workspace of the caller, the storage of the
decoder or the stable output buffer holds. The driver of the stream and
the two buffers of a block take about 430 KiB, which the decoder allocates
for a frame and releases at its end. The reference library streams the
frames of 0.4 and later only.

The source-backed single-frame functions recognize v0.1 through v0.7 in
standard mode. `inspectSourceFrame` reports the version in `legacy_version`,
the v0.7 single-segment flag, the exact end offset, and the decoded size when
the headers establish it. `sourceFrameDecodedSize` returns that optional
size. A v0.6 header's declared content size remains visible as metadata.
Compressed v0.6 blocks can leave the decoded size unknown.

`decodeSourceFrameInto`, `decodeSourceFrameAppend` and
`decodeSourceFrameAlloc` consume one data frame and leave any following
bytes unread. The stream cursor reports a legacy frame as a `legacy`
element. Both interfaces use the same driver. Provide 128 KiB plus three
bytes of staging and `SourceFrameLegacyWorkspaceLen()` bytes in the
workspace's `legacy` slice, aligned to `SourceFrameLegacyWorkspaceAlignment`.
Supply history for the advertised window and any applicable dictionary
content. For v0.1–v0.3 the caller chooses the history capacity and the
decoder ignores dictionary bindings. A modern frame needs no legacy workspace.

The streaming paths keep cumulative decoded positions and advertised sizes
in 64 bits on 32-bit targets. A v0.7 frame may omit its content size; this
does not declare an empty frame. Header staging accommodates all 18 bytes
of a windowed v0.7 header with a four-byte dictionary ID and an eight-byte
content size. Caller block limits apply to both compressed payload and
regenerated block size.

Pending decoded output reports `need_output`, and `finish` reports
`OutputTooSmall` until it is drained. A failed step reports output committed
before the error through the incremental snapshot. Frame setup publishes
allocated buffers only after successful admission, and allocation failures
retain their allocation error rather than becoming `CorruptFrame`.

Source decoding resolves a nonzero dictionary ID through the catalog before
the fallback dictionary. Legacy formatted dictionaries supply entropy tables
and history; raw dictionaries supply history. Output and mutable workspaces
must not alias either dictionary content or its entropy metadata. The same
window limit applies to destination-slice and allocating/append operations.

A frame of 0.1 to 0.3 states no window. Its history grows with its output,
or stays within the history workspace of the caller, and a match that
reaches further than that fails.

The single-frame source contracts exercise 29 reference frames from all seven
versions with a trailing frame that the source refuses to read. Three
additional fixtures use dictionaries formatted by v0.5, v0.6 and v0.7. The
libzstd reference at `01b7154f`, built with full legacy support, matched the
expected decoded length and XXH64 for 31 of these 32 fixtures through
`ZSTD_decompress_usingDict`. The remaining v0.6 long-match fixture declares
the wrong size as described above. `ZSTDv06_decompress` produced the expected
70,000 bytes and XXH64 `11ac2d3b5eeb65f8`.
