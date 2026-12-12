# Zstd Source checksum demand and ring matches

The baseline is `facf145` and the candidate is `0434c0c`. It updates XXH64 only for
frames that require footer comparison or have a seek table checksum.
It still reads a present footer at the same frame boundary. A
dictionary-free match can seed its prefix directly from the history
ring and use the existing exact copy kernel for any staging overlap.
The dictionary path retains its segmented history lookup.

The first combination held the checksum state in an optional and
increased the retained Source decoder by eight bytes. The final
candidate keeps the hash state layout and records a demand flag.
The executor checks for a match inside staging before visiting the ring.
Every measured row retains the same workspaces as the baseline.
The Source probe's `.text` grows from 748,169 to 748,809 bytes.

## Matched results

| Callback read and write cap | Rows | Baseline MiB/s | Candidate MiB/s | libzstd 1.6.0 MiB/s | Candidate / baseline | Paired 95% interval | Candidate / libzstd |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 64 KiB | 72 | 337.07 | 374.36 | 1,222.53 | **1.11063x** | [1.10806, 1.11317] | 30.62% |
| 4 KiB | 12 | 370.28 | 411.34 | 1,337.47 | **1.11090x** | [1.10861, 1.11307] | 30.76% |

Full-file `x-ray` L19 rises from 137.58 to 173.92 MiB/s (1.26418x).
`ooffice` 1 MiB L19 rises from 165.54 to 189.91 MiB/s (1.14722x).
The widest gap in the primary matrix is `xml` 64 KiB L19,
1,051.45 to 4,220.63 MiB/s. The widest gap in the 4 KiB group is
`dickens` 64 KiB L3 at 262.50 to 1,039.69 MiB/s.

The minimum ratios are 0.99868x in the 64 KiB matrix and 1.00245x
in the 4 KiB matrix. All eight caller-buffer controls clear 0.98x,
with a minimum of 0.99773x. The baseline, all candidate builds and the
repeated caller-buffer probes share the same full SHA-256 digest in
the caller-buffer executable.
[Recomputed Source and caller-buffer statistics](aggregate.json)

## Isolation and scope

The adopted Source phase runs on CPU 7, with 0.8165% busy ticks on
SMT sibling CPU 15. The separately repeated caller-buffer phase runs
on CPU 1 and has 0.7640% busy ticks on sibling CPU 9. Both use the
same frozen fixture and competitor digests and observe zero competing
builds or tests. Original attempts remain available. The optional
layout result has an eight-byte workspace delta. The first compact
run has 1.0590% Source sibling busy. A compact-layout repeat on CPU 10
qualifies its Source phase and records 2.2126% busy ticks in the
original caller-buffer phase. The adopted run also moves the
in-staging match check ahead of the window check.

The benchmark uses Zig 0.16.0 ReleaseFast, `x86_64-linux-gnu` and
`skylake+pku+sgx`, on an i7-10700K with powersave and turbo enabled.
Timed children are pinned and single-threaded. The 72 baseline rows
cover 12 Silesia files at 64 KiB, 1 MiB and full size, with Zstd L3
and L19. Each AB and BA child retains two warmups and six timed pairs.
The intervals resample the inner pairs within the fixed corpus and
process orders. RSS includes the reference, fixtures and validation.

Tests and measured batches validate exact input counts, plaintext and
output guards. Replay compares read and write counts, physical byte
traffic and retained sizes. The final compact layout keeps the
retained decoder at 19,112 bytes.

## Supplemental measurements and validation

The hash-only screen covers 12 fixed rows. It gains 1.03278x with
1.3059% sibling busy and uses the original optional layout. The
three checksum-enabled controls set the standard footer flag and append
XXH64's low 32 bits to frozen wires. Baseline and candidate both verify
the transformed streams through the existing benchmark probe. The
archive retains every attempt and the longer small-frame samples.
On the final build, the controls gain 1.10219x with 0.4633% sibling
busy. The smallest result is `dickens` 64 KiB L3 at 0.99015x
with paired interval [0.98466, 0.99564]. The final `ooffice` and
`x-ray` controls reach 1.12217x and 1.20506x.
[Supplemental statistics](aggregate-aux.json)

The Source reverse and history-workspace gates execute on native, i386
and actual WASI, with 520 tests reported by the build. The ring-copy
test checks exact ring-wrap and staging
overlap bytes, rejects invalid distance and verifies guard bytes
and state. Public checksum tests cover seek checksums without footers,
and ignored-footer reads that fail or end early and then resume.
The libzstd differential includes 131,158 nonempty truncated golden
prefixes and two 128 MiB window cases.

The native library run accounts for all 6,268 Zig test indexes. Ten
Debug workers record 6,264 passes and two skips. Two focused
ReleaseSafe runs pass the remaining resource tests. The auxiliary
native suites pass seven tests.
Post-rebase `zig build -j9 check check-wasm --summary all` passes
568 build steps and 240 tests.

The CPU 10 full-file `x-ray` L19 baseline profile attributes 9.00% of
sampled self cycles to the generic `Binding.copyMatch`. It falls below
the 0.8% report threshold in the compact-layout profile. The archive
also retains CPU 7 profiles for the final build on `x-ray` and
`dickens`. These profiles include cycles in libzstd and validation.

The retained output buffer and full-frame shortcut in the pinned
reference inform the next work on Source history and block execution.
[libzstd source comparison](upstream.md)

## Replay

Run from the Vort checkout with the recorded `tools/decode` helpers.
The raw archive contains the candidate patches, complete
timing and isolation records, footer recipes, profiles and test logs.

```sh
vort_epoch=docs/performance/decode/zstd-source-hash-ring-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_replay_dir=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_replay_dir"
PYTHONDONTWRITEBYTECODE=1 python3 "$vort_epoch/replay.py" "$vort_replay_dir"
PYTHONDONTWRITEBYTECODE=1 python3 "$vort_replay_dir/replay-aux.py" "$vort_replay_dir"
python3 "$vort_replay_dir/native-coverage.py" "$vort_replay_dir"
```
