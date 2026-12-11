# Zstd frame spans and decoded bounds

`scanFrame(input, options)` describes the first complete data frame or
skippable record. Its `encoded_len` gives the byte offset of the next
element, even when the offered input includes an unrelated suffix.
`scanStream(input, options)` checks the entire input range and reports its
cumulative decoded bound, data-frame count and skippable counts.

`scanSourceFrame` and `scanSourceStream` provide the same operations on an
absolute source offset and byte length. The encoded length is relative to the
start of the supplied range. The scanner reads frame and block headers and
range-checks the payloads and checksum footer. Dictionary IDs are reported
from the headers. The first-frame query also identifies standard data,
legacy data and skippable records.

When a data frame declares its content size, a valid frame decodes to that
size. For frames composed entirely of raw or RLE blocks, the block headers
give an exact decoded length even without a declaration. Otherwise
`decoded_len` is null and `decoded_bound` sums the exact raw/RLE lengths
and the format's maximum decoded length for each compressed block. For
legacy frames, only v0.7 has an enforced content-size declaration. Skippable
records contribute zero decoded bytes.

`FrameScanOptions` applies frame, skippable-byte, window and block-header
limits. `max_decoded_bound` caps the planned output size, including the
conservative contributions of compressed blocks. The cumulative cap can
reject a stream whose actual output would fit. Decoding remains the step
that validates entropy-coded payloads and checksums.

The corresponding libzstd queries are `ZSTD_findFrameCompressedSize`
and `ZSTD_decompressBound`. The latter charges the frame's block maximum
for every block when the declaration is absent. Vort uses the exact
contributions of raw and RLE blocks. [libzstd frame-size scan](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress.c#L733)
