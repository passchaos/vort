# Private Huffman word packing screen, December 16

The private word-table candidate is **not adopted**. Its terminal three-way
screen is partial: 14 complete measurement windows retain 756 children, but
only six of seven workload conditions obtain a qualified CPU window. X-ray
prepared fails the SMT activity gate on all five CPUs. The original
`result.json` retains `complete=false` and `contrasts={}`; no aggregate or
confidence interval is filled in for the incomplete screen.

Qualified word-only SAO ratios are 0.926876x cold and 0.921376x prepared;
Mozilla is 0.963149x. Composing the word kernel with the earlier Generic
field-reader candidate gives SAO 1.017233x/1.014354x, below the required
1.20x weak-row repair, and Mozilla 0.969593x. The measured rows already
rule out advancing either variant under this screen's acceptance rule.

## Candidate and validation scope

The word variant adds a private 2,048-entry `u16` lookup, with each count
in the low byte and symbol in the high byte. This 4 KiB table is prepared
once per admitted owner call by byte-swapping the existing Complete11
entries. The global entry type and public decoder API remain unchanged.
The five-symbol assembly loop collects lookup words with PINSRW, extracts
the symbols with PSHUFB, and emits exactly five output bytes per stream
using one four-byte and one byte store. It retains the existing reservoir
guards, GPR cursors and refill order.

Admission requires at least 16 KiB of literals, canonical four-segment
geometry, equal cursor advancement and destination disjointness from input,
lookup, readers and positions. Width seven, unsupported targets, aliases
and other geometries use the existing immediate-store reference path.
The combined variant adds the previously screened
[Generic field reader](../zstd-generic-field-wide-20261215/README.md).
Both variants come from separate isolated worktrees with frozen source
snapshots and exact patches in `reproduction/`.

Recorded targeted word contracts pass 13/13 tests for each variant; the
combined Generic field contracts also pass 13/13. These cover reader and
cursor state, exact backing bytes and guards, admitted and declined
geometries, aliases, tails and reuse. Each performance ELF separately passes
144 original-wire public API conditions: 72 wires across cold/prepared
lifecycles, full output, exact output length, input preservation, guards
and prepared priming. These correctness lanes use CPU7, two measured rounds
and zero warmup; their timing is excluded from the screen. The reports do not
claim exact compressed-input consumption.

Four debugger runs on the frozen word ELF record actual owner calls:

| Condition | Owner hits | Total decodes | Calls per decode |
| --- | ---: | ---: | ---: |
| SAO full L3 cold | 218 | 2 | 109 |
| SAO full L3 prepared | 327 | 3 | 109 |
| X-ray 64 KiB L3 prepared | 3 | 3 | 1 |
| NCI 64 KiB L19 cold | 0 | 2 | 0 |

Prepared debugger runs include one priming decode. Breakpoint addresses
bind to the real ELF symbol and are retained with commands, GDB stdout,
probe stdout and terminal exit receipts. These counts establish execution
of this word owner on the four conditions; they do not count every decoder
route or attribute the combined variant's runtime calls.

Both candidate owner functions have 1,657 machine-code bytes and the same
code SHA256 `a4278db0e5b2ff805562c357b7c7a54ec4811d93ffe8bba050951006946feb15`.
Their bounded hot loop has 169 instructions, 20 lookup loads, 16 PINSRW
inserts, four MOVD initializers, four shuffles and eight exact stores
(four dword plus four byte stores). It has zero count-extraction shifts,
explicit stack references or calls. These are loop properties; they do
not establish that the complete function has no stack storage or that
the kernel improves whole-decode time.

## Matched three-way screen

Each CPU window runs all six permutations of `current`, `word`, `combined`.
For each role and permutation, three child processes run two warmup and
six measured native/reference pairs. The child with the least combined
measured native-plus-reference time is selected; all children remain in
the archive. Per-condition ratios are geometric means across the six
selected permutations. A ratio above one means faster than the denominator.

The fixed CPU order is 11, 2, 13, 4, 6. The first window whose sibling busy
fraction is at most 1% qualifies; eight raw `/proc/stat` fields determine
that fraction. Retries are selected by this activity test, not performance.
The host is Intel i7-10700K, Linux x86_64, Zig 0.16.0 LLVM ReleaseFast,
`skylake+pku+sgx`, one codec thread, `intel_pstate`/powersave with turbo
enabled. This is a development-host observational screen.

Cold APIs match `decodeFrameInto` with `ZSTD_decompress`; prepared APIs
match `NativeFrameDecoder.decodeIntoSlice` with a retained DCtx using
`ZSTD_decompressDCtx`. Original compressed wires and expected bytes are
frozen; no recompression occurs. Input/encoded extents and the number of
decodes in each inner pair are recorded below.

| Condition | Input bytes | Encoded bytes | Iterations | Selected CPU | SMT busy | Word/current | Combined/current | Combined/word |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| SAO full L3 cold | 7,251,944 | 5,527,504 | 1 | 11 | 0.8671% | 0.926876 | 1.017233 | 1.097486 |
| SAO full L3 prepared | 7,251,944 | 5,527,504 | 1 | 2 | 0.6974% | 0.921376 | 1.014354 | 1.100913 |
| Dickens 1 MiB L3 prepared | 1,048,576 | 372,119 | 20 | 11 | 0.8942% | 1.007338 | 1.002329 | 0.995027 |
| Mozilla full L3 prepared | 51,220,480 | 18,227,296 | 1 | 11 | 0.6287% | 0.963149 | 0.969593 | 1.006690 |
| NCI 64 KiB L19 cold | 65,536 | 3,884 | 100 | 2 | 0.4535% | 1.006014 | 0.994003 | 0.988061 |
| XML 64 KiB L19 cold | 65,536 | 4,473 | 100 | 2 | 0.2475% | 0.992607 | 0.998284 | 1.005720 |
| X-ray 64 KiB L3 prepared | 65,536 | 51,729 | 100 | None | All rejected | — | — | — |

X-ray's rejected-window data remains explicit:

| CPU | SMT busy | Word/current | Combined/current |
| --- | ---: | ---: | ---: |
| 11 | 5.5276% | 0.705038 | 0.706778 |
| 2 | 5.2698% | 0.699079 | 0.699521 |
| 13 | 4.3805% | 0.702256 | 0.703837 |
| 4 | 1.2642% | 0.702890 | 0.700732 |
| 6 | 3.1447% | 0.698527 | 0.700534 |

These rejected ratios are recorded observations and are ineligible for
performance conclusions or aggregate statistics. Fourteen windows equal
`1 + 2 + 1 + 1 + 2 + 5 + 2`; each has 54 children, giving 756 total.
The recorded screen exits 2 after writing the partial result. The separate
public 144-condition checks are correctness validation, not a full144
performance confirmation.

Advancement requires target GM at least 1.03 with a CI excluding parity,
both SAO conditions at least 1.20 and every row at least 0.98, followed by
a complete matched full144 timing confirmation. The incomplete aggregate,
SAO results and Mozilla regression prevent adoption. No full-library gate,
global parity, decoder leadership or peak-memory/RSS comparison is claimed.

## Frozen identity and offline replay

The experiment starts from `def810e755b212d64afda0af484bbb9a4b132591`.
The retained baseline-stability receipt states that its Zstd production,
build and tools match the previously bridged `1c58` stage, with production
epoch `8e9f46beab8d882ebae7aa49990653bcabe65f70` and Zstd source SHA256
`4574790a06d5a7c0155ade338f11d55a86ada8fa1118d273c8b7b5ab2adc034a`.
This scopes the fixed f49 comparator; it does not establish complete-program
equivalence. The actual compared files are frozen in `reproduction/`:

| Role | ELF/shared-library SHA256 |
| --- | --- |
| Current/f49 | `f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c` |
| Word | `1e661339422f59790a4a47d4123edfa4434ddc4d0673f59cb461a16c8877f6fc` |
| Combined | `5b13c805ab4e7dd3421e4cf5ee9a29c7eb8a04d7be484cf5caaca72e622dae59` |
| libzstd | `8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b` |

The reference is libzstd 1.6.0, revision
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`, GCC 11.4.0, upstream release
`-O3 -DNDEBUG -march=skylake -fPIC`, default ASM enabled (`ZSTD_NO_ASM=0`).
Two complete changed-source snapshots and exact patches bind word and
combined variants; the original fixture manifest and reference identity
are retained. Source-level private-table capacity is 4 KiB, while measured
process-memory scope remains absent.

`raw.tar.xz` uses direct root-relative member names. It preserves root
receipts/scripts and every screen, coverage, public-api, reproduction,
codegen, history and combined record. Initial failed build and GDB argument
attempts remain under `history/`. Only the producer's active `package/`,
Python bytecode caches and duplicate `install/`, `diagnostic-install/`,
`combined/install/` directories are excluded. All three performance ELFs
and the reference remain; the diagnostic executable is not a timing sample.
No `analysis/` directory existed in the finalized producer.

The raw archive SHA256 is
`88b98d2f66483e0b14d70be60bb79041779f185e7cf58744b88368167944ec4a`:
7,604,848 compressed bytes, 48,185,289 uncompressed bytes, 1,185 members
and 1,184 indexed files. `artifact-index.json` binds every archived regular
file except itself to its exact byte count and SHA256. Producer bytes are
checked again after sealing. Outer `result.json` is a byte-exact copy of
`screen/result.json`, with SHA256
`77efc2f89905abd9685f73251a6e5fb8e8deb6fc14d9e56c875a0a5be5c64ee3`.
The copied local statistics support is pinned to SHA256
`cc46ee36122573d357adb8caf18574a3cd2986feec465298fd62b7474a5683a7`.
That support uses this checkout's `tools/decode` statistics/report validators
selected from the support file's location. Run replay in this package within
the Vort checkout; helper discovery does not depend on the invoking CWD.

The independently written `replay.py` validates original child stdout and
reports, balanced role order, least-delayed selection, raw SMT ticks,
all 14 windows, six qualified rows, absent X-ray selection, both public
lanes, frozen source/ELF/reference hashes, codegen and GDB witnesses.
It preserves the empty aggregate and checks all archive members. Replay
is offline and executes no build, codec, benchmark or profiler:

```sh
python3 -I -B replay.py
sha256sum --check SHA256SUMS
```

Final replay output and command/stdout/stderr/exit receipts are package-local.
`SHA256SUMS` lists all package files except itself.
