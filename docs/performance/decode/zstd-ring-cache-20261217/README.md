# Zstd ring cache frozen correctness evidence — not adopted

This portable package preserves the independent Ring cache candidate on exact
base `4097044eb6a18bf54d2b8d6682c46c0c6e9e9e0a`, the seven-file Compact overlay,
and the five-file Ring overlay. It contains correctness, source, build, discovery
and bounded-stack evidence plus the coordinated fresh Ring144 public run and
its actual zero public/replay terminals. The same delta also preserves the interrupted Ring12 pilot with actual returncode1. No throughput, leadership or adoption result is claimed.
Log wall times are retained as original build output and are not performance
measurements.

Ring keeps the same 48KiB table pool, 1024B description pool and eight FIFO
entries. Eviction updates only metadata and occupied byte totals; retained data
keeps its physical positions. Contiguous symbols retain the existing numeric
5B/7B serialization. A single symbol crossing the pool end uses fixed 7B scratch.
The production cache is 50,408B and the decoder entropy workspace is 56,352B.
Tests add 24B diagnostic counters, producing a 50,432B test cache.

| Frozen RF role | Source inventory digest | ELF SHA256 |
| --- | --- | --- |
| Base409, reused | `0737bad39e6ed395b5dded1153c22c6952c86c5738cfdb03bc1b24bfb664c794` | `826521879408888ba24e5fca1d328d1d19299c886b2ae739fa9376694a4370b0` |
| Compact7, reused | `e1fbdc00e32c7dbdac3506955366bd966002f73c268afa9d79794df600c43a85` | `305f01ecb5357beaa638e6415368fce9effaf6c6e91e27ff984074d75662eeb7` |
| Ring | `55f8a8a303fcc26e601195fa6b5005fc7d5d2275d416b3a55a940bba346d9681` | `d78607bfd69bc27be25de86b883863a0b59415dd9a46c569c64d52bb2bc9a24e` |

The complete source maps contain 3319 Base files, 3325 Compact files, 3328 final
Ring files and 18 Vail files for every role. Sources are stored by digest; the
source maps fully specify every logical path. The Base build origin, Compact
source/build before and after records, and final Ring records bind all three
ELFs. The Ring RF image is 10,257,152B. No image is rebuilt by this package.

The two final ReleaseSafe narrow runs use `x86_64` and `skylake+pku+sgx`, target
`x86_64-linux-gnu`, affinity `0,8`, `-j2` and filter `decode cache`. Both actual
terminals are zero with 28/28 tests. Both discovery terminals are zero and their
raw Zig metadata messages contain identical 28-entry inventories, including the
same 13 named Compact/Ring contracts. Both exact test ELF images are retained.
Source, Vail, fixture, reference and control identities are equal before/after.
The sole final Ring RF build has actual zero and an 11/11-step summary.

The independent Ring public plan SHA256 is
`dabd38ccdf9a91a836355346f0fbdc1fcccd0b7269655d304fe97bc85977b4d9`.
The fresh144 public receipt is
`e3f0517c6de1b884c92ad186d4ff872f277fc2ff5007dbb7c43528cac076a2ad`.
Its unchanged before/after input snapshot SHA256 is
`fc8ffe6c2b57ba29fc7221be3bb20fd367c80b019b5f4db3f381a503efa335e4`.
The public and replay processes both actually exited zero, with waited terminal
and identity-after flags. Only `public/ring/*.json` supplies fresh candidate
records. The 288 Main/Compact reports are retained under separate read-only
control names and validated against their own 826/305f executable identities.
They do not substitute for any fresh Ring record.

The final selection SHA256 is
`064cd3fae5d80ae34eb20c77781bd27c6ef0eec33928189850df3dd60d73e0b2`:
214 pilot files plus312 external read-only records (288 controls and24 actual
producer stage files). The small driver/helper sources, original JSON,
freeze/check/control/public/replay stdio and snapshots are preserved. Two sealed
future-scope JSON files are inert metadata. The original pure `validate_report`
and argv builder validate all432 raw reports offline with file reads disabled.
Durations remain ineligible; no statistical summary or aggregate ratio is computed.

The random differential test performs 4096 stores and checks complete restored
semantic fields, FIFO order, counts, descriptions and lifetime hits against the
frozen Compact implementation. It records 4089 evictions, 233 table wraps and
513 description wraps. The Compact oracle would relocate 70,893,792 table bytes
and 3,141,469 description bytes; Ring's retained physical positions and byte
hashes stay unchanged. Exhaustive tests cover all 49,152 table start positions,
all 1024 description positions, both symbol widths, three pool-pressure cases,
field/admission bounds, moved input offsets and malformed markers.

Real 1MiB NCI tests force the first LL, OF and ML symbols across the physical
end in three layouts while also wrapping the description. Each layout verifies
all output bytes, six fresh entries, two ordinary Repeat blocks, 12 warmed hits,
41472 table bytes, 427 description bytes and zero additional warmed heap
allocations. Existing SmallLargeSmall, once-per-frame OOM fallback, raw/RLE
zero allocation and malformed-error reuse contracts are retained.

The existing Skylake test ELF ran protocol indices 9–13 under Linux
`RLIMIT_STACK=262144`. The real NCI wrap/warm, ordinary NCI, SmallLargeSmall/OOM,
raw/RLE and malformed-reuse tests all returned flags zero, and the process
actually exited zero. This is bounded-stack execution evidence for those five
tests. It is not a measured maximum stack depth for arbitrary input. Static
Ring `storeTable` prologues are 88B each; this describes local frames only.

The initial baseline attempt is preserved separately. Its real terminal is
zero with 27/27 tests and source digest
`07ea5575cfd1d40fc9dd5e0d13faf6ef0525a8d8f4f010273962e29434f95391`.
It predates the extra real-NCI wrap test and maximum-count assertion. Its 3327
source-file map and the two original differing source files are reconstructed
from the final source and checked against every original digest. Its original
stdout, stderr, argv, exit and before/after manifests are unchanged.

The only shared dependency is the already committed sibling
[`zstd-medium-adoption-20261216`](../zstd-medium-adoption-20261216/README.md):
canonical compressed SHA256
`c61cd6d8907e34e9625bd7d559e35fbe687472ec23e3e1bd27603f318341e386`,
222,566,528B in its original four parts of at most64MiB. `archive.json` pins its
manifest and exact digest/member map. The byte-identical `pilot-dependency.py`
loader validates every canonical part, the concatenated stream and all25,502
regular tar members against its internal25,501-file index. It shares Base
source, fixture, reference and Base ELF bytes without duplicating them locally.
The canonical Medium package retains its own historical partial/non-adoption
state; Ring correctness does not reinterpret that state.

The local split-xz archive contains new content blobs, its manifest and internal
SHA index. It excludes all build cache/global trees. Historical absolute paths
remain inert metadata. The independent verifier reads only this package, the
supplied sibling and a newly created scratch directory. It validates every
local and shared payload SHA, complete source maps and overlays, all original
terminal/stdio bindings, raw discovery/stack protocol messages, 4096 diagnostic
fields, immutable manifests and the three source-to-ELF origins. An audit hook
forbids native execution, subprocesses, signals and reads from old live paths.

Verify from a clean copy of this package beside the canonical sibling:

```sh
sha256sum -c SHA256SUMS
taskset -c 0 /usr/bin/python3 -B verify.py
```

`--dependency /path/to/zstd-medium-adoption-20261216` supports relocation.
`--scratch /path/to/empty-parent` chooses the parent for a fresh temporary
directory. No compiler, test ELF, codec or benchmark runs during verification.
`capture.py verify` preserves the offline verifier's actual child terminal.

The sole Ring12 timing scope stopped at actual1 after a new external Zig process
appeared in the after-guard of native attempt334. It preserves37 complete windows
of nine children,333 after-guard-verified attempts, one partial Main child and
all334 raw reports. The failing identity is pid1936161/starttime323369140 in
`timing/zstd_reymont_1048576_19_prepared/0/0/2/main-0.json`. No native restart,
foreign signal or resampling followed. The manager was in no-owned mode.

The original managed archive is7,719,368B, SHA256
`d7712a34eb7dda410e54272fc3e6be565dadf76011f71da13e45a7df068a4b96`.
It contains2308 file members (1938 regular and370 confined hardlinks), including
its own2307-file SHA index. The final
delta retains that exact archive and deduplicates its individual logical members
with existing source/public blobs. All532 immutable pin contents, source before
and after, actual external supervisor argv/terminal/stdout/stderr,1487 guard
snapshots, sealed raw windows and the original sampler/manager/guard sources are
bound. It preserves the actual0 once-only read-only replay terminal and summary.

Offline verification reuses the unchanged original window-function AST and
original pure child validator to replay37 complete windows and the single partial
child. It checks sealed/raw byte identities and recomputes window selection and
qualification only. Seven first-pass windows qualify; all12 rows lack complete
aggregates. No full `result.json`, target geometric mean or CI exists. The primary
and structural gates remain unevaluable. This package claims no performance win,
cliff repair, adoption, full-library gate or leadership.

The initial docs pack preceded the parent's fresh-public handoff. Its script,
raw output, terminal and superseded archive metadata remain as `pack-initial.*`;
its initial archive payload is superseded by the final delta. This differs from
the fully preserved original Ring native baseline attempt.

Future timing pilots require separately coordinated evidence with the parent
task. Timing is not inferred from the public duration fields or future-scope
declarations and is not authorized by this correctness package.

Final delta: **18,004,080B** in one part (17.170029 MiB), SHA256
`2e8debd3f6836db93ab0852d657fa6ebad84658df2784a9428c611a791ebfb59`.
It has1926 indexed payload members,1925 local blobs,3586 shared canonical blobs
and16399 logical files. The final standalone offline run completed at actual0,
with its original inputs unchanged and no native process launched. Its external
`verify-terminal.json`, raw stdout/stderr, input checksum copy and
`verification.json` are retained. The original timing terminal remains actual1;
the package's successful verification does not change that interrupted result.
