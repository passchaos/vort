# Zstandard small literal-only blocks on a fresh reusable context

The measured Vort API is `NativeFrameDecoder.init(c_allocator)`, `decodeIntoSlice` and `deinit` per decode. Both implementations receive the same caller-provided output and frozen wire bytes. The cold reference creates a DCtx, calls `ZSTD_decompressDCtx`, and frees the DCtx per decode. Prepared rows prime and retain one context per side. The public stateless `zstdDecodeFrameInto` already uses a separate allocation-free path. This package makes no timing claim for that API.

The baseline is `ae8c5a12cc9f987796976fc9e811a9d7a4f47eb4`. `admission` skips the entropy workspace for complete raw/RLE literal sections with zero sequences while using the uncached decoder. `direct` also copies or fills these bytes immediately after validating their section bounds. Both candidates defer other forms to the existing decoder and keep newly created sequence workspaces across calls. Both accept the existing extended two-byte representation of zero.

## Wires and measurement

The 256-byte RLE sample comes from Silesia `mozilla[31288:31544]`. The pinned library's `ZSTD_compressSequences` with no external matches produced a 14-byte frame with one compressed block, RLE literals and zero sequences. The 64-byte raw-literal sample contains `dickens[4096:4160]` in an explicitly constructed 76-byte RFC 8878 frame. This representation costs more than an outer raw block. Three additional Silesia fixtures come from the pinned library's normal level-3 compressor. They cover an 8-byte outer raw frame payload, one sequence with raw literals, and 21 sequences with Huffman literals. `fixtures.json` records the exact selectors, shapes and SHA-256 values. The source files have SHA-256 `657fc3764b0c75ac9de9623125705831ebbfbe08fed248df73bc2dc66e2a963b` (mozilla) and `b24c37886142e11d0ee687db6ab06f936207aa7f2ea1fd1d9a36763c7a507e6a` (dickens).

The Intel Core i7-10700K ran one decoder thread pinned to logical CPU 7, sibling 15. Zig 0.16.0 built in ReleaseFast mode for `skylake+pku+sgx`. The reference was the existing libzstd 1.6.0 shared object at `/home/passchaos/Work/zstd/lib/libzstd.so.1.6.0`, SHA-256 `c76f4c4457df67a5e0c7bb6bb4f58b9857cf4f2cdd7925bfb9345daac4e6b83e`. The associated local checkout was clean at `01b7154f1172432f8abe9b3bb9909e14a1176b7d`. Each child verified the runtime version, mapped shared library, complete plaintext, guards, output length every iteration, and unchanged input/wire after each batch. Both timed variants were built from identical benchmark code. Only the evidence-local probe patch changes the standard `cold` lifecycle.

There are eight adjacent baseline/candidate process pairs per row and ten rows per candidate (160 children per candidate). Within each child the implementations alternate first position for two warmup and eight timed pairs, each with 6,000 decodes (100,000 for outer raw). The runner reverses row ordering on odd rounds and balances baseline/candidate order within each row. Per-row throughput improvement is the geometric mean of the eight paired ratios of baseline/candidate child median times. The reference-normalized ratio is the geometric mean of paired child median reference/Vort ratios (candidate divided by baseline). Reference-relative throughput is the median of the candidate children's median paired reference/Vort ratios. Nanoseconds per decode are medians of child medians. As a result, separately aggregated median times do not divide exactly to the paired ratio. The equal-weight two-cold-target CI resamples whole paired process rounds 10,000 times with seed 20261219.

## Results

Both candidates were archived. Admission-only reached **33.4531×** on the two fresh-context targets (paired 95% CI **32.6120–34.5129×**). Prepared RLE was **0.9519×** and cold Huffman was **0.9555×**, below the 0.98 control floor. Direct literal execution reached **56.6900×** on the two cold targets (95% CI **51.7414–60.9399×**). The fresh RLE and raw target candidate/reference throughputs were **0.6537×** and **0.8173×**. The warmed target gains were **1.4726×** and **1.4516×**. Outer raw was **0.9131×** cold and **0.8913×** prepared, and the cold raw-literal one-sequence control was **0.9719×**. Direct literal execution also missed the reference-normalized floor on prepared outer raw (**0.9648×**) and cold Huffman (**0.9667×**).

CPU 15 was available to other processes during timing. A live process snapshot during the first campaign showed other host threads on both logical CPUs. The second campaign captured per-child user/nice/system/idle/iowait/irq/softirq/steal tick deltas from Linux `/proc/stat` for CPUs 7 and 15. Sibling utilization (excluding idle and iowait) ranged from **0 to 85.7%**, with a median of **22.2%** over 160 child lifetimes. CPU ticks include the child's untimed setup and validation. The large fresh-context memory/latency difference is reproducible here but attribution of small control differences requires an idle physical core.

| Wire | Context | Admission/base | Direct/base | Direct/base, ref-normalized | Base ns | Direct ns | Reference ns | Direct/reference |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| rle-zero | cold | 32.0454 | 52.9399 | 51.3651 | 24480.9 | 456.0 | 305.0 | 0.6537 |
| rle-zero | prepared | 0.9519 | 1.4726 | 1.4446 | 651.2 | 434.5 | 91.5 | 0.2108 |
| raw-zero | cold | 34.9225 | 60.7058 | 64.4803 | 23277.9 | 364.0 | 296.5 | 0.8173 |
| raw-zero | prepared | 1.0025 | 1.4516 | 1.7150 | 592.0 | 369.9 | 93.4 | 0.2798 |
| outer-raw | cold | 1.0304 | 0.9131 | 0.9854 | 22.6 | 24.3 | 278.7 | 10.4727 |
| outer-raw | prepared | 1.0773 | 0.8913 | 0.9648 | 18.7 | 19.6 | 57.6 | 2.8193 |
| raw-sequences | cold | 1.0519 | 0.9719 | 1.0001 | 24176.7 | 24036.5 | 378.3 | 0.0157 |
| raw-sequences | prepared | 0.9806 | 1.0397 | 1.0086 | 701.5 | 693.0 | 165.5 | 0.2396 |
| huffman-sequences | cold | 0.9555 | 1.0271 | 0.9667 | 31118.7 | 30459.3 | 2315.0 | 0.0754 |
| huffman-sequences | prepared | 1.0075 | 0.9879 | 0.9900 | 6484.3 | 6692.8 | 2164.2 | 0.3236 |


The ns columns use the direct campaign's independently remeasured baseline and reference. Both campaigns retain every child and within-child observation (including warmups) in `raw.jsonl.gz`, and the per-row paired ratios and executable/library hashes in `summary.json`. `allocations.txt` calls the admission candidate `candidate` and the immediate-write variant `direct`. These observations measure one optional decoder allocation and include caller-provided output outside the decoder's heap. The experiment did not measure process RSS or libzstd heap use.

## Verification

The final direct variant passed the focused ReleaseSafe test, native decode-memory tests and WASI decode-memory gate in one build (13/13 steps, 58/58 native tests, WASI runner success). This includes initial and warmed zero requests, single retained allocation for coded blocks, denied-cache fallback, one- and two-byte zero counts, checksum success/failure, no writable output, output guards, earlier-block publication and error precedence for truncation, trailing bytes, oversized block and content-size mismatch. The final verification log is in `direct/verification.log.gz`. Only experiment artifacts are committed. An earlier draft of the new test expected SizeMismatch for a block larger than a single-segment frame's Block_Maximum_Size. The corrected regression separately checks CorruptFrame at that limit and SizeMismatch on a subsequent valid block exceeding the remaining frame output.

## Reproduction

Use a sibling worktree under the project's parent so the relative `../vail/archive_crypto` dependency resolves. Run these commands from a checkout holding this evidence. Build both probes at the same workspace path. The original probe records a git-ignored installed binary under each prefix.

```sh
package="$(pwd)/docs/performance/zstd/decode-small-literal-workspace-20261219"
run_dir="$(mktemp -d)"
tree="$(dirname "$PWD")/vort-replay-small-literals"
ref=/home/passchaos/Work/zstd/lib/libzstd.so.1.6.0
git worktree add --detach "$tree" ae8c5a12cc9f987796976fc9e811a9d7a4f47eb4
cd "$tree"
gzip -dc "$package/probe.patch.gz" | git apply
taskset -c 1,9 zig build -j2 build-decode-compare -Doptimize=ReleaseFast -Dcpu=skylake+pku+sgx --prefix "$run_dir/base"
python3 "$package/fixtures.py" "$run_dir/fixtures" /home/passchaos/Work/corpora/silesia-20261025/files "$ref"
for variant in admission direct; do
    gzip -dc "$package/$variant/production.patch.gz" | git apply
    gzip -dc "$package/tests.patch.gz" | git apply
    taskset -c 1,9 zig build -j2 build-decode-compare -Doptimize=ReleaseFast -Dcpu=skylake+pku+sgx --prefix "$run_dir/$variant"
    taskset -c 7 python3 "$package/measure.py" "$run_dir/base/bin/vort-decode-compare" "$run_dir/$variant/bin/vort-decode-compare" "$run_dir/fixtures" "$ref" "$run_dir/$variant-results"
    taskset -c 1,9 zig build -j2 test-zstd test-zstd-decode-memory test-zstd-decode-memory-wasm -Doptimize=ReleaseSafe -Dzstd-test-filter='reusable decoder only allocates an entropy workspace' --summary all
    gzip -dc "$package/tests.patch.gz" | git apply -R
    gzip -dc "$package/$variant/production.patch.gz" | git apply -R
done
```

The C interposer checks only the single live 56,344-byte allocation on this glibc target and is excluded from timed runs. `gdb -batch -ex "p sizeof(struct 'zstd.SequenceDecodeWorkspace')" "$run_dir/base/bin/vort-decode-compare"` gives 56,344. To reproduce an allocation row, build `cc -Wall -Wextra -Werror -O2 -shared -fPIC "$package/workspace_alloc.c" -o "$run_dir/alloc.so"` and prefix the probe command with `env LD_PRELOAD="$run_dir/alloc.so"`, replacing its batch options with `--iterations 1 --rounds 2 --warmup 0`. In this diagnostic, two fresh calls to each nonzero-sequence input allocate and free two workspaces. A primed retained context allocates once. Outer raw allocates zero. Both zero-sequence inputs allocate once per newly used baseline context and zero on either candidate. All observed workspaces were freed. The Zig regression additionally counts all allocator requests with a failing allocator and a counting allocator, verifies zero requests for the target, and verifies the existing fallback when the first coded block cannot obtain its workspace.
