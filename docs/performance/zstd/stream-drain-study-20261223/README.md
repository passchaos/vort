# Zstd stream output delivery

Vort and Facebook libzstd reported identical bytes consumed, bytes written and frame-completion status at **every public step** on eight registered push schedules and a separate 20-condition output-capacity sweep. They did different amounts of work inside those boundaries. On the four Dickens and OpenOffice 4 KiB schedules, steps producing output while consuming zero input accounted for **69.89–70.56%** of Vort's measured frame instructions and **0.76–0.86%** of libzstd's. Growing only the output offer from 4 KiB to the full plaintext length saved **1.39–5.70%** of Vort's frame instructions across the five swept inputs. With an entire frame of output capacity available, Vort still retired **3.40–6.30 times** as many instructions. [Recomputed counts and ratios](summary.json)

## Native push, CPU 7

Each implementation received the same frozen checksummed wire and the same input/output boundaries. Offers stop at the next absolute chunk boundary or the frame's end. Vort used its ordinary owned-history push decoder. Facebook libzstd used `ZSTD_decompressStream` with a retained DCtx and a maximum window. Each visit included a guarded complete warmup followed by one measured decode on that same context. The second epoch reversed both row and role order. The observer verified each returned output fragment and its untouched suffix, then checked the complete plaintext and guards. The two epochs and two implementations reproduced each condition's whole sequence of public transitions.

| Registered input | Input/output offer (KiB) | Plaintext delivered by zero-input output steps | Vort instruction share | libzstd instruction share |
| --- | ---: | ---: | ---: | ---: |
| Dickens 1 MiB | 4/4 | 87.50% | 69.89% | 0.77% |
| Dickens full | 4/4 | 87.49% | 70.08% | 0.76% |
| OpenOffice 1 MiB | 4/4 | 87.50% | 70.56% | 0.85% |
| OpenOffice full | 4/4 | 86.48% | 70.20% | 0.86% |
| MR slice | 4/8 | 87.50% | 67.56% | 0.78% |
| Mozilla slice | 16/4 | 89.84% | 65.39% | 3.81% |
| Reymont slice | 8/8 | 75.00% | 58.78% | 0.62% |
| Samba slice | 32/8 | 83.20% | 59.61% | 1.43% |

“Zero-input output” describes a step returning positive output and consuming zero new compressed bytes. Vort can execute pending sequences in those calls. The instruction shares are arithmetic means of the two epoch percentages for that row and implementation. Identical step signatures establish matching progress, while the counters measure the entire public call and do not attribute instructions to individual functions.

## Fixed input, larger output offers

The sweep fixed each wire, plaintext, input offer, window, API, retained context and measurement protocol. It varied the output offer across 4 KiB, 16 KiB, 64 KiB and the full frame. All five inputs had the same public step transitions on both implementations at each of the four capacities. Frame instruction counts are the means of the two observed epoch totals for each role. The saving compares the 4 KiB and frame-sized endpoints of **the same sweep**. [All four capacities per wire](summary.json)

| Input | Fixed input offer | Vort instruction saving, 4 KiB to frame | Vort/libzstd instructions at frame-sized output |
| --- | ---: | ---: | ---: |
| Dickens 1 MiB | 4 KiB | 4.03% | 5.336× |
| Dickens full | 4 KiB | 3.91% | 5.409× |
| OpenOffice 1 MiB | 4 KiB | 1.55% | 6.302× |
| OpenOffice full | 4 KiB | 1.39% | 6.087× |
| Mozilla slice | 16 KiB | 5.70% | 3.403× |

Vort's consumer can already receive a full frame on the final sweep setting. The remaining instruction gap warrants testing the work involved in materializing decoded blocks or executing sequences inside the same API and resource contract.

The i7-10700K native observer counted user instructions on CPU 7 from just before to just after public reset, step and Vort finish. libzstd reports frame completion in its last step. Frame totals sum these raw intervals. The ordinary set had 32 visits and 28,812 step intervals. The sweep had 80 visits and 55,656 step intervals. All 7,168 empty observer windows (64 per visit) measured exactly 25 instructions, and every native counting window had equal positive enabled and running times. The summaries retain the observed raw overhead. All instruction ratios in this study are development-host PMU observations; throughput requires a separate timed comparison.

## Go pull, CPU 4

The klauspost/compress v1.21.0 experiment used `Decoder.Reset(io.Reader)` and `Decoder.Read([]byte)` with concurrency one, `WithDecodeBuffersBelow(0)`, Go 1.27.5 and `GOAMD64=v3`. A single OS thread was locked to CPU 4. Its reader exposes only `Read` and stops each return at the next absolute input boundary. One public Go read can call that reader multiple times before returning. A later public read can copy already-materialized block bytes without making an underlying call.

| Public window across 24 measured decodes | Calls | Caller bytes | Raw user instructions |
| --- | ---: | ---: | ---: |
| Read returning output with no underlying read | 14,772 | 66,111,534 | 9,212,226 |
| Read obtaining new compressed input | 1,080 | 4,942,476 | 1,066,541,653 |
| Reset | 24 | 0 | 16,002 |
| Final read probing EOF | 24 | 0 | 25,361 |

The no-pull reads delivered **93.0441%** of the 71,054,010 caller bytes and used **0.8563%** of 1,075,795,242 instructions. Input-taking reads used **99.1398%** of the instructions. Each called the underlying reader 2–24 times (8.41 on average). Across 15,900 public reset/read returns there were 9,108 underlying calls, including 24 zero-byte EOF probes. The figures pool actual bytes and counters across three repetitions of eight cases; each repetition followed its own complete warmup. All 1,536 empty Go counting intervals (768 per operation label) measured 39 instructions. The Go call includes work performed by nested reader callbacks, while the native caller regains control after a single push. The experiments also use different CPUs. A cross-API speed comparison would require a matched end-to-end measurement. [Go measurements and native results](summary.json)

## Verification and replay

Run from this package in a checkout with the six published sibling studies. The first command performs read-only offline arithmetic, restores the original images and verifies the evidence. The second adds complete plaintext and per-call execution without opening a performance counter. Python 3.9+ and the zstd CLI are required. Live replay also needs compatible Linux x86-64 hardware for `skylake+pku+sgx` and `GOAMD64=v3`, and an executable scratch filesystem. `--siblings` and `--scratch` accept explicit directories. Each invocation uses a new private temporary directory.

```sh
python3 -B verify.py
python3 -B verify.py --replay
```

The native replay loads the byte-exact ordinary Vort ELF `6bea97e5…` and libzstd 1.6.0 ELF `c76f4c44…` (upstream revision `01b7154f1172432f8abe9b3bb9909e14a1176b7d`), recovered from the published checksum-clock chain. The ordinary Vort library came from revision `863e6b94cf928ea86ff0b374fff28e6025ea77f3`, built with Zig 0.16.0 ReleaseFast. The replay runs the original offers and compares full plaintext, guards and every consumed/written/done triple for the recorded 112 visits and their warmups. The archived native observer and its C source retain their original identities. [Shared native inputs and images](../block-local-checksum-clock-20261223/README.md)

The measured Go ELF `3d9db49b…` is restored losslessly from a delta against the published Go whole-frame image. Its original xz representation and all 48 sealed files are reproduced and checked. The original Go offline verifier validates the actual measured ELF, 20 linked symbols, its source provenance, all public/underlying-call ledgers and each original process stdout. Its original executable always opens hardware counters. The clockless replay therefore uses a separately linked ELF, built by compiling only the single-file driver with its counting and fixed-affinity checks removed. All 127 cached dependency package files in its link input matched the original build cache byte for byte, including the klauspost Zstd package. Removing debug sections from the replay executable preserved all allocated sections. Its 20 checked symbols retain their original lengths; relinking changed their encoded bytes. The actual replay verifies every returned byte and guard, all 15,900 public returns and all 9,108 underlying reads against the historical progress. [Clockless driver source difference](go-replay.patch.gz) · [Build identities](go-replay-build.json) · [Shared Go image](../go-whole-frame-study-20261223/README.md)

The observation archive includes the native `calls.json` and `sweep-calls.json`, original analysis results and drivers, Go per-call records, source proof, build receipts and image differences. Historical paths are retained inside sealed producer receipts. Neither public verification command dereferences those paths or requires the original corpora, compiler caches, a Go SDK, Zig or a PMU. [Observation archive](observations.tar.xz) · [Verification receipts](verification.json)

The prepublication manifest and original versions of the presentation files are preserved in [publication-originals.tar.xz](publication-originals.tar.xz). Extract it over a copy of this directory and run `sha256sum -c SHA256SUMS` to check the original delivery.
