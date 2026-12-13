# Dispatching oversized Zstd Huffman blocks before history fusion

Trial `026af9d` moves the oversized check into the buffered block
dispatcher. It consults the already buffered literals header and
uses an isolated function for split Huffman decoding. Ordinary
resident input and single-page cases enter the usual fused history
function. The two entropy pages keep their original capacities.
The original [shared-dispatch trial](../zstd-source-split-history-20261214/README.md)
preserves its raw samples and the repeated `ooffice` control loss.

The common fused-history function compiles to 2,081 bytes versus
2,071 in the baseline and 2,259 in the first trial. Its normalized
instruction listing changes. The total defined Zstd text in the
probe reaches 313,493 bytes versus 308,268 (+1.69%). The baseline
remains `5edca0c` with the same frozen wires, workspaces, ReleaseFast
compiler and libzstd 1.6.0 pairing as the first trial.

| Campaign | Cases | Vort trial / baseline | Vort trial / libzstd |
| --- | ---: | ---: | ---: |
| Buffered history, full files, CPU 1 | 24 | 1.01783x [1.01384, 1.02170] | 71.65% |
| `x-ray` L3 target, CPU 1 | 1 | 1.70233x [1.69435, 1.71080] | 83.95% |
| `x-ray` L3 target repeat, CPU 5 | 1 | 1.66100x | 83.05% |

On CPU 1, `x-ray` goes from 383.30 to 652.50 MiB/s with the reference
at 777.22 MiB/s. The trial delivers 638.57 MiB/s in the repeat. The full
cohort reaches 812.12 MiB/s from 797.89 MiB/s. The full-cohort gain remains
below 3%. [Paired aggregates](aggregate.json)

The CPU 5 campaign retests the target and eight controls. Four
low CPU 1 estimates clear 0.98x. The `reymont` L3 control reaches
0.96682x on CPU 5 and 0.97116x on CPU 2. The co-timed reference ratios
are 0.97787x and 0.97193x. A fourth core runs four AB and four BA
outer pairs per row with these results.

| Expanded retiming, CPU 7 | Trial / baseline, paired 95% interval |
| --- | ---: |
| `reymont` L3 | 1.00150x [0.99512, 1.00840] |
| `ooffice` L19 | 0.99871x [0.98949, 1.00726] |
| `samba` L19 | 1.00876x [0.99651, 1.02152] |

The archive includes all attempts before the first qualified window
in each batch. Frame output, canaries, exact source progress and
retained capacities are checked per paired probe.

## Expanded controls

All 144 additional cases complete, including the six missing
buffered-staged rows and six missing 1 MiB rows on new cores.
The original unqualified windows remain in the archive.

| Control | Rows | Trial / baseline | Co-timed libzstd ratio | Estimates below 0.98x |
| --- | ---: | ---: | ---: | ---: |
| Ordinary staged, full file | 24 | 0.98807x | 0.98280x | 7 |
| Ordinary history, full file | 24 | 1.00101x | 1.00297x | 5 |
| Buffered staged, full file | 24 | 0.97984x | 0.98824x | 9 |
| Buffered history, 64 KiB | 24 | 0.99768x | 1.00169x | 1 |
| Buffered history, 1 MiB | 24 | 1.00446x | 0.99840x | 2 |
| Resident linear | 4 | 0.99958x | 1.00448x | 0 |
| Resident wrapped | 20 | 1.00461x | 1.00400x | 1 |

The buffered staged control group is below 0.98x. Several
point estimates in the ordinary lanes co-vary with the
reference. The production decision uses the measured absolute
controls and the full-matrix improvement of 1.78%.
The candidate remains experimental. [Control estimates](controls.json)

## Ordinary callback profiling

The hardware PC profiles monitor user cycles across each complete
benchmark process. This includes both libraries, adapters and
verification. `copyNextDisjoint` accounts for 26.02% of all samples
on ordinary `dickens` 64 KiB L3, 34.22% on ordinary `x-ray` full
L3 and 36.29% on ordinary `sao` full L3. With buffered history on
`x-ray`, the largest Vort decode symbols include the split
sequence loop and the split Huffman decoder. No lost samples
were recorded in these runs.

The earlier [short-run reservoir trial](../zstd-source-huffman-screen-20261213/README.md)
improved the ordinary matrix with different sequence execution code.
A follow-up can keep the short-run cache local to the staged whole-page
sequence loop, then verify the original history loop's generated code
and retest both workloads on the current decoder base.

## Validation and replay

The ReleaseSafe Source gate passes 17/17 steps with 260/260 native
and i386 tests and the WASI runner. The differential with pinned
libzstd passes 11/11 steps. The focused test checks both history
geometries, failure/retry boundaries, both literal pages and the
immutable compressed payload. The local candidate remains experimental with the completed
controls above. The whole-repository release gate has not run on it.

```sh
epoch=docs/performance/decode/zstd-source-split-history-dispatch-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
for lane in primary confirmation retest
do
    python3 "$copy/control-ab.py" --out-dir "$copy/$lane" --replay
done
python3 "$copy/stability-ab.py" --out-dir "$copy/stability" --replay
python3 "$copy/aggregate.py" primary confirmation retest stability | cmp - "$epoch/aggregate.json"
```

To replay the extended controls:

```sh
control=$(mktemp -d)
tar -xJf "$epoch/controls-raw.tar.xz" -C "$control"
for lane in ordinary buffered-staging-resume-1 resident prefixes-resume-1
do
    python3 "$control/control-ab.py" --out-dir "$control/$lane" --replay
done
for lane in buffered-staging prefixes
do
    python3 "$control/timing-prefix.py" "$lane" control-ab.py | cmp - "$control/$lane-prefix.json"
done
python3 "$control/summarize-extended.py" | cmp - "$epoch/controls.json"
```
