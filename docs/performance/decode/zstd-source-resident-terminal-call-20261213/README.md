# Zstd resident decode with a separate terminal function

The candidate at `823123b` moves the terminal sequence decode, bounded
copies, and trailing literals to a non-inlined `finishBlock`. The
counted loop always advances its three FSE states. The terminal reader
checks exact end of stream before the frame executor commits any block
state. Trial failure retains the existing ordinary callback fallback.
[Previous terminal specialization](../zstd-source-resident-sequence-tail-20261213/README.md)

## Resident input

Both binaries start from `823123b` and receive the same frozen
Silesia L3/L19 full-file wires, immutable input, and retained workspaces.
The same libzstd 1.6.0 reference receives resident 64 KiB windows. Vort
uses Zig 0.16.0 ReleaseFast with `x86_64-linux-gnu` and
`skylake+pku+sgx` on one thread of an i7-10700K. The driver alternates process
order, interleaves decoders within each process, and checks exact bytes,
canaries, input consumption, and workspace capacities.

| Core and history | Conditions | Candidate / production | Paired 95% interval | Candidate / libzstd |
| --- | ---: | ---: | ---: | ---: |
| CPU 9, linear | 4 | 1.05261x | [1.04005, 1.06709] | 70.29% |
| CPU 9, wrapped | 20 | 1.04647x | [1.04226, 1.05065] | 73.57% |
| CPU 15, linear | 4 | 1.02369x | [1.01866, 1.02838] | 70.22% |
| CPU 15, wrapped | 20 | 1.03101x | [1.02666, 1.03548] | 73.68% |

The 24-row geometric mean is 1.04749x and 1.02979x respectively.
The weakest confirmation row, wrapped `nci` L19, reaches 0.90129x.
The libzstd timing in the same outer comparison also falls to 0.88421x.
Both matrices finish and keep the rejected SMT windows.
[Raw resident timings and build identities](aggregate.json)

The compiled resident sequence function is 2,555 bytes. The production
function is 2,866 bytes and the earlier inlined-terminal variant is
3,327 bytes. The new terminal function is 878 bytes. ReleaseSafe passes
all 96 Source tests, including exact bitstream termination, original
callback error priority, zero sink publication after terminal failure,
and guarded output.

## Ordinary callbacks

The sensitive full-file `osdb` L19 repeat reaches 0.98848x with a
paired 95% interval of [0.97347, 1.00192]. The other three ordinary
screen rows reach 0.99131x to 1.00329x. The 96-condition ordinary
matrix qualifies 78 rows on CPU 9. The remaining 18 qualify on CPU 11
with the original AB/BA order after sibling activity rejects eight
windows at batch 14. All rejected attempts remain in the archive.

| Ordinary callback cohort | Rows | Candidate / production | Initially below 0.98x |
| --- | ---: | ---: | ---: |
| History as output, full file | 24 | 1.00227x | 3 |
| Default, full file | 24 | 1.00852x | 1 |
| Default, 1 MiB | 24 | 1.00528x | 1 |
| Default, 64 KiB | 24 | 1.00172x | 0 |

CPU 4 repeats the five low rows with four AB and four BA process
pairs per condition. Every repeat clears 0.98x.

| Condition | Initial ratio | Independent ratio | Paired 95% interval |
| --- | ---: | ---: | ---: |
| History full-file `reymont` L3 | 0.92712x | 1.00474x | [0.99836, 1.01096] |
| Default full-file `ooffice` L19 | 0.96141x | 0.99242x | [0.98556, 0.99915] |
| History full-file `osdb` L3 | 0.97533x | 0.99802x | [0.99277, 1.00262] |
| Default 1 MiB `xml` L3 | 0.97886x | 0.99322x | [0.98767, 0.99883] |
| History full-file `xml` L3 | 0.97891x | 0.99025x | [0.98342, 0.99714] |
[Ordinary coverage and repeat data](aggregate.json)

The separate PMU capture compares the production, previous inlined
terminal, and separate terminal binaries on ordinary `osdb` L19.
Counters cover the whole paired process and include libzstd and
verification. Two of 18 windows meet the SMT limit. Both use the
earlier binaries. The raw counter and timing receipts retain all
windows. The retained windows are insufficient for a candidate CPU
counter comparison.

The candidate remains experimental. The independent 24-row result
falls below the 3% adoption bar. The pinned reference still leads in
both history geometries.

## Replay

Run from the Vort checkout root. The archive keeps both source patches,
build and contract records, all fixture identities and timing commands,
raw probes and counters, and rejected timing windows.

```sh
vort_epoch=docs/performance/decode/zstd-source-resident-terminal-call-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
cmp "$vort_copy/aggregate.json" "$vort_epoch/aggregate.json"
```
