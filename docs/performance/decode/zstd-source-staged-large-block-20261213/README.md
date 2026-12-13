# Zstd Source oversized staged input reuse

The candidate reads a compressed payload that exceeds its sequence page
into staging. It decodes Huffman literals into the two existing entropy
pages and copies the reverse sequence stream into a disjoint portion of
the second page. If a literal stream must straddle the pages, it first
decodes into the tail of staging beyond the compressed payload. When
this preparation succeeds, the sequence executor uses staging for
output. A failed read propagates before decoding. A failed trial sends
the original callback to the checked executor, which can recover the
original decode error after staging has been reused.

The local candidate is `5d80692` on `e311457`. It includes the
previously measured four-stream history variant. The baseline uses the
source-equivalent staged decoder with the identical probe page-size
options. Both benches use 64 KiB literal and sequence pages. The fully
buffered path uses the same caller-owned memory on every matched row.

## Throughput

The measurements use the frozen Silesia inputs and compressed L3/L19
wires, libzstd 1.6.0, ReleaseFast Zig 0.16.0 and
`x86_64-linux-gnu/skylake+pku+sgx`, with warmed contexts on one
i7-10700K thread and 64 KiB input and output callback caps. Four AB
and four BA process pairs check exact plaintext, progress, and
canaries. Full-file matrix and independent repeat use separate cores.

| Comparison | Baseline MiB/s | Candidate MiB/s | Candidate / baseline | Candidate / libzstd |
| --- | ---: | ---: | ---: | ---: |
| Full 24-case staged matrix | 647.87 | 677.49 | 1.04572x [1.04336, 1.04800] | 59.26% |
| `x-ray` L3, staged screen | 297.17 | 502.90 | 1.69228x [1.68179, 1.70531] | 64.31% |
| `x-ray` L3, staged repeat | 298.42 | 499.89 | 1.67514x [1.66355, 1.68674] | 64.38% |
| `x-ray` L19, staged repeat | 241.96 | 306.32 | 1.26595x [1.25187, 1.28122] | 50.85% |

The L3 repeat reduces Vort's callback requests from 3,868 to 199.
L19 moves from 2,205 to 762 requests. L19 read bytes rise from
5,129,977 to 6,660,214 because unsuccessful trials reread through
the checked route. Both decoders produce exactly 8,474,240 bytes on
each wire.

## Regression controls

The wrapped resident `nci` L19 result moves from 0.97235x to
1.00425x on independent repeat. The full staged matrix still has
three confirmed low rows.

| Condition | Initial | Independent repeat |
| --- | ---: | ---: |
| `dickens` L19 | 0.96653x | 0.97542x [0.96441, 0.98451] |
| `dickens` L3 | 0.97078x | 0.97019x [0.96154, 0.97896] |
| `mr` L3 | 0.97705x | 0.97467x [0.96753, 0.98119] |

The frozen inventory contains zero oversized compressed blocks for
these three cases. The baseline's contiguous fused loops have 3,054
and 2,543 bytes. The candidate emits short entry functions and
separate `executeWire` loops. The ELF records show that the shared
contiguous path changed. These observations identify the next
isolation experiment and do not establish a single code-layout
cause for the regression. This candidate remains experimental.

## Correctness and replay

All 100 ReleaseSafe Source tests pass, including split-stream layout
with exact capacity and one byte less, short callback failure and
retry before publication, and a corrupt last Huffman stream checked
by ordinary replay. The ReleaseFast probe passes all 11 build steps.
The archive retains the complete raw samples, build and source
fingerprints, ELF symbol sizes, rejected timing windows, and
per-case memory and callback totals.

Run from the Vort checkout root.

```sh
vort_epoch=docs/performance/decode/zstd-source-staged-large-block-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_extract=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_extract"
bash "$vort_extract/replay.sh"
cmp "$vort_extract/aggregate.json" "$vort_epoch/aggregate.json"
```
