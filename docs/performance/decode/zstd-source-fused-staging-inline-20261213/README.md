# Zstd Source fused staging inlining screen

The first build inlines the checked staged block entry. The measured
build also inlines its sequence driver. Both build from the
history-output baseline `06b2b47` with the prior staged fusion patch.
In the original binary the staged function is 7,243 bytes. The staged
fusion pilot reduced it to 314 bytes. The first inlining variant has
385 bytes there and emits the sequence driver separately. Forcing the
driver inline places 4,610 bytes in the function; this does not restore
the original compiler decisions for shared helpers.

The eight buffered staged cases improve 1.29685x geometric mean.
`x-ray` L3 full-file falls to 0.83518x [0.81828, 0.84798] in this
screen. The other seven cases remain above 1.0x. The frozen Silesia
L3/L19 input, libzstd 1.6.0, 64 KiB callbacks, warmed contexts,
retained capacities, Zig 0.16.0 ReleaseFast target, single i7-10700K
thread, and guarded output checks match the pilot's methodology.
The screen runs on CPU 1, the six selected original-input controls
run on CPU 14, and the three buffered-history controls run on CPU 5.
[Prior staged fusion results](../zstd-source-fused-staging-pilot-20261213/README.md)

| Control | Input | Candidate / baseline | libzstd candidate process / baseline process |
| --- | --- | ---: | ---: |
| `reymont` 64 KiB L3 | Ordinary | 0.73314x | 1.05319x |
| `mr` 64 KiB L19 | Ordinary | 0.76943x | 1.00851x |
| `dickens` 64 KiB L3 | Ordinary | 0.74888x | 1.00350x |
| `mr` 1 MiB L19 | Ordinary | 0.78364x | 1.00411x |
| `dickens` full L19 | Ordinary history | 1.04176x | 1.03981x |
| `sao` full L19 | Resident linear | 0.99678x | 0.99897x |
| `mr` full L19 | Buffered history | 1.00320x | 0.99133x |
| `ooffice` full L3 | Buffered history | 0.98303x | 0.98496x |
| `webster` full L19 | Buffered history | 1.01971x | 0.98306x |

Both builds pass 97/97 ReleaseSafe Source tests. The candidate stays
experimental. The next variant restores the ordinary staged driver
source and replays failed buffered trials through the existing
resumable executor. [Paired timing and build data](aggregate.json)

Run from the Vort checkout root.

```sh
vort_epoch=docs/performance/decode/zstd-source-fused-staging-inline-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
cmp "$vort_copy/aggregate.json" "$vort_epoch/aggregate.json"
```
