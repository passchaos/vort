# Block preflight: per-sequence window clamp hoisted out of the loop

Landed 2026-12-25 as a series increment behind
[`self-validating-literals-20261225.md`](self-validating-literals-20261225.md).

## Change

`rleSequencesCompressedBlockDecodedSize` decides, for every sequence, how many
history bytes that sequence may reference:

```zig
const frame_available = try stream_count.addLocal(frame_output, produced);
const history_available = try stream_count.addLocal(initial_output_len, produced);
const available = if (frame_available >= history_window) @min(history_available, window) else history_available;
```

Both operands only grow, `produced` never decreases, and a frame reaches its
window at most once per block, so the clamp is a one-way transition. It is now
established before the loop: `clamp_at` is the exact `produced` value at which the
frame crosses the window, and the loop compares against it. One of the two
checked additions disappears entirely and the other becomes an always-false
guard that reports exactly the overflow the checked add reported.

`frame_output > maxInt(Count) - regenerated_size` is still rejected before the
loop, and the per-sequence guard covers `produced` growing past the section size,
so no reachable input changes behaviour. The change is arithmetic-only: no
allocation, no new state, no altered error ordering.

## Registered epoch

`epochs/clamp-hoist-06`, image
`8d8a95f5f73d3b3c344480af9beb5700e1f61eecbbccca4df52dfeecad40bf8b`, paired
against `selfcheck-literals-05` (`ec0ae3fb…`). Same 16-row protocol, six
permutations per row, verified isolation receipt, `complete: true`.

| Group | Geomean | Paired bootstrap 95% CI |
|---|---:|---|
| all 16 rows | 1.010345x | [1.006399x, 1.014123x] |
| four primary targets | 1.014991x | [1.007141x, 1.022334x] |
| twelve controls | 1.008800x | [1.004210x, 1.013287x] |

**No control row fell below 0.98x** (`below_0_98_controls: []`), unlike the
previous candidate. Largest gains: Dickens 1 MiB owned 1.03431x, Dickens full-file
owned 1.03251x and 1.02957x. The two smallest rows are OpenOffice 1 MiB bound
0.98388x and stable 0.98619x, both inside the floor.

The registered gate still reports `screen_gate_passed: false`, and this record does
not overstate it: at +1.5% on the primary group the increment is below the project's
3% standalone acceptance bar. It is landed as a verified series increment — CI
excluding parity on every group and zero control regressions — and the next
combined delta is what must clear the bar.

## Validation

`zig test` over the incremental, window-sequence-stream and external-prefix roots
at ReleaseFast: **1652 passed, 2 failed**; the two failures are the checksum
CRC-32/CRC-32C "runtime dispatch reaches the linked object" tests that need the
separately linked checksum object and fail identically before this change.

## Where the remaining time goes

A fresh `perf` sample of `selfcheck-literals-05` on Dickens 1 MiB at 4096/4096
(warm, 300 frames) attributes:

| Function | Share |
|---|---:|
| `decodeIntoOwnedWindow` | 40.6% |
| `parsedCompressedBlockDecodedSize` (preflight) | 25.0% |
| `__memmove_avx_unaligned_erms` | 14.2% |
| `writeBlockSequences` | 5.4% |
| `HuffmanLiteralCursor.readSymbol` | 1.9% |
| `decodeFourStreamHuffmanReservoirNative` | 1.6% |
| `XxHash64.update` | 1.6% |

Removing the literal re-walk moved work out of the preflight but the preflight is
still a quarter of the loop, because it must read the whole sequence stream before
the executor may write: the exact-W ring cannot accept a block whose destination
range is unknown. The next structural step remains generating a block without a
prior size/depth proof — into a bounded scratch that is appended to live history
afterwards, or into retained slack — so the preflight is executed once instead of
twice.
