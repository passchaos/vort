# Deflate block loop split, doubling tables and a checked tail, 2026-12-06

This increment lowers the fixed and per-token cost of the
[total-bit block decoder](../total-bit-block-20261206/README.md) and
measures it with the three-child harness against that decoder's matrix on
`3168fcde`. It changes no wire bytes and no ratio.

## Change

Commit `c11a07df4`:

- **Block loop split.** The loop is instantiated with and without stride
  mode. A block whose literals have no dominant codeword length keeps no
  stride state live in its registers.
- **Primary table by doubling.** The table grows one codeword length at a
  time and doubles after each, so every slot is written once per doubling
  instead of once per codeword it repeats.
- **Checked tail.** The tokens after the loop's reserves were decoded by
  the compact reference decoder, which reads a codeword one bit at a time
  and costs about 900 instructions per token. A checked loop on the same
  tables decodes them. It stages no byte past the input, stores no byte
  past a match, and accepts a token only when all of its bits are staged.
  An unused index is an unused codeword once every codeword of the alphabet
  could have been read; before that it reports a truncated frame.
- **Short codewords.** Blocks whose longest literal/length codeword is at
  most nine bits took the `FastDecoder` path. They now take this decoder as
  well when there is no dictionary and the buffers do not overlap.
- **Header and table construction.** The dynamic header parser decodes its
  316 code lengths from a local bit reservoir for the buffered reader
  instead of calling back into the reader for each symbol. The Huffman
  table constructor reverses codewords with two byte lookups.

Commit `eb03c0afc` precedes it with a fix to the first increment: the loop
compared the output position with a limit computed by saturating
subtraction, so an output buffer shorter than its 32-byte reserve let the
loop start at offset zero. A stride run that stops after one literal, two
more literals and a match then fit in one iteration, and the match's
16-byte copy store wrote past the end of the buffer: a five-byte buffer for
six bytes of output decoded successfully instead of reporting
`OutputTooSmall`. The loop now starts only when the input and the output
both hold the full reserve. The guard test covers the case on the total-bit
path.

## Results

Three-child matrix on `c11a07df4`, probe
`838bfd15b1d7e9fe52c7b7b6d977a424821587f6b60aa1d463f73d8eed259047`,
against `3168fcde`:

| Matched cold API | `3168fcde` | This increment | Vort MiB/s |
| --- | ---: | ---: | ---: |
| Raw Deflate / libdeflate 1.26 | 82.57% | **87.62%** (CI 87.46%–87.76%) | 1,113.7 → 1,185.0 |
| Zstd / libzstd 1.6.0 | 79.11% | 79.02% | control |
| Brotli / libbrotli 1.2.0 | 82.12% | 82.02% | control |

| Deflate cold ratio | 64 KiB | 1 MiB | Full file |
| --- | ---: | ---: | ---: |
| `3168fcde` | 77.67% | 86.37% | 83.96% |
| This increment | **85.57%** | **90.19%** | **87.03%** |

Vort batch time, new/old, geometric mean over the 72 rows of each codec:

| Codec | Cold | Prepared |
| --- | ---: | ---: |
| Deflate | **0.9398** (0.7937–1.0123) | **0.9392** (0.8048–1.0066) |
| Zstd | 0.9974 (0.9679–1.0300) | 0.9957 (0.9621–1.0216) |
| Brotli | 0.9966 (0.9477–1.0206) | |

- The weakest Deflate row moves from `xml` 64 KiB L9 at 64.3% to `mr` 64 KiB
  L6 at **79.2%**. `xml` 64 KiB L9 gains the most, 64.3% → 81.3% (Vort time
  0.794x), followed by `xml` 64 KiB L6 at 0.816x. Both are match-dominated
  with 5- and 6-bit literal codewords, where the compact tail and the
  per-block table construction weighed most.
- `mozilla` 1 MiB reaches **122.1%** (L9) and **123.0%** (L6) of libdeflate.
- One Deflate row is slower in Vort time: `ooffice` full L9 at 1.0123, with
  its reference at 1.0100 in the same run. The next slowest are 0.9888x
  (`ooffice` 1 MiB L9) and 0.9834x (`mr` full L6).
- Reference times moved by −4.1% to +3.2% on single rows between the two
  runs and by −0.3% to +0.1% per codec.

Instruction counts from the probe builds agree with the timing: on `mr`
64 KiB L9 the decoder retires about 10% fewer instructions, on `mozilla`
1 MiB 8% fewer, and on a block with a 142-byte output 42% fewer.

## Validation

- The decoder's tests compare both loops on crafted blocks, every copy
  kind, subtable codes, the error contracts, and 320 encoded inputs across
  levels 1, 4, 6 and 9 with every smaller output size. They now include the
  blocks with codewords of at most nine bits. The unused-codeword case
  asserts `InvalidHuffmanCode` directly: the semantic loop's compact tail
  reports a truncated frame there because it cannot prove an unused
  codeword without reading the longest codeword of its alphabet.
- The Deflate suite in ReleaseSafe passes **885/887** from a temporary test
  root; the two failures are the CRC dispatch linkage tests that need the
  kernel objects (`test.log.gz`).
- `zig build run-fuzz-smoke` passes. Deep differential fuzzing passes for
  raw Deflate, zlib and gzip (`--seed=0x51deb10c`) and for all codecs
  (`--seed=0x5eed1234`): 14,680 valid wires round-trip and interoperate with
  the system references, 408,566 truncation cuts are classified alike by
  Vort and the references, and 466,014 mutations produce no output mismatch
  (`fuzz-*.log.gz`).
- The package validates offline: 360 rows, 1,080 children, 2,160 selected
  measured pairs and all paired-child RSS sidecars.
- The full gate on `edb7ebc30` failed one test: the buffered dynamic-header
  parser did not commit its reservoir on an error exit, so after a repeat
  overrun `parseDynamicLengths` left the reader at the start of the header.
  `9cae07bbe` fixes it with a test that compares both readers on every
  prefix of a header. The full gate on `7393a7336` passes: **426/426 steps, 6167/6169 tests, 2 skipped** (`zig build -j12 test check check-wasm -Doptimize=ReleaseSafe --summary all`, 10:04 to 12:45 on 2026-12-06; `full-gate.log.gz`). The log carries the two known `failed command` lines, from `source_reverse_wasm_gate.js` and from a nested `vort-tests --listen=-`; the Build Summary is authoritative.

## Artifacts and reproduction

`manifest.json.gz`, `probe.gz`, `raw-rows.tar.gz`, `summary.json`,
`matrix.csv.gz`, `matrix.log.gz`, `test.log.gz` and `fuzz-*.log.gz`
preserve the original bytes. `aggregate.json` is derived by `verify.py`;
`prepare.py` records the child count; `ab.py` is the interleaved A/B runner.
Offline validation from the measured revision's harness:

```sh
epoch=docs/performance/deflate/block-loop-split-20261206
(cd "$epoch" && sha256sum -c SHA256SUMS)
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$PWD/tools/decode" python3 "$epoch/verify.py" "$epoch"
```

Host and contract are those of the baseline: Intel i7-10700K, Linux
6.8.0-79-generic, children pinned to logical CPU 15, Zig 0.16.0 ReleaseFast,
`skylake+pku+sgx`, three fresh children per row with the least-delayed rule.
