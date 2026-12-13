# Zstd Source long Huffman runs with a counted bit position

The [ordinary Source profile](../zstd-source-short-literal-runs-20261214/README.md)
retains substantial time in the five-symbol checked literal loop.
The trial advances the relative bit position with each code
length and loads the next word using that position. The long
path drops the sentinel and trailing-zero count from every
reload. It uses the cached page only. The existing checked
tail handles short runs, page boundaries and malformed streams.

The code starts from `f2b8c4d`. Total defined Zstd text in the
ReleaseFast probe rises from 299,113 to 299,153 bytes. The primary
comparison uses 24 frozen Silesia full-file L3/L19 wires, single
thread, 64 KiB callback caps, equal retained workspaces and a
pinned libzstd 1.6.0 stream baseline. Both executables use Zig
0.16.0 and `skylake+pku+sgx`.

The 98 Debug Source tests pass, including callback retry for
15-byte, 16-byte and wider reverse pages. Every measured primary
row checks exact output, guards, workspace sizes and callback
counts across both Vort executables.

| Full-file ordinary staged | Baseline MiB/s | Trial MiB/s | Trial / baseline, paired 95% interval | Trial / libzstd |
| --- | ---: | ---: | ---: | ---: |
| CPU 2 | 642.28 | 646.62 | 1.00675x [1.00169, 1.01213] | 56.42% |

The co-timed reference moves to 1.00666x. L3 `sao` reaches
1.02671x, `x-ray` 1.00974x and `dickens` 0.97804x.

An independent repeat qualifies six rows on CPU 9. Eight subsequent
windows for the next batch exceed the 1% SMT sibling activity limit.
CPU 11 resumes the outstanding 18 rows. Across the same 24 paired
wires the geometric mean is 637.55 → 639.17 MiB/s, or 1.00254x,
and the trial reaches 56.20% of libzstd. The matched reference
time changes by 0.11% in throughput terms. All rejected windows
are retained.

L3 `sao` repeats at 1.02635x and `x-ray` at 1.01363x.
`dickens` repeats at 0.96890x. The improvement stays below the
ordinary full-file acceptance bar and one low point repeats.
`4e55bb6` is the local experimental commit.
[Primary results](primary.json) and [independent results](confirmation.json)

## Replay

```sh
epoch=docs/performance/decode/zstd-source-literal-bit-position-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
for lane in primary confirmation-resume-1
do
    python3 "$copy/control-ab.py" --out-dir "$copy/$lane" --replay
    python3 "$copy/exact_reports.py" "$copy/$lane" | cmp - "$copy/$lane-exact.json"
done
python3 "$copy/timing-prefix.py" confirmation control-ab.py | cmp - "$copy/confirmation-prefix.json"
python3 "$copy/exact_reports.py" --qualified-prefix "$copy/confirmation" | cmp - "$copy/confirmation-prefix-exact.json"
python3 "$copy/aggregate.py" primary | cmp - "$epoch/primary.json"
python3 "$copy/recovery.py" | cmp - "$epoch/confirmation.json"
```
