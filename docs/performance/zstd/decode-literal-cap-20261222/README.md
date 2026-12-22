# Check terminal literal capacity before constructing the decode tree

Source `f48ce57ea4dc59a4d22bde23fb50b1183c8e4dc8` (tree `efc64c92d4f2119e4103783d78bb13cd732f41f3`) checks the regenerated literal count immediately after parsing the literal header in a speculative terminal-member decode. If that count exceeds the available literal storage, the member falls back before constructing the Huffman tree. The public parser otherwise retains its original checks and error order. On SAO 64 KiB L3 the actual ELF constructed two trees per call, down from three on 5ba08ec6. The ooffice/osdb pair constructed four, down from six. Each member has more than 16,384 literals.

## Allocating decode

Vort and default-assembly libzstd 1.6.0 (`01b7154f1172432f8abe9b3bb9909e14a1176b7d`) decoded identical inputs in one thread, allocating and releasing each output. The reference used decompressBound, allocation, decompression, shrink and release. The two Vort libraries and reference ran all six role orders within each measured child after two warmups. The 12-file Silesia corpus covered 4/16/64 KiB prefixes at levels 3 and 19, single-member and two-member inputs. It also included predeclared known-size controls and tiny unknown-size inputs. The host was an Intel Core i7-10700K with CPU 6 and observed SMT sibling 14, running Linux x86-64. Vort was built with Zig 0.16.0 ReleaseFast and skylake+pku+sgx. Every batch verified the complete output and the input identity.

| Conditions | Rows | Candidate / 006bf877 | Candidate / libzstd |
| --- | ---: | ---: | ---: |
| Unknown size, 4/16/64 KiB | 144 | **2.25537×** | **0.89971×** |
| Unknown size, 4 KiB | 48 | 2.62749× | 0.85237× |
| Unknown size, 256 B | 48 | 2.51277× | 0.54655× |
| Known-size controls | 24 | 0.99777× | 0.80024× |
| All conditions | 216 | 2.11005× | 0.79495× |

The official full matrix obtained all 864 qualified slots in 2,271 attempts. For the 144 unknown-size cases the fixed-condition 95% intervals were **2.25047–2.25962×** baseline and **0.89735–0.90206×** reference. Fifty-two of 144 rows exceeded reference throughput. The top-level known-size samba 64 KiB L19 single-member estimate was **0.97209×** release baseline (0.93013–0.99805×), below the 0.98× floor. Its individual windows were 0.99828×, 0.99783×, 0.98662× and 0.90860×. All original and follow-up observations were kept.

The independent long-batch confirmation used 4 MiB per role per timed batch. All 21 conditions received six qualified windows (126 of 192 attempts), including samba at **0.99139×** (0.98719–0.99521×). SAO 64 KiB L3 single improved to **0.99259×** the release baseline (0.99076–0.99447×), and ooffice 64 KiB L3 paired to **1.00177×** (1.00028–1.00309×). Separate matched observations directly against 5ba08ec6 gave **1.01065×** and **1.00693×** on those two conditions. All 14 old-fast, boundary and related controls in the latter comparison had four qualified slots and exceeded 0.98×; together they averaged 1.00147×. The two workloads still reached approximately 0.48× and 0.34× reference throughput in the full corpus clock.

The separate 30-row release comparison measured **2.41546×** baseline (2.39938–2.44116×) on four designated two-member 64 KiB targets, with a minimum control of **0.98861×**. All 30 current and baseline glibc allocation traces matched. Guarded-stack high-water is recorded per role and row in current-source. These results use identical compressed payloads; no encoding or ratio tradeoff contributes to the improvements.

## Caller-buffer decode

A separate matched 144-condition operation covered all 12 Silesia files at 64 KiB, 1 MiB and full size, levels 3 and 19. Cold calls used caller-provided output. Primed runs retained decoder context. Fixed first observations gave 0.99471× reference for cold calls and 1.02802× for primed calls. The 70/72 cold and 71/72 primed physically qualified rows yielded **0.99463×** and **1.02537×** respectively. The remaining three conditions exhausted their attempts. The additional launch set tested 52 potential weak rows in 224 independent children. Twenty-three repeatedly measured below 0.98× under the registered rule. Mozilla 1 MiB L3/L19 cold and primed medians ranged from 0.85166× to 0.85915×. Samba 1 MiB L19 primed measured 0.89044×. These observations use a different API lifecycle from the allocating matrix.

## Ordinary streaming callbacks

The same f48ce57e source ran the public source/sink initialization and pump operation against a retained libzstd stream decoder under matching input/output transfer limits. Eight wires covered four Silesia prefixes, 64 KiB or 1 MiB per frame, at levels 3 and 19. With 4 KiB transfer caps the physically qualified throughput ratio was **0.47907×** reference (0.47753–0.48053×), with 664.4 versus 1,386.8 MiB/s. With 64 KiB caps it was **0.47075×** (0.46906–0.47242×), with 665.2 versus 1,415.4 MiB/s. The final independent run filled all 64 slots in 73 attempts. Per-row ratios spanned 0.41602–0.54970× and 0.40036–0.56171×, respectively.

The first coordinator's Python timeout-wait inflated some outer process wall times after the child had finished and over-rejected short windows. The archive preserves its 603 attempts and fixed first observations. The corrected coordinator used blocking waitpid plus an external watchdog, with the same acceptance limits, pinned core and internal timing operation. The two runs have separate receipts and all callback, retained-workspace and output observations are preserved.

## Validation

The subsequent rebase incorporated upstream Deflate commit 06070415. Only src/deflate.zig and its new regression test differed from the verified source snapshot across the checked library, build and tool inputs. All Zstd inputs matched exactly. All allocated ELF sections, including their addresses and contents, were identical in the measured and rebuilt ordinary source/sink executables, allocating decoder libraries and caller-buffer benchmark executables. The full result above is bound to its pre-rebase source. The merged codec scope and post-rebase checks are recorded in rebase/scope-and-checks.json.

The integrated full ReleaseSafe verification completed with Build Summary: 573/573 steps succeeded; 6567/6569 tests passed (2 skipped). The executed root test binary had SHA-256 22b323ed665b6c8ddec53f256825756a3312e350a70ab4043cc4f81978bfb9bd. The first attempt began with two empty, source-isolated Zig caches. Linux killed the root test compiler under memory pressure. The full retry ran with -j1 and reused only these same private caches at the identical source tree. It had no pre-existing root test binary. The retry compiler command, executed binary identity, eight regression names, final exit status and full verbose log are in verification.json and release-gate.log.gz. The first exit status, kernel record and full initial log are retained in release-first-attempt.json and release-first-attempt.log.gz.

The ReleaseSafe and actual ReleaseFast decoders matched the earlier strict baseline on both archived boundary sets (907 inputs / 7,884 allocator observations and 1,728 inputs / 15,179 observations), all 432 Silesia cases, 1,792 upstream streams, 1,168 other stream error and allocation outcomes, and 24 continuing-block repeat-offset witnesses. Twelve inputs traced the actual early-exit call sequence. Twelve raw observation files matched the preceding layout. On 90 additional wire conditions all 789 injected allocation outcomes matched. Eighteen threshold and error-priority inputs supplied another 128 allocator observations. A valid 16,385-literal member decoded through the fallback, and truncated inputs retained TruncatedFrame before the first output allocation.

The x86-64 focused ReleaseSafe validation passed 14/14. Three cross-target binaries (ELF32 x86 native, AArch64 musl QEMU, Node WASI) each actually ran 23/23 tests. Their public production routes take the ordinary member decoder. A direct unguarded test also exercised capacity 1,769 versus 1,770, the tree state before and after successful parsing, and the public truncation contract. The source tree, actual ELF/WASM identities and outputs are in the cross and contracts archives.

## Additional experiment

A different experiment placed regenerated literals in the tail of the same private staging array that would hold the block output. Checked overlap-safe copying reduced the stack peak on six oversized single members from 218,544 bytes to 85,288–87,880. All heap traces matched. Per-call retired instructions fell 36.0% on x-ray L3 and 12.6% on SAO L3 but rose 22.7% on x-ray L19 and 14.8% on SAO L19. The generic tail-overlap implementation remains an experiment. Its 673 validity/error inputs and 5,499 allocation-failure observations are preserved with the PMU results. No clock claim was made from that screen.

## Replay

Use `sha256sum -c SHA256SUMS` and `python3 -B verify.py` here. The release-clock archive contains both real-clock baselines, the predeclared controls, full raw attempts, actual binaries or binary hashes and per-condition tables. Caller-buffer, cross and allocator contract receipts are independently verifiable. The cross verifier reconstructs the historical source archive from decode-terminal-staging-20261222 and cross-source.delta.gz. The two earlier contract packages supply exact reference artifacts and byte-identical observations. capacity.patch.gz is the production change relative to 5ba08ec6.
