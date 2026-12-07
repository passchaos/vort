# Runtime CPU dispatch pilot: verified pattern, 2026-12-02

Status: landed for the IEEE CRC-32 PCLMUL fold and the Castagnoli CRC-32C
SSE4.2 fold. This is roadmap item 4 of the first architecture wave,
"once-per-context runtime CPU dispatch". Before it, every kernel in the
tree was selected at comptime from `builtin.cpu.features`, so a generic
build never used hardware the host has, and a `-mcpu` build could not run
on a lesser host. These two folds are the first kernels a baseline x86-64
binary reaches at runtime.

## What was verified

Two probes under `/tmp/vort-goal-20261202`, both built for
`x86_64-linux-gnu` with `-mcpu=baseline` so the compiled feature set has no
PCLMUL (`compiled pclmul=false`):

1. **Runtime detection.** `std.zig.system.resolveTargetQuery(io, .{})`
   returns a `Target` whose `cpu.model.name` is `skylake` and whose
   `cpu.features` carry `pclmul`, `sse4_2` and `avx2` on this host. The
   lower-level `std.zig.system.x86.detectNativeCpuAndFeatures` is not a
   public member in Zig 0.16; `resolveTargetQuery` is the public route.
2. **Cross-feature linking.** A kernel module compiled with
   `-mcpu=x86_64+pclmul` into an object, exporting `vort_probe_pclmul`
   through the repo's existing vector asm pattern (`"+x"` / `"x"`
   constraints on `@Vector(2, u64)`, no clobber list), links into the
   baseline binary via `extern fn` and runs: the product of 1 and 2 is 2.
   Zig 0.16 rejects the string clobber form; the constraint-only form is
   the one that compiles.

## Landed result

| Build | `crc32-best` on 1 MiB | `crc32c-best` on 1 MiB | Path |
| --- | ---: | ---: | --- |
| native `-mcpu` (comptime) | 29,578 MiB/s | 12,417 MiB/s | inline fold |
| `-Dcpu=baseline` before | 3,730 MiB/s | 3,792 MiB/s | slice32 fallback |
| `-Dcpu=baseline` with the objects | **28,515 MiB/s** | **12,664 MiB/s** | CPUID, then the object |

A generic baseline binary gains 7.6x on CRC-32 and 3.3x on CRC-32C on a
capable host, landing within 3.6% of and on top of the comptime rows. Both
folds share one cached CPUID leaf 1 read: ECX bit 1 is PCLMULQDQ, bit 20
is SSE4.2. The Castagnoli object is registered through the same
`checksumKernelObject` helper, so a third kernel adds one line. In the baseline test binary every PCLMUL
instruction sits inside `vort_crc32_pclmul_update`; the main code loads the
detection state, runs CPUID once and tail-calls the object. The existing
differential test across all lengths, offsets and incremental updates now
runs on the baseline build too, because `cpuFeatureReport().x86_pclmul`
includes the runtime answer, and a focused test asserts the object is
linked, the host is capable and the fold matches slicing at and below the
128-byte minimum; the Castagnoli one walks every length from 0 to 64 at
every offset so the 8-byte, 4-byte and bitwise tails all compare against
the table path. Focused CRC tests pass 108/108 on native and baseline,
`check-wasm` 96/96, and the checksum bench gate 13/13.

Two details the probes settled. The weak symbol must be read as an integer:
`@intFromPtr(pclmul_entry) != 0` is a real runtime check, while
`pclmul_entry != null` is folded to true because the optimizer treats an
optional `@extern` as non-null. And the object has to be added to every
module that should reach it (`vort_mod`, `vort_mod_releasefast`,
`tests_mod`); a module without it still links and falls back, which is
what the first baseline bench showed before the ReleaseFast root module
was included.

## Pilot shape

Target the IEEE CRC32 PCLMUL fold first: it is already differential-tested
across lengths, alignments and incremental updates, it is the kernel the
benchmark builds already select at comptime, and `CpuFeatureReport` already
reports it.

1. Move the PCLMUL fold body from `src/checksum.zig` into
   `src/checksum/crc32_pclmul_object.zig` behind one exported entry that
   takes `(crc, data)` and returns the updated crc. The comptime-gated
   body in `checksum.zig` becomes a call to that entry when the target has
   PCLMUL, so existing `-mcpu` builds are unchanged.
2. Register the object in `build.zig` with
   `cpu_features_add = .{ .pclmul = true }` for x86-64, beside the existing
   `zstd_huffman_x2_obj`, and add it to every module that links `checksum`.
   Non-x86-64 targets register nothing and keep the comptime path.
3. Detect once: a module-level `std.once` or an atomic holds the resolved
   `Crc32Dispatch`. `resolveTargetQuery` needs an `Io`, so the first
   caller that has one resolves it; callers without one keep the comptime
   choice. The report's `ieee_crc32_uses_hardware` reflects the runtime
   answer after resolution.
4. Dispatch through a function pointer chosen at resolution, never inside
   the byte loop. The scalar and sliced paths stay as the oracle.

## Third kernel: enhanced REP MOVSB needs no object

`rep movsb` is a baseline x86-64 instruction; the `ermsb` feature only
decides whether it beats `memcpy` at a given size. So the Zstd raw-block
copy in `frame/raw_copy.zig` and the long-overlap match copy in
`sequence/match_copy.zig` reach it at runtime through a cached CPUID leaf 7
EBX bit 9 probe, with no kernel object. All three x86 probes (PCLMUL,
SSE4.2, ERMSB) now live in `src/cpu_features.zig`; each consults the
comptime target first so a `-mcpu` build never executes CPUID, and the
checksum module's private leaf 1 read moved there.

The probe is not free of scope limits. On the twelve Silesia 64 KiB rows at
L3 the baseline encode is unchanged (equal-row GM 1.0019, every row within
noise) because those inputs never produce a 128 KiB raw block or a 64 KiB
overlap, and on 1 MiB of random data the encode is likewise unchanged
(1.0028) because the match finder dominates ninety milliseconds. Where the
path fires it is a real win: decoding that 1 MiB raw frame on a baseline
build drops from 38.2 to 30.1 microseconds per frame, **1.27x**, with all
eight pairs between 1.26 and 1.29. The decode side is where this kernel
matters.

## Kernels that do not benefit: the Zstd Huffman x2 decoder

The x2 literal decoder is already a separate object, compiled for the
build target. Building it with `+avx2` instead of baseline turns 66 xmm
instructions into 36 ymm ones, so the compiler does vectorize more widely.
It does not decode faster: on four compressed 64 KiB frames the equal-row
throughput ratio is 0.9921 with every row inside noise (nci 0.979, xml
1.007, dickens 0.986, mozilla 0.998). The kernel is bound by table-lookup
latency and the bit reader, not by vector width, so it is not a runtime
dispatch candidate. Deflate has no comptime feature branch and no inline
asm at all; its hot loops are portable Zig the compiler vectorizes for the
target, and a runtime object for them would mean compiling the decoder's
state machine twice for a gain this measurement gives no reason to expect.

## Constraints

- Identical results across the comptime, runtime and scalar paths on every
  length, alignment and incremental update; the existing differential tests
  run against all three.
- A host without PCLMUL must never reach the object's code; the dispatch
  table is only populated after detection says so.
- WASM, AArch64 and 32-bit targets compile the object registration out and
  keep their current paths.
- The benchmark matrices keep recording the dispatch actually taken, so a
  runtime-dispatched row is never compared against a comptime row as if the
  build were the same.

## Gates

Focused Native tests for the three paths and the dispatch table, the
checksum differential and benchmark gates, `check check-wasm`, then a
matched A/B of a baseline build with and without the runtime object on this
host: the runtime-dispatched baseline must reach the comptime PCLMUL row
within noise, and a baseline without the object must be unchanged.
