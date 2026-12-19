# Borrowing a complete Zstd block across a caller history wrap

Candidate `6c8a01f0` runs a sequence-bearing block directly from the current
input slice into an idle, disjoint caller compressed workspace. It accepts
input only once the private trial succeeds. The existing drain publishes
output, advances the checksum and appends the delivered prefix to the history
ring. Split payloads and failed trials take the buffered path. The candidate
is retained on its experiment branch.

## Actual copy counts

The eight 1 MiB streams advertise a 128 KiB window and use 64 KiB input and
output chunks. The comparison program advances its input cursor by each
step's accepted bytes. A separate counter build records each admitted
workspace drain, including its wire and decoded offsets. Nine complete
decodes of every stream produce identical block traces. The table counts one
decode per wire. The denominator includes the blocks that reach the wrapped
caller-ring executor.

| Stream | Borrowed / wrapped blocks | Encoded copy bytes avoided | Decoded copy bytes avoided |
| --- | ---: | ---: | ---: |
| Mozilla L3 | 52 / 52 | 410,781 | 688,128 |
| Mozilla L19 | 13 / 17 | 91,460 | 350,482 |
| OOffice L3 | 11 / 15 | 228,096 | 393,216 |
| OOffice L19 | 7 / 10 | 265,015 | 524,288 |
| X-ray L3 | 1 / 8 | 18,131 | 24,576 |
| X-ray L19 | 10 / 13 | 311,603 | 524,288 |
| XML L3 | 8 / 8 | 155,954 | 917,504 |
| XML L19 | 10 / 10 | 119,875 | 917,504 |
| **Total** | **112 / 133** | **1,600,915** | **4,339,986** |

These counts measure the two eliminated copies. Caller output delivery and
ring updates still copy their normal published bytes.

## Validation and timing scope

ReleaseSafe passes 48 history-workspace tests and 144 compressed-workspace
tests. The crossing regression covers zero initial output, a three-byte
drain, released borrowed input, an oversized binding with valid input in its
unlent suffix, overlap rejection, retained encoded payload after failure,
unchanged published history and zero decoder-owned heap. The timed executable
passes 72 upstream full-byte checks and eight 256 KiB stack checks in each
workspace mode.

The target is the eight caller-wrap rows. Controls cover the eight matching
owned-wrap rows and eight non-wrap rows. The machine is an Intel Core
i7-10700K. Zig 0.16.0 builds the comparison probe with ReleaseFast and
`skylake+pku+sgx`. The baseline production tree at `ae8c5a12` matches
the timed `0549982e` tree in `src/`, the incremental comparator and the
build script. The reference is libzstd 1.6.0 at `01b7154f`.
Vort runs retained-context `reset+step+finish`. Libzstd runs
`ZSTD_DCtx_reset(session_only)+ZSTD_decompressStream`. Each child is
single-threaded. The unchanged matrix driver measures 24 iterations per pair,
with two warmup pairs and six timed pairs. It requires a CPU-to-wall ratio of
at least 0.95, within-child time spread at most 1.20, and SMT sibling activity
at most 1%. Each complete row requires four qualified children in BCCB order.
The development host also ran unrelated work.

All eight target rows were attempted first on CPUs 5/13 and then on CPUs
3/11. The two target passes produced 209 executed children and zero complete
qualified rows. On CPUs 5/13 the owned-wrap controls qualified 0/8 rows
across 89 executed children, and the non-wrap controls qualified 5/8 rows
across 150 executed children. The archive retains all 448 child reports and
844 preflight receipts. The eight-row target throughput and the production
adoption threshold remain unverified.

## Replay

`raw.tar.xz` contains the candidate and counter patches, plans, raw timing
samples, sibling and CPU receipts, validation logs, wire identities and the
counter trace for every replay. Each plan and child report records the binary
hashes and arguments. The timed probe and the instrumented probe were built
separately. Run the following in this directory.

```sh
sha256sum -c SHA256SUMS
python3 verify.py
```
