# Preserve dense terminal throughput while decoding small mixed-mode blocks once

The integrated source `5ba08ec6c49d57288d75b7cfa3bb9254c279e409` (Git source tree `7c31cc38b6cd6c563d5728319a25c14ac1c3de96`) passes the literal count, literal buffer and sequence state directly to the dense output function. Mixed and ordinary preparation use a separate small-output function. The eight, sixteen and sixty-four KiB dense output frames preserve their bounds, exact allocation order and terminal repeat-offset behavior. The previous b0cd0d33 implementation passed an aggregate containing those fields. The explicit parameters restore the dense loop instruction sequence from b725105d while keeping the new forms of small-member decoding.

## Direct release-baseline throughput

The baseline was `006bf8777640bf56691a16f9e439c8fc96315688`. Each Vort call allocated, decoded and released its output. Pinned default-assembly libzstd 1.6.0 at 01b7154f1172432f8abe9b3bb9909e14a1176b7d computed its output bound, allocated, decompressed, shrank and released. Inputs were independently encoded with known or omitted content sizes and fixed levels 3 and 19. The known/unknown pairs share identical block headers and compressed payloads. The CPU was an Intel Core i7-10700K on the shared development host. Vort used Zig 0.16.0 ReleaseFast, x86-64 skylake+pku+sgx and one decoding thread. Timing children ran on CPU 6 with SMT sibling 14 monitored; six execution orders followed two warmups.

The whole-corpus clock covered 12 Silesia files, 4/16/64 KiB prefixes and single or paired frames. The 144 unknown-size conditions, 24 known-size controls and 48 unknown 256-byte conditions each produced four qualified windows (864 of 1,367 attempts). Independent processes checked the entire plaintext and source identity. The fixed first observations and every subsequent attempt are in the release-clock archive.

| Scope | Rows | Candidate / 006bf877 | Candidate / libzstd |
| --- | ---: | ---: | ---: |
| All conditions | 216 | 2.10569× | 0.79651× |
| Unknown size at 4/16/64 KiB | 144 | **2.25116×** | **0.90138×** |
| Unknown size at 4 KiB | 48 | 2.61719× | 0.85251× |
| Unknown size at 256 bytes | 48 | 2.50207× | 0.54703× |
| Known-size controls | 24 | 0.99888× | 0.80400× |
| Historical nine dense-hit controls | 9 | 2.23058× | 1.08043× |

The fixed-row 95% interval for the 144-row improvement was 2.24783–2.25431×. Fifty of those 144 rows were faster than libzstd; the remaining gap to geometric-mean parity was 9.86%. Every primary point estimate exceeded the 0.98× baseline floor. The minimum was the SAO 64 KiB L3 single member at 0.98271×.

**Two independent long-batch results still fell below the control floor.** Nineteen release-baseline conditions ran all 114 registered long-batch slots. SAO 64 KiB L3 single measured 0.97760× (0.96021–0.98847×) and ooffice 64 KiB L3 paired measured 0.97986× (0.96123–0.99311×). Both involve members with more than 16 KiB regenerated literals. The initial, primary and independent results are preserved in first-and-confirmation-exceptions.csv inside the release-clock archive. Further work on those declines remains open.

A separate 30-condition comparison of the same revisions obtained 240 qualified windows in 423 attempts. Its four predeclared concatenations with two 64 KiB unknown-size members averaged **2.42377× baseline** (2.40378–2.45703×) and reached 1.03503–1.08580× reference throughput. The 26 controls averaged 1.06619× with a minimum of 0.98754×. All 30 measured glibc heap traces matched. Stack watermarks on guarded, twice-painted 4 MiB pthread stacks ranged from 53,368 bytes lower to 128 bytes higher. These resource measurements exclude process RSS.

## Restoring earlier fast rows

The comparison against `b725105d` used that revision's actual ELF, the same reference workload and the same 216 conditions. It completed 864 of 864 slots in 1,177 attempts. Every row exceeded 0.98× baseline. The nine formerly regressed dense rows averaged 1.00308× b725105d and 1.07795× reference. The original 44 additional short-header conditions averaged 2.13599× b725105d. The 144 unknown conditions averaged 1.32771× b725105d and 0.90181× reference.

A separate confirmation used the actual `b0cd0d33` ELF as its baseline, with 78 of 78 slots in 119 attempts. Its nine dense rows averaged 1.03025×. The ooffice 16 KiB L19 pair reached 1.00191× b725105d in the primary campaign and 1.04715× b0cd0d33 (1.04401–1.05029×) in the long-batch run. The four retained-benefit controls averaged 0.99913× b0cd0d33. The two baselines identify distinct experiments.

## Validation

The clock ELF, its source-mapped ReleaseSafe bridge and the unchanged semantic oracle matched earlier results on 907 inputs / 7,884 allocation-failure observations and 1,728 inputs / 15,179 failure observations. The two sets cover 1,991 distinct wires. All 432 Silesia cases and 1,792 upstream valid inputs matched the full original bytes. Additional observations include 24 actual across-block repeat-offset updates, 888 dual-live ownership checks, the 20 capacity/final-bit cases with 152 failure observations, and 1,168 existing stream contracts. The malformed four-literal section remained a pre-allocation CorruptFrame. Direct observations of the uninstrumented clock ELF covered the nine earlier dense-hit rows, fourteen members and zero fallbacks, in addition to separate mixed, ordinary and short dense admissions.

Each of the three ReleaseSafe targets (native ELF32 x86, emulated AArch64 musl and Node WASI) actually executed 23/23 focused tests through the architecture's public fallback. The production x86-64 kernels were covered by the native differential runs. Earlier experimental results and the stricter minimum-four-stream fix are described in the decode-small-mixed-20261222 package.

## Replay

Run `sha256sum -c SHA256SUMS` and `python3 -B verify.py`. The current-source, previous-dense-clock and release-clock archives contain the three actual timing campaigns, input and executable identities, raw results and replay instructions. The cross archive uses a binary delta from the adjacent decode-terminal-staging-20261222 source archive. The verifier recreates the exact historical gzip before checking every source blob, object and cross-test executable. The previous integrated contract archive supplies the original ten raw records and oracle library for byte-for-byte comparison. layout.patch.gz contains the production change from b0cd0d33.
