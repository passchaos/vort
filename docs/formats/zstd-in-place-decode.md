# Zstd in-place decoding

`inspectFrameInPlace(wire, options)` measures a complete current-format
stream without writing. It reports the exact `decoded_len`, the minimum
`required_buffer_len` for Vort's in-place decoder, and `margin()`, the
difference between them. The count pass computes decoded lengths even when a
frame omits its content size.

Put the compressed stream in the final `wire.len` bytes of a buffer at least
`required_buffer_len` bytes long. Then call
`decodeFrameInPlace(buffer, wire.len, options)`. The returned length describes
the decoded prefix of the same buffer. Pass the same options to both calls.

The layout includes every frame and skippable record. Raw blocks may overlap
their own payload during the move. The RLE decoder reads its value byte before
writing, and compressed blocks leave their entire payload intact until they
finish. The decoder clips each block's writable range at the unread bytes.
Libzstd offers a conservative margin based on block sizes and framing overhead.
Vort computes the required space from the measured output frontier and each
block's unread boundary. [libzstd implementation](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress.c#L837)

Standard and magicless frames use the existing dictionary, output, window,
block, frame-count and skippable-byte policies. Older frame versions return
`UnsupportedZstdFeature` from this interface. Borrowed dictionary storage must
be disjoint from the bytes written. The decoder uses bounded stack scratch and
zero requested heap.

The buffer stays unchanged on layout or admission failure, including
`OutputTooSmall`. The preflight checks sizes and structural metadata. The
execution pass checks decoded content, including the frame checksum. An
execution error can leave the buffer partially decoded. To retain the
compressed stream through checksum validation, keep it in independent storage.
