# Brotli prepared encoding dictionaries

Prepare a `SharedDictionary` once with
`PreparedEncodeDictionary.init(allocator, dictionary)`. The prepared
owner builds matching indices for the ordered RAW prefixes and any serialized
custom words. Pass `prepared.view()` as `shared_dictionary` to planned
one-shot, chunked, reusable or incremental encoding, including explicit HQ.

```zig
var prepared = try br.PreparedEncodeDictionary.init(allocator, shared);
defer prepared.deinit();
const wire = try br.encodePlannedStreamWithOptionsAlloc(
    allocator,
    input,
    .{ .quality = 5, .shared_dictionary = prepared.view() },
);
defer allocator.free(wire);
```

The owner copies the outer RAW descriptors and borrows the underlying RAW
bytes and the parsed serialized view and its bytes. Keep those bytes
unchanged and keep the owner at a stable address until its encoders have
finished using the view. Independent encoder instances can share the
read-only index. Use `prepared.dictionary()` to obtain the corresponding
wire descriptor for decoding.

The indices preserve ordinary candidate selection and wire output.
`retainedCapacity()` reports the owner's requested index bytes. An encoder's
working-memory ledger charges its own allocations, while the prepared
owner's index remains with the caller. The existing exhaustive serialized
search applies when the dictionary's candidate count exceeds the index cap.
An attachment mismatch or writable overlap with prepared storage returns
`InvalidBlockPlan`.

`run-br-prepared-dictionary-diff` checks cross-instance reuse against
libbrotli's `BrotliEncoderPrepareDictionary` and
`BrotliEncoderAttachPreparedDictionary`.
[libbrotli ownership and attachment rules](https://github.com/google/brotli/blob/558fc647cdaf391228d614ca85f711e02e4e583b/c/include/brotli/encode.h#L336-L378)
