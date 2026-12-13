# Zstd Source segmented history with a bound contiguous destination

One physical reservation can hold a complete maximum-size block
for most long frames in the two-slice history layout. The trial
binds that backing at block entry. A match uses the bound physical
base plus its output position. Both contiguous and split output
use the same distance checks, bounded 16-byte copy and exact
seam fallback. Literal copies and sequence progress retain wire order.

The candidate and `f2b8c4d` baseline use ordinary Source callbacks,
history output enabled and zero additional history blocks.
History, staging and both entropy pages have the same sizes.
The candidate decoder object adds 72 bytes. The primary probes
use 24 frozen Silesia full-file L3/L19 wires, 64 KiB I/O,
one i7-10700K thread, Zig 0.16.0 ReleaseFast and pinned libzstd 1.6.0.

| Campaign | Wires | Baseline MiB/s | Trial MiB/s | Trial / baseline, paired 95% interval | Trial / libzstd |
| --- | ---: | ---: | ---: | ---: | ---: |
| CPU 13, zero extra history | 24 | 649.47 | 685.88 | 1.05606x [1.05089, 1.06065] | 60.10% |

The primary minimum is `reymont` L19 at 0.99341x. Read calls,
read bytes and written bytes match. The sink receives 78
additional calls across the corpus because leases can cross a seam.
The default staging control on CPU 13 reaches 0.99378x
[0.98850, 0.99903] with zero callback-count differences.
Five absolute estimates are below 0.98x. On the lowest
`samba` L19 control, the Vort estimate is 0.88332x alongside
0.88298x for the co-timed reference.

On CPU 14 the independent 24-wire repeat measures
642.75 → 677.82 MiB/s, or 1.05456x [1.04941, 1.06005], and
60.22% of the reference. `reymont` L19 reaches 0.97066x
alongside 0.95589x for the co-timed reference.
An independent high-sampling round repeats the five initial
default controls using four AB and four BA outer pairs per row.

| Default staged control | Initial Vort ratio | Independent Vort ratio |
| --- | ---: | ---: |
| `dickens` L3 | 0.97436x | 1.00258x |
| `mr` L3 | 0.96657x | 1.00303x |
| `osdb` L19 | 0.97620x | 1.04691x |
| `samba` L19 | 0.88332x | 1.01595x |
| `webster` L19 | 0.96118x | 1.01910x |

A separate high-sampling repeat of `reymont` L19 on CPU 11
reaches 0.99916x [0.99632, 1.00217]. The co-timed reference
reaches 1.00689x. After the repeats all observed low controls
clear the 0.98x floor in these measured lanes.
[Aggregates and row estimates](aggregate.json)

## Validation and replay

The native Debug Source suite passes 103 tests. ReleaseSafe
Source portability passes 17/17 steps including the WASI
runner and 264/264 native and i386 tests. The pinned libzstd
Source/sink differential passes 11/11 steps. The local
candidate commit is `a95d39d`. The whole-repository gate
belongs to the eventual integrated revision.

```sh
epoch=docs/performance/decode/zstd-source-segmented-history-contiguous-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
for lane in primary control confirmation
do
    python3 "$copy/control-ab.py" --out-dir "$copy/$lane" --replay
done
for lane in stability stability-compact
do
    python3 "$copy/stability-ab.py" --out-dir "$copy/$lane" --replay
done
for lane in primary confirmation control stability stability-compact
do
    python3 "$copy/lease-counters.py" "$copy/$lane" | cmp - "$copy/$lane-leases.json"
done
python3 "$copy/aggregate.py" primary confirmation control stability stability-compact | cmp - "$epoch/aggregate.json"
```
