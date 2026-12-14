# Medium shared dense kernel：独立 NCI 两目标/六控制 pilot，未达到推进门槛

本次原 pilot `run.exit=0`、state complete。独立预声明的 **NCI 64 KiB L19 cold 与
prepared 两行**分别为 **1.125549106055632x（+12.554911%）** 与
**1.1528869971537745x（+15.288700%）**，两目标 geomean 为
**1.1391360450049821x**。六个 controls geomean 为 **0.9984560164853308x**，
全部 ≥0.98。

**NCI 两行均未达到各自 1.20 的预声明门槛，`screen_can_advance=false`、
`adopted=false`。13.9% 是这两行的 target geomean，不是 global gain。**
未运行 full144/cross-platform/full-root gate，也没有 Source 或 Zstd 领先结论。

[aggregate.json](aggregate.json) 精确保留原八行结果，沒有套用旧七行的 target
分类。原 targets/controls 为：

| 分类 / 原 workload | Candidate / baseline | Qualified CPU |
| --- | ---: | ---: |
| Target：NCI 64 KiB L19 cold | 1.1255491060556320 | 11 |
| Target：NCI 64 KiB L19 prepared | 1.1528869971537745 | 11 |
| Control：SAO full L3 cold | 0.9990276608112627 | 11 |
| Control：SAO full L3 prepared | 0.9966610207869540 | 11 |
| Control：Dickens 1 MiB L3 prepared | 1.0013411544654214 | 2 |
| Control：Mozilla full L3 prepared | 0.9998137938091195 | 11 |
| Control：X-ray 64 KiB L3 prepared | 0.9961849073374177 | 13 |
| Control：XML 64 KiB L19 cold | 0.9977172838155965 | 2 |

## 预声明门槛与 CI scope

| 推进条件 | 本次事实 |
| --- | --- |
| 独立八行全部 qualified | 通过 |
| 两 targets geomean ≥1.03 | 通过：1.1391360450049821 |
| 两个 NCI 点各 ≥1.20 | 失败：1.1255491061 / 1.1528869972 |
| 六 controls 各 ≥0.98 | 通过，最低 X-ray 0.9961849073 |
| `screen_can_advance` / adoption | false / false |
| Full144/3%/SAO20%/all floors | 保持原要求，没有运行或替代 |

NCI cold 的 paired-log time CI 为
`[0.8832998023749024, 0.8888732150369306]`，转换后的 throughput CI 为
`[1.1250198375686822, 1.1321184464338487]`；prepared 的 time CI 为
`[0.8670126324709179, 0.8707771262249479]`，throughput CI 为
`[1.1483994812028055, 1.1533857322817531]`。

这些是 seed `0x20261214`、2,000 resamples 的 **固定 row/order 与 selected-child
条件区间**，不是 corpus、ASLR-selection 或 whole-product uncertainty；selected-
median 点估计与 paired-log center 分别保留，不混为单个 estimator。
结构改进和局部区间不替代预声明 runtime 判定。

## 全部窗口、child 与原 ticks

精确计数为 **12 windows / 576 children / 8 qualified / 4 SMT rejects**。
每窗口八个 interleaved AB/BA order，每 role/order 三个独立 child，因此每窗口
48 个；八个 qualified 窗口有 384 个 child，四个 reject 另有 192 个，全部保留。
每 child 两对 warmup 与六对 measured pairs，合计 **1,152 warmup pairs /
3,456 measured pairs**。

| 被拒原窗口 | Candidate / baseline | 原 raw ticks 推导 sibling busy |
| --- | ---: | ---: |
| Dickens CPU 11 | 1.0196191900611110 | 2.748177% |
| X-ray CPU 11 | 1.0023212669789858 | 4.632588% |
| X-ray CPU 2 | 0.9988278891467622 | 3.840000% |
| XML CPU 11 | 0.9946249535785039 | 1.333333% |

没有把被拒 Dickens 的较高点晋升为结果，也没有覆盖原 raw。原重试顺序
`11,2,13,4,6`、1% sibling gate、before/after 八项 `/proc/stat` fields 均保留。
重放重新计算 busy fraction/资格、全部三份 child 的 combined Vort+reference
duration 最小 winner、每个 row 的 bootstrap 和原 aggregate。

## 当前 frozen source 与原 exact cold contract

当前源码 origin 为 `/tmp/vort-zstd-medium-dense-kernel.m5e4lb8i`，clean base
`1c0625b0cfc1b6cce8d1f0d15bd646f65bcf5fbe`。Measured source patch 为
`dda136e8646f13383299258f51360533c97a40526266c8a80ab7e2f6efa064e5`，51,318 bytes；
full **3,316-file source fingerprint** 为
`c4fd91d0563bf815ec69914579cb747e31d98c0300a24d2883e045f346397966`。
Actual probe 是
`c4f9fccb30e0e2e11b5aab319d801eff539067d1de699e5b67f89fa43997c581`，
来自 `/dev/shm/vort-zstd-medium-dense-validation.mb2wmjmk/install`。

共享 `dense_execute.execute` 提取原 dense algorithm：old Dense 容量 16 KiB、
retain=false，alias-normalized algorithm 与原 code 保持。新 Medium 只在两个
private x64 caller 的原 raw mode 0xa8、既有 empty-history guard 内使用
4 KiB+16 scratch、retain=true；runtime parameters 与 old Medium 相同。
Original Medium/direct/diagnostic/Repeat/non-x64 路径保持原文。

Cold callback 使用原 exact `executeMediumSplitHuffmanSequenceCold` branch，
old Dense callback 仍为 `executeSplitHuffmanSequenceCold`。**L0 与 unpublished
suffix 反例保留 whole-buffer 检查，没有归一化、放宽或抹掉 suffix。**
Normalized source audits、三份 changed snapshots、baseline preimages、dirty patch
和 callback-retention proof 都保存。后续 noalias-state keyword variant 不属于此
source、probe 或 performance scope。

真实 NCI fixture provenance 是 3,884-byte wire、3,874-byte compressed block、
2,200 literals、1,342 sequences、raw mode 0xa8。既有 large-JSON fixture 的源路径
与 SHA256 独立保留，不生成或打包 corpus 正文。新 untracked shared module/tests
均包含在 source fingerprint 与三个 snapshots 内。

## Actual focused gates 与 static CG

原当前 candidate 的 receipts 全部 exit 0：

- 新 Medium focused：**15/15 ReleaseSafe tests**。
- 旧 Dense control 0：**13/13 tests**，filter `zstd split Huffman all-FSE path matches generic decode`。
- 旧 Dense control 1：**14/14 tests**，filter `zstd dense sparse-literal blocks select grouped decode`。
- Public probe build：**11/11 ReleaseFast steps**。

第二个 old control 原日志是 14/14，按真实 terminal 保存，未写成两次 13/13；
这些也不是旧 public 14-test candidate 的 validation。
原 control-live 与后来的 control-complete receipts 都保留，不把中间 state 当终态。

CG 与 actual probe SHA 绑定，原 whole-function metadata 为 **3,298 bytes /
739 instructions / 70 conditional branches / 188 stack refs**；原 asm/hash、
calls 与 scope 均保存。它是 static complete-function evidence，不是 dynamic
gain、compiled-stack/RSS 或某个 opcode 的因果 cycles。

Baseline native revision 为 `8e9f46beab8d882ebae7aa49990653bcabe65f70`，probe
`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`。当前 base 的
src/tools/build 输入与 baseline 相等。两者是 Zig 0.16.0 ReleaseFast、
`x86_64-linux-gnu`、`skylake+pku+sgx`、一个 codec thread；observer CPU 0 与
采样核分开。Pinned libzstd 1.6.0、固定 wire/geometry 和 matched cold/prepared
lifecycles 保持不变，source buffer容量不是实测 memory leadership。

## 原字节、最小重放与文件边界

[raw.tar.xz](raw.tar.xz) 有 **689 files**，大小 **1,154,056 bytes**，SHA256：
`a387eb48eb103c9a39aa0f161105f17be53aa9dc89614311a858573a80735f2e`。
保存全部 qualified/rejected raw、interleaved commands/durations、原八行 plan、
source/fixtures-provenance/gates/controls/cold audits、原脚本与 static CG。
ELF/cache/corpus 正文不打包，Source/Module/Test snapshots 保留。

[archive-index.json](archive-index.json) 逐文件记录 bytes/SHA；
[preservation.json](preservation.json) 复核 **685 个原输入**封包后不变，另外四个
文件是三个生成 preimages 与 empty baseline-equivalence diff。
[identities.json](identities.json) 的 **3,427 个 fullsource/probe/lib/fixture** 文件
before/after SHA 全部一致。四个 exact helper 副本单独保存。

[replay.py](replay.py) 不需要旧 ELF、库、corpus、source checkout；使用 exact
archived validators 与 lexical metadata-path adapter，完整遍历并重算所有 child/
winner/ticks/CI/独立 target-control aggregate，**final terminal exit 0**。
[negative-tests.json](negative-tests.json) 的 **13 个既有 semantic mutations**全部
拒绝，包含 old-seven-row plan 替换、SMT reject 晋升、tick/scalar 伪造、缺 child、
output/guard/CPU/executable、winner/CI；没有扩大 mutation framework。

```sh
cd docs/performance/decode/zstd-medium-dense-kernel-pilot-20261215
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I -B replay.py --check replay-result.json
taskset -c 0 python3 -I -B replay.py --negative-tests --check negative-tests.json
```

本轮只在本新目录做 CPU 0 的取证/封包/离线重放，未修改任何原 source/root/raw、
其他 docs 或新 noalias-state 树，没有 build/timing/signals/commit/push。
