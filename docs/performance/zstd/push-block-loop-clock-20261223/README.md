# Public Zstd push decoder with owned history, prepared tables and the block loop

The four registered warm 4 KiB conditions decoded at **1.91108×** the Vort baseline (paired 95% interval **1.90261–1.91872×**) and **0.11415×** the matched libzstd. The 16-condition matrix **passed** the registered throughput and control rules. All 12 control point estimates reached the floor, so the registration called for no independent long-batch confirmation.

The primary gain threshold was 1.03× with a paired lower endpoint above 1.0. The 20% cliff threshold evaluates the 4 KiB group and each affected operation separately. 4 of its four individual cases reached 1.20×. The control floor was 0.98×.

| Main condition | Baseline MiB/s | Candidate MiB/s | libzstd MiB/s | Candidate / baseline | Candidate / libzstd |
| --- | ---: | ---: | ---: | ---: | ---: |
| 0 · dickens-1m · owned/warm · 4,096 in / 4,096 out | 72.9 | 109.9 | 1020.1 | 1.50828× | 0.10774× |
| 1 · dickens-full · owned/warm · 4,096 in / 4,096 out | 71.6 | 108.0 | 968.2 | 1.50826× | 0.11153× |
| 2 · dickens-full · owned/warm · 65,536 in / 65,536 out | 100.2 | 113.7 | 976.6 | 1.13388× | 0.11638× |
| 3 · dickens-1m · owned/cold · 4,096 in / 4,096 out | 72.8 | 110.0 | 1020.5 | 1.51171× | 0.10779× |
| 4 · dickens-1m · bound/warm · 4,096 in / 4,096 out | 90.7 | 100.3 | 1026.0 | 1.10612× | 0.09779× |
| 5 · dickens-1m · stable/warm · 4,096 in / frame output | 92.7 | 106.2 | 1038.3 | 1.14579× | 0.10225× |
| 6 · ooffice-1m · owned/warm · 4,096 in / 4,096 out | 45.0 | 100.3 | 891.3 | 2.22724× | 0.11253× |
| 7 · ooffice-full · owned/warm · 4,096 in / 4,096 out | 40.7 | 107.2 | 853.5 | 2.63265× | 0.12557× |
| 8 · ooffice-full · owned/warm · 65,536 in / 65,536 out | 85.0 | 109.4 | 876.8 | 1.28781× | 0.12478× |
| 9 · ooffice-1m · owned/cold · 4,096 in / 4,096 out | 45.0 | 99.6 | 894.4 | 2.21463× | 0.11141× |
| 10 · ooffice-1m · bound/warm · 4,096 in / 4,096 out | 87.6 | 94.7 | 920.8 | 1.08064× | 0.10280× |
| 11 · ooffice-1m · stable/warm · 4,096 in / frame output | 87.2 | 97.1 | 943.4 | 1.11399× | 0.10292× |
| 12 · mr-slice · owned/warm · 4,096 in / 8,192 out | 85.8 | 133.0 | 1150.2 | 1.54894× | 0.11561× |
| 13 · mozilla-slice · owned/warm · 16,384 in / 4,096 out | 77.0 | 672.3 | 2965.0 | 8.73262× | 0.22675× |
| 14 · reymont-slice · owned/warm · 8,192 in / 8,192 out | 94.0 | 127.6 | 1125.2 | 1.35756× | 0.11343× |
| 15 · samba-slice · owned/warm · 32,768 in / 8,192 out | 92.3 | 278.8 | 1668.5 | 3.01916× | 0.16707× |

## Physical sampling

The main phase filled all 96 slots with six different orders of the baseline, candidate and reference per row. It kept 302 attempted visits and 833 child reports, including partial visits and physically rejected children. The lowest initial control ratio was 1.08064×.

A 45-second survey of all eight physical cores and their SMT siblings on this Intel Core i7-10700K found no alternate pair meeting the registered idle criterion. The controller waited until the earlier ring-and-tables campaign ended. A complete triplet then ran on CPU 6 under the historical shared lock, with CPU 14 as its SMT peer. Both CPUs needed positive, entirely idle or I/O-wait ticks in an immediately preceding 200 ms preflight before any timed child. Each role could wait for up to ten such checks. All three children had to satisfy sibling busy ticks at most 1%, minimum per-frame thread CPU/wall at least 0.95, maximum-to-minimum batch duration at most 1.20, and foreign benchmark exclusion. Every rejected or skipped visit and preflight remains in the raw ledgers. The site is a development host.

Each child timed complete frames inside the same C runner. Warm contexts were created and primed outside the measured spans, then reset for each frame. Cold contexts included creation and destruction in the measured work. Vort used the public NativeIncrementalFrameDecoder step/stepStable API. Stable output used one unchanged full-frame destination and the matching upstream stableOutBuffer. Other libzstd cases used its ordinary buffered DCtx. The first phase measured three frames per child for full files and seven for other cases. All children verified source immutability, guards, byte counts and complete output. A separate untimed check compared every returned input extent, output extent, status and newly written slice between both measured Vort images on all 16 rows.

Decoded throughput uses uncompressed bytes. The per-row file includes wire sizes and absolute rates. Each accepted triplet contributes its three median child times and two direct ratios. The interval resamples whole triplets within each row, recomputes the four equal-weight primary log means and uses 10,000 preseeded draws. Raw and summarized memory fields distinguish Vort live/peak working bytes, fixed decoder bytes and caller storage. The libzstd DCtx size includes its fixed context. The foreign peak and process RSS were outside this clock.

## Source and replay

The baseline was `273cc7a4f2e99630d2b5badda60684e8ca07103d`, compiled from `src` tree `241bd493b54fc6569820b19b596417d0230bb8d0`. The candidate was `d282c8fdd6fc8934c3e1a92be35df90a221726d7` with tree `7013c1f4294f6bea1f8d08a791b01a9d19b0a758`. Both used Zig 0.16.0 ReleaseFast for `skylake+pku+sgx` and the same ordinary production bridge. The baseline and candidate ELF SHA-256 values were `de2dab77deaa2eae100f1e5f1394a64ce93eb67ed522844c1d82e4b86e3eca09` and `8f05c9c46fcd99a57b8be076fbb81eb32ac4a9977fd52a08d833a3857b618503`. The runner resolved the pinned upstream libzstd 1.6.0 shared object `c76f4c4457df67a5e0c7bb6bb4f58b9857cf4f2cdd7925bfb9345daac4e6b83e`. The source proof applies the cumulative patch and recomputes both trees. The measurement compares the complete combined candidate against its registered production baseline. Component attribution needs a separate experiment.

The archive retains the complete source proof, exact executable identities, frozen input hashes, registration, all raw reports, both ledgers, independent confirmations when selected and the decoder correctness check. The published push-owned-history-screen-20261222 and push-ring-prepared-study-20261223 siblings supply original shared bytes, including the measured baseline ELF, unchanged runner and remaining frozen frame slices. The registered study indexed each shared artifact by its exact digest. Only the current experiment contributes timing samples to these results.

```sh
sha256sum --quiet -c SHA256SUMS
python3 -B verify.py
```

[Every row and resource scope](per-row.csv) · [Machine-readable estimates](summary.json) · [Registered matrix](plan.json)
