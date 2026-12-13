# Zstd Source output retained in two existing buffers

Trial `570bc98` joins the caller's history and staging slices into
a virtual circular reservation. It selects the compact path for an
ordinary dictionary-free sink with history output enabled and no
contiguous history arena or pledged linear destination. Live history
and the next maximum-size reservation are disjoint. A successful
block advances the ring head and supplies one or two sink spans.
A retryable read fault leaves the window, ring head and publication
state intact. The verified sink copies both spans only after checking
frame scratch capacity and waits for the checksum before writing.

The comparison uses `f2b8c4d`, history output enabled and zero extra
history blocks on both sides. The two probes retain the same history,
staging and entropy allocations. The candidate's decoder object
adds 72 bytes. Each comparison runs one i7-10700K thread on the
same frozen Silesia L3/L19 wire and pinned libzstd 1.6.0.
The compiler is Zig 0.16.0 ReleaseFast with `skylake+pku+sgx`.

| Campaign | Wires | Baseline MiB/s | Trial MiB/s | Trial / baseline, paired 95% interval | Trial / libzstd |
| --- | ---: | ---: | ---: | ---: | ---: |
| CPU 1, no extra history | 24 | 638.13 | 521.25 | 0.81684x [0.81042, 0.82398] | 45.98% |

Twenty wires select the compact path. The measured decoded
block lengths on those wires imply 396,815,550 bytes of old
nonterminal history appends eliminated per corpus decode.
Across 24 paired probes there are 78 more sink calls from seams
with equal total bytes. Read call and byte counts match.
All output and guards pass, with 21 points below 0.98x.
[Paired estimates](aggregate.json)

An independent user-cycle capture of `dickens` L3 records 2,466
samples in the segmented match helper and 2,232 in the Vort
probe's memcpy, versus 733 in the baseline probe's memcpy.
The old whole-page loop records 4,541 samples and the new
block runner records 3,197 with separate match helper samples.
Reference samples remain in the profile. These samples
motivate a bounded short-match entry and contiguous literal path.

## Validation and replay

The Debug Source suite passes 102/102 tests. The integration
fixture crosses both physical seams, tests read rollback and
retained-output quota retry, and verifies partial sink writes
in direct and checksum-verified publication. The geometry test
checks the retained window with a bytewise overlap oracle.

```sh
epoch=docs/performance/decode/zstd-source-segmented-history-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
python3 "$copy/control-ab.py" --out-dir "$copy/primary" --replay
python3 "$copy/lease-counters.py" "$copy/primary" | cmp - "$copy/primary-leases.json"
python3 "$copy/aggregate.py" primary | cmp - "$epoch/aggregate.json"
```
