# Delivering ready literal spans to a Zstd source/sink output

On the two ordinary staged decoding targets, the combined candidate reached **1.01167×** baseline throughput (paired 95% interval 1.00835–1.01456×). The predeclared acceptance threshold was 1.03×. The paired comparison normalized to the same pinned libzstd 1.6.0 benchmark yielded 1.01130× (1.00804–1.01498×). The patch remains an experiment.

| Frame and output mode | Complete qualified pairs | Baseline → candidate MiB/s | Candidate / baseline |
| --- | ---: | ---: | ---: |
| Dickens, 64 KiB, L3, ordinary staging | 8/8 | 436.1 → 424.5 | 0.97347× |
| Mozilla, 1 MiB, L19, ordinary staging | 8/8 | 1,291.1 → 1,357.4 | 1.05136× |
| Dickens, 64 KiB, L3, history output | 8/8 | 438.9 → 430.2 | 0.98013× |
| Mozilla, 64 KiB, L3, history output | 7/8 | 693.3 → 679.9 | 0.98068× |

Production revision 53f1af5a and a separate build of its patched source ran the public source-to-sink init and pump lifecycle on x86-64 Skylake+pku+sgx, Zig 0.16.0 ReleaseFast, on Intel Core i7-10700K CPU 6 with SMT peer 14. Each role had one decoding thread, retained workspaces and 64 KiB transfer caps. Every timed process checked the regenerated plaintext and input identity. The last Mozilla control exhausted the attempt budget for its second-indexed epoch. The first driver also assumed zero retained staging capacity for history output. The archive retains its unpaired baseline child and every subsequent attempt. The historical identity, input and executable hashes, reference version, ABI lifecycle, row sizes, invocations and physical admission rules are in the paired plan.

The prototype reused unused space in a resident Huffman input page for decoding one complete segment. A fresh execution could copy from that segment or a ready raw page directly. In separate diagnostic builds the measured retired instruction count per decoder call fell 12.48% on Dickens and 7.95% on Mozilla. Injecting a source error at each observed input read produced the same callback order, returned error, output prefix and guard bytes for the baseline and candidate across 1,160 positions. The regular performance executables excluded the instrumentation. The default and candidate timings above are the basis for the decision.

To replay the measurements from saved data, extract observations.tar.xz and run the following commands. VORT_DECODE_TOOLS should point to this checkout’s tools/decode directory. The original diagnostic executable hashes and build scripts are in diagnostics/identities.json and diagnostics/build-pmu.sh. Machine-specific debug binaries are retained in the original local experiment archive.

```sh
python3 -B diagnostics/summarize.py | cmp - diagnostics/summary.json
VORT_DECODE_TOOLS=/absolute/path/to/vort/tools/decode python3 -B paired/verify.py
```
