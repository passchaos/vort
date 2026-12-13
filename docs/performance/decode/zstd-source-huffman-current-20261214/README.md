# Zstd Source Huffman execution after whole-page sequences

Both trials use the whole-page Source sequence implementation as
the baseline. The timed executable was built with Zig 0.16.0
ReleaseFast for `x86_64-linux-gnu`, `skylake+pku+sgx`, from
`b7e31df`. Its source matches the rebased `8813a0e`.
The tests use one thread of an i7-10700K, warmed workspaces,
identical frozen Silesia L3/L19 wires, 64 KiB read and write
limits, and libzstd 1.6.0 from `01b7154f1172`. Four AB and four
BA process pairs verify exact decoded data, progress, guards, and
retained workspace sizes. The paired intervals condition on
the fixed corpus and measured child processes.

## Individual resident segments

The first trial, `f0d1da3`, bulk decodes an already-loaded
Huffman segment of at least 8 KiB into the spare end of its page.
It moves short cached literal runs with exact fixed-size stores.
The original cursor handles segment transitions, refill and
terminal checks. Speculative decoding advances the logical
cursor only when a complete cached segment has been consumed.
Failure to decode the segment exactly leaves the original bit
position for the checked path.

The frozen full-file census finds fitting segments in 65/66
`x-ray` L3 blocks, 27/102 `ooffice` L3 blocks and 2/306
`sao` L3 blocks. `xml` L19 has zero fitting segments. These
counts describe size and workspace eligibility.

| Ordinary staged trial | Candidate / baseline | Paired 95% interval |
| --- | ---: | ---: |
| `x-ray` full L3 | 0.99543x | [0.98832, 1.00350] |
| `ooffice` full L3 | 0.99851x | [0.99142, 1.00533] |
| `sao` full L3 | 0.97249x | [0.96408, 0.98125] |
| `xml` full L19 | 0.98595x | [0.98080, 0.99112] |
| `sao` 64 KiB L3 | 0.96485x | [0.96302, 0.96682] |

The complete nine-row geometric mean is 0.98444x, with four
rows below 0.98x. The trial passes 97/97 ReleaseSafe Source
tests. The cursor contract also checks exactly sized and one
byte short pages and a failing next-stream refill. The trial
stays experimental.

## Buffered oversized four-stream blocks

The second trial, `407aec9`, starts from the earlier split-page
Huffman layout. It peeks the first literal-header byte before
collecting the block. Four-stream blocks can use staging for wire
bytes while their literals decode into the two existing pages.
The reverse sequence bytes are moved out of staging before
regenerating the block. Raw and single-stream blocks go directly
to the checked executor after the first-byte probe. If the trial
rejects the four-stream block for layout or decode reasons,
the checked executor rereads it to preserve normal validation.
The opt-in block-read wrapper permits payload reads ahead of
format validation. Ordinary callbacks keep the checked path.
[Previous oversized experiment](../zstd-source-oversize-raw-20261213/README.md)

| Buffered staged result | Candidate / baseline | Paired 95% interval |
| --- | ---: | ---: |
| Full file, 24 cases | 1.04232x | [1.03749, 1.04684] |
| Full `x-ray` L3, independent nine-row pilot | 1.44476x | [1.43134, 1.45942] |
| 1 MiB `x-ray` L3, pilot | 1.41728x | [1.40717, 1.42733] |
| Full `ooffice` L3, pilot | 1.20324x | [1.19644, 1.21032] |
| Full `mozilla` L19, pilot | 1.01746x | [1.00649, 1.02865] |

The 24-case group reaches 59.57% of libzstd. The full-file
`x-ray` L3 pilot reaches 64.53%. The full matrix observes
physical read callbacks falling from 3,868 to 263 for
`x-ray` L3 and from 1,610 to 245 for `ooffice` L3.
The `mozilla` L19 calls rise from 5,796 to 5,821, one peek
per oversized raw block. The independently retimed two low
full-file rows clear 0.98x. The lower estimate is `dickens`
L19 at 0.99437x.

The candidate passes 99/99 ReleaseSafe Source tests. The
directly admitted four-stream case checks output equivalence,
bounded short callback reads, callback failure followed by
retry, corruption fallback, and workspace guards.

The first four-stream build adds 15,173 bytes of defined Zstd text
symbols to the exact probe. Its 6.18% growth exceeds the project's
5% codec-text threshold. The compact trial, `d597f06`, reuses one
sequence loop for contiguous and split literal output. It replaces
two oversized sequence specializations totalling 5,913 bytes with
one 3,115-byte specialization. Its Zstd text totals 257,699
bytes versus 245,465 in the baseline, a 4.984% increase.
The compact trial passes the same 99/99 Source tests.

The compact pilot recovers two cases on a separate core after the
first core exceeds the 1% SMT sibling activity limit. Its nine
cases improve 12.00% in geometric mean, including a 51.05% gain
on full-file `x-ray` L3. That row reaches 66.79% of libzstd.
The first complete 24-case full-file compact screen gives
1.02724x [1.02282, 1.03207], reaching 59.24% of libzstd. The
three compact rows below 0.98x on that run clear the floor
on independent retiming. The lowest is `mr` L19 at 0.99476x
[0.98529, 1.00383]. An independent 24-case matrix gives
1.02077x [1.01681, 1.02492], reaching 59.09% of libzstd.
In that matrix full-file `x-ray` L3 keeps a 49.48% gain and
reaches 67.12% of libzstd. The compact approach stays
experimental because both full-file matrices fall below 1.03x.

The first oversized variant also completes all 48 smaller
buffered, 96 ordinary, and 24 buffered history conditions,
and 18 of 24 resident conditions. It remains experimental
on the code-size gate. The archive preserves the 17 estimates
below 0.98x across the ordinary, history and resident comparisons,
plus the interruption of the remaining resident rows and
small-buffer retiming by competing builds.

## Offline replay

Run from a repository root with the frozen decode helpers.
The archives contain command lines, wire and reference hashes,
candidate patches, build provenance, pair order, raw timings,
workspace sizes and rejected timing windows.

```sh
vort_epoch=docs/performance/decode/zstd-source-huffman-current-20261214
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
```
