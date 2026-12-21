# Bounded unknown-size member decoding for mixed sequence modes

The integrated candidate is `b0cd0d33548c5f5ad394694571e74cfb46e99223`, source tree `09e4269a7ca9199d569739b07d06b206303f8ea6`. It preserves the dense terminal path, admits short four-stream blocks using their literal and sequence headers, and uses a bounded 8 KiB slot for other small members. Eligible mixed sequence modes can consume the result of the existing four-stream Huffman decoder. Successful trials allocate and append only after consuming the full compressed block. A declined or invalid trial returns to the ordinary decoder with the initial frame state. The conditional use of the 16 KiB output slot remains confined to the short dense path.

## Direct release comparison

The previous release candidate was `006bf8777640bf56691a16f9e439c8fc96315688`. The two subsequent standalone experiments b725105d and 025a397f had each failed a non-regression confirmation. The integrated candidate was measured directly against 006bf877. A separate comparison against b725105d isolates the effect on previously fast dense blocks.

Both full clock campaigns used frozen Silesia prefixes at 4, 16 and 64 KiB per member, levels 3 and 19, single members and concatenations of distinct adjacent corpus files. They included 24 preselected known-size controls and 48 unknown-size 256-byte targets. The shared i7-10700K used CPU 6 with SMT sibling 14, Zig 0.16.0 ReleaseFast for Linux x86-64 skylake+pku+sgx, and one decoding thread. Vort and the pinned default-assembly libzstd 1.6.0 comparator allocated and released output in every call. Libzstd determined the output bound and shrank excess capacity. Each child validated complete output and source identity. The two Vort builds and the reference shared a process with six interleaved execution orders after warmup. All original observations and rejected children are retained.

| Direct comparison with 006bf877 | Conditions | Candidate / previous release candidate | Candidate / libzstd |
| --- | ---: | ---: | ---: |
| All unknown-content-size conditions | 144 | **2.2436×** | **0.8943×** |
| 4 KiB unknown | 48 | 2.6213× | 0.8472× |
| Unknown 256 B controls | 48 | 2.5240× | 0.5475× |
| Known-size controls | 24 | 0.9988× | 0.8030× |
| Nine previously fast dense rows discussed below | 9 | 2.1904× | 1.0511× |

All 216 conditions obtained four qualified windows (864 of 1,128 attempts). The fixed-row 95% interval for the 144 unknown-size throughput ratio was 2.2401–2.2468× baseline. All 216 primary point estimates exceeded 0.98×. A separate 4 MiB long-batch comparison completed 52/52 slots across thirteen predeclared rows, including all nine previously fast dense conditions. In a further sensitivity check the SAO 64 KiB L3 single-member row reached **0.97882×** in five of six qualified slots. Its original four-slot result was **0.9855×**. The sensitivity check retained the missing slot and the original result. A small regression on that condition remains plausible.

The earlier 30-condition matrix directly compared the same two source revisions with a distinct harness and four target concatenations of 64 KiB members. It obtained 240 of 429 windows. The four targets averaged **2.36263×** 006bf877 (2.30193–2.39524×), and the minimum of 26 control results was 0.99286×. Each target’s candidate and reference MiB/s was respectively 1,337/1,301, 1,147/1,065, 1,857/1,781 and 1,876/1,746 for Mozilla/Dickens L3/L19 and Samba/XML L3/L19. The corresponding paired reference ratios ranged from 1.0293× to 1.0774×. These four inputs represent a subset of the 12-file corpus.

## Comparison with the dense-only staging experiment

The separate 216-condition campaign against **b725105d** obtained 864/864 qualified slots in 1,251 attempts. It measured 1.32039× baseline and 0.89477× reference on all 144 unknown conditions. The 48 unknown 4 KiB conditions measured 2.13350× baseline and 0.85092× reference. The 48 tiny conditions improved 2.52910×. On x-ray 4 KiB L3, the single-member and paired forms reached 5.26745× and 4.24819× b725105d, respectively, or 0.58154× and 0.68309× libzstd. Independent longer batches replicated the improvement.

Nine earlier dense-hit conditions in this matrix fell below 0.98× b725105d. For example, ooffice 16 KiB paired L19 was 0.9540× (0.9492–0.9597×) and L3 was 0.9608× (0.9595–0.9623×). The worst point estimate was 0.9242× for osdb 64 KiB paired L19, with a wider interval of 0.7958–0.9971×. These regressions remain visible independently of the direct release-baseline improvement.

## Validation

All 30 glibc heap traces matched the release baseline, with zero outstanding output after release. The separate 4 MiB guarded pthread stack probes showed per-row changes between 53,336 bytes less and 128 bytes more. The scope includes the tested bridge, explicit allocator and public decoder. Process RSS and allocator metadata are outside the painted-stack measurement.

The exact native ReleaseFast DSO, a separately built ReleaseSafe bridge and the strict baseline matched on the two original matrices of 907 inputs / 7,884 allocation frontiers and 1,728 inputs / 15,179 frontiers (1,991 distinct wire hashes collectively). All 432 Silesia cases, 1,792 upstream inputs and 1,168 other error and allocation observations passed. The formal source rejected a malformed four-stream input with just four declared regenerated literals before any allocation. Both builds of the historical materialization prototype had incorrectly returned seven bytes. A valid eight-literal comparator returned the expected bytes. The tests also cover published repeat offsets across 24 two-block cases, 888 dual-live-output ownership checks and 20 output-capacity/bit-end cases with 152 failure frontiers.

The native x86-64 focused integrated tests passed 28/28. Native ELF32 x86, emulated AArch64 Linux musl and Node WASI each executed 23/23 focused tests. The first x86 cross screen omitted a lazily imported short-header classifier test; the corrected wrapper explicitly imported it and all three final binaries include it. The non-x86-64 production dispatch selected the ordinary member decoder. The coverage and binary receipts distinguish direct test coverage from native optimized dispatch.

## Replay

Run `sha256sum -c SHA256SUMS` and `python3 -B verify.py` to verify identities and recompute the stored results. The current-source archive is the 30-row clock. The release-clock and preceding-source-clock archives contain the two 216-row clocks. The contracts and cross archives preserve the original commands, outputs and measured executables. To avoid storing another copy of unchanged source, the verifier reconstructs the exact cross source archive using the adjacent decode-terminal-staging-20261222 package and cross-source.delta.gz. Git and gzip are required. The net production patch applies to 006bf877.
