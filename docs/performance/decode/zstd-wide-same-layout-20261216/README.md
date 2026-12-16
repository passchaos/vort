# Zstd Wide same-layout disabled-proof control

On X-ray prepared, the Wide candidate reaches **0.972759x** composition.
Disabling the proof calls in that same ELF reaches **0.980666x**
composition. The direct Wide/disabled estimate is **0.991937x** with a
conditional 95% interval of **[0.992581, 1.005134]**. Most of the point
estimate loss against composition persists with the calls disabled.
The data leave the proof preconditions, checked-loop code generation
and across-image layout bundled in that remaining difference.

On SAO, enabling the proof and nonterminal loop improves **1.19%**
cold and **3.22%** prepared against the same-layout disabled control.
Their geometric mean is **1.022032x**, conditional 95% interval
**[1.015939, 1.031302]**. Wide reaches **1.006828x** target GM against
the original composition and still misses the X-ray control.

| Frozen condition | Wide / composition | Disabled / composition | Wide / disabled |
| --- | ---: | ---: | ---: |
| SAO full L3 cold | 1.000979 | 0.989165 | 1.011943 |
| SAO full L3 prepared | 1.012710 | 0.981097 | 1.032222 |
| Dickens 1 MiB L3 prepared | 1.006307 | 1.006652 | 0.999657 |
| Mozilla full L3 prepared | 1.002853 | 0.991855 | 1.011089 |
| NCI 64 KiB L19 cold | 1.001228 | 0.998563 | 1.002669 |
| X-ray 64 KiB L3 prepared | 0.972759 | 0.980666 | 0.991937 |
| XML 64 KiB L19 cold | 1.009569 | 1.022103 | 0.987737 |

For the X-ray prepared variant, the original checked loop starts
at `0x12bc5b7`, 55 bytes after a 64-byte boundary. The trial's
checked loop starts at `0x12bd8c4`, four bytes after that boundary.
Stack reservation grows from `0x20108` to `0x20128` bytes.
The physical `shlx` load remains at offset 50 modulo 64.
The first three FSE entries come from the same table offsets.
The trial stores all three to stack slots early. The older image
keeps one in a register at that point. These are properties of the
linked binaries and do not separately establish timing effects.

The measured increment against the disabled image supports a test
with the proven loop isolated in its own function and the original
checked loop as its own fallback owner.

The archive retains **26 attempted windows and 234 children**,
including 12 rejected windows. All 14 qualified windows replay.
Both paused gate trees resumed with all 11 original process start
identities after timing.

## Exact control and route checks

The experiment uses the exact composition and Wide probes from the
[Wide nonterminal screen](../zstd-wide-nonterminal-20261216/README.md)
on rebased Medium `242a27be`. The third probe is a binary control using
the Wide image with two patched direct calls to the table proof routine.
At `0x12bbcee` and `0x12bd0a4`, the five-byte calls are replaced with
`xor eax,eax` and three single-byte NOPs. The original instructions
testing bit zero of AL and selecting the checked Wide path follow
at the same addresses. The rest of the ELF is byte-identical.

The patch verifier binds the measured ELF hash, executable load ranges,
both original call targets, and the two following `test` instructions.
It regenerates the ten changed bytes on replay. GDB checks both return
sites. The disabled control has zero successful decisions in two
SAO cold decodes, three SAO prepared decodes including priming, and
three X-ray prepared decodes. The original Wide image also declines
on every X-ray invocation. All three exact images pass all 144 public
conditions with full decoded bytes, exact sizes and guard checks.

On X-ray, the same-layout contrast measures the effect of bypassing
the proof call while keeping the checked branch. On SAO, it measures
the combined effect of calling the proof and using the proven
nonterminal loop. The disabled/composition contrast also includes
the inactive admission logic and differently compiled checked code.

## Timing and replay

Host is i7-10700K with Zig 0.16.0 ReleaseFast, x86_64-linux-gnu
skylake+pku+sgx, one codec thread, the restored byte-identical
Silesia compressed fixtures, and pinned default-ASM libzstd 1.6.0.
Each full caller-buffer condition gets two windows on distinct
physical cores. Each attempted window rotates three roles across
three draws. The second pass reverses row and role order. Each of
nine children runs two warmups and six measured native/reference
pairs. Minimum combined elapsed time selects each role's child.
The first window with at most 1% SMT sibling activity qualifies.
Point estimates use selected child medians. Intervals resample
paired log durations within the selected windows and children.

```sh
sha256sum -c SHA256SUMS
scratch=$(mktemp -d /tmp/vort-wide-layout-replay.XXXXXXXX)
tar -C "$scratch" -xf raw.tar.xz
(cd "$scratch" && sha256sum -c SHA256SUMS)
taskset -c 0 python3 -B "$scratch/patch-control.py" --replay
taskset -c 0 python3 -B "$scratch/layout.py" replay
```
