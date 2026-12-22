# Multi-block history pair in the Zstd staged segment executor

**Pilot decision: rejected.** On the registered Dickens full L19 weak row, direct throughput was 1.11920× baseline against a 1.20× repair target. Across Dickens 1 MiB L19, Dickens full L19 and Reymont full L3, the fixed-row paired geometric mean was 1.11546× [1.10825, 1.12170]. Advancement also requires at least 1.03× on that mean, a 95% lower bound above 1× and every control at or above 0.98×. This bounded continuation survey measures eleven fixed conditions. [Complete row table](per-row.csv)

| Condition | Qualified pairs | Candidate / baseline | 95% interval | Reference-normalized | Candidate / libzstd |
|---|---:|---:|---:|---:|---:|
| dickens-1m-l19 | 8/8 | 1.12328× | [1.11537, 1.13039] | 1.12069× | 0.59101× |
| dickens-full-l19 | 8/8 | 1.11920× | [1.09892, 1.14577] | 1.10848× | 0.62854× |
| reymont-full-l3 | 8/8 | 1.10398× | [1.09389, 1.11327] | 1.10939× | 0.62106× |
| dickens-1m-independent | 8/8 | 1.00475× | [1.00017, 1.00881] | 1.04194× | 0.61403× |
| dickens-full-independent | 8/8 | 1.00105× | [0.99709, 1.00512] | 1.00497× | 0.59588× |
| dickens-64k-l3 | 8/8 | 0.99984× | [0.99158, 1.00903] | 1.00401× | 0.56015× |
| sao-64k-l3 | 8/8 | 1.00067× | [0.99363, 1.00558] | 0.99648× | 0.38527× |
| sao-64k-l19 | 8/8 | 1.00195× | [0.99744, 1.00733] | 0.99922× | 0.49767× |
| mozilla-1m-l3 | 8/8 | 0.99694× | [0.98570, 1.00834] | 0.99989× | 0.45312× |
| mozilla-1m-l19 | 8/8 | 1.02255× | [1.01121, 1.03178] | 1.02744× | 0.58245× |
| mr-full-l19 | 8/8 | 1.15919× | [1.14198, 1.17642] | 1.15904× | 0.57912× |

## Exact change and gates

The baseline is the first-output-block correction at ef95dd5b7703d336fb29acec20d7b7208927bcf3, represented by plain ELF SHA-256 765b4bc45f6d879372188a80a39387d952d442c8a5b868b8d79d494bc8a397f2. The candidate ELF SHA-256 is a5345474c3491465e76290f07802de1d0f87e3e15b3d0053411cb0632e2cf175. The previous rejected single-span change was excluded. The candidate extends paired literal/match copying into previous block history only where the current staged segment supports a bounded pair, the retained history is valid, and sixteen source bytes lie in a single initialized, disjoint physical span. First-output execution retains its own instantiation. The f48-relative patch and the increment over the baseline were applied independently and produced the actual candidate source. The benchmark root is byte-identical. [Incremental patch](implementation/history-over-first.patch) · [Source-owner receipt](implementation/ready.json)

Before acquiring the physical clock, both executable identities, source-owner test results, actual retained-history coverage and the same-decoder retry evidence were checked. The implementation diagnostics recorded 43,335 / 537,445 actual history pairs on Dickens 1 MiB/full L19, 3,985 same-decoder retries and 27 ReleaseSafe tests. All eleven frozen wires were checked against their complete source plaintext using pinned libzstd 1.6.0 (SHA-256 8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b). Independent-member controls use the same target-sized Dickens plaintext with 16 or 156 separately encoded one-block sources. Each member was regenerated and checked.

## Physical policy

On an Intel i7-10700K, Zig 0.16.0 ReleaseFast for x86_64-linux-gnu with skylake+pku+sgx, each child alternates Vort ZstdSourceSinkDecoder.init+pump and retained libzstd ZSTD_DCtx_reset(session_only)+ZSTD_decompressStream over the same immutable input and verified output. Both callbacks use 64 KiB caps and one decoder thread. The published libzstd 1.6.0 was built from 01b7154f1172432f8abe9b3bb9909e14a1176b7d with default assembly, GCC 11.4.0 and -O3 -DNDEBUG -march=skylake -fPIC. Warmed workspaces are equal across baseline/candidate children; JSON reports identify decoder, context and retained buffer sizes. Each child has two paired warmups and six paired measured batches with 128, 24 or four decodes per side for 64 KiB, 1 MiB or full files.

The shared CPU 6/14 lock was requested after source-owner admission. A 100 ms idle sample on sibling CPU 14 and external matched.py exclusion precede each real adjacent wall-clock pair. Each of the two children must have CPU/wall ≥0.95, sibling busy ≤1% and a maximum/minimum time within 1.20× for both implementations' measured batches. Eight B/C slots per condition have balanced order. Direct throughput is baseline Vort median elapsed / candidate Vort median elapsed. Bootstrap intervals resample the same eight paired epochs with 10,000 fixed-seed draws. A separate ratio pairs each child's own reference. One hour after the first successful lock acquisition, 880 actual pairs or three complete phases bound the campaign. Incomplete rows never produce a qualification decision.

88/88 slots were accepted in 547 attempts (1094 actual children). 1,107 unsuccessful idle tick checks launched no child. All lock receipts, raw reports, every rejected pair and preflight samples remain in the package. The archive includes the full MR L19 control. Shared original wires, baseline and reference derive byte for byte from the prior clock archive; the candidate is restored from its exact reversible binary delta. Run `python3 -B verify.py` here to recompute the results from all original child and host receipts. The compressed observations include the candidate binary delta and a hash index for shared files. Reconstruct and execute the entire original acquisition layout with `python3 -B restore.py --previous /path/to/previous/observations.tar.xz`. The preceding single-span acquisition archive must match the SHA-256 recorded in the restore index. Source patches, matched callback contracts and PMU diagnostics are included. The production decoder continues to use the first-output specialization.
