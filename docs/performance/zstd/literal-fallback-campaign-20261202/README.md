# Literal fallback six-round campaign, 2026-12-02

Raw records behind the [literal fallback plan](../literal-fallback-plan-20261127.md)
update. This is the predeclared DefaultL3 formal shape (12 Silesia 64 KiB
rows, six paired rounds, 72 pairs / 144 children) run on the development
host, not a dedicated performance host.

Baseline is the frozen d5d9d8aa probe; candidate is the frozen `beb79f99…`
prototype, whose three Zstd source files are byte-identical to the worktree
at commit time (`literal_fallback.zig` `f87ae0ff…`, `controlled_frame.zig`
`c7add1f1…`, `zstd.zig` `0904e598…`). Public `encodeFrameWithLevelAlloc`
level 3, greedy / search-budget 24 / rep-beam false / fast-compressed, no
dictionary. Warm one owning encode/free outside the timer, then one
continuous encode / length-mix / free. ReleaseFast, `x86_64-linux-gnu`,
`skylake+pku+sgx`, CPU 2 affinity, one codec thread, AB/BA interleaved.

`rounds6/` holds every child's original probe JSON and `summary.json`, which
recomputes each row's paired geometric mean and 95% t-interval from the raw
ns. Every baseline/candidate initial warm wire is byte-identical.

| Row | Paired GM | 95% CI | Min pair |
| --- | ---: | --- | ---: |
| dickens | 1.0488 | [1.0442, 1.0534] | 1.0447 |
| mozilla | 1.0177 | [1.0029, 1.0327] | 1.0016 |
| mr | 1.0458 | [1.0366, 1.0550] | 1.0324 |
| nci | 1.0779 | [1.0574, 1.0988] | 1.0467 |
| ooffice | 0.9985 | [0.9683, 1.0298] | 0.9421 |
| osdb | 1.0827 | [1.0777, 1.0877] | 1.0744 |
| reymont | 1.0535 | [1.0511, 1.0559] | 1.0509 |
| samba | 1.0145 | [1.0107, 1.0183] | 1.0089 |
| sao | 1.0404 | [1.0334, 1.0475] | 1.0295 |
| webster | 1.0596 | [1.0488, 1.0706] | 1.0518 |
| x-ray | 1.0057 | [0.9963, 1.0151] | 0.9965 |
| xml | 1.0172 | [0.9985, 1.0362] | 0.9848 |

Equal-row aggregate GM **1.0382x**. Every row clears the 0.98 point floor.
One row, ooffice, has a 95% lower bound below 0.98: its candidate time is
bimodal (typically ~2.89 ms, one child at 3.10 ms) while the baseline stays
within 2.91-2.95 ms. A separate twelve-pair ooffice run before this campaign
gave GM 1.0084 with every pair at or above 0.980; it is a different epoch and
is not merged into these numbers.

No sample was filtered, retried or added. The two-round pilot's 0.9755
ooffice rejection came from a single 0.9305 pair; six rounds move the point
estimate above the floor but do not tighten the interval enough to clear a
per-row CI floor on the development host.
