# Rejected: noalias executor output, 2026-12-09

The Zstd sequence executors take `output: []u8` without `noalias`, so the
compiler must assume that stores to the output could alias the sequence
state, repcode array or spec tables. The hypothesis was that marking the
output slice `noalias` in the dense, medium, split, raw and Huffman executors
and their copy helpers would let more state stay in registers across the copy
stores and reduce the spills seen in the annotated dense loop.

## Method

Paired A/B with the probe (`--lifecycle cold`, 6 pairs per round, two rounds)
on `dickens` 1 MiB L19, `nci` 64 KiB L19, `mozilla` 1 MiB L3 and `osdb`
64 KiB L19. The reference time is measured inside each pair, so the paired
time ratio is the stable quantity; absolute Vort times move by several percent
between rounds.

## Results

Paired time-ratio deltas (negative means the noalias build is faster):

| Row | Round 1 | Round 2 |
| --- | ---: | ---: |
| `dickens` 1 MiB L19 | +0.15% | +1.08% |
| `nci` 64 KiB L19 | -0.13% | +0.70% |
| `mozilla` 1 MiB L3 | -0.65% | -0.25% |
| `osdb` 64 KiB L19 | -0.08% | -0.65% |

Mixed sign and within the row noise floor; no consistent gain. The compiler
already disambiguates these typed accesses, or the remaining spills are not
alias-driven. Reverted.

## Conclusion

Do not add `noalias` to the executor output as a performance lever. The next
Zstd attempt needs a live-value reduction in the dense loop itself, not an
aliasing annotation.
