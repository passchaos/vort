# V2 linear-only bounded screen commands

Disk free49GiB; no cache cleared. New worktree/branch from86f310a, apply V1 source patch then independently change optimal to original outlined guard+scanner, keep linear frontend. V1 package/tree/sample files remain frozen.

Build `bash -x build.sh after`: ReleaseFast/native/libc, CPU0,8, frozen Boltha754e318 + exact harness + FBZ + real Huffman object. Copy fresh-current baseline beforeaf27... unchanged.

Tests `taskset -c 0,8 zig test --cache-dir /tmp/boltha-ipc-match-front-linear-20261217/zig-cache -O Debug focused-tests.zig` and ReleaseFast; same flags for record-differential-original.zig1920 and record-differential.zig13440. All commands/exit codes logged. Focused root imports existing controlled_search_tests only; match_length test block officially reaches full boundary tests and new optimal maximum/probe guard.

Wire verification `taskset -c 0,8 python3 verify.py` before timing: before/after/cached full wires, independent Arrow full logical values/wire stats.

After parent CPU15 grant only `python3 run.py`: frozen policy5pairs,1024writes+256warmups; baseline3503713±15%; Zstdgeo>=1.03+95%CI lower>1,LZ4>=.98; retain all20samples, no retries/exclusions.

On primary pass only `bash -x controls/build.sh`, `python3 controls/run.py`: exact previous12row counts,32warmups,5pairs each, each geo>=.98; full wires and independent zstd CLI decode. No recalibration or retries.

Generated-code evidence: nm -S controlled_search/match_length, readelf whole .text, findBest/planReuseWithIndex/matchAt disassembly; optimal matchAt must have original guards+scanner in one outlined boundary and no non-tail scan call. Compare source and symbols to clean86f310a baseline and frozen V1, preserving both.

No full gate, main/old evidence writes, third variant, commits, merge or push.
