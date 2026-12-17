# Current Boltha 453 integration observation

This is a separate current-source epoch using Boltha
`453f25690f33ca4abd3d35bb0917703c22bff790`, fresh Vort before
`f835b31293cdeb8b72f772e9792d9fac6e775a9e`, and after
`89a642174865f34d6d310881ee299293fda0c68f`. The original Boltha 754 candidate
screen and its 140 samples remain separately preserved in the parent archive.
Current evidence contains 20 primary samples and six reference samples; these
26 samples are not combined with the old screen or its 12 level controls.
The small Vort package copies five JSON files byte for byte. The
[Boltha current453 package](../../../../../../boltha/docs/performance/arrow-ipc-match-front-linear-20261217/integration-current453/README.md)
retains the complete current raw evidence. [current453-origin.json](../current453-origin.json)
maps local copies and the corresponding peer paths.

| Current full IPC write | Paired geomean | 95% paired log-t CI | Worst pair | Wire bytes |
| --- | ---: | --- | ---: | ---: |
| Zstd | 1.1653201618135371x | 1.1553938192828273–1.1753317845962203 | 1.1516828473113252x | 24,024 |
| LZ4 | 0.991980261124313x | 0.9698996346315618–1.014563572687667 | 0.962062250821431x | 72,712 |

[summary.json](summary.json) retains all five paired rounds per codec and the
`PASS_CURRENT_PRIMARY` decision under the declared geomean gates. The LZ4
worst pair and confidence interval lower bound are retained exactly as measured;
there were no exclusions or retries. [predeclared-policy.json](predeclared-policy.json)
declares 1,024 writes, 256 warmups, CPU 15, fresh ReleaseFast/native/libc
executables, and no repeat of the old control matrix.

The baseline median is 3,561,676 rows/s. An inherited derived label originally
used 3,394,391 as its reference; the predeclared reference is 3,503,713. The
corrected correspondence is 1.0165433070573988x. Both the original derived
[summary-original-derived-label.json](summary-original-derived-label.json)
and corrected summary are preserved byte for byte, together with the original
correction explanation in [identities.json](identities.json). This offline
label correction left all 20 timings, codec statistics, sources, and binaries
unchanged and did not rerun timing.

[reference-three-pairs.json](reference-three-pairs.json) is a separate
observation of three after/reference complete-stream pairs against the existing
Arrow RS 59.1.0/libzstd 1.5.7 executable. Median throughputs are 4,134,011 and
23,644,304 rows/s, giving 0.17484172932305386x; wire sizes are 24,024 and
46,040 bytes. This observation is not an acceptance gate and is not pooled
with the primary samples.

The current executable identities are before SHA256
`c56a63c7ab0c5519c730a4f08a61b82ce00ce1ee19fea23de185c80b298cd2d5`
and after SHA256
`58f520a6a2deae995e37e38fe638f81546aef85af925f7d5916de06a539e71d6`.
Their `.text` sizes are 2,570,301 and 2,572,221 bytes, a delta of 1,920 bytes.
These current identities are distinct from the original 754 executables.

The canonical [Vort gate record](../vort-final-gate-pending.json) now records
session 33837 as completed with exit 0 and the owner's original terminal
receipt. Its `pending` filename remains for existing links. The current453
addition itself changed no gate or static-launch fields; the later frozen
terminal evidence is preserved independently in
[gate-terminal-origin.json](../gate-terminal-origin.json). Original current453
JSON files and their pre-terminal source sidecar remain unchanged.
Historical session 65441 is not evidence that this candidate passed its new
full gate. No build, timing, or gate operation was performed while copying
these current summaries.
