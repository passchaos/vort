# Width9 register prototype: correctness and interrupted pilot

The prototype has passed correctness validation and actual decoder entry
inspection. The original correctness archive captured it before timing; a subsequent pilot
was interrupted and supplies no complete performance conclusion or adoption. Its repeated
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
| Frozen Medium experimental control | `104c485888bf73143a81dd98fffd7d7d33a0f605fb1255ba1c55aa237b261052` |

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

The pilot as preserved in the original correctness archive binds cursor,
registers and current Medium images to
fresh complete source inventories. Its two SAO full L3 targets and six
controls use two qualified physical cores, three role rotations and nine
children per window, two warmups, six interleaved pairs, first qualifier
at at most 1% SMT sibling activity, and one completion epoch per pass.
The second pass reverses rows/roles and excludes the first physical core.
Intervals resample paired log times 2,000 times with decimal seed 20261216.

`registers/cursor` attributes the kernel change; `registers/medium` measures
the complete experimental graph against its frozen Medium experimental base.
That Medium base was subsequently rejected by the expanded current-source
matrix. The three-role pilot does not establish a current-main ranking. The
diagnostic `cursor/medium` cannot authorize adoption. Incremental target GM
must reach 1.03 with its interval above parity; combined SAO cold/prepared
must each reach 1.20, with target GM at least 1.03, interval above parity,
and every control at least 0.98. Every attempted window is retained.

At the original correctness capture point, the pilot had replayed 432 existing
public reports without launching new probes and had generated no timing
artifacts. The later interrupted execution is archived separately below. Any active Zig compiler blocks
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

## Subsequent foreign-interrupted pilot

The separate `pilot.tar.xz.part000` archive preserves the actual execution,
without changing any member of the original 382-member `raw.tar.xz`. Both v1
and v2 supervisors returned actual exit code **1**, with their true waited
terminal receipts and complete restoration records retained. V1 encountered
foreign compilation before native sampling and consumed zero native windows.
V2 ran the original frozen eight-condition protocol until a foreign compiler
was detected after the eighth child in a Mozilla prepared attempt, while the
last verified child count was seven. It waited for the actual pidfd exits,
preserved the partial data, stopped and restored the three leased processes
and all 28 threads. Foreign processes received no signals.

V2 retains **9 complete attempt windows and 89 raw child receipts**, including
8 children in one incomplete window missing `registers-2.json`. Only two
first-pass attempts qualified; zero rows have the required pair of distinct
physical-core windows. Completion epoch1 and the second pass were never run.
All original attempts and their SMT eligibility are retained unchanged. No
overall geometric mean or CI is computed, and partial comparisons authorize
no gain, loss, leadership or adoption claim. No additional native sampling
was performed after this interruption.

The new archive preserves the original plan and scripts, all source/index/HEAD
byte inventories for cursor, registers and Medium, exact ELF identities,
libzstd 1.6.0 default-ASM reference and all 108 original plain/wire byte inputs,
432 previously proved public receipts, both wrapper versions and the original
manager, all guard/foreign/restore records and the supplied background facts.
The parent's unpinned-affinity static diagnostic (0.919 seconds, no native
execution) is recorded as a fact; it never changes eligibility retrospectively.
The original fullgate handle13147 remained separate. A later parent-reported
actual gate exit0 is a new observation; original captured nulls and leases are
unchanged, and the interrupted pilot remains exit1.

### Exact sibling dependency

This small delta depends on the landed sibling
`../zstd-medium-adoption-20261216`, whose four concatenatable parts reconstruct
canonical SHA256
`c61cd6d8907e34e9625bd7d559e35fbe687472ec23e3e1bd27603f318341e386`.
The offline verifier first validates every dependency part, the full canonical
SHA, all 25501 indexed members and the input manifest; then it resolves
**3441 shared blobs** by SHA. This pilot supplies **417 additional blobs**.
All complete source, ELF, reference and fixture bytes remain independently
bound. README/checksum additions and later fullgate supplements in that
sibling do not alter the dependency: its canonical parts and original manifest
stay fixed. The canonical pilot SHA is
`b376fcdb425bb598ce38286044628dd7b64a8c6435b0d54f2b3853948343b72c`;
only its 17,986,268-byte part000 is distributed, with the whole retained in/tmp.

Verify the delta offline:

```sh
python3 -B verify-pilot.py --dependency ../zstd-medium-adoption-20261216
```

The verifier reads only the two repository packages and temporary extraction
files. It hashes all required source/Git objects, ELF sections, reference and
fixture bytes, replays 432 historical public receipts and each preserved
complete/partial raw report, and independently verifies all owned-thread
accounting and recovery. It neither executes a decoder nor invokes the frozen
collector or CI routine for missing scope. A verifier exit0 proves archive
consistency; it never replaces the pilot's true exit1.

### Fresh offline verification result

The independent verifier completed from a new directory containing copies of
only these two repository packages, with actual verifier exit code **0**. Its
true waited terminal, exact argv and stdout/stderr hashes are preserved in
`pilot-verification-terminal.json`; `pilot-verification.txt` reports the data
checks. All 1569 indexed pilot members, all 25501 indexed dependency members,
3858 required blobs, 108 original fixture paths, 432 old public receipts and
89 timing raw receipts passed integrity replay. The verifier confirms 9 complete
attempt windows, 8 partial children, two first-pass qualifiers and zero complete
rows with the required two physical cores. It executed no codec or native probe.

The captured pilot itself still has actual exit1 and incomplete scope. The
offline verifier computes no overall geometric mean or CI and makes no gain,
loss or adoption conclusion. Original SMT eligibility, scope, source heads,
plan, runtime null captures, source/ELF identities and restoration records stay
unchanged. The separate later fullgate observation never retroactively turns
this interrupted pilot into a completed performance gate.
