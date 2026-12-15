# Zstd FSE group-width census, 2026-12-15

For **25,702,440 of 30,643,009 all-FSE sequences**, the parsed tables
prove at block entry that the three extra fields and three state
transitions fit in the existing 56-bit group. The census spans 72
original Silesia wires from the
[matched baseline](../zstd-default-asm-baseline-20261215/README.md).
It finds 6,040 eligible blocks out of 6,968 all-FSE blocks, and a
maximum combined bound of 71 bits.

| Wire | Sequences in eligible all-FSE blocks | All-FSE sequences | Maximum combined bits |
| --- | ---: | ---: | ---: |
| NCI 64 KiB L19 | 1,342 | 1,342 | 52 |
| SAO full L3 | 429,839 | 429,839 | 51 |
| Dickens 1 MiB L3 | 108,055 | 122,409 | 58 |
| Mozilla full L3 | 1,122,954 | 3,297,591 | 69 |

The census uses the existing prepared sequence parser on the original
frames. For each of the three active FSE tables it takes the maximum of
`additional_bits + state_bits` over initialized entries and adds the
three maxima. This bounds all combinations of the next LL, OF and ML
states in the block. The terminal sequence has no transition fields.
The grouped reader still needs its separate remaining-input guard.

The bound can be recorded while constructing each table and reused
for the full block, including prepared-context table reuse. That would
make a decoder that has already proved the 56-bit bound eligible to
drop its per-sequence width check. The census measures applicability
only. It does not time table construction, prove that a candidate
reduces cycles, or measure actual fast-lane dispatch.

The archive includes the diagnostic source, exact fixture manifest
and command, CSV, build output and terminal receipt. The collection
checked the SHA256 of every original encoded input before invoking
the tool. Replay recomputes the totals from the raw table census.

```sh
cd docs/performance/decode/zstd-fse-group-width-20261215
sha256sum -c SHA256SUMS
python3 -B replay.py
```
