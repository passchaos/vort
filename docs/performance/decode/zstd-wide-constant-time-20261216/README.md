# Zstd constant-time Wide admission

The frozen screen completed with missing qualified windows.
The incomplete rows are `zstd_mozilla_full_3_prepared`.
The missing windows prevent an aggregate gate result.

Completed SAO rows below 1.20x are `zstd_sao_full_3_cold`.

| Frozen condition | Constant / baseline | Constant / outlined | Baseline / libzstd | Constant / libzstd |
| --- | ---: | ---: | ---: | ---: |
| `zstd_dickens_1048576_3_prepared` | 1.006350 | 1.003271 | 0.853997 | 0.863482 |
| `zstd_mozilla_full_3_prepared` | Pending | Pending | Pending | Pending |
| `zstd_nci_65536_19_cold` | 1.009693 | 0.993713 | 0.754792 | 0.761963 |
| `zstd_sao_full_3_cold` | 1.196266 | 1.007770 | 0.656482 | 0.780533 |
| `zstd_sao_full_3_prepared` | 1.200257 | 1.010919 | 0.653206 | 0.781125 |
| `zstd_x-ray_65536_3_prepared` | 1.052552 | 0.995998 | 0.883576 | 0.923827 |
| `zstd_xml_65536_19_cold` | 0.999605 | 1.003991 | 0.787299 | 0.783613 |

The terminal capture preserves **39** windows and
**624** children, with **13** qualified windows.
Scope-invalidated attempts remain separate and their logs are archived.

## Candidate and controls

The candidate reuses the outlined Wide nonterminal owner and replaces
scan-based admission with a bound on parser-produced maximum extra
widths and accuracy logs. The fresh compressed-table, four-stream,
physical-word, nonterminal and zero-ML-extra gates remain required.
The conservative bound admitted the same 272 observed blocks as the
scan on the 72 frozen compressed inputs. See the
[width verifier](../zstd-normalized-width-20261216/README.md).

All probes use the Medium candidate base
`242a27be5843f0ce497023e433466acf93fc488d`. The baseline is that
unmodified snapshot. Composition adds Generic bulk and Huffman batching.
Outlined adds the scan-based Wide proof. Constant replaces the
Wide proof with metadata. The linked archive retains the source
overlay, ELF identities, checked-loop inspection and GDB counts.
The constant-time image passes 144 public API conditions. Both
ReleaseSafe contract suites pass 13 tests each.

## Matched timing and replay

The probes use Zig 0.16.0 ReleaseFast, x86_64 Linux GNU,
`skylake+pku+sgx`, Intel Core i7-10700K, one codec thread and
the same Silesia wires with pinned default-ASM libzstd 1.6.0.
Cold uses caller-buffer one-shot decoding. Prepared retains both
decoder contexts. The raw manifest and child reports preserve the
sizes and hashes of the compressed inputs and plaintext. The
comparison measures whole-buffer wall time.

Each attempted window rotates the four roles across 16 fresh
children. A child measures two warmup and six timed native/reference
pairs. Selection uses the minimum combined Vort and reference time.
The first window with SMT sibling activity at most 1% qualifies.
The second pass reverses the row and role order and excludes the
first selected physical core. Both passes allow one retry epoch
for rows without a qualified window. A completed row aggregates
the two ratios by geometric mean. The conditional interval resamples
paired log times from recorded selections. Each SAO lifecycle
requires 1.20x over baseline, SAO GM at least 1.03x with the
interval above parity, and every aggregate control at least 0.98x.

Run from this archive's directory.

```sh
sha256sum -c SHA256SUMS
scratch=$(mktemp -d /tmp/vort-wide-constant-replay.XXXXXXXX)
tar -C "$scratch" -xf raw.tar.xz
(cd "$scratch" && sha256sum -c SHA256SUMS)
taskset -c 0 python3 -B "$scratch/constant.py" replay
```
