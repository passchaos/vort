# Medium dense state-noalias：独立八行 pilot，NCI 20% 门槛失败

原 runner `run.exit=0`、state complete，八行 diagnostic 全部取得资格。NCI cold 与
prepared 分别为 **1.1206020117412852x / 1.1541610529191928x**，两目标 geomean
为 **1.137257753446723x**；六 controls geomean 为 **1.0011433086707684x**，全部
≥0.98。但两个 NCI 点都未达到预声明的各 1.20，原 [aggregate.json](aggregate.json)
保持 **`screen_can_advance=false`、`adopted=false`**。

本包与原 [Medium shared dense pilot](../zstd-medium-dense-kernel-pilot-20261215/README.md)
都是独立对 native f49 baseline 的 screen。**没有 interleaved incremental A/B；
不能将两个独立 pilot 的 ratios 相除作为 keyword 增量收益。** 两目标 GM 也不是
global gain，没有 full144/cross-platform/full-root/industry-leadership 结论。

## 固定计划与精确窗口

| 原分类 / workload | Candidate / f49 | Qualified CPU |
| --- | ---: | ---: |
| Target：NCI 64 KiB L19 cold | 1.1206020117412852 | 11 |
| Target：NCI 64 KiB L19 prepared | 1.1541610529191928 | 6 |
| Control：SAO full L3 cold | 1.0054922779447695 | 11 |
| Control：SAO full L3 prepared | 1.0004079295626740 | 11 |
| Control：Dickens 1 MiB L3 prepared | 0.9985898034231516 | 11 |
| Control：Mozilla full L3 prepared | 1.0025866816785447 | 11 |
| Control：X-ray 64 KiB L3 prepared | 1.0040010763291345 | 11 |
| Control：XML 64 KiB L19 cold | 0.9958143775722623 | 11 |

总计 **12 windows / 576 raw children / 8 qualified / 4 SMT rejects**。
四个 reject 都是 NCI prepared：CPU 11/2/13/4 后 CPU 6 qualified；其余七行首个
CPU 11 窗口 qualified。所有 rejected ratios、raw samples、原八项 ticks、命令/
logs/exits、least-delay winner 和 conditional bootstrap 完整保留，没有覆盖旧窗口。

每窗口八个 outer AB/BA order，每 role/order 三个独立 child，48 children/window。
八个 selected 窗口有 384 children，加四个 rejected 窗口 192，合计 576。
每 child 两对 warmup、六对 measured pairs，合计 **1,152 warmup / 3,456 measured
pairs**。SMT qualification 由保存的 before/after 八项 `/proc/stat` fields 重算，
阈值仍为 1%；retry 顺序 `11,2,13,4,6` 与原计划相同。

固定推进条件仍是 target GM≥1.03、两个 NCI 各≥1.20、六 controls各≥0.98。
Target GM 与 controls 条件通过，两个 NCI 20% 条件失败。原 full144/3%/SAO20%/
all floors 没有改变，也没有由八行 diagnostic 替代。

Row CI 固定原 corpus/outer order/selected child，seed `0x20261214`、2,000
resamples，不覆盖 corpus或selection/ASLR uncertainty；没有新的 global acceptance CI。

## 一处 source keyword，独立 runtime measurement

Actual candidate 是
`29325d7d1f3611aeb69c80705861749e95ab18cf5979783484cd0f2aec972e4b`，
来自 `/dev/shm/vort-zstd-medium-state-noalias-validation.mdyy6v3h/install`。
Measured patch 为
`de95a50ce9a1c2db1dcc29f5739cbc291ad7a560650f56971f96e6e4e072e778`，51,326 bytes；
one-keyword delta 为
`8c0a1e7afd66b9f4434d0ec75104af9674bed25b0afb676fd37935e519c621b2`。
完整 **3,316-file source fingerprint** 是
`52bb089e532deb51c4dc6286f0a13d9130add1b8ec5b152503b23484c15718c1`。

对原成熟 Medium source，只在 `tryDecodeMediumSplitHuffmanSequencesDenseNative`
的一处 `state: *SequenceDecodeState` 加入 `noalias`。其余 source全部相同，共享
`dense_execute.zig` 与 `medium_dense_tests.zig` snapshots逐字节一致。原完整 patch
`dda136…` 与 parent candidate `c4f9fccb…` 单独保存，不混成此次 measured candidate。

Domain audit 是两个 private raw0xa8 routes 的 local state/output/written/frame/spec
独立 storage，以及 tests 的独立对象/allocator buffers。**没有承诺 derived spec
pointees、input/output/reader.bytes/LZ pointers 或完整对象图无 alias**，也没有
new spec/scheduler/thread/frame-field 改动。Original runtime ABI 保持。
原 strict cold L0/unpublished suffix callback proof、source audits、three snapshots/
preimages/patch/registry 与 parent source归档保留，不放宽 cold 语义。

## Static CG 与原函数 bytes 明确不同

原新旧 whole function 都为 **3,298 bytes / 739 instructions / 70 conditional
branches / 188 stack refs**。但 raw function bytes 不同：

| 函数 code slice | SHA256 |
| --- | --- |
| 原 Medium `base-medium.code` | `82e429f2c93749781b5996281af61335eb4b12d1ac5dc6cb2fd2589934b60126` |
| Noalias `trial-medium.code` | `0e330e7658e250b06c95203dea32626a6749de34be2dcb57f0851008f6e57cf1` |

每个 `.code` 只含该 3,298-byte function slice，不是 ELF payload。Raw code、
code-bytes JSON、instruction identity/diff、asm与CG probe身份均保存。差异位于
末尾 frame reps publication reorder 与 anon注释；`whole_instruction_text_equal=false`。
**Counts相同不代表whole machine code相同，也没有动态因果或keyword增量性能结论。**

## 实际 positive gates 与原字节

本 candidate 的 **15/15 ReleaseSafe focused tests 与 11/11 ReleaseFast probe-build
steps** 都 exit 0，使用此次 noalias patch/source，而不是原成熟 Medium validation。
原成熟 source/cold proof作为ancestor scope保留，不扩写成新 cross-platform/full gate。

Baseline 是 native revision `8e9f46beab8d882ebae7aa49990653bcabe65f70`，probe
`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`；
clean base为 `1c0625b0cfc1b6cce8d1f0d15bd646f65bcf5fbe`，production inputs相等。
两个role是 Zig0.16.0 ReleaseFast、x86_64-linux-gnu、skylake+pku+sgx、一个codec
thread；observer CPU0与采样核分开。原 pinned libzstd1.6.0/fixture bytes/geometry
保持，encoded/plain/ELF/cache不打包。

[raw.tar.xz](raw.tar.xz) 含 **699 files**，大小 **1,683,148 bytes**，SHA256：
`4e10a3ef15e80bfcc2130e3942fed100f9e06d1a4ea6442984a117812b9128f2`。
所有原 raw/源码/验证/CG/bytes/controls信息存档，三个baseline preimages与一个
empty equivalence diff作为生成文件区分。
[preservation.json](preservation.json) 验证 **695 个原输入**封包后不变；
[identities.json](identities.json) 保存 **3,427 个source/probe/lib/fixture身份文件**
的before/after SHA，全部相等。没有触碰任何原Root/source/docs/cache。

## 最小 standalone replay

[replay.py](replay.py) 使用 exact native validators 与 lexical metadata-path adapter，
无历史binary/library/corpus/source依赖。它重算全部 raw children、tick资格、
least-delay/CI、独立8行aggregate/gate、one keyword/source snapshots和不等code bytes。
**最终真实CLI pure replay terminal exit0**。
[negative-tests.json](negative-tests.json) 的 **13个既有semantic mutations**全部拒绝、
exit0，未扩大框架。

Preliminary复制缺CLI entry的空执行与错误沿用Dickens reject用例的失败记录单独
保留；它们不记作验证。补齐CLI并针对实际NCI prepared reject后，final结果另存。
没有把同count/code-difference/独立pilot归作functionality/IPC/memory/leader结论。

```sh
cd docs/performance/decode/zstd-medium-dense-state-noalias-20261215
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I -B replay.py --check replay-result.json
taskset -c 0 python3 -I -B replay.py --negative-tests --check negative-tests.json
```

本轮所有heavy固定CPU0，无build/timing/signals/source edits/commit/push；原Medium、
R4与其他docs/source/worker文件不改，拒绝后没有继续采样。
