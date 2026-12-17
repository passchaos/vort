# B source freeze and integration review

B has a separate uncommitted branch `boltha-ipc-zstd-index-stride-20261217` at Vort base `da6695f89a8103bd1e9b9737a2240d63c4e79f5d` in `/home/passchaos/project-z/vort-ipc-zstd-index-stride-20261217`. Parent owns main-cleanliness checks, final gate, commit and ff integration. This worker does not commit.

Exact source files:

- `src/zstd/match/controlled_search.zig` SHA256 `f902172b5c0431e6e5c81247d527987111bd49551595b76a0adfa8599ed3167b`.
- `src/zstd/match/controlled_search_tests.zig` SHA256 `419d540f6a4f21d9d9ab69dfb0b6481fd86720b68809bf9f99efafc9e5390770`.

`candidate.patch.gz` is the complete two-file B versus DA diff. `sources/after` contains exact frozen file bytes; patch equality and source equality have passed. `candidate-b-versus-a.patch.gz` isolates the stride change. A's original worktree and all A artifact hashes remain unchanged.

Suggested focused commit title: `perf(zstd): reduce controlled match index build overhead`.

Validation already terminal exit0: Debug24/24 (73029), ReleaseFast24/24 (18981),1920-case record differential25/25 (89008), fresh before/after IPC build (1505), fixed5x1024 full IPC samples (42750), conditional control build (94549),120 control timings (25459), IndexScratch capacity probe build (65864) and run. Wires and full logical values are exact; GNU text and actual `.text` decrease400bytes; cold absent-prefix retained IndexScratch requested heap saves196736bytes, with retained-prefixed capacity scope explicitly unchanged.

Primary IPC paired geomean1.27893500x and CI[1.26149694,1.29661412], LZ4 paired geomean1.00276572x. All twelve control rows meet the predeclared paired geomean>=0.98; weakest `text.l1`0.98283759x. Preserve its median0.97713122x, worstpair0.95327986x and CI[0.95877487,1.00750422] in integration review; this is not a claim of every statistic exceeding0.98.

Remaining parent steps:

- Verify main remains clean and identify the main revision before integrating the frozen two-file source.
- Assess the text.l1 weak control disclosure against the repository merge policy.
- Run the real complete `test`, `check`, `check-wasm` gate and wait for terminal status before any commit/push claim.
- Archive the current-source evidence bundle with the fresh before/frozen Boltha de35 lifecycle explicit, preserving all slow samples and A's REJECT evidence.
- Save only a coherent accepted increment, then rebase/verify/push and ff integration under the repository workflow.
