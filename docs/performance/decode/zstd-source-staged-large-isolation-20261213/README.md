# Zstd oversized staged blocks with a separate sequence loop

The candidate `b3f79ed` starts from the released staged decoder
`663880a`. Its normal and wrapped sequence driver sources match
production. Oversized staged payloads keep the previous trial's
in-place workspace layout but call a separate sequence loop. The
common complete four-stream Huffman implementation also supports
independent output slices. The split history trial from the previous
combined experiment is absent.
[Previous oversized block evidence](../zstd-source-staged-large-block-20261213/README.md)

Both sides use 64 KiB literal and sequence pages. The fixture,
reference libzstd 1.6.0, compiler, warmed lifecycle, and single-thread
i7-10700K setup match the previous experiments. Four AB and four BA
process pairs per scenario check output bytes, canaries, progress,
retained workspaces, and callback counts.

| Buffered staging comparison | Candidate / baseline | Candidate / libzstd |
| --- | ---: | ---: |
| 24 full-file cases | 1.03649x [1.03409, 1.03884] | 58.68% |
| Independent `x-ray` L3 | 1.68661x [1.67663, 1.69624] | 64.73% |
| Independent `x-ray` L19 | 1.22627x [1.21234, 1.23893] | 51.36% |

The 24-case matrix moves from 648.47 to 672.13 MiB/s against
1,145.44 MiB/s for the reference. The three original low rows
recover to 0.98901x–0.99867x. The ordinary and resident screen
ranges from 0.98423x to 1.02904x. The original fused loop symbols
have identical sizes, with different load addresses. The full
matrix surfaces six further rows under the 0.98x floor.

| Full-file case | Matrix | Independent repeat on fixed commit |
| --- | ---: | ---: |
| `nci` L19 | 0.93208x | 0.98234x [0.96519, 0.99986] |
| `mozilla` L19 | 0.95799x | 0.95122x [0.94141, 0.96109] |
| `ooffice` L19 | 0.96838x | 0.99547x [0.98403, 1.00691] |
| `nci` L3 | 0.97109x | 0.98417x [0.97807, 0.99108] |
| `reymont` L19 | 0.97454x | 0.97235x [0.95730, 0.98583] |
| `reymont` L3 | 0.97723x | 1.00156x [0.99389, 1.00979] |

The earlier six-case repeat reached its end with all timing windows
qualified, then rejected publication because HEAD changed during the
run. The package keeps the original reports and recomputes those
diagnostic estimates separately. The adopted comparison for the
table uses the subsequent fixed-commit repeat.

The `mozilla` L19 wire has 25 oversized compressed blocks out of
2,100, accounting for 2,994,924 decoded bytes. `reymont` L19 has
zero oversized blocks. The combined evidence leaves the candidate
experimental because both rows remain below the control floor.

The final build passes all 99 ReleaseSafe Source tests, and the
ReleaseFast probe builds in 11/11 steps. The archive retains exact
commands, executable/source fingerprints, checksums, rejected
timing windows, and the initial build error caused by dropping
the codec's source error from the new module's return type.

Run from the Vort checkout root.

```sh
vort_epoch=docs/performance/decode/zstd-source-staged-large-isolation-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_extract=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_extract"
bash "$vort_extract/replay.sh"
cmp "$vort_extract/aggregate.json" "$vort_epoch/aggregate.json"
```
