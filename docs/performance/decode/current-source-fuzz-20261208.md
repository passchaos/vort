# Current-source codec differential fuzz, 2026-12-08

One default campaign, four deep campaigns and a Silesia real-file campaign
over the current source. Every run completes with zero output mismatches.

## Scope

- Source: `f7ba900`; the last code commit is `d087366` and every later
  commit is documentation, so the probe binary equals the current code.
- Probe: `tools/codec_differential_fuzz.zig`, Debug x86_64-linux-gnu build.
- References: zlib 1.2.11, zstd 1.4.8, and libbrotli decoder 16777225
  (system 1.0.9) for the synthetic and real-file lanes. The dictionary smoke
  uses the local RAW-capable libbrotli 1.2.0 build
  (`~/Work/brotli/build-vort`, decoder version 16785408).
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

## Real-file lane, Silesia

The reference-encoder real-file lane runs all twelve Silesia files through
64 KiB flush boundaries, then checks the complete wire, three flush-cut
checkpoints and the truncated tail through the Vort one-shot, exact-size and
incremental facades.

```sh
BIN=$(ls -t .zig-cache/o/*/vort-codec-differential-fuzz | head -1)
ARGS=(); for f in ~/Work/corpora/silesia-20261025/files/*; do ARGS+=("--real-file=$f"); done
"$BIN" "${ARGS[@]}" --real-limit=67108864 --real-flush-cuts
```

- Corpus: 12 files, 202.1 MiB source. Reference wires total 322.1 MiB:
  raw Deflate, zlib and gzip 65.1 MiB each, Zstd 65.9 MiB, Brotli 61.0 MiB.
- Reference encoders: libz level 6, window bits -15/15/31, memLevel 8,
  `Z_SYNC_FLUSH` per chunk; libzstd level 3, windowLog 17, checksum,
  unknown-size, `ZSTD_e_flush`; libbrotli q5, lgwin 16, lgblock 16,
  `BROTLI_OPERATION_FLUSH`.
- Complete wires: 60/60 (12 files x 5 codecs) pass Vort round-trip,
  exact-size and reference interop, with zero one-sided acceptances.
- Truncated tail: 24/24 schedules per codec (12 files x progressive and
  pledged), 19,014,804 incremental calls, zero failures.
- Flush-cut checkpoints: 72/72 schedules per codec (12 files x 3 checkpoints
  x 2 schedules), 28,792,008 incremental calls, zero failures. The reference
  decoder rejects every unfinished stream after its flush.
- Wide Brotli smoke (`--real-brotli-wide`): exit 0, one long-distance wire,
  1/1 external check, 2/2 schedules and 10,224 calls pass.

### Vort-encoder real-file lane

The reference-encoder lane above checks only reference-produced wires. The
new `--real-vort-encode` mode also encodes a bounded prefix with Vort and
runs the same one-shot, exact-size, reference and incremental contracts,
closing the encoder side of the real-file differential.

```sh
BIN=$(ls -t .zig-cache/o/*/vort-codec-differential-fuzz | head -1)
ARGS=(); for f in /tmp/vort-real-vort-20261208/*.bin; do ARGS+=("--real-file=$f"); done
"$BIN" "${ARGS[@]}" --real-limit=2097152 \
  --real-vort-encode --real-vort-limit=1048576
```

- 12 Silesia 1 MiB prefixes, 12 MiB source. Vort levels: raw Deflate, zlib
  and gzip 6; Zstd 3; Brotli 5. `--real-vort-limit` defaults to 1 MiB.
- 60/60 Vort wires pass Vort round-trip, exact-size and reference interop;
  the 60 reference-produced wires on the same prefixes also pass, so the
  classification reports 120/120 external checks.
- Incremental tail: 48/48 schedules per codec (12 files x 2 wire sources x 2
  schedules), 2,477,349 calls, zero failures.

## Raw-dictionary smoke, libbrotli 1.2.0

The system libbrotli 1.0.9 has no shared-dictionary API, so the smoke is run
against the local RAW-capable 1.2.0 build instead of the system library:

```sh
LD_LIBRARY_PATH=~/Work/brotli/build-vort \
  "$BIN" --real-dictionary-smoke
```

The built-in fixture is a 32 KiB raw dictionary plus a 196,941-byte input
with cross-chunk repeats and forced flushes. Exit 0, zero failures.

- Four wires (raw Deflate, zlib, Zstd, Brotli; gzip is excluded by the raw
  dictionary contract) pass Vort round-trip, exact-size and reference
  interop, 4/4 external checks.
- Tail schedules pass 2/2 per codec and flush-cut schedules 6/6 per codec.
- Fault matrix: a missing dictionary is rejected by all four decoders; a
  wrong dictionary is rejected by zlib and Zstd (required) and produces
  different output for raw Deflate and Brotli (allowed); no fault returns
  the original plaintext.
- Zstd dictionary rotation verifies two frames with different dictionary
  IDs; the reference decoder rejects both wrong-history variants.
- zlib dictionary admission verifies the bytewise and paused incremental
  schedules, including a wrong-ID request followed by resumption.

### Real-file dictionary lane, Silesia prefixes

Each Silesia input is paired with its own 32 KiB prefix as the raw
dictionary, so the dictionary is load-bearing rather than incidental. Eight
inputs are capped at 8 MiB; `xml`, `ooffice`, `reymont` and `sao` are used
whole. Total source is 88.2 MiB.

```sh
head -c 32768 "$input" > /tmp/dict.bin
LD_LIBRARY_PATH=~/Work/brotli/build-vort \
  "$BIN" --real-file="$input" --real-dictionary=/tmp/dict.bin \
  --real-limit=16777216
```

- 48/48 wires (12 files x raw Deflate, zlib, Zstd, Brotli) pass Vort
  round-trip, exact-size and reference interop.
- Truncated tail: 96/96 schedules (12 files x 2 schedules x 4 codecs),
  7,445,706 calls, zero failures.
- Flush-cut checkpoints: 288/288 schedules (12 files x 3 checkpoints x 2
  schedules x 4 codecs), 11,232,508 calls, zero failures.
- 96 fault checks (4 codecs x missing/wrong per file): a missing dictionary
  is rejected by all four decoders; a wrong dictionary is rejected by zlib
  and Zstd and produces different output for raw Deflate and Brotli; no
  fault returns the original plaintext.
- 12/12 zlib dictionary-admission receipts pass.
- `--real-limit` must be larger than the input: a file exactly at the limit
  makes `readFileAlloc` return `StreamTooLong`.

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
- `/tmp/vort-fuzz-real-silesia-20261208.log`: Silesia real-file campaign,
  per-file wire hashes, flush checkpoints and final counts.
- `/tmp/vort-fuzz-vort-real-silesia-20261208.log`: Vort-encoder real-file
  lane over 12 Silesia 1 MiB prefixes.
- `/tmp/vort-fuzz-vort-real-smoke-20261208.log`: README smoke for the new
  `--real-vort-encode` mode.
- `/tmp/vort-fuzz-br-wide-20261208.log`: wide Brotli smoke.
- `/tmp/vort-fuzz-real-dict-20261208.log`: raw-dictionary smoke against
  libbrotli 1.2.0, including the fault matrix, zlib admission schedules and
  Zstd rotation receipts.
- `/tmp/vort-fuzz-real-dict-xml-20261208.log` and
  `/tmp/vort-real-dict-20261208/<file>.log`: per-file real-dictionary lane
  over the twelve Silesia inputs.

## What this establishes

The cumulative decoder changes validated by this campaign (the legacy Zstd
window enforcement `332d09b`, `cf0631c`, `d8bf53d` and `d07ee8d`, and the
Brotli packed-tree index rejection `50771aa`) introduce no output mismatch
on these seeds. One-sided acceptances stay in the documented protocol
classes; no reference-only acceptance of a valid Vort wire was observed.

The real-file lane extends the same source to 202.1 MiB of Silesia input
with 64 KiB flush boundaries: every complete wire round-trips, matches the
exact-size contract and interoperates with the reference decoder, and
47,806,812 incremental calls over the tail and flush-cut schedules pass with
zero failures. The raw-dictionary smoke against libbrotli 1.2.0 confirms the
shared-dictionary contract for raw Deflate, zlib, Zstd and Brotli, including
the missing/wrong dictionary matrix, zlib admission and Zstd rotation. The
real-file dictionary lane repeats the contract on 88.2 MiB of Silesia input
with a load-bearing 32 KiB prefix per file: 48/48 wires, 96/96 tail
schedules, 288/288 flush-cut schedules, 96/96 fault checks and 12/12 zlib
admission receipts pass. The new Vort-encoder real-file lane validates
Vort-produced wires on 12 MiB of real input: 60/60 wires pass round-trip,
exact-size and reference interop, and 2,477,349 incremental calls pass with
zero failures. This is a functional-validation increment, not a performance
claim.
