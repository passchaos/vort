# Zstd Wide independent nonterminal owner

The frozen screen completed with missing qualified windows.
The incomplete rows are `zstd_nci_65536_19_cold`, `zstd_x-ray_65536_3_prepared`.
Aggregate performance promotion remains pending.

| Frozen condition | Outlined / baseline | Outlined / composition | Outlined / inline |
| --- | ---: | ---: | ---: |
| `zstd_dickens_1048576_3_prepared` | 1.003609 | 1.004545 | 1.007432 |
| `zstd_mozilla_full_3_prepared` | 1.001636 | 0.998821 | 1.004985 |
| `zstd_nci_65536_19_cold` | Pending | Pending | Pending |
| `zstd_sao_full_3_cold` | 1.185947 | 1.001670 | 0.996463 |
| `zstd_sao_full_3_prepared` | 1.193637 | 1.006927 | 0.999623 |
| `zstd_x-ray_65536_3_prepared` | Pending | Pending | Pending |
| `zstd_xml_65536_19_cold` | 0.998855 | 1.006077 | 1.004972 |

The terminal capture preserves **79** windows and
**1264** children, with **12** qualified windows.
Scope-invalidated attempts remain separate and their logs are archived.

## Changed boundary and verification

Four roles share the Medium base `242a27be`. Baseline, composition
and inline Wide reuse the exact previously timed probes. The
outlined role applies the verified source delta to inline Wide.
The same pre-Repeat fresh-table and zero-ML proofs now select
between two noinline functions. The original Wide signature and
section serve the checked loop. The proven function is linked in
its own section and runs the nonterminal loop and checked tail
over one private literal buffer. Both functions instantiate the
same inline execution source.

Both ReleaseSafe focused suites pass 13/13, including the Wide
guarded output, exact error, publication and nonterminal/terminal
handoff contracts. The outlined ReleaseFast build passes 11/11
steps. Every timed role passes all 144 public caller-buffer
conditions with exact bytes, counts, guards and unchanged inputs.
The archive holds linked disassembly and GDB entry observations
for the exact outlined probe. Its normalized instruction comparison
compares symbol-relative positions and instructions with direct
branch targets normalized and RIP-relative displacements hidden.
Both checked functions match that comparison completely. They retain
their 2,506- and 2,857-byte sizes and move 1,024 bytes, preserving
their positions modulo 64. Each differs in ten linked bytes.
The stock Huffman reservoir and both cursor bodies move by the
same offset and are byte-identical. GDB observes 109 proven calls and zero
checked calls per SAO decode, and one checked call and zero proven
calls per X-ray prepared decode.

## Matched timing and replay

Host is i7-10700K with Zig 0.16.0 ReleaseFast, x86_64-linux-gnu
skylake+pku+sgx, one codec thread, the restored byte-identical
Silesia wires, and pinned default-ASM libzstd 1.6.0. Each condition
gets two windows on distinct physical cores. Each attempted window
rotates four roles across four draws. The second pass reverses row
and role order. Each of 16 children runs two warmups and six
measured native/reference pairs. Minimum combined elapsed time
selects each role's child. The first window with at most 1%
SMT sibling activity qualifies. Intervals condition on selected
windows and children.

```sh
sha256sum -c SHA256SUMS
scratch=$(mktemp -d /tmp/vort-wide-outlined-replay.XXXXXXXX)
tar -C "$scratch" -xf raw.tar.xz
(cd "$scratch" && sha256sum -c SHA256SUMS)
taskset -c 0 python3 -B "$scratch/outline.py" replay
```
