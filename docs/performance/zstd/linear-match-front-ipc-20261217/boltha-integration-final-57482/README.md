# Completed Boltha integration verification 57482

The accepted implementation was integrated at fixed source commit
`4f7bab70fac04edbe062a18a268a09b467f65b86`, as recorded by the original
fast-forward receipt. Both full gates completed: the frozen Vort gate 33837
and the subsequent Boltha integration gate 57482. This package preserves the
Boltha verification: session
57482, launch chunk `efbf3f`, terminal chunk `a8d649`, exit 0, with
**215/215 steps succeeded; 17964/17964 tests passed**. The command was
`taskset -c 0,8 zig build test -j2 --summary all` in the Boltha worktree, using
Boltha source `453f25690f33ca4abd3d35bb0917703c22bff790`.

Eleven original files are copied byte for byte, with deterministic gzip for
the five rollout records and completed log. [origin.json](origin.json) maps
the stored names, original bytes, and hashes. The
[Boltha peer package](../../../../../../boltha/docs/performance/arrow-ipc-match-front-linear-20261217/integration-final-57482/README.md)
contains the corresponding evidence. The original
[integrated-verification.json](integrated-verification.json) is a derived
index; it is checked against the following original record chain:

| Original record | Captured fact |
| --- | --- |
| [7364](original-rollout-line-7364.json.gz) | CommandExecution backgrounded, process 57482, exact redirected command and execution ID |
| [7365](original-rollout-line-7365.json.gz) | Output element 7 is the actual launch result; earlier elements preserve rebase and fast-forward receipts for delivery 4f7bab |
| [7369](original-rollout-line-7369.json.gz) | Same CommandExecution ID and process, completed with exit 0 and duration 846.870762697 seconds |
| [7373](original-rollout-line-7373.json.gz) | TerminalInteraction process 57482; call_id points to that CommandExecution |
| [7376](original-rollout-line-7376.json.gz) | Output element 1 contains the fulfilled terminal result; elements 2 and 3 preserve the actual summary, Boltha 453 HEAD, and Vort 4f7bab HEAD |

[direct-launch-result.json](direct-launch-result.json) exactly matches the
original launch result. [direct-terminal-result.json](direct-terminal-result.json)
exactly matches the original terminal result and has no session field; no
field or payload was added. The original records, execution ID, process ID,
terminal interaction, and tool call IDs establish the correspondence.

The [completed log](boltha-full-integrated.log.gz) decompresses to 37,435
bytes with SHA256
`e98efe716c9b8f1fa51af2ebb1e9aa37faf4adb6958f0905950edad98fdfabbf`.
Its final summary agrees with the raw terminal observation and derived index.
This is a separate completed Boltha verification from the frozen Vort gate
33837 and the current453 performance observation; their original identities
and samples remain unchanged.

Read-only Git object checks establish delivery `4f7bab` parent `ab55f7f`,
gated `89a6421` parent `f835b312`, identical build inputs between `ab55f7f`
and `f835b312`, and identical build inputs between delivery `4f7bab` and gated
`89a6421`. Build inputs are `src`, `build.zig`, and `build.zig.zon`. The three
delivery source files match the original timed/current hashes. The current
HEAD may advance through documentation commits; the verifier allows changes
to `README.md` and `docs/` with the same build inputs. The absent old `4f130425`
context is not used as an object or identity.

[cancelled-verification-note.json](cancelled-verification-note.json) preserves
the reason for cancelled session 43280, exit 130: the attempted fast-forward
failed and that build still used pre-V2 source. Its
[empty original log](boltha-full-before-integration-cancelled.log) is retained.
This cancelled attempt is excluded from validation.

[verify_integration.py](verify_integration.py) checks stored/original hashes,
the original record chain, direct-result equality, derived-index consistency,
Git source relationships, protected existing evidence, and optional peer
copies. It parses original tool records as data and never executes or replays
their commands. Run it with `--require-peer`, or use the parent archive's
verifier. No build, test, timing, gate, replay, commit, or push was performed
while assembling this package.
