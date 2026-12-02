# Deflate default-path repair, 2026-12-02

Status: unadopted source repair of the [a65 default admission
repair](default-admission-repair-20261128.md). Focused Native/actual WASI
gates and the whole-library ReleaseSafe gate pass. The original 54-row
default-stream diagnostic now clears its 0.98 point floor on every row.
This is part of the three-codec functionality/performance goal, not a claim
of competitor parity or industry leadership.

## Source changes

The a65 repair kept direct caller output and removed the raw alias re-check,
but every one-byte drain still re-entered raw admission. On gzip Fixed
structured 4 KiB with output quantum 1 that cost 0.664x. This repair separates
the hot drain from production and moves the default untracked resource shell
off the managed ledger path:

- Wrappers drain their own pending list first. Only when it is exhausted with
  room to spare does an out-of-line `produce` loop publish the header, step
  raw, batch, or write the footer. The hot `step` body no longer carries the
  4 KiB scratch frame or the production loop's register pressure.
- When the caller's window is smaller than raw's pending suffix, one bounded
  raw step copies that suffix through stack storage into the wrapper's list.
  The list reserves capacity before raw runs, so the transfer is infallible
  after raw output. One raw admission now serves up to 4096 one-byte drains,
  matching the d5 baseline's amortization without its fallible append.
  A window that can take the whole suffix still receives raw output directly.
- Batched bytes are counted by the ordinary drain, never at transfer. The
  earlier version that advanced wrapper counters at transfer time reported
  output the caller had not received; the failure-progress gate caught it.
- `Owner.untracked` and `wrapper_resources.defaultUntracked` let a default
  step record only its caller and the null policy. No profile validation,
  retained-capacity scan, ledger bind or policy resolution runs per drain.
  The four policy reads combine into one branch.
- `build/codec_encode_plans.zig` is split into `deflate_stream_resources.zig`
  and `zstd_huffman_fallback.zig` over a shared `codec_test_gate.zig`, so the
  Deflate increment commits independently of the Zstd fallback prototype.

The failure-progress oracle now accepts every raw byte as either delivered
past the header or retained in the wrapper's own pending list. The former
"delivered immediately" assertion encoded direct output as a contract; the
conservation it protected (no lost raw byte) is unchanged.

## Validation

Focused Native and actual WASI gates pass **65/65 steps, 246/246 tests**:
stream resources 17/17, encoder borrows across Deflate/Deflate64/Brotli/Zstd,
encoder lifecycle, wide encode and dynamic admission. The whole-library
ReleaseSafe `test check check-wasm` gate completed with actual exit 0:
**420/420 steps succeeded; 6109/6111 tests passed (two skipped)**, with
`run test vort-tests` at 5934 pass / 2 skip. Its log is retained at
`/tmp/vort-goal-20261202/whole-v10.log`; the 420th step is the split
Zstd fallback compile target, which still compiles the unadopted prototype.

## Default-path diagnostic

The frozen d5d9d8aa length-check probe and the original 54 rows ran with
ReleaseFast, `skylake+pku+sgx`, CPU 2 affinity, one codec thread and 100
complete owning stream lifecycles per child. Three paired rounds gave
**108 pairs / 216 children**, GM **1.163x**. Three rows showed one slow
outlier child each; eight paired rounds on those rows gave:

| Row | 3-pair GM | 8-pair GM | 8-pair min |
| --- | ---: | ---: | ---: |
| raw Fixed, empty, output1 | 0.958 | 1.099 | 1.076 |
| gzip Fixed, empty, output1 | 0.953 | 1.029 | 0.992 |
| gzip Fixed, structured 4 KiB, output17 | 0.973 | 1.070 | 1.034 |

The original weak structured output1 rows, all above the floor:

| Default row | a65 | This repair |
| --- | ---: | ---: |
| gzip Fixed, structured 4 KiB, output1 | 0.664 | 1.038 |
| zlib Fixed, structured 4 KiB, output1 | 0.714 | 1.048 |
| raw Fixed, structured 4 KiB, output1 | 0.896 | 1.010 |
| gzip Best, structured 4 KiB, output1 | 0.739 | 1.011 |
| zlib Best, structured 4 KiB, output1 | 0.847 | 1.007 |
| raw Best, structured 4 KiB, output1 | 0.902 | 1.014 |

Opaque 4 KiB rows measure 1.37-1.45x. That margin is an allocator artifact of
the probe, not an encoder win: the baseline's repeated `appendSlice` growth
hits a slower GPA path after the probe's provenance capture, while the
reserved-capacity batch allocates once. The micro probe with a warm allocator
shows 1.00x on the same rows. No throughput claim is made from opaque rows.

## Residual cost and measurement limits

`perf stat` on gzip Fixed structured output1 (2.7 M steps) counts about
**+61 instructions per step** over d5: the inlined default admission, the
inlined `snapshot().flushing` barrier and the larger `validateInput` frame.
Cycle counts vary by 3-4% between rebuilds of identical source, so the
remaining 2-3% cannot be resolved below the code-layout noise floor with this
host. The diagnostic clears the floor; the predeclared six-round formal
controls with confidence intervals remain required before adoption.

## Gates

```sh
zig build -j2 test-deflate-stream-resources -Doptimize=ReleaseSafe
zig build -j2 test-deflate-stream-resources-wasm -Doptimize=ReleaseSafe
zig build -j2 test check check-wasm -Doptimize=ReleaseSafe
```
