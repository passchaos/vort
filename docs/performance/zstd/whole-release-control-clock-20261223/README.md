# Zstd retained whole-frame release control

Corrected / baseline throughput was **0.99136x [0.98190, 1.00007]** across eight retained whole-frame workloads. Against the same libzstd children the baseline reached **0.96108x [0.95651, 0.96564]**, and the corrected source reached **0.95277x [0.94444, 0.96051]**. All eight controls passed the preregistered 0.98x decision. The main-phase intervals cross the 0.98 threshold on dickens-1m, dickens-full, ooffice-1m, mozilla-slice, reymont-slice, samba-slice. [Decision and phase totals](summary.json) / [All row rates and paired intervals](rows.csv)

| Phase | Case | Qualified | Baseline MiB/s | Corrected MiB/s | libzstd MiB/s | Corrected / baseline [paired 95% interval] |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| main | dickens-1m | 6/6 | 1110.0 | 1081.6 | 1073.3 | 0.97440x [0.94977, 0.99700] |
| main | dickens-full | 6/6 | 1007.7 | 999.5 | 1017.2 | 0.99186x [0.97134, 1.00405] |
| main | ooffice-1m | 6/6 | 947.3 | 927.6 | 987.2 | 0.97922x [0.92735, 1.01514] |
| main | ooffice-full | 6/6 | 876.7 | 883.1 | 945.2 | 1.00721x [0.99275, 1.02280] |
| main | mr-slice | 6/6 | 1208.0 | 1209.6 | 1221.5 | 1.00137x [0.99113, 1.01391] |
| main | mozilla-slice | 6/6 | 3159.7 | 3172.6 | 3760.3 | 1.00406x [0.97939, 1.02926] |
| main | reymont-slice | 6/6 | 1230.7 | 1208.3 | 1186.3 | 0.98174x [0.96376, 0.99968] |
| main | samba-slice | 6/6 | 1845.4 | 1829.8 | 1992.9 | 0.99153x [0.95865, 1.01535] |
| confirm | dickens-1m | 6/6 | 1133.4 | 1114.4 | 1099.5 | 0.98325x [0.97418, 0.99297] |
| confirm | ooffice-1m | 6/6 | 956.2 | 960.8 | 992.3 | 1.00481x [0.99086, 1.01949] |

dickens-1m confirmed at 0.98325x. Its 95% interval remains below parity. The point estimate is the preregistered release statistic. [Separate confirmation rows](rows.csv)

The ledger retains 130 attempted visits, 364 child processes and 3486 measured decodes including physically rejected attempts. [Physical totals](summary.json)

## Scope and acquisition

This control compares the measured whole-frame caller-buffer ELFs for baseline Vort 273cc7a4 (source tree 241bd493) and corrected Vort cafdc358 (source tree b7023b78). The same ReleaseFast Zig 0.16.0 bridge calls NativeFrameDecoder.decodeIntoSlice. The reference is libzstd 1.6.0 at 01b7154f, using ZSTD_decompressDCtx. All three roles run the same C driver. Each process owns one retained decoder and one full-sized caller destination. The single warm-up, input and destination preparation, allocation/deallocation, checksum-independent bytewise comparisons and guard checks occur outside the codec timer. Each checked input carries the original frame content checksum. The eight frozen inputs are the two Dickens sizes, two OpenOffice sizes and the MR, Mozilla, Reymont and Samba slices used in the earlier descriptive whole-frame study. [Build identities](identity.json) / [Frozen input metadata](fixtures.json)

The historical build directories match all 2,468 baseline and 2,470 corrected source files to their respective Git trees. Each variant also reproduced its original 23 executable sections and all 39 allocated sections from the same absolute source path with the same Huffman object. The two frameDecode symbols themselves differ (12,061 vs 12,239 bytes), so preserving the public API and near-identical retired-instruction counts does not establish equal throughput. [Original build commands and same-path proof](identity.json)

The Intel i7-10700K acquisition ran on logical CPU 6 with SMT sibling 14. The coordinator stayed on CPU 0. The preceding 22-row push clock and any required confirmation reached a terminal status before this study began. The before-lock and per-child prechecks require positive entirely idle/iowait ticks on both siblings over 200 ms. An exclusive flock on the same registered inode covers the three child roles. Each retained child needs at most 1% sibling busy ticks, at least 95% thread CPU/wall time for every measured decode and at most 1.20x maximum/minimum wall-duration spread. A failed or partial triplet does not advance its role-order slot. Complete successful decodes additionally require exact output length, all original output bytes, unchanged compressed input and both destination canaries. [Frozen protocol](plan.json) / [Every precheck, visit and raw child](observations.tar.xz)

Each row acquires six qualified baseline/corrected/reference triplets, one for each role permutation. A row ratio is the geometric mean of paired median wall times. All three ratios use the same triplets. The eight-row main result weighs rows equally. Confidence intervals use 10,000 within-row whole-triplet bootstrap draws and represent the observed sample variation on this host. Any main estimate below 0.98x requires six newly acquired independent triplets with longer per-child batches. Triggered rows use their own confirmation decision. The report retains both phases and does not pool selectively confirmed rows into the main aggregate. [Statistical registration](analysis-registration.json) / [Offline audit](audit.md)

The earlier shared-CPU ratios came from different batches. The direct paired ratio and its interval above answer this cross-API control. The result applies to these two builds, these inputs and warmed caller-owned whole-frame decode. No Go decoder or incremental push call enters any triplet.

## Reproduction

Run `python3 -B verify.py` from this package in a Vort checkout. The default read-only check restores all eight wires and plaintexts, the four measured ELF images, all successful and rejected visits, and phase selection. It repeats the independent gate and confidence intervals offline. `--restore EMPTY_DIRECTORY` keeps all original records. `--smoke` replays the original ELFs on CPU 2 using every full input. The published sibling packages supply the baseline whole image, unchanged C driver, pinned libzstd and original wires.
