# Deflate, Zstd and Brotli functionality review

The review started from `9488ccb16daa0ba4a24260546137092e8af0e527` with
Zig 0.16.0. It covers the public stream and source APIs, reference wire
compatibility, dictionary selection, resource admission and publication
after failures. The earlier repository-wide `test check check-wasm` run
started at `bd6e57c` and completed 539 steps with 6,459 tests passed and two
skipped. The current review uses the scoped gates below.

## Verified coverage

| Family | Gates and coverage | Upstream |
| --- | --- | --- |
| Deflate | 189 tests across dynamic Huffman admission, wide offsets, Source block pauses, in-stream dictionaries, wrapper detection, verified member publication and checkpoints. Incremental fuzz smoke passed. | zlib 1.2.11 and zlib-ng 1.3.2 passed the raw and wrapped Source and stream dictionary differentials. |
| Zstd | 224 tests in the Source reverse, admission, quota and skippable observer groups. The range fix then passed 226 native and x86 tests, executed WASI and range and dictionary CLI checks. | libzstd 1.6.0 passed Source sink and full-dictionary differentials, including four rotation frames, 12 reference boundaries and two source budget replays. |
| Brotli | 515 native and x86 tests passed with WASI prefix, Source, length pledge and metadata checks. The smoke counter fix passed all 50 seeds. The dictionary parser and builder run passed 28 tests. | libbrotli 1.2.0 passed Source encode and decode, RAW compound dictionaries and 16 prefix fixtures in 32 native and x86 executions. An experimental build passed 22 serialized and four ordered attachment cases. |

Reproduction entry points include `check-deflate-dynamic-admission`,
`test-deflate-wide-decode`, `test-deflate-auto-source-verified`,
`run-deflate-wrapped-source-decode-diff` and
`run-deflate-stream-dictionary-diff` for Deflate. Use
`-Dzlib-ng-root=../zlib-ng` with a compat build for the second reference.
`check-zstd-source-reverse`, `run-zstd-source-sink-diff`,
`run-zstd-full-dictionary-diff` and `test-zstd-seekable-range-cli` cover the
Zstd rows. For Brotli use `test-br-prefix-decode` and its `-x86` and `-wasm`
variants, `run-br-incremental-fuzz-smoke`, `run-br-prefix-decode-diff`,
`run-br-source-decode-diff`, `run-br-encoder-take-output-diff` and
`run-br-compound-dictionary-diff`.

## Reproducible differences closed in this review

- The serialized Brotli dictionary parser and builder require the final
  stringlet's length field to be zero. The 17-byte fixture with a one-byte
  NUL stringlet and no separate terminator is refused. The corresponding
  18-byte fixture with a terminator is accepted by Vort and by the
  experimental parser from libbrotli `558fc647`. The builder rejection
  preserves the caller's output. [Parser and builder contract](../formats/brotli-serialized-dictionary.md)
- The Brotli smoke driver now checks bytes accepted at each step and the
  completed member size separately. The first failing seed, index 15,
  accepted 14 bytes and returned one as lookahead. The committed member
  was 13 bytes. The corrected smoke run classified 23 accepted, 14 rejected
  and 13 incomplete seeds. [Accounting checks](../../src/br/incremental/fuzz_driver.zig)
- Source seekable range decoding now admits supported v0.1 through v0.7
  frames, sizes their caller workspace and verifies each selected frame
  before publishing its intersection. Upstream contrib with legacy support
  verified mixed archives for v0.5, v0.6 and v0.7. The Vort CLI matched four
  ranges per archive, including both boundaries and the full plaintext.
  [Source seekable contracts](../formats/zstd-source-seekable.md)

## Remaining recovery work

- Deflate incremental recovery can scan to a full-flush marker in a damaged
  payload. The callback Source facade has no entry for that recovery. In a
  gzip fixture, zlib-ng 1.3.2 reports a data error at offset 11, synchronizes
  at 49, and completes at 78 with `RECOVERABLE SUFFIX!`. This is a
  Source recovery item. [Incremental full-flush recovery](../formats/deflate-wide-decode.md#recover-at-a-full-flush-point)
- Zstd Source can retry header admission. A frame with no content-size field
  can reach an output cap inside its body after publishing an early block.
  A two-Raw-block fixture reproduces this at a 3-byte cap with a 9-byte
  decoded frame. Resuming at the blocked block would avoid replaying
  delivered output. [Source checkpoint and output semantics](../formats/zstd-source-output.md#resume-writes-within-a-frame)

The [three-codec decode matrix](decode/current-baseline-20261212/README.md)
and [callback baseline](decode/zstd-source-sink-20261212/README.md) describe
their own measured revisions. The functionality checks above contain no
new timing measurements.
