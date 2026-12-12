# Source-backed Zstandard seekable ranges

Use `zstdOpenSourceSeekTable` to open a Zstd contrib seekable stream from
`ByteSource` rather than a contiguous compressed slice. This supports files and
other stable random-access sources, including compressed offsets above 4 GiB
on 32-bit targets. The source covers exactly one complete seekable container;
its terminal seek table must end at `source.len`. To create such an archive
without buffering the full input or output, use the [source-backed writer](zstd-source-seekable-encode.md).

1. `zstdOpenSourceSeekTable(source)` reads the terminal footer and the table's
   skippable header. It returns the entry count without reading compressed
   frames or index entries.
2. `table.buildIndex(entries)` loads entries into caller-owned storage. It
   validates the table's cumulative compressed length against the table offset.
   No frame bytes are read. `entries` must fit `table.entry_count` elements of
   type `ZstdNativeSeekTableEntry`; a failed build can leave tentative entries
   in that storage, but does not return an index.
3. `zstdSourceSeekableRangeRequirements(index, offset, length, options)` reads
   only the selected data-frame headers and reports the sizes of the required
   `ZstdSourceFrameWorkspace` slices and the separate range scratch.
   Callers that already have appropriately sized buffers can skip this step.
4. `zstdDecodeSourceSeekableRangeInto(index, offset, output, workspace,
   range_scratch, options)` writes exactly `output.len` plaintext bytes on
   success. Reuse the same index for subsequent reads; its binary search skips
   zero-output entries and does not reread the table.

For example, given a `ByteSource`, caller-owned `entries` and reusable buffers:

```zig
const table = try vort.zstdOpenSourceSeekTable(source);
const index = try table.buildIndex(entries);
const options: vort.ZstdSourceSeekableDecodeOptions = .{
    .max_window_size = 8 * 1024 * 1024,
    .frame_decoded_max = 32 * 1024 * 1024,
};
_ = try vort.zstdDecodeSourceSeekableRangeInto(
    index, offset, output, workspace, range_scratch, options,
);
```

Only entries intersecting the requested plaintext range are decoded. An empty
range, including one at the end of the stream, needs no workspace and reads no
frames. Out-of-bounds ranges return `RangeOutOfBounds`; zero-output entries
(including skippable or empty frames) and unselected entries are not inspected.
Each selected entry must contain exactly one current Zstd data frame or a
supported legacy frame (v0.1 through v0.7), and its
actual compressed end and decoded length must match the seek table. Both the
frame checksum and seek-table checksum are verified when present, including if
the requested range ends well before the frame ends. There is no verification
claim for unselected data.

For ranges that need not fit a local slice, use
`zstdSourceSeekableRangeRequirementsWide` and
`zstdDecodeSourceSeekableRangeToWriter` with `u64` offset and length. The latter
writes each verified intersection directly from `range_scratch`, without a
second plaintext buffer for the full request. It does not flush or close the
writer. Keep the writer interface and its buffer disjoint from each other and
from the index, dictionary and workspace buffers. If verification fails, the
failing frame contributes nothing to the writer; a `WriteFailed` can leave a
partial write of a frame that did pass verification.

All intermediate storage is caller-owned. Only the largest **selected
intersection** is required in `range_scratch`, not the full decoded frame.
The workspace retains frame history including any selected dictionary, staging
for one block, and bounded entropy pages for current-format frames. A legacy
selection uses the returned `legacy` size for the aligned `workspace.legacy`
slice. Use `vort.zstd.SourceFrameLegacyWorkspaceAlignment` when allocating it.
The library publishes an intersection after
verifying its complete frame; if a later frame fails, earlier verified ranges
remain written, and the failing frame's output stays untouched. Scratch and
workspace contents are unspecified after a failure.

## Resume after a partial range failure

`zstdDecodeSourceSeekableRangeIntoWithProgress` takes the same arguments and
returns `ZstdSourceSeekableRangeOutcome`. Both `.complete` and
`.failed.progress` give the verified `output_written` prefix, the absolute
`next_decoded_offset`, and `frames_committed` for this call. An intersection is
counted only after the complete selected frame passes size and checksum checks
and its requested bytes have been copied. Skipped and zero-output entries do
not count.

A failure includes `err` and, if a selected frame was being processed,
`frame.frame_index` and `frame.compressed_offset`. `frame.dictionary_id` is
null when the header could not be validated, zero for an ID-less frame, and
otherwise the wire ID (useful for `NeedDictionary` and `DictionaryMismatch`).
Range, scratch, alias, and index-derived frame-limit admission errors identify
no frame and report zero progress at the original requested offset.

After resolving a transient source failure or supplying the correct dictionary,
reuse the stable source and index. Retry with `failure.progress.next_decoded_offset`
and `output[failure.progress.output_written..]`. The retry starts at the
unwritten intersection and verifies its frame from the beginning; it does not
reread previously committed frames. The result describes publication, not
compressed bytes consumed or scratch state. The simpler error-union API is
unchanged for callers that do not need this information.

## Admission and verification

`frame_decoded_max` applies to each full selected frame and is checked against
the index before frame reads; `max_window_size` is checked at each selected
frame's header before dictionary lookup or block reads. For v0.1 through
v0.3, which lack a declared window, use the indexed decoded size as the
conservative history bound subject to `max_window_size`. Supply a dictionary
catalog for declared IDs and/or a fallback dictionary for ID-less frames (or
IDs absent from the catalog). Keep the source and index storage stable.
The output, range scratch and workspace slices must be disjoint from each
other and from the index, dictionaries and source backing. The opaque source's
context and backing cannot be checked for aliasing by the library.

`zig build check-zstd-source-reverse` covers the range path on native Linux,
32-bit x86 and executed WASI. The checked-in fixture was emitted with libzstd
1.6.0 (`01b7154f`) and the contrib frame log. The same 166-byte wire
(`3bef4c205e71aab5d219e3547a171319aa9a4a8405b7676e61097fd0978c95d5`)
passed 2,662 range comparisons against known plaintext through the upstream
`ZSTD_seekable_initFile` / `ZSTD_seekable_decompress` APIs. Vort's tests also
check read isolation, exact-range sizing, and publication after checksum and
size verification. The contiguous seekable APIs and wire format are unchanged.

The same gate exercises mixed current and legacy frames, including a
range crossing both boundaries and checksum and size failure without
publication of the failed frame. It also exercises rotation between two
full dictionaries trained by
upstream libzstd 1.6.0, with independently verified checksummed data frames.
The [fixture oracle](../../tools/zstd/source_seekable_dictionary_fixture.c)
also verifies refusal when the dictionary is missing or its ID is correct but
its content is wrong. The Vort range crosses adjacent entries with different
IDs, without reading either surrounding frame. Tests verify catalog precedence,
fallback, header-only refusal of a missing dictionary, and retry of only the
unwritten suffix after the preceding frame has already been published.
The progress contracts also inject I/O and checksum errors and model a sparse
source whose selected frames' compressed and decoded offsets exceed 4 GiB.
