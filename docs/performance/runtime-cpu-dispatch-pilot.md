# Runtime CPU dispatch pilot: verified pattern, 2026-12-02

Status: feasibility verified on the development host; no production kernel
dispatched yet. This is roadmap item 4 of the first architecture wave,
"once-per-context runtime CPU dispatch". Every kernel in the tree is
selected at comptime from `builtin.cpu.features`, so a generic build never
uses hardware the host has, and a `-mcpu` build cannot run on a lesser host.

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
