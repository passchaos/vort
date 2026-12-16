# Unmeasured width9 complete-window register prototype

The prototype has passed correctness validation and actual decoder entry
inspection. It has not been timed or adopted into production. Its repeated
window contains 425 instructions, compared with the earlier cursor report's
401; removing explicit stack operands does not by itself establish a gain.

## Implementation and controls

The experiment freezes the private absolute-cursor source at
`513862e4428e198080c80b4b8645c3edf245ecc6` with its exact recorded overlays.
The candidate changes five owned files and preserves the original decoder
as an independent oracle. The new x86_64 BMI2 kernel owns all four independent
16-byte loads, the first five symbols, sentinel splice, remaining seven
symbols and cursor publication. Windows and output pointers occupy GPRs;
bridge and cursor values occupy XMM registers. Lookup entries remain u16,
and symbols are written immediately as bytes.

Keep the original 241-bit threshold for each input stream, at least 12 bytes
in the fourth output lane, per-stream input spans and checked suffix. Targets
without BMI2 retain the frozen scalar kernel. Width10, X2, table building,
Generic and match-copy control sources remain unchanged.

| Role | ReleaseFast probe SHA256 |
| --- | --- |
| Cursor control | `f9f9e474d1638359792f8374c98da5340963104aefe1071045cf42a60aa282ea` |
| Register candidate | `76d65550b90e5fd36649c27c360a708156aabb8409d2772a706a880755c805b9` |
| Current Medium third control | `104c485888bf73143a81dd98fffd7d7d33a0f605fb1255ba1c55aa237b261052` |

Both new probes build with Zig 0.16.0, ReleaseFast,
`x86_64-linux-gnu`, `skylake+pku+sgx` and one codec thread. Each build
returns 11/11 successful steps and validates its complete source and ELF
inventories before and after. The control and candidate inventories include
3,327 and 3,330 source/tool/build inputs, plus 18 local dependency inputs.

## Correctness and actual entries

The named root Huffman contract test runs successfully with both
`-mcpu=skylake` and `-mcpu=x86_64` in ReleaseSafe. Each run lists 13 tests,
including the actual contract that invokes the new differential suite.
The first attempt found only unnamed imports and is explicitly excluded.
Coverage includes every padding and bridge shift 5–52, 16 input alignments,
per-lane thresholds, fourth-lane output capacity, prefix truncation, bit
mutations, full backing storage, guards, readers, positions and checked tails.

Both ReleaseFast probes pass 144 public conditions on the original 72
Silesia wires. These use iterations=1, warmup=0 and rounds=2 and retain
288 raw reports. Full decoded bytes/counts, input identity, output guards,
loaded libzstd 1.6.0, priming and executable SHA256 are checked. The public
process and its read-only replay both return actual exit_code=0. Durations
from these correctness runs are permanently ineligible for timing claims.

GDB verifies the new native function in the actual SAO full L3 decode path.
Cold has 456 entries and prepared 684, including prepared priming: exactly
228 per Vort decode, matching the old cursor owner. All four traced runs
exit normally and pass raw public-report validation. The first entry and
single post-guard body witness show remaining bits
`170458,170844,171264,171431` and fourth-lane space `21840`. GDB durations
are also permanently ineligible.

## Prepared performance comparison

The unexecuted pilot binds cursor, registers and current Medium images to
fresh complete source inventories. Its two SAO full L3 targets and six
controls use two qualified physical cores, three role rotations and nine
children per window, two warmups, six interleaved pairs, first qualifier
at at most 1% SMT sibling activity, and one completion epoch per pass.
The second pass reverses rows/roles and excludes the first physical core.
Intervals resample paired log times 2,000 times with decimal seed 20261216.

`registers/cursor` attributes the kernel change; `registers/medium` measures
the complete experimental graph against current production work. The
diagnostic `cursor/medium` cannot authorize adoption. Incremental target GM
must reach 1.03 with its interval above parity; combined SAO cold/prepared
must each reach 1.20, with target GM at least 1.03, interval above parity,
and every control at least 0.98. Every attempted window is retained.

The pilot has replayed 432 existing public reports without launching new
probes. It has generated no timing artifacts. Any active Zig compiler blocks
timing, and the outer launcher records actual process termination. A finite
incomplete sampling run remains exit_code=2 rather than a passing gate.

## Archive replay

The bundle includes exact source overlays and candidate files, build and
public receipts, both new ELF images, four actual GDB receipts, the complete
input inventories and the prepared pilot. `verify.py` verifies every indexed
member and original handoff hash, reconstructs the 288 public reports and
recomputes the four linked entry/guard witnesses without running a decoder.

Run from this directory:

```sh
sha256sum -c SHA256SUMS
python3 -B verify.py
```

Fixture payloads remain in the original corpus. Offline replay validates
their frozen identities and the captured reports, rather than recompressing
or decoding replacements. This bundle supplies no throughput result or
industry-leadership claim.
