# Brotli literal context and pair coverage

The opt-in meta-block diagnostic now records literal runs, block boundaries,
context independence, code-length histograms and greedy non-overlapping W10/W11
pair opportunities. The tracker is allocation-free; report publication retains
the existing allocator ownership and output-limit contracts. Semantic replay
runs outside production-stage clocks and checks bit position, distance state
and output history against public decoding. Normal decoding does not collect
these counters.

`inline-external` retains the original inline/external route policy and accepts
1..64 trees (default 8). `all-prepared` explicitly expands the diagnostic scope
to prepared routes and accepts 1..256 trees. Pair counts are abstract semantic
opportunities, not measured throughput or proof that a lookup table fits the
existing root width or workspace: W10 needs at least a nine-bit root, W11 at
least ten bits. Reported table bytes are hypothetical geometry only.

```sh
zig build -j2 build-br-literal-pair-probe -Doptimize=ReleaseFast
zig build -j2 test-br-literal-pair-diagnostics \
  test-br-literal-pair-diagnostics-wasm test-br-literal-pair-probe \
  -Doptimize=ReleaseSafe --summary all
zig build run-br-literal-pair-probe -- --help
```

The native/CLI gates pass 41 tests, and actual wasm32-wasi execution passes
37 tests. Coverage includes an independent oracle for all 4,096 length triples,
run/block boundaries, singleton and long-code fallbacks, scope/tree limits,
JSON round trips, semantic replay and induced allocation failures. A forced-
moving allocator also exposed a pre-existing staged-publication leak, fixed
separately by retaining owned records under `errdefer`.

The frozen December 10 survey covers 72 reference Brotli wires in both scopes.
Context-independent blocks without hoisting appear in wide9 (3 rows, 7 blocks,
5,277,701 literals), wide10 generic (2 rows, 8 blocks, 7,778,627 literals), and
paired-wide (2 rows, 2 blocks, 1,446,614 literals). Their union is 6 rows and
17 blocks, all q6. Counts describe execution opportunities, not speedups.
The initial small-tree pair proposal misses the wide9 x-ray 64 KiB q6 cliff;
this evidence instead motivates eliminating unnecessary per-literal context
calculation for fully independent maps before considering larger pair tables.
