# Constant-time Wide FSE width certificates from parsed counts

The bound using the final active symbol and the table accuracy log
admits the same **272 Wide blocks and 1,971,206 physically eligible
nonterminal sequences** as the expanded-table scan on the frozen
corpus. It admits all **109 SAO full L3 Wide blocks**, with a combined
bound of **45–51 bits** against the exact 42–51-bit maxima. X-ray's
bound is 51 bits and its ML table has one extra bit, so the zero-ML
specialization declines.

| Scope | Observed Wide blocks | Scan and constant-time eligible blocks | Eligible nonterminal sequences |
| --- | ---: | ---: | ---: |
| All 72 Silesia wires | 786 | 272 | 1,971,206 |
| SAO full L3 | 109 | 109 | 232,628 |
| X-ray 64 KiB L3 | 1 | 0 | 0 |

## Derivation

For an active FSE symbol with normalized probability `p` in a
`2^L` table, its transition counter ranges from `p` to `2p - 1`.
Its maximum transition width is `L - floor(log2(p))`. Zstd's
low-probability symbol has `p = 1` and one entry. Summing the exact
per-table maxima of transition width plus extra width reproduces
the existing block scan. The
[December 15 exact-bound trial](../zstd-fse-block-bound-20261215/README.md)
calculates that value during a normalized-count scan.

The parser's returned count span ends at an active symbol.
Completing the probability sum requires an active value, and missing
symbols leave that sum unchanged. With the monotone LL, OF and ML
extra-bit tables, the last symbol in the span has maximum extra
width. The per-table conservative certificate adds this width to
the accuracy log. Checking three such values replaces the expanded
entry scan. A zero maximum ML width proves the property of the
whole active table. The native prototype can carry the maximum
extra width from successful parsing through cached active tables
while the existing fresh-table provenance gate controls admission.

## Independent verification

The verifier reads and hashes each of the 72 restored frozen wires.
It walks standard frames, skips the literal payloads and parses
the LL, OF and ML descriptions. It accounts for Repeat tables
and the three initial FSE states. It checks the exact formula by
enumerating each symbol's possible transition counters for all
20,095 parsed compressed tables. It binds all 786 Wide observations
uniquely by literal count, sequence count, initial remaining bits,
fresh-table provenance and active table size. The exact widths and
maximum ML extra widths match both lifecycle censuses. Each bound
record retains the matched normalized-count descriptions.

The result establishes admission coverage. A timed comparison
will measure the parser metadata and constant-time dispatch cost.
Replay reads the byte-verified corpus from the paths in
`native-frozen.json`. The
[earlier restoration receipt and recipe](../zstd-sao-composition-20261216/README.md)
explain how to reconstruct those files.

```sh
sha256sum -c SHA256SUMS
scratch=$(mktemp -d /tmp/vort-normalized-width-replay.XXXXXXXX)
tar -C "$scratch" -xf raw.tar.xz
(cd "$scratch" && sha256sum -c SHA256SUMS)
cd "$scratch"
taskset -c 0 python3 -B verify_widths.py native-frozen.json census.json zstd.zig result.json --replay
```
