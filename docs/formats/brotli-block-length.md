# Brotli one-shot meta-block length

`PlannedEncodeOptions.block_len` selects the one-shot planned encoder's
meta-block target. Zero keeps the quality/level default: 16 KiB for q0,
32 KiB for q6/q7/q11, and 64 KiB otherwise. The chunked
`PlannedStreamChunksOptions.block_len` already exposed the same control.

## Semantics

- A non-zero value must be at least 16 KiB. Non-HQ encoding is limited to
  64 KiB; HQ may select up to its own 16 MiB target.
- The one-shot and reusable APIs honor the explicit target at every quality.
  Ordinary q4–q11 inputs that exceed the target use the same bounded
  meta-block core as the chunked and incremental entry points. Inputs that
  fit the target use the single-meta-block quality search. Legacy levels
  with a nonzero target use the chunked core.
- Adaptive command, literal and distance splits and the distance-parameter
  override apply within each ordinary planned meta-block. Those fields
  can also be set on `PlannedStreamChunksOptions`.
- Ratio and q7–q11 can set `extended_dictionary_probes` to cap the literal
  positions examined for RFC static-dictionary matches. With an explicit
  target that routes to the ordinary chunked core, the budget applies
  separately to eligible blocks of 257–4096 bytes, such as a short final
  block. Other one-shot routes require an input of at most 4096 bytes for
  a nonzero budget.
- q10 and q11 apply their command-state search limits to each explicit
  block. Whole-encoder memory limits cover the full operation, including
  history and retained scratch across blocks.
- q0/q1 matching remains fragment-local. A larger fragment lets the fixed-hash
  parser see more of the input, at the cost of fragment latency and a less
  homogeneous one-pass entropy model.
- Defaults and existing wires are unchanged when `block_len` is zero.
- The CLI exposes `--block-len=BYTES` for `encode-br-file`,
  `encode-br-stream-file` and `encode-br-hex`; the HQ-specific
  `--hq-block-len` remains separate.

## Measured trade-off

On the twelve Silesia 64 KiB/1 MiB prefixes at q0, a 64 KiB target versus the
16 KiB default gives a `0.9710` size geometric mean, but the effect is
content-dependent: `osdb` falls to `0.753...0.755`, `nci.64k` to `0.877`,
`xml.64k` to `0.913` and `x-ray` to `0.920...0.951`, while `dickens` grows
`1.086...1.120`, `webster` `1.067...1.103` and `samba.64k` `1.108`. The
64 KiB target is therefore opt-in, not a default change. A 32 KiB target is
worse overall (`1.0180` geometric mean).

## Validation

Tests cover the 16 KiB lower bound, the non-HQ 64 KiB upper bound, a 64 KiB q0
wire that differs from the default, decode of both wires, and a legacy
fast-level 64 KiB target that routes through the chunked core and stays
within its bound. The explicit quality tests check decoded block boundaries,
matching wire bytes across encoder entry points, search controls and memory
limits. A 16,709-byte input with a 16 KiB target exercises a 325-byte tail
in ratio and q7, with byte parity across one-shot, reusable, chunked and
incremental encoding. At ratio level, a 64-probe budget produces static
dictionary copies in the tail and shrinks the wire compared with the default.

libbrotli treats `BROTLI_PARAM_LGBLOCK` as an input block size and clamps it
for the general quality encoder. The interoperability test flushes libbrotli
at matching plaintext positions and checks both decoders.
[libbrotli block selection](https://github.com/google/brotli/blob/558fc647cdaf391228d614ca85f711e02e4e583b/c/enc/quality.h#L75)

The libbrotli 1.2.0 comparison uses a 33,595-byte fixture. Vort q5 with a
16,384-byte target and q8 with a 16,641-byte target each produce three
data meta-blocks and match the equivalent chunked Vort stream byte for
byte. Both implementations decode both fixtures to the original bytes.
For the 16,709-byte dictionary fixture, libbrotli 1.2.0 decodes the
83-byte ratio and 82-byte q7 Vort streams. Vort also decodes the 70-byte
libbrotli q7 stream produced with `lgwin=16`, `lgblock=16` and a flush at
16 KiB.

```sh
zig build -j2 test-br-quality-block-length test-br-quality-block-length-wasm
zig build -j2 run-br-quality-block-length-diff
```
