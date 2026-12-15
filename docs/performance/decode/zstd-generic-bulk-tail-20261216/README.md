# Zstd Generic FSE bulk body and checked tail

The Generic candidate gains **15.09% on SAO cold** and **14.65% on SAO
prepared** against the same-revision production probe. In the same windows
it gains **3.68% and 5.18%** over the earlier grouped Generic prototype.
The four-target geomean is **1.070261x** with a conditional 95% interval of
**[1.068132, 1.073115]**. Every row clears the 0.98 floor. Both SAO gains
remain below the 1.20x repair gate, so the candidate stays experimental.

| Original wire and public lifecycle | Bulk / current | Grouped / current | Bulk / grouped | Bulk / libzstd 1.6.0 |
| --- | ---: | ---: | ---: | ---: |
| SAO full L3 cold | 1.150916 | 1.110048 | 1.036816 | 0.753093 |
| SAO full L3 prepared | 1.146508 | 1.090083 | 1.051761 | 0.752501 |
| Dickens 1 MiB L3 prepared | 0.993837 | 0.998205 | 0.995625 | 0.853101 |
| Mozilla full L3 prepared | 1.000514 | 1.004007 | 0.996520 | 0.793243 |
| NCI 64 KiB L19 cold | 1.005388 | 1.011887 | 0.993577 | 0.632837 |
| X-ray 64 KiB L3 prepared | 0.993270 | 0.997227 | 0.996032 | 0.888220 |
| XML 64 KiB L19 cold | 0.995017 | 1.001805 | 0.993224 | 0.785059 |

Bulk/current control geomean is 0.997877x. Bulk/grouped target geomean is
1.019883x, with conditional interval [1.017625, 1.023471]. Every contrast
comes from the same six role permutations within each window.

## Changed work

The original Generic owner accepts mix-mode tables and calls the checked
sequence reader on every iteration. The experimental owner reuses the
original route and literal staging. It admits three parser-owned compressed
tables, or a workspace snapshot of those same original modes, after proving
a maximum of 56 bits for the three extras and FSE transitions. The complete
parser tables and initialized state indexes prove every hot symbol access.
The widths are scanned once per admitted block. Repeat-resolved and other
mixed specifications keep the original route.

The nonterminal body loads one 64-bit word after the physical remaining
bits check. It extracts OF, ML and LL extras, resolves the offset, and
decodes three state transitions from that word. It publishes the cursor
at return. A failed repeat offset preserves consumption of the extras
and leaves the FSE states and sequence count at their original values.
The existing reader handles the final sequence and the physical tail,
including precise truncation and terminal checking. Literal and match
copy order, partial output and frame retention follow the original Generic
implementation. The guard, staging and bulk owner are private. Only
x86_64 public dispatch opts into the experiment.

This combines the parser-owned state invariant with a separate bulk loop
and checked tail. It goes beyond the earlier
[grouped Generic](../zstd-native-generic-grouped-20261214/README.md) loop,
which groups fields but rechecks indexes and widths per sequence. The
[parser-proven reader](../zstd-parser-proven-fse-20261215/README.md) keeps
ordinary reads. Neither historical ratio is multiplied into the result.

## Verification

Both focused ReleaseSafe commands finish with 13/13 tests and 5/5 build
steps. They include the new bulk/tail differential contract and the
existing all-FSE split control. The tests cover real parsed tables, exact
full backing and state, cursor publication at 63/64/65 bits, truncated and
surplus input, output capacity, continuation and repeat-offset failures.
The first fixture-based offset test assumed zero-width symbols that the
real fixture lacks. The archived GDB result locates that assertion.
Complete synthetic tables now exercise the offset edges while the real
fixture still covers the bulk-to-tail transition.

Both ReleaseFast probes build with 11/11 steps. The candidate verifies all
144 frozen wire/lifecycle conditions for full decoded bytes, exact size,
unchanged inputs and guards. Separate breakpoint observations show 230
bulk entry hits for two SAO cold calls and 345 hits for three prepared
calls including priming. That gives **115 entries per decode**, with zero
old Generic entries in those runs. NCI cold and X-ray prepared show zero
entries in either Generic owner. The debugger runs supply route evidence.

The parser/cache, physical bounds and input/output overlap implications
also received a source review. The differential test covers the executor
and its error progress. It does not supply an overlapping-buffer witness
or independent route observations for Repeat-derived blocks.

## Batch hardware counts

An independent pass counts the public Vort decode batch on two qualifying
cores per SAO lifecycle. It keeps the rejected CPU2 window for each
lifecycle. Every accepted opening-thread hardware group reports equal
enabled and running time. Cycles per output byte fall by 13.08–14.00% on
cold and 13.28–13.64% on prepared. Retired instructions fall by about
11.13% and branch count by about 19.28% on both. The grouped comparator
also retires more instructions than the new bulk owner on each core.
These are whole-batch counts under PMU control, separate from the
throughput windows. The branch event counts executed branches.

## Measurement and replay

The 12 windows retain all 648 children and five SMT rejections. The first
eligible window on CPU order 11,2,13,4,6 qualifies at no more than 1%
sibling activity. Each of the six three-role permutations runs three fresh
children per role. Each child records two warmup and six measured pairs.
The least combined native/reference duration selects the child per role.
The 2,000-resample CI is conditional on these windows and child choices.

Current and bulk build from `6f58d7db00e111ef3d30c90e026273f27704b60c`.
The archived grouped comparator is the earlier `b84477e` trial. All three
ELFs, the pinned default-ASM libzstd 1.6.0 image, exact build commands and
source overlay are sealed. The stable compressed manifest uses Silesia
L3/L19 wires and matched caller-buffer cold and prepared APIs. Host is
i7-10700K, Zig 0.16.0 ReleaseFast, x86_64-linux-gnu skylake+pku+sgx, and
one codec thread. Allocation, RSS and stack high-water measurement are
outside this pilot. The SAO gate keeps the candidate out of the full144
performance confirmation and full-library acceptance sequence.

```sh
sha256sum -c SHA256SUMS
tmp=$(mktemp -d)
tar -xf raw.tar.xz -C "$tmp"
taskset -c 0 python3 -B "$tmp/verify.py"
```

Replay recomputes children, matched order, selected draws, SMT eligibility,
ratios and intervals. It also verifies the indexed source, exact probe
and reference bytes, public correctness receipts, and debugger counters.
The separate hardware pass replays the original kernel-read words.
The original corpus payloads are outside the archive.
