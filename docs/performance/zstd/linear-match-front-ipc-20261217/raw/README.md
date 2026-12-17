# V2 linear-only inline match frontend screen, 2026-12-17

Decision: **ACCEPT_CANDIDATE**. Authoritative frozen source patch: **candidate-inline-fixed.patch**, source snapshots candidate-source-inline-fixed/, hashes ready-inline-fixed-identities.json. Initial candidate.patch/source/binary/logs are retained preliminary artifacts, whose generated-code check failed before timing; they were never timed. V1 is a separate frozen REJECT screen and was never overwritten or resampled.

V2 splits only four existing call sites: linear findBest's two probes use matchAtLinear (V1 exact shallow first8 frontend), optimal's two probes use original outlined matchAt with original candidate/window/minimum3 guards and scanner in the same boundary. Match aliases remain exactly controlled_source.Match. Initial shared scanner caused LLVM to outline matchAtBlock and insert a non-tail matcher call (15860a exit1). Parent explicitly authorized same-V2 implementation correction before any timing: existing matchAtBlock marked inline, no algorithm/field/split changes. Old raw logs keep original root filenames and are duplicated with initial source/patch/hash/binary in pre-inline-fix/. Corrected generated-code790915 exit0 verifies no nested matcher call, no outlined matchAtBlock symbol, optimal caller has matchAt calls and no extendBlock path. No third hypothesis or post-timing source changes.

Linear prefixless remaining>=8 first LE64 mismatch returns exact ctz>>3 (0..2 empty,3..7 exact), equal word enters extension from8, second word+8, SIMD+16, then original tail. Prefix/history/short paths retain original scanner. Index,Cursor,findBest selection/price,strategy,budget,records/frame/wire/errors unchanged. New match_length test block officially imports match_length_tests; focused root imports only established controlled_search_tests, proving permanent test reachability.

Fresh-current beforeaf27b38456a4f0b141bbda215058d8224bce4e28083bd51627393331301e5672 reused unchanged. Vort86f310a8f206dddb1324661afb8d9543d9fe5d6b production-identical to48768f4f32da87de639a21752e5bd67151bf1ee4; frozen Boltha754e318 and exact harness/FBZ/Huffman object. Corrected afterSHA2b469362860b390e2e8b4934391460e33f97624a302abeaddf019e21c79f9828. ReleaseFast/native/libc, compileCPU0,8, timingCPU15 after explicit parent serial grant.

Corrected full focused31 tests plus original1920 Record and extended13440 Record/every Profile field differential pass Debug and ReleaseFast. Four rep sets, budgets legacy/0/1/2/3/7/16, greedy/lazy/optimal, retained scratch. Independent scalar byteAt and Source.match exact length/distance boundary tests cover first8 lanes,8/15/16/31/32/47/48/last,remaining0..9 and SIMD edges, overlap1..8,dictionary/history combinations/segment edges,exact window pass/fail. New optimal maximum129/distance1 and shared candidate/transition probe allowance guard passes. Initial functional checks also passed but are not used as corrected-source evidence.

Corrected IPC full before/after/cached wires and independent Arrow full logical values/wire stats pass. Zstd24024bytes,LZ472712bytes unchanged.

|Codec|Paired geomean|95% paired log-t CI|Worst pair|Wins|
|---|---:|---|---:|---:|
|zstd|1.158012203x|1.138566587 to 1.177789932|1.138935806x|5/5|
|lz4|1.004344416x|0.994009727 to 1.014786555|0.995421624x|3/5|

One frozen V2 primary screen,5 interleaved pairs,1024fullwrites+256warmups. All20samples retained, no retries/exclusions. Policy Zstdgeo>=1.03 and95%CI lower>1,LZ4geo>=.98. Baseline median3625574rows/s=1.034780531x3503713;15% correspondence pass=True.

All12 public control full bytes and independent zstd CLI full decode pass. Exact previous iteration counts reused,4KiB text/binary/repeat,L1/2/8/19,5pairs,32warmups,no recalibration; every sample retained,each row must geo>=.98.

|Control|Count|Paired geomean|95% CI|Worst pair|
|---|---:|---:|---|---:|
|text.l1|8192|0.996778123x|0.976341524 to 1.017642496|0.972150613x|
|text.l2|8192|1.014454074x|0.930207128 to 1.106331092|0.935625639x|
|text.l8|128|1.017968083x|0.963163168 to 1.075891450|0.993097824x|
|text.l19|128|1.025759875x|0.959435076 to 1.096669642|0.982909906x|
|binary.l1|4096|0.998839733x|0.973605296 to 1.024728211|0.967330719x|
|binary.l2|4096|0.993066813x|0.982414879 to 1.003834242|0.979721982x|
|binary.l8|1024|1.001333333x|0.995516279 to 1.007184377|0.996358704x|
|binary.l19|512|0.997905971x|0.983089037 to 1.012946223|0.984772441x|
|repeat.l1|65536|0.993002185x|0.933306421 to 1.056516186|0.939084532x|
|repeat.l2|65536|1.022565437x|0.962835956 to 1.086000233|0.957790191x|
|repeat.l8|512|1.011758586x|0.986221345 to 1.037957089|0.978735141x|
|repeat.l19|65536|1.014320387x|0.937639013 to 1.097272867|0.911232499x|

Generated sizes: planReuseWithIndex10097base ->10119V2 (V110407),findBest2045base ->2296V2 (sameV1),outlined matchAt752base ->1047V2,scan1089,extend229. Whole ELF .text2565133 ->2567053 (+1920,V2minusV1+1088). This scope includes layout effects and does not attribute control variation to one function.

Sources, policies, manifests, both implementation receipts, all raw samples/commands/oracles/disassembly retained. Small evidence/ archive excludes binaries/caches/source symlinks. No main/old evidence writes, full gate,commits,merge,push or formal docs. Finished Asia/Shanghai:2026-12-17T11:55:47.523396+08:00.
