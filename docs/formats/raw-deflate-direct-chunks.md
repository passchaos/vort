# Raw Deflate direct chunk decoding

`deflate.decodeRawChunksInto(chunks, output)` decodes the first raw-DEFLATE
stream across borrowed compressed spans without joining them. The dictionary
variant is `decodeRawChunksIntoWithDictionary(chunks, output, dictionary)`.
The package facade exports `decodeRawDeflateChunksInto` and
`decodeRawDeflateChunksIntoWithDictionary` with the same arguments.

Both return the existing `DecodeResult`: `input_read` is the exact byte boundary
of the first stream in the logical concatenation, and `output_written` is its
plaintext size. The caller can hand the suffix to another decoder. Buffered
lookahead may inspect bytes past that boundary; the suffix is not interpreted
as another stream.

The operation uses the existing inflater and caller output. It requests no
heap, compressed join storage, or threads. A single nonempty span takes the
ordinary contiguous decoder; multiple spans use the same span reader as direct
gzip decoding. Stored, fixed and dynamic blocks, cross-block history and preset
dictionaries retain the ordinary raw format behavior.

Before decoding, descriptor size, total compressed size and reader bit-count
bounds are checked. For nonempty input, the complete caller output must be
disjoint from every compressed span, the chunk descriptor table and dictionary.
That includes spans after the returned stream boundary. Borrow conflicts return
`InvalidBlockPlan` before output changes. Empty input returns `TruncatedFrame`.

`output.len` is the output bound; insufficient space returns `OutputTooSmall`.
Malformed/truncated input uses the existing decode errors. Format or size errors
can leave a decoded prefix in output, as with ordinary caller-buffer raw decode;
these APIs do not promise transactional output or error-time progress reporting.
Input spans and the dictionary must remain stable for the duration of the call.

The legacy `decodeRawChunks` and `decodeRawChunksWithDictionary` keep their
join-scratch signatures and existing snapshot/alias behavior. The new direct
entrypoints close the compressed-memory gap without changing those contracts.

Validation entrypoints:

```sh
zig build -j2 test-raw-direct-chunks test-raw-direct-chunks-x86 test-raw-direct-chunks-wasm
zig build -j2 run-raw-direct-chunks-diff
```

Removing the join buffer is a resource and API improvement. Throughput must be
measured separately for contiguous, discontiguous and tiny-span schedules; it
does not establish a new ranking against libdeflate.
