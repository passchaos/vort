# Zstd legacy decode option parity, 2026-12-07

The options-based one-shot decode family, the chunk facades and the chunk
methods of the reusable decoder now apply `max_window_size`, `max_frames` and
`dictionary_set` to frames of zstd 0.1 to 0.7 exactly as they do to frames of
the current format. Before this increment the one-shot and counting paths
ignored `max_window_size` and `dictionary_set` for a legacy frame, while the
chunk preflight rejected every legacy frame as soon as a finite window or
frame-count limit was set.

- `legacy.framePrefixInfo` parses only the frame header and reports the format
  and declared window. The formats before 0.4 state no window.
- The counting and decode paths admit a legacy frame against the caller's
  window before resolving its dictionary. A frame of 0.7 that names an ID
  resolves through `FrameDecodeOptions.dictionary_set`; the options-less
  `*WithDictionarySet` family passes its catalog through the same route. A
  frame of 0.5 or 0.6 still takes the single `dictionary` option because its
  header carries no ID.
- The chunk preflight walks a legacy frame's three-byte block headers to its
  end mark with `source_frame.findLegacyFrameEnd`, without reading a payload.
  A finite `max_frames` therefore counts the frame, and the elements behind it
  are still validated before any chunk is coalesced.

## Validation

Focused contracts cover v0.4 to v0.7 window admission at the exact cap and one
byte below it, zero-cap admission of v0.1 to v0.3, frame slots in the
one-shot and chunk paths, a legacy frame followed by a current-format frame,
and v0.7 dictionary-set routing through the options and options-less
families. The fixtures are the reference-produced frames already used by the
legacy decoder tests.

The combined increment passed `zig build -j2 test check check-wasm
--summary all` on `0c4aea9af`: **426/426 steps, 6229/6231 tests (2 skipped),
exit 0**. The focused Brotli suite passes 1773/1774 with one skip, and
`check-zstd-source-reverse -Doptimize=ReleaseSafe` passes 17/17 steps,
180/180 native and x86 tests, and 90/90 tests executed in WASI. This
increment makes no throughput, ratio or memory claim.
