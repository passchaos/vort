# Zstd four-stream Huffman refill budget

The variable five-to-seven-symbol batch projects 24.41% fewer refill
loads on the SAO wire. End-to-end SAO throughput against the inline
comparator is 0.976706x cold and 0.983534x prepared. X-ray improves to
1.040895x, while the four-target GM is **0.990715x** with conditional
95% interval **[0.989661, 0.994648]**. The candidate remains experimental.

## Loaded bits in the original five-symbol batches

The census replays the original [SAO and X-ray Huffman traces](../zstd-huffman-word-pmu-20261216/README.md)
against their exact frozen wires. An independent canonical prefix walk
validates the regenerated symbol counts and every stream's end marker.
The stock schedule then reproduces the recorded bulk input bits, output
positions and batch counts for all 307 blocks.

If `s` is the sentinel shift, the already loaded word has `63 - s`
real bits ahead of that sentinel. With a complete canonical lookup, a
lane can decode a symbol without another word load when this budget is
at least the tree width. Short-code entries repeat across all unused
suffixes. A quartet can append a symbol only when all four lanes have
space and satisfy the bound. The first group still needs seven bytes
before each loaded word to permit a bounded reload.

| Frozen case | Width | Blocks | Original quartets | Can append one | Can append two with one initial proof | Quartets capped at seven |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| SAO full L3 | 9 | 228 | 200,630 | 100% | 43.42% | 151,229 |
| SAO full L3 | 10 | 76 | 21,286 | 100% | 17.67% | 16,403 |
| SAO full L3 | 11 | 2 | 501 | 100% | 5.39% | 394 |
| X-ray 64 KiB L3 | 10 | 1 | 2,851 | 100% | 80.88% | 2,045 |

The first two availability columns describe stock batch boundaries. The
cap column resimulates the whole stream with two consecutive proofs and
updated offsets after every group. Width 11 stays on the stock path in
the tested implementation. On SAO the tested schedule projects
**889,668 to 672,532** bulk word loads, **24.41% fewer**. On X-ray it projects
**11,404 to 8,180**, **28.27% fewer**. No stock lane has a zero-byte retreat.
SAO stock reads 7,117,344 bytes in bulk refills while moving back only
4,276,346 bytes. The 2,840,998 reread bytes reflect overlapping stream
windows, separate from the cache and throughput measurements.

## Executed private-staging trial

The experimental schedule emits five symbols unconditionally and up to
two more at widths 9 and 10. It keeps the same 64-bit reservoir, complete
lookup and tail validator. It accepts only literal scratch owned by the
sequence executor. A failed literal decode discards the scratch before
sequence execution. APIs that decode into public output and the Source
resident handler use the stock loop. X2 selection happens before the
new X1 branch.

The two focused ReleaseSafe commands pass 13/13 each, including guarded
buffer, marker, truncation and reference-decode comparisons. The
ReleaseFast probe builds with 11/11 steps and passes 144 frozen public
conditions with exact bytes, length, input preservation and guards.
GDB counts the actual new function on the measured image. SAO cold
and prepared each enter 304 times per decode. X-ray, NCI and XML enter
once per decode, while Dickens has zero entries. The first routing parser
expected one-line JSON. The final replay recovers the original cold
receipt and uses the complete multiline JSON reports.

The original 2,919-byte reservoir function is byte-identical in both
images at their respective addresses. The 1,777-byte specialization
adds a separate loop. The `inline` comparator's five-symbol loop spans
`[0x12b2f40, 0x12b3245)` and has 180 instructions and 5 conditional
branches. The new loop spans `[0x12b3580, 0x12b39a8)` and has 262
instructions and 15 conditional branches. Four input offsets retain
their individual bounds in each loop. The additional two tests lower
to five conditional jumps each. These counts describe static code.

## Matched end-to-end results

| Frozen condition | Staged / production | Inline / production | Staged / inline | Staged / libzstd |
| --- | ---: | ---: | ---: | ---: |
| SAO full L3 cold | 1.141314 | 1.168533 | 0.976706 | 0.743876 |
| SAO full L3 prepared | 1.143710 | 1.162858 | 0.983534 | 0.746936 |
| Dickens 1 MiB L3 prepared | 1.008172 | 1.007269 | 1.000897 | 0.867083 |
| Mozilla full L3 prepared | 1.013861 | 1.011873 | 1.001964 | 0.800867 |
| NCI 64 KiB L19 cold | 1.042311 | 1.002063 | 1.040165 | 0.658451 |
| X-ray 64 KiB L3 prepared | 1.032592 | 0.992023 | 1.040895 | 0.916040 |
| XML 64 KiB L19 cold | 0.989187 | 0.978202 | 1.011230 | 0.779639 |

The nine windows contain 486 children and two rejected SMT windows.
Each window runs all six role permutations with three fresh children
per role. Each child runs two warmups and six measured native/reference
pairs. Minimum combined time selects the child per role and permutation.
The first window with at most 1% sibling activity qualifies on CPU
order 11, 2, 13, 4, 6. The 2,000-resample interval conditions on those
windows and draws.

Staged/production reaches 1.074753x target GM with conditional interval
[1.073116, 1.078196]. Both SAO rows miss 1.20x against production. The
full-library gate and full144 throughput confirmation follow a qualified
screen. This experiment ends after the seven-row screen and diagnostics.

The separate opening-thread PMU pass qualifies two cores per condition.
Its eight windows include two SMT rejections. All selected event groups
have equal enabled and running time. The comparisons are per output byte,
against the inline build.

| Condition | Instructions | Retired branches | Cycles |
| --- | ---: | ---: | ---: |
| SAO cold | +1.66% | +10.24–10.25% | +0.53–2.19% |
| SAO prepared | +1.66% | +10.24–10.25% | +2.15–2.99% |
| X-ray prepared | +2.64% | +30.48–30.49% | −4.02% to −4.01% |

The X-ray cycle reduction corroborates its wall-throughput gain. These
are whole decode-batch observations. They leave the cycle cost of
individual reloads and branches unresolved.

## Fixed 16-byte window feasibility

A separate model uses a 16-byte window with a sentinel and at most seven
bits of padding. A fixed 13-symbol group at width 9 and a 12-symbol
group at width 10 consume at most 120 real bits. A 15-byte left guard
permits a safe retreat at the next load. On the original SAO width-9/10
streams this schedule requires 342,900 16-byte refills covering
5,486,400 bytes, compared with 887,664 stock 8-byte refills covering
7,101,312 bytes. X-ray projects 4,744 16-byte refills and 75,904 bytes.
The model leaves bit extraction across the middle of the window,
register allocation and throughput untested. The design would use
fixed-size batches and omit per-symbol extension tests.

## Identity and offline replay

Exact production, inline and staged ELFs, default-ASM libzstd 1.6.0,
complete fixture and lifecycle identities, source before/after, build
receipts, timing reports and debugger output are sealed together.
The staged image SHA256 is
`e975bfa748766742ea41504945fd1ed59a943d7d5d4b1feeab0fd43dc20ebd4f`.
Builds use Zig 0.16.0 ReleaseFast, x86_64-linux-gnu skylake+pku+sgx,
one codec thread and i7-10700K. Replay uses the sealed code-length
witness rather than requiring the original corpus payloads. A live
walk can independently recreate that witness from the original paths.

```sh
sha256sum -c SHA256SUMS
tmp=$(mktemp -d)
tar -xf raw.tar.xz -C "$tmp"
taskset -c 0 python3 -B "$tmp/verify.py"
# With the frozen wire files available at the recorded paths:
taskset -c 0 python3 -B "$tmp/cap_seven.py" verify-wire
```
