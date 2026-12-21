# Unspecified content size on a single compressed block

Each row decodes and releases two concatenated 64 KiB frames. Each frame has exactly one compressed block. The known and unknown versions have identical three-byte block headers and identical compressed payloads. Their frame headers differ by one byte per member. This comparison isolates the public behavior selected by those header differences, including sizing, capacity and allocation behavior. The four pairs span Mozilla/Dickens and Samba/XML, levels 3 and 19. Vort used 006bf877, source tree 5a04d9de2b9c8ec25ae4f79762ad32b95275d8e0. The pinned comparator was default-assembly libzstd 1.6.0. Input, plaintext and binary hashes are in plan.json.

| Pair / level | Vort known instructions | Vort unknown instructions | Extra Vort instructions | Extra reference instructions | Unknown user cycles in preflight | Unknown user cycles in output execution |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| primary-L3 | 1,487,017 | 3,254,166 | 1,767,148 | 68 | 51.38% | 47.68% |
| primary-L19 | 1,729,952 | 4,558,403 | 2,828,451 | 68 | 63.81% | 35.20% |
| heldout-L3 | 1,043,467 | 2,282,366 | 1,238,899 | 68 | 53.67% | 44.35% |
| heldout-L19 | 1,110,406 | 2,399,759 | 1,289,352 | 68 | 51.64% | 46.97% |

Each process measured 96 public calls in each of six post-warmup batches. Both perf counters ran for the entire enabled interval. Reversing the process order gave a maximum difference of 6.77 retired instructions per call across the sixteen role/header/corpus combinations. Each batch checked its last complete output, verified every decoded length and checked input identity after release. The instructions include that final plaintext comparison. The reference performed decompressBound, output allocation, decompression, shrink and release.

For cycles, Linux perf recorded user-mode hardware events at 997 Hz with the last-branch call graph in separate processes using the exact Vort bridge. The analysis joins each event’s actual IP to its corresponding branch trace by order and period. A branch trace alone can expose a function entry instead of the sampled instruction. ELF program headers supplied the load-offset correction, and llvm-symbolizer resolved the actual instruction and inlined caller chain. The percentage denominator includes the whole profiled process. For the four unknown-size conditions 0.47–1.52% of weighted periods remained in other or unresolved work. CPU 2 on a shared i7-10700K was used for diagnostics. These counts and attribution estimates do not provide a dedicated-host clock comparison.

The table and header reuse trial still decoded all sequences twice and gained 1.04528× across these targets. The retained-literal trial decoded the Huffman literals once and gained 1.16038×. The measured preflight totals include validation of repeated offsets, sequence fields and Huffman stream ends before the output allocation. A one-pass candidate must preserve those results and allocation ordering.

The profiles archive contains the sampled Vort ELF, original perf records, exported IP and last-branch traces, source-resolution table, raw PMU batches, reversed-order repeat and collection drivers. The two screen archives carry their own input and executable identities, raw attempts, memory and correctness observations. Run `sha256sum -c SHA256SUMS` and `python3 -B verify.py` here with llvm-symbolizer-14 installed to recompute all eight profile summaries.
