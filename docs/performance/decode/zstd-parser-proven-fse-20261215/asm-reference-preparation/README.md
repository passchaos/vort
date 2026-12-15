This directory preserves the upstream default Make ASM build preparation. Its raw archive excludes the ELF library and Python cache; internal-SHA256SUMS.json indexes the archived evidence. The original SHA256SUMS is a passive checksum record for the original build directory, including omitted binary files. No codec or benchmark was executed, and no ratio is combined with the parent candidate campaign.

# Independent upstream Zstd 1.6.0 default Make ASM reference

The build and static evidence stages completed with terminal exit code 0. No codec, benchmark, perf, throughput, or ratio operation was run.

Source revision: `01b7154f1172432f8abe9b3bb9909e14a1176b7d`. Both the original source checkout and detached reference tree have clean tracked sources before and after the build. Version 1.6.0 is read from `lib/zstd.h`; no library API was executed for version detection.

Library: `/home/passchaos/project-z/vort-reference-zstd-default-asm-20261215/lib/libzstd.so.1.6.0`.
SHA256: `8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b`.
ELF Build ID: `8024fa7600a46cb0828b945b686d039db29233d1`.
Header SHA256: `17d279cd45a6881e87eb1801e08d2d29be200ff47811a1ff3168947cad2029bd`.
An identical library and header copy are preserved under `artifacts/`.

The standard upstream Make shared-only release target was used with GCC 11.4.0. Input environment was `CC=<evidence>/gcc_capture.py`, `CXX=/usr/bin/g++`, and `CFLAGS=-O3 -DNDEBUG -march=skylake`. The wrapper forwards every argument to `/usr/bin/gcc`, records the exact argv, cwd, exit, and CPU affinity, and does not alter flags. `commands.jsonl` records the build invocation; `build.stdout.log` and `build.stderr.log` preserve its output. `compile_commands.json` contains all 31 completed translation-unit invocations. `link_commands.json` contains the actual GCC link-driver argv, including all repeated upstream flags. Additional `gcc_internal_dry_inspection_*` logs expand GCC's internal driver commands using `-###`; these are inspection output and are not additional compilations or links.

Actual source compile flags include `-O3 -DNDEBUG -march=skylake -Wa,--noexecstack -fPIC -fvisibility=hidden -DXXH_NAMESPACE=ZSTD_ -DDEBUGLEVEL=0 -DZSTD_LEGACY_SUPPORT=0 -DZSTD_MULTITHREAD`. Upstream adds warning flags for the assembly and link command. Actual link flags include `-z noexecstack -z cet-report=error -shared -pthread -Wl,-soname=libzstd.so.1`. The ELF dynamic dependency is `libc.so.6`. The complete argv, rather than this abbreviated list, is authoritative. These flags are a separate reference identity and are not claimed to match the existing CMake FastC reference's complete code generation.

The real Make ASM switch is `ZSTD_NO_ASM=0`. The requested Make variable `ZSTD_DISABLE_ASM=0` was also passed but has no upstream Make effect. It was never defined as a C preprocessor macro: defining `ZSTD_DISABLE_ASM` even to zero would disable assembly because the source tests `!defined(ZSTD_DISABLE_ASM)`. Source extracts and preprocess output are retained. `-march=skylake` produces `__BMI2__=1`, `DYNAMIC_BMI2=0`, `ZSTD_ENABLE_ASM_X86_64_BMI2=1`, and `HUF_ENABLE_FAST_DECODE=1`.

ASM proof extends beyond symbol presence. Final `nm` identifies X1 and X2 loops at `0xa5680` and `0xa5afd`. The linked X1 dispatcher at `0x92ec0` takes the X1 ASM address, at `0x92ec7` conditionally moves it into r14 when disableAsm is clear, and at `0x92f1c` calls r14. The linked X2 dispatcher at `0x98ecf` takes the X2 ASM address, at `0x98ed6` conditionally selects it, at `0x98f29` passes it to the fast helper, and the helper calls the chosen loop at `0x8f3ba`. The disableFast bit and valid fast-loop input prerequisites still apply. Object relocation and both ASM bodies are also retained. This proves that ASM is compiled, linked, and reachable through the default dispatcher; runtime branch execution was not measured.

`compileThreads=1` and compilation/link CPU affinity `[6]` are verified from every captured translation unit and final link. `ZSTD_MULTITHREAD` is the upstream dynamic-library compile policy, including compression worker support. `decoderThreads` is unmeasured because no codec operation ran. No A/B ratio was produced and this library must remain a separate comparator until a complete matched audit is performed.

Disk checks before checkout and after build are retained. The new detached tree occupies about 13 MiB. Existing frozen binaries, inputs, the original source checkout's files, the prior CMake reference, and other caches were not modified or deleted. No Vort docs, source, memory, commits, or pushes were written by this task. Two initial inspection-command errors were corrected before the successful build; `result.json` records them separately from the terminal build and static evidence exits.
