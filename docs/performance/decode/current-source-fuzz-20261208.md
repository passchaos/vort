# Current-source codec differential fuzz, 2026-12-08

One default campaign and four deep campaigns over the current source. Every
run completes with zero output mismatches.

## Scope

- Source: `f7ba900`; the last code commit is `d087366` and every later
  commit is documentation, so the probe binary equals the current code.
- Probe: `tools/codec_differential_fuzz.zig`, Debug x86_64-linux-gnu build.
- References: zlib 1.2.11, zstd 1.4.8, libbrotli decoder 16777225.
- Default campaign: the built-in seed `0x766f72742d667a7a`
  (`8534165662193842810`), built-in 8 KiB size bound.
- Deep campaigns: `--deep --max-size=65536` with seeds `0x5eed20261208`,
  `0x1111111111111111`, `0x2222222222222222` and `0x3333333333333333`:

```sh
BIN=$(ls -t .zig-cache/o/*/vort-codec-differential-fuzz | head -1)
"$BIN" --deep --seed=0x1111111111111111 --max-size=65536
```

## Results

| Run | Seed | Wires | Truncation cuts | Mutations | External valid checks | One-sided | Output mismatches |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Default | `0x766f72742d667a7a` | 3,768 | 94,858 | 138,080 | 3,768 / 3,768 | 3,805 | **0** |
| Deep | `0x5eed20261208` | 14,686 | 408,311 | 499,536 | 13,830 / 13,830 | 12,125 | **0** |
| Deep | `0x1111111111111111` | 14,682 | 407,087 | 499,677 | 13,826 / 13,826 | 12,242 | **0** |
| Deep | `0x2222222222222222` | 14,681 | 406,209 | 497,904 | 13,825 / 13,825 | 12,165 | **0** |
| Deep | `0x3333333333333333` | 14,685 | 405,516 | 498,676 | 13,829 / 13,829 | 12,287 | **0** |
| Deep total | | 58,734 | 1,627,123 | 1,995,793 | 55,310 / 55,310 | 48,819 | **0** |

Every wire also round-trips, matches the requested exact size and decodes
with the reference decoder, except the 856 Vort-only contract wires per deep
seed (312 magicless Zstd plus 544 Brotli shared-dictionary wires) that have
no reference decoder by design.

## Counter scope

- Truncation cuts are prefixes of valid wires. One-sided acceptance is
  allowed where the reference route has a stricter framing contract; the
  zlib single-stream route requires `Z_STREAM_END` but not `avail_in == 0`,
  and the consumed/remaining observations never change that verdict.
- Mutations are xor, bitflip, overwrite, double-overwrite, insert and
  delete. When both decoders accept, outputs must match byte for byte and a
  mismatch aborts the process.
- One-sided divergence is a protocol observation, not proof of an
  incompatible valid wire. Shared-dictionary Brotli can legitimately change
  copy boundaries under corruption; magicless Zstd keeps a strict length
  check and counts content changes only.
- The harness aborts on the first hard mismatch, so a run that reaches its
  final statistics line passed.

## Raw evidence

- `/tmp/vort-codec-fuzz-20261208.log`: default campaign, full classification
  JSON.
- `/tmp/vort-codec-fuzz-deep-1.log`: seed `0x5eed20261208`, full
  classification JSON.
- The other three deep seeds are recorded as their summary lines; the
  counters above are copied from those lines.

## What this establishes

The cumulative decoder changes validated by this campaign (the legacy Zstd
window enforcement `332d09b`, `cf0631c`, `d8bf53d` and `d07ee8d`, and the
Brotli packed-tree index rejection `50771aa`) introduce no output mismatch
on these seeds. One-sided acceptances stay in the documented protocol
classes; no reference-only acceptance of a valid Vort wire was observed.
