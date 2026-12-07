# Zstd dense executor out-of-line literal copy, 2026-12-08

## Candidate

Move `copyLiteralsFromHuffmanStateFast` out of the dense all-FSE Huffman
sequence loop through a `noinline` wrapper. The intent was to remove the
Huffman cursor/tree/lookup state from the sequence loop's live set, as the
November 23 register-pressure screen recommends reducing live values rather
than adding caches or branches. The copy itself is unchanged.

## Method

- Baseline probe from the current-source baseline, SHA-256
  `4effc6fda6b377746840f489eec1e4a798ddb77c68a439208b1caa26d5aa87fc`;
  candidate probe from `d07ee8d` plus the candidate diff, SHA-256
  `02fb06724477b982c6ee68ad6e4a9180c38b5453e06141da28efa9d95ff69401`.
- Same 216-row cold matrix configuration, references and corpus as
  [current-baseline-20261208](../decode/current-baseline-20261208/README.md).
- Candidate rows divided by the baseline rows of the same key.

## Results

| Codec | Candidate/base geomean | Reading |
| --- | ---: | --- |
| Zstd | **1.00186** | 0.19% slower |
| Deflate (control) | 1.00058 | 0.06% slower |
| Brotli (control) | 1.00237 | 0.24% slower |

The Zstd movement is inside the control drift. Best rows are `nci` full L19
0.9488 and `ooffice` full L3 0.9563; worst are `xml` 1 MiB L3 1.0440,
`xml` 64 KiB L19 1.0283 and `webster` full L19 1.0212. No group reaches the
3% bar and several rows exceed the 0.98 control floor.

## Conclusion

Not merged. The call barrier and per-sequence call overhead offset the
register relief; the Huffman state is not the binding live-value set. This
matches the November 23 conclusion that the executor is bounded by register
allocation and out-of-order overlap, not by any single arithmetic or state
step. The production code is unchanged; the candidate diff is in
`/tmp/vort-zstd-literal-ool-20261208.diff` and the matrix in
`/tmp/vort-zstd-literal-ool-20261208/matrix`.
