# Four-stream Huffman phase boundaries: generated-code rejection

The candidate is **unadopted and not timed**. Separate complete eight-symbol
and five-symbol functions reduce the complete operation's static stack
references from 100 to 79, but fail the predeclared limit of 75. The eight
loop has 22 references, above its limit of 17. The complete operation also
grows from 698 to 768 instructions. These are generated-code counts, not
measured throughput, dynamic instructions or stack high water.

The unchanged plan was committed before implementation in
[next-experiment.json](../zstd-exact-short-sequence-20261215/next-experiment.json).
There is no count/end/cursor follow-up, no performance-selected retry, no
full144 run and no reduced acceptance gate.

## Complete operation and comparable loops

| Complete machine function | Bytes | Instructions | Conditional branches | Stack references | Calls |
| --- | ---: | ---: | ---: | ---: | ---: |
| Frozen f49 reservoir | 2919 | 698 | 21 | 100 | 0 |
| Candidate driver | 679 | 177 | 9 | 29 | 2 |
| Candidate eight-symbol phase | 1400 | 355 | 6 | 32 | 0 |
| Candidate five-symbol phase | 959 | 236 | 6 | 18 | 0 |
| Candidate complete operation | 3038 | 768 | 21 | 79 | 2 |

All three candidate functions count toward the complete operation, including
prologues, phase handoff and final publication. The driver calls each phase
at most once; neither phase has a batch-loop call. This is actual machine
function separation, with no repeated bit-reader initialization.

| Full loop, half-open range | Instructions | Conditional branches | Stack references | Table word loads / byte stores |
| --- | ---: | ---: | ---: | ---: |
| f49 five: 12b2c40..12b2f45 | 180 | 5 | 14 | 20 / 20 |
| Candidate five: 124d210..124d4f9 | 177 | 5 | 8 | 20 / 20 |
| f49 eight: 12b2700..12b2bc5 | 293 | 5 | 28 | 32 / 32 |
| Candidate eight: 124d5d0..124da72 | 295 | 5 | 22 | 32 / 32 |

The five loop keeps its output base in R8, fourth cursor in R12 and positions
in YMM0; its output-base stack-load count is zero. Its eight stack operations
and all twenty byte-store addresses are preserved. The eight loop still
spills and reloads live values. Improvements in five do not excuse the failed
eight and complete-operation limits. The total conditional-branch count is
21, and there are exactly twenty/thirty-two table loads with no last-symbol
lookup added.

## Source, state and compatibility scope

The independent sibling worktree is
`/home/passchaos/project-z/vort-zstd-huf-phases-20261215`, based on main
`9052bbb`. The main src/tools/build inputs remain identical to production
epoch `8e9f46beab8d882ebae7aa49990653bcabe65f70`.

The 106-line `huffman_four_phases.zig` uses a private state containing four raw
Reservoir values and four positions. Its driver initializes them once, runs
the complete phases, then publishes only reader remaining bits and positions.
Each phase keeps its working state local until its batches finish. There is
no allocation, enlarged capacity, table conversion or lookup noalias promise.

The original count-high CompleteTable, width/input/output guards, eight packed
stores, five symbol-to-stream stores and refill order are retained. Ten source
checks confirm both normalized loops and unchanged original bulk, four-stream
preparation, tail and portable implementations. The root's only changes are
the module import, x86_64 selection and private test bindings. Other native
targets and WASM use the original implementation; X2 admission is unchanged.
Borrowed Source tables retain the existing shared boundary.

The root retains the original bulk as the reference. A later structural slice
can move that unchanged body into a cohesive reference module under its own
source and generated-code controls; this experiment does not combine that
move with a throughput claim.

## Verification and original failures

ReleaseSafe phase contracts finish **14/14**, reservoir controls **12/12**,
real native controls **39/39**, borrowed Source controls **14/14** and in-place
controls **13/13**. The ReleaseFast public probe finishes **11/11 steps**.
Every final stage has terminal exit 0. [verification.json](verification.json)
binds the terminal counts and publication checks.

The independent contracts cover 7,168 wide and 12,544 narrow geometry cases,
210 eight-to-five controls and 1,265 complete synthetic streams. They compare
complete backing, guards, positions, reader remaining bits and original bytes,
source/tree/table immutability, width 1..11, independent shortest streams,
markers, zero/one/multiple batches, every prefix truncation and bit mutation
for width 7/11, initialization error order and partial writes. Two existing
libzstd fixtures retain their original wire and independently generated plain
bytes. The original bulk and bit-by-bit scalar reader remain oracles.

The first probe build was started before its new test module was ready and
failed with FileNotFound. That source, command, log and exit 1 are preserved
under initial-probe-missing-test. The first contract compile required an
explicit usize for a runtime-selected test count. Under initial-contract-comptime,
the complete original source/patch/identity and exit 1 remain. The only repair
is one `count: usize` annotation; assertions, coverage and production are
unchanged.

## Reproduction and next work

```sh
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I -B replay.py --check replay-result.json
taskset -c 0 python3 -I -B replay.py --negative-tests --check negative-tests.json
```

The raw archive preserves source preimages/patch/identities, successful and
failed receipts, full disassembly and code bytes, exact ranges, source audits,
and the original plan. It excludes executables, libraries, caches and the
performance corpus. Pure replay does not execute a codec, build or timer.
Independent-directory positive/negative producer and CLI checks all complete
with exit 0; all **17/17** resealed semantic mutations are rejected. The
package imports only its own SHA-pinned replay_support.py. Original temporary
argv-receipt aliasing and corrected standalone checks are preserved under
standalone-checks; the raw archive and replayer were unchanged.

Candidate probe SHA256 is
`588f5762648e89062ec795cb13d4633f394fce6ab892d1bf2eac15f651a01670`;
f49 probe SHA256 is
`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`.
Zig 0.16.0 ReleaseFast/ReleaseSafe, x86_64-linux-gnu, skylake+pku+sgx;
build CPU 6, observer/analysis CPU 0. This slice measures no throughput,
allocations/RSS, portable performance or industry leadership.

This completes the declared phase-boundary CG experiment. A read-only follow-up
rejects a generic source-prefetch hint immediately before the two sampled
16-byte match loads: short literals leave too little independent work. For
old cursor C, literal length L, offset D and frame start F, the bulk-literal
early point is legal only when 16 <= D-L <= C-F, with source C-(D-L), plus the
original admission guards. Its coverage in the filtered load sample is unknown;
no prefetch candidate or gain is claimed. The reference long decoder instead
uses eight stored sequences for advance, a different execution schedule from
adding one immediate hint.

The [follow-up audit](followup-audit.json) also withdraws wide
Group-to-ShiftingGroup and six-symbol HUF batches. Earlier main-path shifting
was neutral; a width-at-most-nine six-symbol trial regressed its Huffman
control and was removed. Missing old patches do not prove identical routing,
but these mechanisms cannot be called untried. The next investigation must
identify additional executed work in matched reference and native hot loops
before selecting an implementation, rather than retry these closed mechanisms.
Any new implementation still needs the original complete144, GM>=1.03,
confidence excluding parity, both SAO>=1.20 and every-row>=0.98 gates. The
complete Zstd leadership goal remains active.
