# Direct Source sequence table return, December 14

The trial returns already-complete Source sequence tables directly when
none of LL/OF/ML uses Repeat_Mode. It preserves the original resolver for
every repeated field. The candidate patch applies to
`e1f99eddf928814e9af68d2433d448b6b420545a`. The baseline executable is
`b7e31df`, whose production source and build files match that main revision.

The six-row ordinary Source staged-output pilot improves 1.43%, below
the default 3% adoption threshold. The change remains experimental.
No broader matrix or production adoption is claimed.

| Frozen full-file wire | Candidate / baseline | Conditional 95% interval |
| --- | ---: | ---: |
| `sao` L3 | 1.01748x | [1.01052, 1.02411] |
| `x-ray` L3 | 1.00622x | [0.99977, 1.01370] |
| `ooffice` L3 | 1.02491x | [1.01659, 1.03303] |
| `mozilla` L3 | 1.02221x | [1.01366, 1.03029] |
| `xml` L19 | 0.99776x | [0.98849, 1.00774] |
| `nci` L19 | 1.01743x | [1.00738, 1.02890] |
| Geometric mean | 1.01429x | [1.01080, 1.01787] |

The selected six rows move from 593.47 to 601.95 MiB/s and reach 48.10%
of the co-timed reference. That percentage describes these selected Source
conditions. Both Vort binaries and the reference use the same original
compressed and plaintext bytes, retained contexts, one thread, and
64 KiB input/output caps. The reference is pinned libzstd 1.6.0.
The i7-10700K probes use Zig 0.16.0 ReleaseFast for
`x86_64-linux-gnu`, `skylake+pku+sgx`. [Exact results](aggregate.json)

Each row contains four AB and four BA outer process pairs, one child per
side and order, two warmup and six measured inner pairs, and one decode
per side per inner pair. All decoded bytes, guards, counts, callback
accounting and retained workspace sizes are checked. The intervals are
conditional on the selected rows and recorded children. Callback totals
and decoder/workspace sizes remain unchanged. No row falls below 0.98x.
The co-timed reference process ratio is 0.99699x.

## Coverage and code generation

The existing 24-file block census contains 6,999 compressed blocks with
sequences; 6,130, or 87.58%, have no Repeat_Mode field. The trial rechecks
the frozen wire hash, block headers and mode bytes against that census.
Only 31 blocks repeat all three fields, making an all-repeat commit-copy
shortcut a much narrower candidate.

The independent-mode return avoids the semantic intermediate resolved
spec. Disassembly still reserves `0x18678` bytes in block preparation.
Its function grows from 12,864 to 13,167 bytes and static memcpy call sites
grow from 19 to 21 because the new branch adds its own return path.
These are static properties, not dynamic copy counts or an RSS estimate.
The limited measured gain motivates a larger reduction in table ownership
and materialization work. [Preparation code](prepare-codegen.json)

## Validation and rejected windows

The ReleaseSafe Source suite passes 126/126 tests, including all 64 wire
mode combinations against the independent slice resolver, malformed
metadata, callback failures, retries and block publication. The
ReleaseFast public probe build returns terminal success.

The first launch inherited observer-only affinity and failed before any
performance sample. Its log and isolation record are retained. The next
launch on CPU 7 exhausted three windows above 1% activity on sibling 15.
CPU 9 qualified four rows but exhausted the `xml` windows on sibling 1.
Only the missing `xml` and `nci` rows then ran on independent CPU 13;
both qualified. All rejected raw samples and checkpoints are retained.
The aggregate uses only the four qualified CPU 9 rows and the two
qualified CPU 13 rows.

Each launch pauses only the verified, locally owned Source repository
build group during sampling. Every isolation record confirms restoration
after success or failure. The existing acceptance queues and the frozen
counted-Huffman candidate remain intact.

## Replay

The archive contains the production patch, complete build and runtime
receipts, exact helper scripts, preparation disassembly, all qualified
and rejected children, frozen manifests and source/binary identities.
The replay checks the partial-window recovery, complete final attempt,
paired aggregate, callback/workspace invariants and process restoration.
It does not require historical libraries or corpus files.

```sh
epoch=docs/performance/decode/zstd-source-resolve-direct-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
PYTHONDONTWRITEBYTECODE=1 python3 "$epoch/replay.py" \
  "$epoch/raw.tar.xz" --check "$epoch/aggregate.json"
```
