# Zstd resident sequence loop with a separate terminal sequence

The candidate decodes the first `sequence_count - 1` sequences
with the resident grouped-field reader. This loop always updates
all three FSE states. The last sequence uses the existing checked
reader, which requires exact end-of-stream without applying an
extra transition. The same bounded literal and match executor
runs each sequence. The candidate retains the ordinary paged
execution and error replay on trial failure.
[Resident decoder in production](../zstd-source-resident-phases-20261213/README.md)

## Frozen comparisons

The baseline and candidate both build at `6ec0a54`. The
baseline is rebuilt unmodified. Both resident probes receive
immutable input and retained workspaces. The libzstd 1.6.0
probe receives the same resident input. Runs are pinned to
separate physical cores on an Intel Core i7-10700K. Vort
uses Zig 0.16.0 ReleaseFast with `x86_64-linux-gnu` and
`skylake+pku+sgx`. The run alternates AB and BA process
order and interleaves decoder order inside each process.
The harness verifies exact output, guard regions, retained
capacity, and callback counts. The raw ledgers include both
rejected SMT-activity windows.

| Campaign | Conditions | Candidate / baseline | Paired 95% interval |
| --- | ---: | ---: | ---: |
| CPU 15, linear | 4 | 1.02672x | [1.02003, 1.03384] |
| CPU 15, wrapped | 20 | 1.03127x | [1.02731, 1.03502] |
| CPU 15, both geometries | 24 | 1.03051x | [1.02721, 1.03374] |
| CPU 1, linear | 4 | 1.04488x | [1.03337, 1.05654] |
| CPU 1, wrapped | 20 | 1.03593x | [1.03092, 1.04100] |
| CPU 1, both geometries | 24 | 1.03742x | [1.03268, 1.04216] |

The lowest resident row is 0.99614x in the first run and
1.00828x in the confirmation. The overall intervals keep
the 24 rows and observed child processes fixed and resample
the paired timings by order. The first campaign's interval
includes the 3% effect threshold. Both intervals exclude parity.

The confirmation timing driver completed all 24 conditions and
wrote its full ledger, CSV and summary. The outer shell returned
2 when a concurrent edit to the later control-repeat branch
interrupted its remaining parse. The owner processes resumed in
the wrapper's cleanup. Exact archive replay independently verifies
all four complete confirmation batches.

The confirmation reaches 826.52 MiB/s for linear history and
842.81 MiB/s for wrapped history, or 70.79% and 73.59% of the
matched libzstd reference.

The full fused function grows from 2,866 to 3,327 bytes because
it also contains a separate terminal execution site. The checked
reader remains 2,935 bytes. These are whole-function symbol sizes.
[Timings and symbol shapes](aggregate.json)

## Correctness

ReleaseSafe passes 96/96 Source tests. A new one-sequence
witness rejects all sequence payload reads at the callback.
The valid resident frame decodes byte-for-byte without that
callback. An extra byte below the reversed sequence stream
causes the trial to reject. The ordinary source fault is then
visible first. When the source fault is cleared the frame
returns `CorruptFrame` and the sink still has zero output.

The candidate with an independent loop section passes the same
96/96 tests. Neither executable changes callback or workspace
counts in the measured comparisons.

## Ordinary callback controls and layout

The 96-row control campaign uses CPU 12 with sibling 4 and
ordinary callback input for Vort and libzstd. Two windows
exceed the 1% sibling activity limit.

| Ordinary callback cohort | Rows | Candidate / baseline | Below 0.98x |
| --- | ---: | ---: | ---: |
| History as output, full files | 24 | 1.00235x | 2 |
| Default, full files | 24 | 0.98656x | 6 |
| Default, 1 MiB | 24 | 0.99202x | 6 |
| Default, 64 KiB | 24 | 0.98677x | 7 |

The independent repeat on CPU 10 and sibling 2 qualifies nine
of the 21 low rows. It stops on the tenth after eight sibling
activity rejections. Among the nine qualified rows, eight
recover to at least 0.98x. Default full-file `osdb` L19 goes
from 0.97289x to 0.97874x [0.96334, 0.99250]. The archive
keeps the complete prefix and the remaining requested rows.

A second candidate places the resident executor and checked
tail reader in a separate link section. The six-row screen
on CPU 5 and sibling 13 has fresh AB and BA outer trials.
Its ordinary `nci` L19 full-file, `mozilla` L3 1 MiB, and
`sao` L19 64 KiB rows reach 1.00624x, 1.00184x, and
0.99663x. Default full-file `osdb` L19 measures 0.97839x
[0.96495, 0.98838]. Linear resident `sao` L19 reaches
1.01868x, and wrapped resident `nci` L3 reaches 1.02371x.
[Full controls and independent repeat](aggregate.json)

The ordinary executor symbols keep their sizes across all
three binaries. The shared 470-byte copy function moves
from offset 2,640 within its code page to 3,040 in the
first candidate and 864 with the independent section. This
is observed layout evidence. The candidates remain experimental
because the ordinary `osdb` control falls below the 0.98x
point-estimate floor in both builds.

## Replay

The archive preserves the build identities, both patches,
symbol measurements, complete and stopped timing ledgers,
and all raw validation records. From the Vort checkout root:

```sh
vort_epoch=docs/performance/decode/zstd-source-resident-sequence-tail-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
cmp "$vort_copy/aggregate.json" "$vort_epoch/aggregate.json"
```

Apply `tail/candidate-source.patch` or
`section/candidate-source.patch` to `6ec0a54` to rebuild.
