# Local X1 four-entry pipeline: three generated-code stops

Three independent candidates remain **unadopted**, with **no timing campaign**.
The scalar pipeline materializes four pending entries but adds spills. Adding
`noalias lookup` at the proven local-table boundary produces exactly the same
kernel bytes. The fixed-register body has 120 instructions and no stack
references, but its surrounding setup/refill still fails the original CG gates.
These are generated-code observations, not throughput or dynamic-cycle results.

| Complete reservoir function | Bytes | Instructions | Conditional branches | Stack references |
| --- | ---: | ---: | ---: | ---: |
| Frozen f49 | 2919 | 698 | 21 | 100 |
| Plain four-entry pipeline | 2768 | 660 | 22 | 99 |
| Local lookup noalias | 2768 | 660 | 22 | 99 |
| Inline fixed registers | 2573 | 621 | 22 | 84 |

All functions have zero calls. Plain/noalias subtract rsp by 0x18; fixed has no
explicit rsp subtraction, which does not mean zero stack use or measured stack
high water. The two plain/noalias code blobs have exactly the same SHA256,
`4273777a176c835a924f04540ed42283b9d109dfb34e802ced0b1a6531ea314d`.
Their ASM text hashes differ because executable/header provenance differs.

## Source and routing scope

Base main is `beb25a7`, production-equivalent to frozen
`8e9f46beab8d882ebae7aa49990653bcabe65f70`. The candidate trees are separate
sibling worktrees under `/home/passchaos/project-z/`; exact paths, source
digests and 3,320/3,321 input maps are in each raw `registry.json`.

Default `CompleteTable` keeps symbol in the low byte and count in the high
byte. A new private `PackedCompleteTable` uses count in bits 0..5, symbol in
6..13 and zero padding in 14..15, with the same canonical builder proof and
two-byte entry size. It is constructed directly in the local large-literals
path. There is no conversion or second table. SourceHuffmanCodec continues
using the old borrowed table and generic decoder; portable explicitly selects
the original route. X2 selection still runs before the local X1 path.

The new small production module retains the original reservoir admission,
eight-symbol body, refill and remaining-bits/positions publication. Its inline
five helper prepares four entries, then keeps stream 0..3 store/consume order
while preparing each next entry. The final symbol has no next lookup: exactly
20 table loads and 20 stores per batch. The common four-stream preparation and
generic tail preserve the original error order and use the prepared table.

The second tree adds only one private `noalias lookup` keyword. The production
caller builds a distinct local table; no input, output, reader or borrowed
Source pointee independence is promised. Its tests use distinct table objects.
The third tree changes only the five body to inline assembly and selects it
on Linux x86_64 with target BMI2. Unsupported targets keep the original public
route. It uses R8..R11 for bits, R12..R15 for output bases, RBX for the table,
and RAX/RCX/RDX/RSI for pending entries, with flags and memory clobbers.
It reads no compressed input and does not use RDI/RBP/RSP.

This slice adds cohesive 128/168-line production modules and factors the table
builder. The remaining root reference reservoir is retained as an unchanged
shared/portable oracle. A later structural slice should move that reference
body into a small `huffman_four_reference.zig` module and keep only routing,
preparation and private test bindings in the facade; it must preserve source
and generated-code controls rather than combine that move with a performance
claim.

## Exact loop ranges and fixed stops

| Half-open range | Instructions | Conditional branches | Stack references |
| --- | ---: | ---: | ---: |
| Plain/noalias five: 12b2b50..12b2ea2 | 208 | 5 | 27 |
| Plain/noalias eight: 12b26c0..12b2ae1 | 244 | 5 | 22 |
| Fixed five: 12b2b00..12b2e0f | 198 | 5 | 25 |
| Fixed eight: 12b26c0..12b2add | 240 | 5 | 21 |
| Fixed ASM only: 12b2b6c..12b2d3a | 120 | 0 | 0 |

All five ranges contain 20 word loads, 20 byte stores and four initial loads
before the first store. The fixed ASM has 20 each of prefix MOV/SHR, table
load, SHLX, symbol SHR6 and byte store. There are no runtime last-symbol
branches or extra final lookups. Eight stores use packed/vector output and
must not be counted as byte stores. Full ASM/code, addresses and range facts
are preserved; static references are not allocation or execution counts.

The pre-build gates stay unchanged: five stack references at most 11, eight
at most 17, whole stack references at most 75 and whole conditional branches
at most 21, plus the declared load/store/admission and base-residency checks.
Both plain and noalias fail 27/22/99/22; fixed fails 25/21/84/22. The
120-instruction core does not override failed surrounding-operation gates. No incremental
sequential-schedule control was built and no paired benchmark ran. The old
global pack6 executable is a static diagnostic, not a causal schedule A/B.
Full144 remains required with GM>=1.03, conditional CI excluding parity,
SAO cold/prepared>=1.20 and every row>=0.98.

## Runtime verification and retained failures

Plain ReleaseSafe checks pass 21/21 table/kernel/public-routing contracts,
12/12 reservoir controls, 39/39 real native controls and 14/14 Source controls.
Noalias and fixed each pass 21/21 contracts and 13/13 in-place/disjoint controls.
All three ReleaseFast probes finish 11/11 build steps with exit 0.

The public contract fixtures are frozen libzstd1.6.0 `ZSTD_compressSequences`
wires with independent 16,385-byte plaintext generation and SHA256 binding.
Cold and retained NativeFrameDecoder calls hit the candidate; borrowed
resident Source, portable, single-stream and successful X2 controls do not.
Tests compare complete outputs, table snapshots, progress, errors, remaining
bits, input immutability and all backing/guards. Test counters are removed from
production; actual native functions contain no lock/xadd instrumentation.

The first compilation failed on a narrow shift-count peer type and the test
Source range error set. The second compilation passed, with 20/21 tests: the
borrowed test had used SliceSource instead of explicit ResidentSource and
returned InvalidBlockPlan. Original sources, logs/exits and the direct test
runner receipt remain in the two `plain/initial-*` scopes. Corrections only
fix types and the test wrapper; no assertion, output suffix or gate was relaxed.

Zig0.16.0, ReleaseSafe/ReleaseFast, x86_64-linux-gnu, skylake+pku+sgx;
builds use CPU6, observation/packing CPU0, one codec thread. There is no new
whole144, portable acceptance, allocation/RSS or industry-leadership result.

## Reference and next evidence

The pinned libzstd1.6.0 `ff67de...` library has X1 fast C and direct C call
targets, with no HUF fast ASM symbol/dispatch target found. The Work `c76...`
library is a distinct build with ASM. Raw disassembly records the pinned
wrapper/dispatcher/flags; no dynamic SAO path was observed.

The completed f49-matched copy8 census measures sequence shape, not production
copy calls or time. NCI64K/L19 has 3/1342 eligible sequences; SAO full/L3 has
0/429839. This excludes short-distance copy8 as this cliff repair direction.
Current Source arena paths and some Native cold paths miss existing exact
non-overlapping 3..7-byte kernels. A separate route-only candidate should keep
`allow_wildcopy=false` and the original overlap/ring/dictionary fallbacks.
The fixed body's surrounding spills also support a later experiment separating
the five phase and keeping cursor/output pointers live across batches. Neither
research direction is implemented or timed by this package.

```sh
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I -B replay.py --check replay-result.json
taskset -c 0 python3 -I -B replay.py --negative-tests --check negative-tests.json
```

`raw.tar.xz` includes source preimages/patches/identities, all terminal receipts,
generated code, source audits and reference/census evidence. It excludes
ELF/libraries/cache/corpus. Pure replay does not build, decode or run perf.
Both actual CLI checks complete with exit 0; 22/22 resealed semantic mutations
are rejected. The separate `next-experiment.json` records unimplemented
directions without changing this package's timing or acceptance scope.
Main production remains frozen f49; the full Zstd leadership goal stays active.
