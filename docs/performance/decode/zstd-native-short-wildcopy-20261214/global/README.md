# Global short forward copies, December 14

This trial adds two or three ordered 16-byte moves for 17--48 byte matches
inside the existing bounded `appendForwardWildcopy16`. It keeps the
rounded-16 write window, overlapping-history order and exact fallback.
The patch applies to `6dbd686`, with the unchanged native `8e9f46b` baseline.

The three targets improve 5.44% at geometric mean, but the independent
`x-ray` control remains below 0.98x. The global trial is not adopted.
[All selected rows](aggregate.json)

| Native lifecycle and frozen wire | Candidate / baseline | Selected CPU |
| --- | ---: | ---: |
| Cold `nci` 64 KiB L19 | 1.05993x | 6 |
| Prepared `nci` 64 KiB L19 | 1.06444x | 11 |
| Prepared `osdb` 64 KiB L19 | 1.03907x | 11 |
| Prepared `mozilla` 64 KiB L19 control | 1.02004x | 11 |
| Prepared `x-ray` 64 KiB L3 control, independent repeat | 0.97365x | 2 |
| Prepared `mozilla` full L3 control | 1.00110x | 11 |

The initial qualified `x-ray` control is 0.97811x on CPU 11. Its independent
CPU 2 repeat confirms the loss. Four initial cold `nci` attempts exceed
1% SMT sibling activity; the subsequent CPU 6 attempt qualifies. Every
initial, rejected and retimed child remains archived. The aggregate uses
the explicit merged selection and leaves the initial screen intact.

Both probes use Zig 0.16.0 ReleaseFast for `x86_64-linux-gnu`,
`skylake+pku+sgx`, one i7-10700K thread, pinned libzstd 1.6.0 and identical
frozen plaintext/wires. Cold and prepared caller-buffer lifecycles match.
Each row has eight outer AB/BA pairs and three children per side and pair,
selecting the lowest combined Vort/reference duration. Each child has
two warmup and six measured inner pairs. The table reports geometric
means of selected median-time ratios; the separately recorded conditional
bootstrap uses inner paired log ratios.

ReleaseSafe passes 12/12 short-copy tests and 13/13 real medium/generic
comparisons, including output capacity, partial progress, errors and suffix
guards. The ReleaseFast public probe build succeeds. Each sampling wrapper
pauses only the verified locally owned Source build group and restores it.

Static parsing of the exact `nci` wire finds 1,326/1,342 sequences already
using wildcopy. The new fixed moves cover 605 sequences: 313 matches of
17--32 bytes and 292 of 33--48 bytes. Extending the caller write window
would not address this cost and would violate the frame suffix contract.
The next trial isolates this kernel to the existing medium executor while
preserving the generic copy implementation.

## Replay

The archive preserves build/test receipts, the exact source patch and
identities, all initial/retimed samples, SMT records and process restoration.
It needs no historical shared libraries or corpus files.

```sh
epoch=docs/performance/decode/zstd-native-short-wildcopy-20261214/global
(cd "$epoch" && sha256sum -c SHA256SUMS)
PYTHONDONTWRITEBYTECODE=1 python3 "$epoch/replay.py" \
  "$epoch/raw.tar.xz" --check "$epoch/aggregate.json"
```
