# Zstd Source large Huffman literal sections

The frozen full-file `x-ray` L3 wire contains 53 compressed blocks
whose payloads and decoded literal sections both exceed 64 KiB.
They account for 6,946,816 of 8,474,240 decoded bytes. Their stored
payloads span 88,726–101,759 bytes, and their literal sections span
66,171–104,232 bytes. Splitting the decoded literals after the second
stream makes both halves fit in the existing 64 KiB pages for all
53 blocks. [Frozen-wire census](census.json)

## Capacity diagnosis

The diagnostic probe changes only the caller's entropy workspace
capacities in the same binary. Both sides use the buffered callback
input contract. The staged source baseline is `ee5f333`, with a
probe-only overlay to select page sizes. Compare the two results
within each row. The three page experiments use different physical
cores and keep 64 KiB callback request sizes.

| Condition | Literal page | Sequence page | Candidate / 64 KiB pages | Candidate / libzstd |
| --- | ---: | ---: | ---: | ---: |
| Staged `x-ray` L3 | 112 KiB | 64 KiB | 1.01359x | 38.19% |
| Staged `x-ray` L3 | 64 KiB | 112 KiB | 0.82770x | 32.25% |
| Staged `x-ray` L3 | 112 KiB | 112 KiB | 1.79295x | 68.59% |
| Staged `x-ray` L19 | 112 KiB | 64 KiB | 1.00333x | 40.84% |
| Staged `x-ray` L19 | 64 KiB | 112 KiB | 1.45581x | 59.14% |
| Staged `x-ray` L19 | 112 KiB | 112 KiB | 1.48126x | 59.04% |
| Buffered history `x-ray` L3 | 112 KiB | 112 KiB | 1.76988x | 75.39% |
| Staged `sao` L3 | 112 KiB | 112 KiB | 1.02960x | 59.91% |
| Staged `osdb` L19 | 112 KiB | 112 KiB | 0.99046x | 62.56% |

The two-page configuration adds 96 KiB of caller memory. The
sequence-only L3 result reaches some complete payloads whose large
literals still need the checked executor. The whole-operation result
includes that route. The L19 sequence-only result clears the
compressed-payload limit for its dominant blocks.

## Four-stream decode across two existing pages

Buffered history output already copies the compressed payload into
idle staging. The two entropy pages can then hold all four decoded
literal streams. The trial reads from the immutable compressed
payload, preserves FSE state in block-local storage, and leaves
history publication to the existing commit boundary. If it fails,
the checked executor replays the same bytes.

The first candidate decodes the four streams separately. It reaches
0.99009x on full-file `x-ray` L3 and 1.00519x across four buffered
history rows. The second candidate reuses the existing interleaved
four-stream Huffman reservoir with one output range per stream. The
original contiguous destination uses the same reservoir body.

| Buffered history comparison | Cases | `x-ray` L3 candidate / baseline | `x-ray` L3 candidate / libzstd |
| --- | ---: | ---: | ---: |
| CPU 14 | 4 | 1.74154x [1.73124, 1.75234] | 74.59% |
| CPU 4 | 2 | 1.74315x [1.73051, 1.75617] | 74.72% |
| CPU 5 | 24 | 1.74756x [1.73636, 1.75908] | 74.81% |

The full 24-case matrix improves 1.01798x [1.01581, 1.02019].
It reaches 70.75% of libzstd as a geometric mean. The weakest three
point estimates recover on CPU 10. The separate `osdb` L19 screen
goes from 0.97414x on CPU 14 to 0.99660x on CPU 4.

| Initial low row | Initial ratio | Independent ratio |
| --- | ---: | ---: |
| `xml` L19 | 0.97121x | 1.00752x |
| `ooffice` L19 | 0.97581x | 0.99213x |
| `samba` L3 | 0.97989x | 0.99078x |

Four ordinary and resident controls range from 1.00158x to
1.04997x. The full matrix gain stays below the default 3% adoption
bar. This implementation remains experimental.

## Validation and replay

Both split builds pass 98/98 ReleaseSafe Source tests. The added
witness compares both split pages with the slice literal oracle,
checks exact capacity and one byte less, and covers backpressure,
final plaintext, and canaries.

The measurements use frozen Silesia L3/L19 wires, one thread on an
i7-10700K, Zig 0.16.0 ReleaseFast for x86-64 with
`skylake+pku+sgx`, and libzstd 1.6.0. Both inputs use the same
matched callback or resident lifecycle within a comparison. Four AB
and four BA child pairs per row verify exact output, guards, and
progress. The archive records per-case compressed lengths, callbacks,
retained workspaces, isolated process RSS, exact commands, executable
identities, and rejected timing windows. [Paired data](aggregate.json)

Run from the Vort checkout root.

```sh
vort_epoch=docs/performance/decode/zstd-source-large-huffman-pages-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
cmp "$vort_copy/aggregate.json" "$vort_epoch/aggregate.json"
```
