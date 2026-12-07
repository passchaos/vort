# Brotli packed tree cache rotation reset, 2026-12-07

The full gate on `d9b2c2be` crashed in two Brotli decode tests:

- `br adaptive distance split writes all 256 types and context trees`
- `br minimal compressed stream switches final RFC command block type`

Both reported `index out of bounds: index 170, len 8` (170 is `0xAA`) inside
`switchCommandPrefixForDecode` or `switchDistancePrefixForDecode`. A header
owner may pass `undefined` storage to `readMinimalCompressedHeaderInto`, and
the command and distance tree readers reset the cache indices and active index
but not the `u3` rotation cursors `packed_command_cache_next` and
`packed_distance_cache_next`. The literal reader already reset its cursor. The
undefined `0xAA` byte was then used as the slot index.

The fix writes all three rotation cursors in the minimal, large-window,
profiled and incremental header paths and in both lookup-state reset
functions. A regression test parses a header with the complete 256 command
block types over `0xAA`-poisoned storage and checks every cursor and active
index. This is a correctness fix with no wire-format or performance claim.
