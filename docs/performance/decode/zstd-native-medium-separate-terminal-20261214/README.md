# Native Zstd medium split Huffman with an out-of-line terminal sequence

The candidate handles the terminal sequence in a separate function.
The grouped FSE loop always advances its three states, and both
routes share the same bounded copy logic. The tail validates the
exact reverse end before resolving offsets or copying literals.
The generated hot medium symbol is 3,389 bytes. It was 3,278 in
the production-equivalent baseline and 5,172 in the
[inline terminal candidate](../zstd-native-medium-terminal-20261214/README.md).

The probes match frozen Silesia bytes and a pinned libzstd 1.6.0.
They use Zig 0.16.0 ReleaseFast for `skylake+pku+sgx` and one
i7-10700K thread. Eight outer AB/BA pairs use three fresh child
processes per binary. Selection uses the existing caller-buffer
criterion of the lowest combined decode time within each side.
The reported point is the geometric mean of selected median
ratios. Every recorded child checks plaintext and guards.
Qualified windows have at most 1% SMT sibling activity.

| Candidate and workload | CPU | Candidate / baseline | Co-timed libzstd |
| --- | ---: | ---: | ---: |
| Inline tail, `dickens` 64 KiB L19 cold | 11 | 0.99659x | 0.99933x |
| Inline tail, `nci` 64 KiB L19 cold | 11 | 1.04089x | 0.99842x |
| Separate tail, `nci` 64 KiB L19 cold | 2 | 1.07190x | 1.00673x |
| Separate tail, `nci` 64 KiB L19 prepared | 11 | 1.06283x | 1.00139x |
| Separate tail, `dickens` 64 KiB L19 cold | 13 | 0.99092x | 0.98923x |
| Separate tail, `mozilla` 64 KiB L19 cold | 11 | 1.00438x | 1.00544x |
| Separate tail, `x-ray` 64 KiB L3 cold | 11 | 1.00573x | 1.00571x |
| Separate tail, `nci` 1 MiB L19 cold | 13 | 0.99669x | 0.99748x |

The original 0.94176x `dickens` control remains in the archive.
One candidate process took about 11.55 ms per batch while most
candidate processes took about 7.2–7.5 ms. The original median
of paired ratios was 0.99551x. Cycle sampling with the inline
candidate and baseline places roughly 46% of process periods in
the dense split-Huffman executor on both sides. Its 875 disassembled
instructions have 16 differences, all RIP-relative data addresses.
The recordings did not reproduce the slow process. They establish
the active executor and leave the cause of that process unresolved.

The split-Huffman ReleaseSafe filter passes 13 tests each on native,
i386 and WASI. The fixture checks exact output, a short output
buffer and surplus reverse bits. The screen qualifies the focused
target and four controls. The complete 144-row result is nearly
neutral, and the candidate stays experimental.
[Validated estimates](aggregate.json) · [Full matrix](full/README.md)

```sh
epoch=docs/performance/decode/zstd-native-medium-separate-terminal-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$PWD/tools/decode" \
  python3 "$epoch/replay.py" "$epoch/raw.tar.xz" --check "$epoch/aggregate.json"
```
