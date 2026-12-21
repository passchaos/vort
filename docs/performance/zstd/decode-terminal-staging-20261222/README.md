# One-pass Zstandard decoding of a bounded terminal member

Commit `b725105d636f9bfe4d87486b392bc7d192800c78` on source tree `e9d1e24f6ebe66d75abf1f4c300c37fa52a4104f` decodes selected unknown-size members once before publishing an exact output allocation. The baseline was `006bf8777640bf56691a16f9e439c8fc96315688`. The frame parser admits dictionary-free members with one compressed block and a decoded block bound at most 64 KiB. The tested path requires a compressed payload of at least 2,048 bytes, a complete four-stream Huffman literals section of at most 16 KiB, at least 64 sequences and three compressed FSE tables. A declined shape or an invalid trial replays the normal decoder from its original state. The allocation happens after the trial succeeds. Later checksum and member errors retain their original priority. The common dense executor receives a repeat-offset destination only when the next block needs that state.

## Allocating API throughput

Each of four target inputs concatenates two independently encoded 64 KiB Silesia prefixes without content-size fields. On the shared i7-10700K development host the candidate achieved **2.39229× baseline** over these targets (paired 95% interval **2.38667–2.39873×**). The reference was default-assembly libzstd 1.6.0 at 01b7154f1172432f8abe9b3bb9909e14a1176b7d. Both Vort builds used Zig 0.16.0 ReleaseFast, Linux x86-64 skylake+pku+sgx and one decoding thread. Each call allocated and released its output. The reference used decompressBound, allocation, decompression, shrink and release. Every timing child checked each batch’s complete last output and input identity. The 30-row comparison admitted 240 of 737 windows on CPU 6 with SMT sibling 14.

| Prefix pair | Level | Wire bytes | Vort MiB/s | libzstd MiB/s | Vort / baseline | Vort / libzstd |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Mozilla / Dickens | 3 | 43,047 | 1,280.4 | 1,248.4 | 2.2434× | 1.0252× |
| Mozilla / Dickens | 19 | 38,247 | 1,110.9 | 1,035.5 | 2.8427× | 1.0718× |
| Samba / XML | 3 | 29,362 | 1,846.3 | 1,766.6 | 2.2633× | 1.0404× |
| Samba / XML | 19 | 25,676 | 1,825.3 | 1,713.5 | 2.2692× | 1.0729× |

The 26 control ratios had a geometric mean of 1.01288×. The 1 MiB unknown-size Mozilla/Dickens L3 control initially measured **0.97825×** (0.93722–1.00260×), below its 0.98× floor. Its eight qualified windows include the 0.8487× observation. An independent, longer-batch comparison retained 75 attempted adjacent baseline/candidate process pairs, of which twelve qualified. The direct ratio was **1.00431×** (1.00018–1.00784×) and the reference-normalized ratio was **1.00427×** (0.99947–1.00928×). Both measurements and their raw samples are included.

## Whole-corpus comparison

A separate one-thread comparison covered all 12 Silesia files at 4, 16 and 64 KiB per member, levels 3 and 19, as single frames and as pairs of different adjacent corpus files. All 144 unknown-size conditions and 24 preselected known-size controls received four independent qualified windows each (672 of 1,059 attempts). Fixed first observations were saved separately. The unknown-size geometric mean was **1.7000×** the baseline (1.69715–1.70257×) and **0.6783×** the reference (0.67661–0.68008×). The 24 known-size controls averaged 1.0000× baseline, with all above 0.98×.

| Unknown-size input | Vort / baseline | Vort / libzstd | Rows faster than libzstd |
| --- | ---: | ---: | ---: |
| 4 KiB per member | 1.2307× | 0.3990× | 0/48 |
| 16 KiB per member | 2.1014× | 0.9143× | 21/48 |
| 64 KiB per member | 1.8996× | 0.8556× | 29/48 |

The 4 KiB x-ray level 3 single and paired inputs reached only 0.1111× and 0.1611× reference throughput. They were also the two unknown-size broad rows below 0.98× baseline (0.9696× and 0.9768×). Neither entered the terminal staging executor. Independent branch observations across 288 known/unknown calls confirmed that 45 of the 72 distinct unknown members completed the staging trial. On those single-member rows throughput averaged 1.0657× reference. The 27 others averaged 0.3547×. Per-row timing, lifecycle, file and executable hashes appear in the broad-clock archive. Coverage and separate diagnostic instruction counts appear in coverage.

Both x-ray conditions stayed below the 0.98× direct control floor in a separate adjacent-process confirmation. Twelve qualified pairs per condition gave single-member throughput of 0.97253× (0.97027–0.97495×) and double-member throughput of 0.97737× (0.97444–0.97960×). The reference-normalized point estimates were 0.97004× and 0.98222×. The standalone publication of b725105d was withdrawn before its full-library compilation started. This measured source remains the comparison point for subsequent small-frame repairs. All attempts and metrics are in broad-control-confirm.tar.xz.

## Validation

The Huffman preparation, FSE construction and output slot have disjoint stack lifetimes. On the 30-row resource matrix all heap traces matched. The four target stack watermarks fell by 3,080–13,544 bytes, ten rows matched, and the other sixteen rose by 112 bytes. Each watermark uses a guarded 4 MiB pthread stack in an isolated process, with two different fill bytes. Stack high-water and glibc usable heap bytes exclude RSS.

The ReleaseFast timed library and an independent ReleaseSafe bridge produced the same results as the strict baseline on 907 inputs and 7,884 allocator-failure observations. Nineteen additional capacity and final-bit inputs supplied 146 more failure observations. The 8,192-byte and 9,216-byte window conditions actually used the small and large slots respectively. All 432 Silesia and 1,792 upstream cases matched the original bytes, and 1,168 earlier error/allocation observations agreed. Twenty-four two-block inputs verified publication of changed repeat offsets for a successor block, including nineteen for which default offsets would produce different output. The three cross-target ReleaseSafe runners (native ELF32 x86, AArch64 QEMU and Node WASI) each passed 19 selected tests through their applicable public paths. Actual x86-64 specialized-route hits are documented in the native coverage and contract archives.

The first scratch layout added 23,632 stack bytes per target. Calling the existing dense terminal executor with minimal state reduced that difference to between −2,120 and +8,344 bytes. Separating Huffman and output lifetimes reduced it to between −9,928 and +536 bytes. The final version also finishes FSE construction before entering the output-slot frame. The intermediate run that had 36 rejected children was replaced after its stack measurements. Its initial launch had a missing executable permission bit. A later coordinator handoff briefly overlapped two schedulers. All nine observations during that handoff were unqualified, the raw log was preserved, and the continuation ran under an exclusive lock. These events apply to the exploratory stack-lifetimes archive. The committed-source 30-row clock used its own fresh locked schedule and two independently identified libraries.

Restore the tested source from the baseline and production.patch.gz when reproducing after a Git rebase. Verify the package with `sha256sum -c SHA256SUMS` and `python3 -B verify.py`. The archives retain the exact commands and physical admission rules, full wire identities, raw observations, tested binaries or their identities, and regeneration inputs.
