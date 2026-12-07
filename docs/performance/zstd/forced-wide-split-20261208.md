# Zstd forced-wide split executor screen, 2026-12-08

## Candidate

The split path currently selects the dense executor when the literal section
fits 16 KiB and the wide executor otherwise. The candidate disabled the dense
branch, so every split block with literals up to the 128 KiB wide capacity
used `tryDecodeAllFseSplitWideHuffmanSequences`. This is the raw data a
classifier-backed dense/wide choice would need.

## Method

- Baseline probe from the current-source baseline, SHA-256
  `4effc6fda6b377746840f489eec1e4a798ddb77c68a439208b1caa26d5aa87fc`;
  candidate probe from `d0b06ae` plus the candidate diff, SHA-256
  `fff8e3791f9a2d5a2af7b2e3b5114d4ba4e0093f427a7a47f9e4630df61f676c`.
- Same 216-row cold matrix configuration, references and corpus as
  [current-baseline-20261208](../decode/current-baseline-20261208/README.md).
- Candidate rows divided by the baseline rows of the same key.

## Results

| Codec | Candidate/base geomean |
| --- | ---: |
| Zstd | **1.01138** (1.14% slower) |
| Deflate (control) | 0.99955 |
| Brotli (control) | 1.00277 |

The split is by block shape, not text versus binary. The wide executor wins
on large, high-level rows: `nci` full L19 0.9350, `ooffice` full L3 0.9719,
`x-ray` full L19 0.9840, `reymont` full L19 0.9840, `samba` 1 MiB L19 0.9858
and `xml` 1 MiB L19 0.9868. It loses on 64 KiB rows: `mozilla` 64 KiB L19
1.1055, `xml` 64 KiB L19 1.1051, `mozilla` 64 KiB L3 1.0542 and `nci` 64 KiB
L3 1.0433.

## Conclusion

Not merged. A classifier by sequence count or block size could route only the
large L19 shapes to wide, but the measured upside is about one percent, below
the 3% bar, and the 64 KiB losses show that a size-only threshold is not
enough. The production code is unchanged; the candidate diff is in
`/tmp/vort-zstd-forced-wide-20261208.diff` and the matrix in
`/tmp/vort-zstd-wide-classifier-20261208/matrix`.
