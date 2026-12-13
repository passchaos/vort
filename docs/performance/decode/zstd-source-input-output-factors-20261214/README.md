# Zstd Source input residency and history output

Two campaigns on logical CPUs 4 and 7 use the same ReleaseFast
`f2b8c4d` diagnostic binary, pinned libzstd 1.6.0, and four frozen
wires. Only the input adapter, history output option, and the
explicit reference-residency control vary. Vort has the same
history capacity, including two additional blocks, and the same
staging and 64 KiB entropy pages in all six modes. Each probe
verifies the full output, guards, and progress with 64 KiB I/O.

The reference runs retained `ZSTD_DCtx_reset(session_only)` and
`ZSTD_decompressStream` with ordinary callback input. Only the last
column also gives libzstd resident input. Counters include adapter
and sink work. Six interleaved measurements follow two warmups
on one i7-10700K thread. Each selected group has equal PMU enabled
and running times and at most 1% sibling activity. Selection
prefers the repeat and then the branch-count group. Two `ooffice`
cells use quiet groups from the initial core. All groups are in
the raw archive.

| Frozen wire | Callback / staging | Callback / history | Resident / staging | Resident / history | Block read / history | Both resident / Vort history |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `dickens` 64 KiB L3 | 2.440x | 2.443x | 2.458x | 1.797x | 1.816x | 1.824x |
| `ooffice` full L19 | 1.931x | 1.931x | 1.947x | 1.558x | 1.562x | 1.580x |
| `sao` full L3 | 2.369x | 2.339x | 2.369x | 1.481x | 1.536x | 1.502x |
| `x-ray` full L3 | 2.130x | 2.085x | 2.133x | 1.292x | 2.042x | 1.308x |

Cells report Vort cycles divided by libzstd cycles. The ordinary
callback staging path uses 1.67–1.89x the reference instruction
count. When both inputs are resident and Vort writes to history,
the remaining instruction ratio is 1.20–1.42x. Exact counts and
retained sizes are available in [factors.json](factors.json).

Resident backing alone leaves read counts unchanged in staging.
Ordinary callbacks with history output keep the same read counts
and change median Vort cycles by around 0–2%. The combination
admits the fused decoder and saves around 19–39% of cycles on the
four wires. With history output, block-read input gets close to
resident performance on three wires.

On `x-ray`, block read plus history cuts Vort read callbacks
from 3,980 to 199 and cycles per output byte from 12.49 to 12.00.
Resident input plus history takes 7.59 cycles and makes 69 calls.
53 of 66 blocks regenerate more than 64 KiB of Huffman literals.
The buffered history path stores the wire in staging. The fused
history decoder asks for that same staging space as a literal
destination when the literal page is too small. Its overlap
check declines the trial and the paged executor decodes the
block. Resident history has separate backing and can use the
staging space for literal output. [Frozen block census](census.json)

libzstd uses a complete input span directly when available,
loads a split one into its input buffer, and then calls the same
block kernel. Its sequence loop consumes decoded literals and
executes matches directly in the output buffer. In Vort, the
admission and scratch layout determine whether an available
complete payload can reach equivalent fused execution. Remaining
cycles after fusion include codec and adapter work.

The two hardware-counter campaigns predate the oversized Huffman
candidate. Its benefit on staged block reads is tracked
separately. [Oversized Huffman evidence](../zstd-source-huffman-spans-20261214/README.md)

## Replay

```sh
epoch=docs/performance/decode/zstd-source-input-output-factors-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
for run in initial confirmation
do
    python3 "$copy/$run/measure.py" --replay | cmp - "$copy/$run/summary.json"
done
python3 "$copy/compact.py" | cmp - "$epoch/factors.json"
```

With the frozen wire available at its recorded path, run
`python3 "$copy/census.py" | cmp - "$epoch/census.json"`.
