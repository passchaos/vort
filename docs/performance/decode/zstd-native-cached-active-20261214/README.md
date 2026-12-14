# Active entries in native cached FSE snapshots, December 14

The candidate copies only the active compressed FSE entries from a retained
native decode cache. It preserves resolved modes, RLE values, table lengths,
accuracy logs and the current bitstream offset. It adds no allocation or
larger container. The patch applies to `e1f99ed`. The frozen baseline
`8e9f46b` has identical production source and build files.

The three prepared targets are neutral at 0.99829x geometric mean.
The three controls reach 1.00122x. The trial does not meet the 3% adoption
threshold and remains experimental. [Replayed estimates](aggregate.json)

| Frozen native lifecycle and wire | Candidate / baseline |
| --- | ---: |
| Prepared `nci` 64 KiB L19 | 1.00128x |
| Prepared `osdb` 64 KiB L19 | 0.99325x |
| Prepared `mozilla` 64 KiB L19 | 1.00036x |
| Cold `nci` 64 KiB L19 control | 0.99720x |
| Prepared `x-ray` 64 KiB L3 control | 1.00613x |
| Prepared `mozilla` full L3 control | 1.00034x |

The paired children use the exact frozen Silesia plaintext and wires,
caller output buffers, pinned libzstd 1.6.0 and matching cold/retained
context lifecycles. The i7-10700K runs one thread. Both probes use
Zig 0.16.0 ReleaseFast for `x86_64-linux-gnu`, `skylake+pku+sgx`.

Each row contains eight outer AB/BA pairs. Each side starts three children
and selects the one with the lowest combined Vort/reference duration.
Children use two warmup and six measured inner pairs, with 100 decodes per
side for 64 KiB input and one for full input. Every child verifies complete
plaintext, guards, counts, input immutability, lifecycle and provenance.
The table reports geometric means of selected median-time ratios.
The archive also retains the separately computed conditional paired
log-ratio bootstrap; its estimator differs from the median-time point.
These are development-host observations.

The first `nci` prepared attempt on CPU 11 exceeds the 1% activity limit
on SMT sibling 3. It remains archived and is excluded; independent CPU 2
qualifies. All other rows qualify on CPU 11. The isolation wrapper pauses
only the verified, locally owned Source build group for each row and
restores it after measurement. Every attempted child and group-state
record is preserved.

## Correctness and interpretation

The ReleaseSafe snapshot suite passes 14/14 tests. Its two focused tests
cover 64/128/256/512 states, 27 resolved-mode combinations, active entries
and complete metadata, guard bytes, source immutability, and real libzstd
fixtures with relocated cache descriptions and reader progress/errors.
The ReleaseFast public probe build completes all 11 steps.

The frozen `nci` target uses three 256-state tables. The old cache hit
copies three full 512-entry containers, 12,336 bytes including headers.
The candidate copies the 6,144-byte active entry region plus the same
headers. Reducing that copy volume produces no material end-to-end gain
in this screen. It also does not address the cold medium sequence loop.
The next candidate should target measured sequence/match execution cost.
No full matrix, production adoption or performance leadership is claimed.

## Replay

The archive contains all selected and unselected children, the rejected
SMT attempt, exact source patch, build/test receipts, frozen manifest,
source/binary identities, helper scripts and isolation records. The
standalone replay revalidates every child, recomputes selection, medians,
paired bootstrap and aggregates, and checks restoration. It does not
require the historical shared libraries or corpus files.

```sh
epoch=docs/performance/decode/zstd-native-cached-active-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
PYTHONDONTWRITEBYTECODE=1 python3 "$epoch/replay.py" \
  "$epoch/raw.tar.xz" --check "$epoch/aggregate.json"
```
