# Incremental dictionary seeding and provision

Raw Deflate and Deflate64 seed the final format window of a temporary
dictionary into caller-owned history. The dictionary source is borrowed only
until that copy finishes. `initWithDictionary` and `seedDictionary` support
exact, forward and backward history/source overlap with memmove semantics.
Raw seeding does not read a discarded dictionary prefix and does not allocate
an input-sized snapshot.

`seedDictionary` now returns `Error!void`. Callers must handle the checked
operation, normally with `try decoder.seedDictionary(dictionary)`. The
existing fallible `initWithDictionary` signature is unchanged.

Before writing, seed validates the following invariants:

- An active semantic generation returns `InvalidStreamState`, including for
  an empty dictionary. Its scratch, workspace, receiver and pending output
  remain unchanged.
- A compact pending match with remaining bytes must keep at least its match
  distance in the new history. A zero/invalid distance or insufficient seed
  returns `InvalidStreamState` without replacing the old history or token.
  The caller can provide a sufficient seed and continue the same match.
- The actual writer `history[0..min(history.len, dictionary.len)]` must be
  disjoint from the complete public receiver. A conflict returns
  `InvalidBlockPlan` before copying or recording diagnostics.

Sufficient compact pending-match seeds remain supported. A zero-remaining
match, partial header, stored payload, symbol parsing and completed stream
do not introduce a blanket state restriction. Later new matches still pass
their normal history checks. This preserves stopped-state seeding while
avoiding any new check in the symbol/match hot loop.

The source may borrow receiver bytes, including metadata that will change
after seeding: the copy consumes the old source before `history_len` and
`history_pos` are updated. Source bytes in an attached workspace or inactive
second history window are also allowed; seeding does not initialize that
workspace or write the second window.

Only the actual history write prefix participates in seed destination
admission. A receiver residing solely in the unused history tail does not
conflict with this copy. The later `step` contract still requires independent
receiver/history storage before decoding can continue; seed does not waive
that persistent storage rule.

## Appending to raw history

`appendDictionary` on the raw Deflate and Deflate64 incremental decoders
keeps the newest format window of **old history followed by the supplied
bytes**. It allocates nothing and does not change input/output counters, the
bit reservoir or the pending token. Use it for an out-of-band dictionary that
extends the current history, not for replacing history as `seedDictionary`
does. An empty append is a no-op.

A nonempty append needs caller-owned history and a live, compact decoder.
Missing history returns `OutputTooSmall`. A completed or finished stream,
a recorded decode error, or an active semantic generation returns
`InvalidStreamState`. For a decoder with semantic scratch, either stop at a
non-final block boundary with `stepToBlockBoundary` or explicitly hand off to
the compact path as described below. An append can also resume a compact
mid-block or pending-match state; the next match bytes use the amended history.

The two possible history write spans must be independent of the receiver
and any attached semantic workspace. A partial append also needs its source
disjoint from those spans; borrowing the untouched part of the ring is fine.
A dictionary at least as large as the ring replaces it with the retained tail
using one memmove, so its source may alias history. Rejections do not change
history or decoder progress.

`test-deflate-wide-decode` and `test-deflate-wide-decode-wasm` cover both
window sizes, partial matches and ring wrapping. `run-deflate-checkpoint-interop`
checks the decoded bytes and unchanged checkpoint on a raw stream whose second
block requires both prior output and an appended byte. The same fixture is
accepted by libz and zlib-ng using `inflateSetDictionary`.

### Encoding a dictionary insertion

The fixed and best Raw Deflate incremental encoders expose
`appendDictionary(dictionary)` before input or at a drained block
boundary. End the current block with `blockFlush`, `partialFlush`,
`flush` or `fullFlush` and complete the flush before appending.
`blockFlush` can leave an incomplete wire byte and the following block
continues in that byte. The method copies the newest 32 KiB of the
old history followed by the supplied dictionary. It updates the
matcher's history while leaving plaintext and wire positions at the
insertion boundary. An empty append is a no-op.

Use the same bytes on the decoder at the matching block boundary.
Carry the dictionary and insertion point out of band in the surrounding
protocol. A partial append can combine the old plaintext, an initial
preset and the injected bytes in one match. A dictionary of at least
32 KiB supplies the entire window. An ordinary reset restores the
initial preset, and a history-preserving reset carries the appended
window forward.

The encoder copies the dictionary through its tracked allocator and
rejects aliases with encoder-owned mutable storage. It reports
`InvalidEncoderState` when plaintext, pending wire, a flush or another
control boundary still needs to complete. Capacity or allocation
refusals preserve the current history and the bit writer.
[zlib-ng encoder dictionary update](https://github.com/zlib-ng/zlib-ng/blob/a04670521df1c4274a23b7fc78478509838f74a2/deflate.c#L431)

For callback encoding, complete
`RawDeflateSourceEncoder.flushWithMode(.block, sink)` before calling
`appendDictionary`. The callback decoder can pause at the corresponding
boundary and deliver its output before requesting a dictionary insertion.
[Pausing callback decoding at a block](deflate-source-decode.md#pause-at-a-raw-block-boundary)

```sh
zig build -j2 test-deflate-encoder-append-dictionary test-deflate-source-block-boundary
zig build -j2 test-deflate-encoder-append-dictionary-wasm test-deflate-source-block-boundary-wasm
zig build -j2 run-deflate-stream-dictionary-diff
```

### Handing off inside a semantic block

Call `drainSemanticToCompact(output)` to stop at the end of the current
semantic generation rather than waiting for the whole block. It takes no
compressed input, emits only bytes already generated and does not change
the compressed bit reservoir. `need_output` asks for another output slice;
`need_input` acknowledges compact state, where `appendDictionary` can be
called before resuming `step` with the original unconsumed input suffix.
A committed non-final block end sets `block_boundary`; a committed final
block end returns `done` without consuming any trailing input. Expected-size
validation still applies at a final block end.

The handoff does not rewind already decoded tokens. A dictionary added after
the handoff affects future matches, not bytes already delivered or queued in
the semantic generation. Output admission and stop-at-limit clipping follow
the ordinary step contract. An active failed or prematurely finished decoder
cannot hand off. An already compact decoder returns `need_input` with zero
progress (or `done` if it has finished).

The handoff regression appends a byte at decoded offset 32,513 in one dynamic
block; the next distance-one match reproduces that byte. On the same fixture,
system zlib 1.2.11 and zlib-ng 1.3.2 using `inflateSetDictionary` at that offset
produced the same 32,835 bytes as the Vort handoff.

## Exporting retained history

`retainedHistoryLen()` returns the number of bytes available in the
sliding history. `copyHistory(output)` writes exactly that many bytes, oldest
first, into the prefix of caller storage and returns that prefix. Both
methods work with the full raw Deflate and Deflate64 incremental decoders,
zlib, gzip, and the zlib/gzip autodetector. The history capacity is 32 KiB for
Deflate and 64 KiB for Deflate64.

The snapshot includes surviving preset or appended bytes and plaintext
already delivered to the caller. In the dynamic fast path, any bytes staged
for a future output call are excluded. The query works during a pending
match, at a member footer or end, and after a failure. In the latter case it
reflects bytes delivered before the error and carries no validity guarantee
for the rest of the stream. A wrapper retains the last member's history
until it starts the next member. Reset clears it. The autodetector reports
zero before selecting a wrapper, and a raw decoder initialized without
history also reports zero.

Copying leaves decoder progress, its tables, and its history unchanged.
`OutputTooSmall` means the supplied buffer cannot hold the full snapshot.
The written prefix must be disjoint from the decoder, history/scratch,
attached tables, and any retained dictionary descriptors and bytes.
`InvalidBlockPlan` leaves both decoder and destination untouched.
`captureBlockRestart` also records compressed position and applicable
distance limits when a restartable block boundary is available.

A reference experiment used a 40,073-byte preset with byte `i` equal to
`(31 * i + i / 257) & 255` and compressed the final 700 bytes with zlib
level 6. After 137 bytes of output, zlib 1.3.1, zlib-ng 1.3.2 and zlib-rs
0.6.9 each exported the same 32,768 bytes through `inflateGetDictionary`.
Vort's snapshot matched all three byte for byte. The shared SHA-256 was
`7ac941ddfb31bb59d39eefaca0898658148219a48d806f4cc64f36a8fedb4b24`.
Native and WASI regressions also cover both raw window sizes and physical
wrapping during an active semantic generation.
[zlib](https://github.com/madler/zlib/blob/51b7f2abdade71cd9bb0e7a373ef2610ec6f9daf/inflate.c#L1280) · [zlib-ng](https://github.com/zlib-ng/zlib-ng/blob/a04670521df1c4274a23b7fc78478509838f74a2/inflate.c#L1221) · [zlib-rs](https://github.com/trifectatechfoundation/zlib-rs/blob/7daf3c0d95f2ea56a464d0b71097e7079bf43430/zlib-rs/src/inflate.rs#L2859)

## Keeping history across raw streams

The full incremental raw Deflate and Deflate64 decoders and encoders support
`resetKeepHistory()`. Each call starts a new raw stream with fresh byte counts,
bit state, and diagnostics. The new stream uses the surviving sliding-window
bytes as its dictionary. Both sides of the raw stream protocol must agree to
carry this history across the boundary.

The decoder keeps preset or appended bytes and the newest plaintext delivered
to the caller. A reset during a dynamic block compacts the delivered tail of
the semantic window and discards any staged plaintext. Decode history and
workspace storage stay attached.

The encoder keeps the newest bytes of blocks it already encoded. Reset discards
unprocessed input and any pending wire. Finish encoding and drain the wire,
then finish decoding it, before resetting both peers for the next stream.
Committed full-flush boundaries still clear the earlier match history.
The next stream can reuse the owned capacities while the matcher rebuilds its
index against the surviving bytes.

The decoder's `resetKeepHistoryWithOptions(options)` can replace its output
pledge and limits. The encoder's
`resetKeepHistoryWithOptions(options, expected_input_len)` can replace its
options and set or clear the input pledge. Ordinary `reset()` empties decoder
history and restarts encoder history from its configured preset, if present.

The Raw Deflate callback encoder and decoder expose this transition through
`nextStreamKeepHistory` after successful delivery of a complete stream.
[Source encoding](deflate-source-encode.md#reuse-limits-and-retry) · [Source decoding](deflate-source-decode.md#continue-a-raw-stream-with-history)

`run-deflate-reset-keep-interop` tests dictionary-dependent streams in both
directions using the reference library's `inflateResetKeep` and
`deflateResetKeep`. [zlib-ng inflate](https://github.com/zlib-ng/zlib-ng/blob/a04670521df1c4274a23b7fc78478509838f74a2/inflate.c#L63) · [zlib-ng deflate](https://github.com/zlib-ng/zlib-ng/blob/a04670521df1c4274a23b7fc78478509838f74a2/deflate.c#L516)

## Wrapper dictionary provision

Zlib `provideDictionary` first checks a complete unresolved FDICT request
and the unfinished-input state. It admits the actual seed destination before
hashing or error recording, hashes the complete dictionary for DICTID, then
copies only the required suffix. Request clearing, phase publication and
diagnostic clearing happen after successful checked seeding. Ordinary ID
mismatch retains the request and history for a correct retry.

Automatic wrapper provision protects its complete outer receiver in addition
to the child. Temporary sources may still borrow child or outer receiver
bytes; their hash and copy finish before metadata publication. Overrides are
not cached for reset or later members, and their storage may be reused for
output after provision returns.

Configured zlib dictionaries and dictionary sets keep their separate
long-lived contract across reset and later members. The
[step-borrow contract](deflate-incremental-step-borrows.md) protects their full
bytes and descriptors. An override's temporary source must not be subjected
to those permanent-reader restrictions.

Admission lives in `src/deflate/incremental/decoder/dictionary_borrows.zig`.
Independent tests under `src/deflate/incremental/tests/dictionary_borrows/`
use RFC fixed dictionary-only matches verified with Python zlib, complete
state rejection snapshots and independent retries.

## Preparing zlib dictionaries

RFC 1950 stores the Adler-32 of the entire preset dictionary in DICTID.
Deflate can refer to at most its final 32 KiB. For a contiguous dictionary,
`ZlibPreparedDictionary.init(bytes)` hashes the full slice once and returns
its ID and a borrowed view of that suffix in `history`. The caller can reuse
the prefix immediately. Keep the suffix readable and immutable until all
users of the view have released it.

For chunked input, keep a `ZlibPreparedDictionary.Builder` in caller-owned
storage and feed each chunk to it.

```zig
var builder: vort.ZlibPreparedDictionary.Builder = .{};
for (chunks) |chunk| try builder.update(chunk);
const prepared = builder.finish();
var decoder = try vort.ZlibIncrementalDecoder.initWithPreparedDictionary(
    .{ .allow_concatenated = true }, &history, prepared,
);
```

The builder maintains a rolling 32 KiB window and an incremental checksum
without heap allocation. Each chunk can be released after `update`.
An input chunk overlapping the builder returns `InvalidBlockPlan` before any
change. `finish` arranges its history in oldest-first order. The returned view
borrows the builder's storage, so keep the builder at a stable address and
resume updates only after releasing that view.

Both `ZlibIncrementalDecoder` and `ZlibOrGzipIncrementalDecoder` accept
`initWithPreparedDictionary`. Each FDICT member compares its ID against the
cached value, including after reset or cloning. Each decoder borrows only
the retained suffix. Output and restart snapshots can use the discarded
prefix. A prepared dictionary configured on the autodetector stays borrowed
while reading gzip so it can be reused on the next reset.

Use `ZlibDictionarySet.preparedEntry(prepared)` when different members select
different presets. The existing set accepts prepared and full-byte entries
together. Lookups use the first entry with the requested DICTID. These entries
work with both incremental wrappers and the contiguous concatenated zlib
decoders.

```zig
const entries = [_]vort.ZlibDictionaryEntry{
    vort.ZlibDictionarySet.preparedEntry(first_builder.finish()),
    vort.ZlibDictionarySet.preparedEntry(second_builder.finish()),
};
var decoder = try vort.ZlibIncrementalDecoder.initWithDictionarySet(
    .{ .allow_concatenated = true }, &history,
    vort.ZlibDictionarySet.fromEntries(&entries),
);
```

Each prepared entry borrows at most 32 KiB of dictionary history. Keep the
descriptor array and retained histories immutable for the lifetime of the set
and all decoders using it, including clones. The incremental decoder uses the
cached DICTID for a prepared entry and still validates the complete bytes of a
full-byte entry. A miss can be resolved for that member through either
provision method.

For a single unresolved request, call `providePreparedDictionary(prepared)`.
An ID mismatch keeps the request pending. Success copies the suffix into the
decoder's history, and the caller can then release the prepared dictionary.
The existing `initWithDictionary` and `provideDictionary` APIs compute the ID
from the supplied bytes when resolving a request.
