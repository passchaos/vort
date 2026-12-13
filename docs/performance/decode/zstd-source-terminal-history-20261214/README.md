# Zstd terminal sequence outside the fused history loops

The `9b286ba` candidate keeps the regular history
sequence loops advancing all three FSE states. The
terminal sequence moves to an out-of-line function
that checks exact reverse-stream end and finishes
the literal tail. Both contiguous-literal and dual-page
history execution use this layout. The base is the
[`e6b0291` combined decoder](../zstd-source-combined-main-20261214/README.md).

The matched buffered-history screen uses six full-file
Silesia L3/L19 wires, 64 KiB input and output caps,
and warmed decoders with two extra history blocks.
One i7-10700K thread runs on CPU 2. Both probes use
Zig 0.16.0 ReleaseFast for `skylake+pku+sgx` and
pinned libzstd 1.6.0. Four AB and four BA outer
pairs per wire verify exact bytes, guards, progress
and retained workspace capacity.

The six-wire geometric mean rises from 597.26 to
613.98 MiB/s, or 1.02800x [1.02492, 1.03123],
and reaches 79.18% of libzstd. The mean increase is
2.80% and its interval includes the 3% adoption mark.

| Full-file wire | Candidate / baseline, paired 95% interval | Candidate / libzstd |
| --- | ---: | ---: |
| `x-ray` L3 | 1.02741x [1.01641, 1.03768] | 92.44% |
| `x-ray` L19 | 1.03914x [1.02895, 1.04957] | 86.53% |
| `sao` L3 | 1.00845x [1.00422, 1.01311] | 72.01% |
| `sao` L19 | 1.02852x [1.02061, 1.03610] | 79.65% |
| `ooffice` L3 | 1.02772x [1.02142, 1.03432] | 72.43% |
| `ooffice` L19 | 1.03705x [1.03174, 1.04253] | 74.16% |

The two history-loop symbols shrink from 2,603 and
2,424 to 2,438 and 2,358 bytes. Their separate terminal
functions occupy 973 and 1,058 bytes. Another fused
instantiation grows from 3,110 to 3,189 bytes.
The raw archive retains the symbol table and build
identities.

## Independent confirmation

CPU 5 runs the same six cases with the same binaries
and four AB and four BA outer pairs per wire. The
geometric mean rises from 593.75 to 612.56 MiB/s,
or 1.03168x [1.02754, 1.03568]. All six wires improve.
The candidate reaches 79.41% of libzstd. `x-ray` L3
reaches 92.11% and gains 2.93% over the combined
baseline. The two screen point estimates bracket the
3% target.
[Independent measurements](confirmation/aggregate.json)

The native Debug Source gate passes 131/131 tests.
The new cases check a single-sequence exact bitstream,
callback error priority on fallback, and an extra byte
before the reverse sequence stream in the dual-page
path. The surplus is rejected before output publication
in both linear and wrapping history. The ReleaseFast
probe build completes. [Paired results](aggregate.json)

## Full-file matrices

The full-file matrices compare the same two builds and
frozen wires. CPU 7 runs buffered history and CPU 6 runs
resident history. The latter has four linear and 20
wrapping conditions. Both sides use warmed workspaces,
64 KiB I/O caps and identical input.

| History lifecycle | Cases | Baseline MiB/s | Trial MiB/s | Trial / baseline, paired 95% interval | Trial / libzstd |
| --- | ---: | ---: | ---: | ---: | ---: |
| Buffered callback input | 24 | 867.23 | 894.24 | 1.03115x [1.02657, 1.03570] | 79.79% |
| Resident input | 24 | 874.24 | 895.23 | 1.02401x [1.01876, 1.02935] | 78.49% |

All buffered point estimates clear 0.98x. Two resident
wrapping estimates need independent retiming. The
`dickens` L3 row is 0.96931x [0.93223, 1.00337], with
its co-timed libzstd at 0.97180x. The `mozilla` L19 row
is 0.97764x [0.94908, 1.02815], with libzstd at 0.94221x.
The two resident retimes clear 0.98x. Seven buffered
staged rows remain below 0.98x after the independent
campaign. [Complete paired results](full/aggregate.json)
· [Cross-lifecycle controls](controls/README.md)

```sh
epoch=docs/performance/decode/zstd-source-terminal-history-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
(cd "$epoch/confirmation" && sha256sum -c SHA256SUMS)
repeat=$(mktemp -d)
tar -xJf "$epoch/confirmation/raw.tar.xz" -C "$repeat"
bash "$repeat/replay.sh"
cmp "$repeat/aggregate.json" "$epoch/confirmation/aggregate.json"
(cd "$epoch/full" && sha256sum -c SHA256SUMS)
full=$(mktemp -d)
tar -xJf "$epoch/full/raw.tar.xz" -C "$full"
bash "$full/replay.sh"
cmp "$full/aggregate.json" "$epoch/full/aggregate.json"
```
