# Zstd push decoder with block-local checksum updates

The 8 ordinary checksum-enabled targets decoded at **1.18149×** the d282 baseline (paired 95% interval **1.17605–1.18720×**) and **0.15304×** the matched libzstd throughput. The eight checksum-disabled conditions on identical compressed payloads measured **0.99230×** against baseline. The registered decision was **pass**.

The descriptive 95% interval for the checksum-disabled group was **0.98785–0.99689×**. Its lowest row, off-ooffice-full, was **0.98055× (95% interval 0.96928–0.98909×)**. The weakest of the six additional controls was on-ooffice-1m in stable mode at **1.09859× (95% interval 1.09385–1.10398×)**. The per-control floor is judged on its point estimate. [Group and weakest-row intervals](control-intervals.json)

All 14 initial control point estimates met the 0.98× floor, with a minimum of **0.98055×**. The registration called for no independent long-batch confirmation.

## Identical-payload comparisons

Each pair uses the original upstream-produced checked frame and the same bytes with the checksum flag cleared and four-byte footer removed. The fixed libzstd reference decoded both frames completely to identical plaintext. The pair ledger contains all wire identities, footer bytes and payload hashes. The checked and unchecked operating conditions used separate qualified triplets.

| Input | Checked candidate / baseline | Unchecked candidate / baseline | Checked baseline MiB/s | Checked candidate MiB/s | Checked libzstd MiB/s |
| --- | ---: | ---: | ---: | ---: | ---: |
| dickens-1m | 1.17253× | 0.98753× | 108.7 | 127.4 | 1,032.1 |
| dickens-full | 1.17292× | 0.99286× | 108.8 | 127.7 | 975.2 |
| ooffice-1m | 1.13857× | 0.98886× | 100.4 | 114.3 | 897.0 |
| ooffice-full | 1.14780× | 0.98055× | 107.5 | 123.4 | 866.2 |
| mr-slice | 1.15909× | 0.99482× | 132.2 | 153.2 | 1,130.6 |
| mozilla-slice | 1.27993× | 0.99919× | 651.1 | 833.3 | 2,938.4 |
| reymont-slice | 1.18671× | 0.99559× | 128.3 | 152.2 | 1,122.9 |
| samba-slice | 1.20001× | 0.99916× | 275.1 | 330.1 | 1,676.6 |

The six additional controls exercise caller-bound history and stable output on Dickens and ooffice, a cold ooffice 1 MiB decode, and a warm full Dickens decode with 64 KiB input/output caps.

| Additional control | Input cap | Candidate / baseline | Candidate / libzstd |
| --- | ---: | ---: | ---: |
| history-control · on-dickens-1m | 4,096 | 1.18705× | 0.11774× |
| stable-control · on-dickens-1m | 4,096 | 1.11527× | 0.11288× |
| history-control · on-ooffice-1m | 4,096 | 1.15525× | 0.12120× |
| stable-control · on-ooffice-1m | 4,096 | 1.09859× | 0.11292× |
| cold-control · on-ooffice-1m | 4,096 | 1.13202× | 0.12744× |
| 64k-control · on-dickens-full | 65,536 | 1.17386× | 0.13458× |

## Source, lifecycle and validation

The candidate is `863e6b94cf928ea86ff0b374fff28e6025ea77f3`, with complete source tree `ff6b9e12d6cdb4c5e6756ae6862ce84f39b64f64`. It updates the frame XXH64 state once for a contiguous output span from the block's sequence writer, preserving public progress and error boundaries. The baseline from the earlier push study is `d282c8fdd6fc8934c3e1a92be35df90a221726d7`, tree `7013c1f4294f6bea1f8d08a791b01a9d19b0a758`. The measured base and candidate shared objects have SHA-256 `8f05c9c46fcd99a57b8be076fbb81eb32ac4a9977fd52a08d833a3857b618503` and `6bea97e5bad2f7630f9fcea8ff76dfcf0d01d118add6c5f82017de345c0d0e99`. Both use Zig 0.16.0 ReleaseFast, x86-64 Linux, target `skylake+pku+sgx`, and the same ordinary bridge. The pinned upstream libzstd 1.6.0 shared object is `c76f4c4457df67a5e0c7bb6bb4f58b9857cf4f2cdd7925bfb9345daac4e6b83e`.

The registered public Vort operations are NativeIncrementalFrameDecoder.step and stepStable. Each child runs complete frames inside the same C runner. Its upstream counterpart uses buffered ZSTD_decompressStream, with stableOutBuffer and a fixed full-frame destination in stable mode. Warm contexts receive an out-of-clock warmup and are reset for each measured decode. Cold samples include creation and destruction. There are three measured frames per child for full files and seven for the other inputs in the main phase. The guard comparisons, whole-output memcmp and memory query are separate from the reported timing. The 22-row untimed contract also compared every public step status, consumed extent, newly published slice and final byte between both exact bridges. The final-source focused ReleaseSafe checksum test passed 14/14.

## Registered physical clock

This single-threaded development-host comparison used Intel Core i7-10700K CPU 6 and SMT sibling 14 under the historical shared coordinator lock. Every child required a preceding 200 ms idle interval for both CPUs, with no competing benchmark requesting that pair. Each planned role could receive at most ten waiting intervals inside the triplet. Both partial and completed rejected visits are archived. All three children in an admitted triplet needed SMT busy ticks at most 1%, minimum per-sample thread CPU/wall at least 0.95, maximum frame-batch spread at most 1.20, valid provenance, full input consumption, intact guards and exact output.

The main phase registered six different role orders per row and its terminal holds 132/132 qualified triplets across 416 attempted visits. Each triplet contributes three median frame durations. The 95% interval resamples whole qualified triplets within each row, aggregates eight equal-weight checksum-on log means, and uses 10,000 seeded draws. The target requires a geometric mean of at least 1.03× and a lower endpoint above parity. Each of the 14 controls must reach 0.98×. If an initial control fell below the floor, the plan prescribed eight longer independent visits for it and fixed anchors on-Dickens-1m and off-MR. No 20% repaired-cliff claim is registered.

The resource columns report observed Vort live/peak working bytes and fixed context separately, plus caller history where applicable. libzstd retained DCtx size includes its fixed context. The comparison excludes RSS, allocator overhead and harness copies. The archive retains every preflight, child report, failed visit, source receipt, correctness check and input identity. [Every row, interval and memory measurement](per-row.csv) · [Machine-readable decision](summary.json) · [Registration](protocol.json)

## Offline replay

Place this directory beside the published push-block-loop-clock-20261223 and push-buffered-output-study-20261223 archives and their published dependencies in docs/performance/zstd. Default replay recovers the actual three comparison implementations, all original reports and all input bytes. It validates the complete source proof and recalculates both published outputs. For another layout pass `--siblings PATH_TO_ZSTD_STUDIES`.

```sh
sha256sum --quiet -c SHA256SUMS
python3 -B verify.py
```
