# Brotli context-independent literal reservoir split, 2026-12-08

## Candidate

Make `context_independent` a comptime parameter of
`processExternalLiteralLookupCompressedPayload`, dispatch to separate
instantiations, and keep the fast bit reader's reservoir in locals for one
run of the context-independent literal loop. The reader is written back
around a refill, the long-code path and errors. This is the
"split the executor into separately compiled functions" prerequisite
recorded on December 6.

## Method

- Baseline probe from `1c4af02`, SHA-256
  `4effc6fda6b377746840f489eec1e4a798ddb77c68a439208b1caa26d5aa87fc`;
  candidate probe from the working tree at `d2306e8` plus the candidate
  diff, SHA-256
  `79c3ad13759e414d06b98f88204a6ff3955806a253e6d96db2026b827fcfca1a`.
- Both probes built with
  `zig build build-decode-compare -Doptimize=ReleaseFast -Dcpu=skylake+pku+sgx`.
- Same 216-row cold matrix configuration, references and corpus as
  [current-baseline-20261208](../decode/current-baseline-20261208/README.md).
  Baseline and candidate ran back-to-back on the same host and CPU.
- Candidate rows are divided by the baseline rows of the same key; the
  reference-normalized ratio removes most host drift.

## Results

Brotli over all 72 rows: candidate/base **0.99633** (0.37% faster).
Controls: Deflate 0.99990, Zstd 0.99785 (about 0.2% host drift).

| Brotli group | Candidate/base | Best row | Worst row |
| --- | ---: | --- | --- |
| q6, 36 rows | **0.98426** (1.57% faster) | `mozilla` 1 MiB 0.8418 | `reymont` 1 MiB 1.0817 |
| q11, 36 rows | **1.00855** (0.86% slower) | `mozilla` 1 MiB 0.9891 | `dickens` 64 KiB 1.0751 |

The q6 gains are concentrated: `mozilla` 1 MiB 0.8418, `osdb` 64 KiB
0.9042, `sao` 1 MiB 0.9358, `nci` 64 KiB 0.9643. The q11 regressions are
layout effects: the context-dependent instantiation's code changed only by
the signature and the removed runtime bool, yet `dickens` 64 KiB q11,
`samba` 64 KiB q11 and `reymont` full q11 lost 5.7% to 7.5%.

## Conclusion

Not merged. Even if the q11 instantiation were preserved byte-for-byte, the
q6-only gain would leave Brotli about 0.8% faster overall, below the 3%
geometric-mean bar, and the q6 group itself contains rows up to 1.082. The
experiment confirms the December 6 conclusion: the executor is not robust to
its own code layout, and the literal-loop gains cannot land until a split
that leaves the context-dependent code untouched is found.

The candidate diff is in `/tmp/vort-br-context-reservoir-20261208.diff`; the
baseline and candidate matrices remain in
`/tmp/vort-decode-current-20261208/matrix` and
`/tmp/vort-decode-candidate-20261208/matrix`.
