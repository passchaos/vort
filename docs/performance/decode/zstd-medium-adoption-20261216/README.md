# Zstd Medium expanded current-source slice — not adopted

This package preserves the entire fixed 144-row current-source experiment,
including positive NCI results, control regressions, failed eligibility windows,
foreign-build interruptions, startup repair and process stop/resume evidence.
The original matrix finished with actual exit **2**: **139/144** rows have two
qualifying windows, with **717** complete windows, **4,302** timing children and
**283** qualifying windows. The final external queue exited **1** after recording
that incomplete result and declining another attempt. `adopted=false` and
`performance_pass=false` are the final decisions. No additional sampling was
used to fill missing rows or change the decision.

The two declared NCI targets pass their original target gate. Their geometric
mean speedup is **1.2129157975x**, with conditional paired-log 95% CI
**[1.2096929855, 1.2159293786]**. Two aggregate controls fall below the fixed
**0.98x** floor, and five rows lack a qualifying window. The package makes no
reference-leadership or dedicated-host acceptance claim.

| Row | Candidate/current throughput | Candidate/libzstd throughput | Result |
| --- | ---: | ---: | --- |
| NCI 64 KiB L19 cold | 1.2014475556x | 0.7659564418x | Target passes |
| NCI 64 KiB L19 prepared | 1.2244935078x | 0.9117427553x | Target passes |
| MR 64 KiB L19 cold | 0.9791768612x | 0.8105308678x | Control below 0.98x |
| OSDB full L19 cold | 0.9709445321x | 0.8104087156x | Control below 0.98x |

All throughput ratios use identical compressed inputs and the matched caller
lifecycle. The candidate remains below libzstd on both NCI targets. The original
algorithm does not produce an overall geometric mean or overall CI when the
complete-matrix condition is false; no substitute overall result is claimed.

| Exact missing row | Missing pass |
| --- | --- |
| `zstd_dickens_full_19_cold` | Second |
| `zstd_reymont_1048576_19_prepared` | Second |
| `zstd_webster_65536_3_prepared` | Second |
| `zstd_webster_1048576_3_prepared` | First |
| `zstd_xml_full_3_cold` | Second |

For Webster 1 MiB L3 prepared, all ten first-pass windows from the original
epoch and the single completion epoch exceeded the SMT threshold. The smallest
observed sibling activity was **1.0526315789%**; the largest was
**24.1706161137%**. These are retained eligibility failures. No threshold was
rounded or relaxed and no completed window was resampled.

The fixed protocol uses 72 Silesia wires, levels 3/19, 64 KiB/1 MiB/full inputs,
cold/prepared lifecycles and two qualifying windows per row on distinct physical
cores. CPU order is `[11, 2, 13, 4, 6]`; the second pass reverses row order and
starting role and skips the first selected physical core. Each window has three
isolated children per role and six paired rounds per child, after two warmup
rounds. Selection is the original least total paired Vort/reference time,
separately per role. The sibling ceiling is 1%, with one completion epoch per
pass. Aggregation and the seeded 2,000-resample CI are unchanged.

The host is an Intel Core i7-10700K, Linux 6.8.0-79, glibc 2.35,
`intel_pstate`/`powersave`, turbo enabled. Each probe runs one thread. Both probes
use Zig 0.16.0 ReleaseFast, `x86_64-linux-gnu`, `skylake+pku+sgx`. The pinned
competitor is libzstd **1.6.0**, revision
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`, upstream Make release, GCC 11.4.0,
`-O3 -DNDEBUG -march=skylake -fPIC -fvisibility=hidden`, `DEBUGLEVEL=0`, legacy
disabled, multithread support built, assembly enabled. Timing is codec API time
inside each isolated child; this slice does not establish codec-only RSS or heap
leadership. Host policy remains the original development-host observational
policy. Compressed size and bytes are fixed by the archived wire fixtures.

The source base is `4097044eb6a18bf54d2b8d6682c46c0c6e9e9e0a`. Complete working
and indexed source/tool/build inventories for both roles and the local
`vail/archive_crypto` dependency are retained. The candidate changes five
production/test files. Their implementation came from the earlier
[two-window Medium experiment](../zstd-medium-two-window-20261216/README.md);
that earlier record and its rejected attempts remain separate evidence. The
expanded result above is the adoption decision for this slice.

| Role | Current ELF SHA256 | Matching earlier accepted ELF SHA256 |
| --- | --- | --- |
| Current | `826521879408888ba24e5fca1d328d1d19299c886b2ae739fa9376694a4370b0` | `46425d05842e26cbfb416d9d58fcf8e2f933767e0bf9af3f2e51c5d43c64ac5f` |
| Combined | `104c485888bf73143a81dd98fffd7d7d33a0f605fb1255ba1c55aa237b261052` | `562f0cab36852ae74dbfd1e664fbf3e3553dc61c73eca78c9455aa6b279be86e` |

Static ELF replay binds each current image to its corresponding earlier image:
all 49 allocated-section layouts/initialized contents and all four load layouts
match. Loaded file differences are confined to the ELF header `e_shoff` metadata.
Both current images and both earlier images, the identity inspector, original
identity reports and actual successful probe-build receipts are archived. No
new probe or compiler was started for this package.

The 18 focused ReleaseSafe Medium tests and 288 public raw reports are preserved
as their original evidence. Public replay verifies the 144 conditions per role,
decoded counts/full output, input/guard invariants and the mapped pinned
reference. At archive sealing, the original full `test check check-wasm` build
remained unreturned: handle **13147**, root **1077871/starttime 320676181**,
runner **1077874**, compiler **1141515**. The immutable raw observation retains
`exit_code=null`, `result=null`, `terminal_verified=false`; archiving did not
wait, pause or take over that build.

The coordinator subsequently read that same original handle and observed
**actual exit 0**. `full-gate-terminal.json` and the complete `full-gate.stdout`
record **573/573 steps succeeded, 6,539/6,541 tests passed (2 skipped)**. The
root test binary accounts for 6,280 passes and two skips. Source, fixture and
reference identities were revalidated against this frozen Medium slice after
the terminal returned. This later terminal supplements the earlier null
capture without rewriting it. It does not change the rejected performance
decision or verify the separately built Dense, Huffman or table prototypes.

Verify this supplemental terminal without executing a codec or compiler:

```sh
python3 -B verify_full_gate.py
```

Managed sampling temporarily stopped only the identified build subtree using
pidfds and checked every thread at each original timing guard. All actual
foreign Zig lifetimes were observed with pidfd exit events, never signaled.
The original manager and both queue execution versions, all 63 managed runs,
both queues, every successful/failed terminal, stdout/stderr/exit marker,
initial/guard/final process/thread snapshots and incomplete-window quarantines
are retained. The final run replays 581 prior complete windows byte-for-byte,
then visits all 717. Its 1,437 guard snapshots record unchanged stopped CPU
accounting and no active foreign Zig; final SIGCONT restores all three owned
lifetimes and all 28 original threads.

The old queue's final new dry-stop read a transient empty `/proc/cmdline` during
exec initialization, stopped that new process and recorded actual `-15` before
any build loan. The repair uses READY/ACK pipes before executing the same frozen
manager, with the actual bootstrap OS argv recorded separately from the internal
manager request. Both source versions and the exact patch are preserved. A later
read-only observer saw an exit marker immediately after creation before its
bytes were written; its error did not affect the primary result. Offline
verification uses the final complete marker/terminal bytes and never rewrites
the primary receipts.

The raw archive includes complete content-addressed source, dependency,
plain/wire fixture and reference inputs, the untouched matrix/plan/public files,
all 717 seven-file windows, all management history and a manifest with bytes and
SHA256 for every member. Supplements and verification tools sit outside the
frozen root Python/helper inventory. Historical OS argv strings and logical paths
are retained; offline replay does not forge relocated terminal commands.

The canonical `raw.tar.xz` has **222,566,528 bytes** (212.255981 MiB), SHA256
`c61cd6d8907e34e9625bd7d559e35fbe687472ec23e3e1bd27603f318341e386`, with
**25,501 indexed files plus `artifact-index.json`** (25,502 tar members).
Repository distribution consists of `raw.tar.xz.part000` through `part003`,
each at most 64 MiB. The canonical whole is retained under
`/tmp/vort-medium-adoption-20261216/raw.tar.xz` and is excluded from Git.
`archive.json` records every part's bytes and SHA256. Replay verifies the four
parts, concatenates them only in scratch storage, verifies the original whole
SHA256, and extracts the unchanged raw contents. The initial whole-archive
replay receipt and the final parts replay receipt are both retained.

Reproduce validation from the package directory with:

```sh
taskset -c 0 /usr/bin/python3 -B archive.py replay . --scratch /tmp
```

The archive verifier itself returns **0** when all evidence matches. It imports
the unchanged original matrix to recompute every window, role/draw selection,
SMT decision, distinct-core choice, aggregation, CI and final decision. That
original algorithm returns **2**, exactly matching the archived incomplete
terminal. No codec process or sample is launched. It also replays static ELF
identity, all input hashes, all actual manager/queue terminals and thread stop/
CPU/resume invariants. `verification.json`, the externally recorded replay
receipt, `artifact-index.json`, `archive.json` and `SHA256SUMS` report the result.

The next work is to investigate the two observed cold-control regressions and
collect a separately declared complete matrix on an appropriately isolated
performance host. Preserve this failed slice and its eligibility gaps; it does
not authorize production adoption or a leadership claim.
