# Zstd source/sink first-output-block FSE admission

The release owner's performance review for this candidate **passed** on the frozen development host. The full originally registered 64 KiB group reached **1.17736×** the f48 Vort baseline and **0.51929×** its matched libzstd 1.6.0 reference. The 48 disjoint-offset conditions reached **1.10856×** f48. The sole primary point estimate below 0.98× reached 0.99368× in independent confirmation (95% interval 0.95770–1.02396). All 72 corrected extended conditions reached the 0.98× point-estimate floor. The registered rule therefore called for no further extended confirmation.

Intel Core i7-10700K, single thread, ReleaseFast, retained workspaces and 12 Silesia files. Full input, wire, CPU policy, software and memory identities appear in [METHOD.md](METHOD.md).

| Measurement epoch | Conditions | Qualified slots | Adjacent attempts | Rejected attempts | Child reports |
| --- | ---: | ---: | ---: | ---: | ---: |
| primary | 80 | 320 | 683 | 363 | 1366 |
| confirmation | 10 | 60 | 671 | 611 | 1342 |
| previous-extended | 72 | 288 | 1087 | 799 | 2174 |
| extended | 72 | 288 | 2840 | 2552 | 5680 |

## Matched throughput

Direct estimates compare Vort before and after this patch. The last column gives candidate throughput divided by the matched upstream throughput. The 95% bounds resample the four fixed slot epochs in the two main matrices.

| Epoch | Group | Candidate / f48 (95% interval) | Candidate / libzstd |
| --- | --- | ---: | ---: |
| primary | original-64k | 1.17736× (1.17163–1.18222) | 0.51929× |
| primary | original-1MiB | 1.02001× (1.01918–1.02140) | 0.47772× |
| primary | history | 1.00003× (0.99456–1.00631) | 0.41818× |
| primary | independent-offset | 1.10856× (1.10535–1.11202) | 0.49835× |
| extended | full-size-64k-cap | 1.01043× (1.00673–1.01298) | 0.51413× |
| extended | 1MiB-64k-cap | 1.01761× (1.01502–1.01973) | 0.48728× |
| extended | 64KiB-4k-cap | 1.17405× (1.16972–1.17863) | 0.53900× |

## Controls and independent confirmations

Each direct point estimate below 0.98× is retained with the phase that produced it. Historical and corrected extended epochs use separately measured comparisons to f48. The full row identities, confidence bounds and both candidate/reference series are in [extended-comparison.csv](extended-comparison.csv).

| Epoch | Condition | Direct / f48 |
| --- | --- | ---: |
| primary | mozilla-offset2097152.32768.L3.cap65536-staging | 0.96115× |
| previous-extended | dickens.full.L3.cap65536-staging | 0.97685× |
| previous-extended | dickens.full.L19.cap65536-staging | 0.86245× |
| previous-extended | mr.full.L19.cap65536-staging | 0.95806× |
| previous-extended | reymont.full.L3.cap65536-staging | 0.94611× |
| previous-extended | dickens.1048576.L19.cap65536-staging | 0.97754× |

For each primary or corrected extended below-floor condition, the corrected independent runs returned the following direct estimates.

| Condition | Source epoch | Long-batch / f48 |
| --- | --- | ---: |
| mozilla-offset2097152.32768.L3.cap65536-staging | primary | 0.99368× |

## Dickens and the first block

In Dickens 1 MiB L19, all 11 blocks satisfied the earlier FSE table criterion. The corrected public execution entered the optimized kernel only at wire offset 12. Admission checks whether the current member has produced any output. A legal empty first physical block preserves eligibility for the following block, as observed in the x86-32, AArch64 and WASI runs. The other ten blocks had 47,296 matches beginning in previous frame history. The benchmark published the exact 1 MiB in 19 writes. The per-block counter output is in [per-block.csv](per-block.csv).

| Epoch | Dickens 64 KiB L3 | Dickens 1 MiB L19 | Dickens full L19 |
| --- | ---: | ---: | ---: |
| previous-long | 1.38387× | 0.96971× | — |
| primary | 1.38709× | 1.01362× | — |
| confirmation | 1.38475× | 1.00365× | — |
| previous-extended | — | 0.97754× | 0.86245× |
| extended | — | 1.01435× | 0.99858× |

The cold ReleaseSafe build of the frozen source revision `ef95dd5b7703d336fb29acec20d7b7208927bcf3` completed all 573 steps with 6,569 of 6,571 tests passed and two skipped. The recorded root run passed 6,302 tests and skipped two. Its executed ELF SHA-256 was `e1b1e3961f9a1ebf4144512748855c75d2c3d189d10fc40dd3aa27ba03750878`. The release owner records subsequent Git integration and publication separately.

87 native public conditions, 3,324 failure/retry ordinals, 46 actual first-output entries and six cross-platform executables were verified. The default replay reconstructs the exact corrected source tree and all measured binary images. The 72 larger-matrix wires were also independently regenerated with the pinned libzstd and matched byte for byte.

[All absolute rates and retained bytes](throughput.csv) · [Machine-readable timing results](results.json) · [Release owner performance decision](publication-review/performance.json) · [Corpus verification](corpus-verification.json) · [Replay instructions and scope](METHOD.md)
