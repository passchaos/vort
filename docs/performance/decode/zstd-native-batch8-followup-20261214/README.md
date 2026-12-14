# Native batch8 followup：inline 未完成，compact 完整 pilot 明确退步

本包保存两个独立的七行 native pilot。**inline 的父 state 为 failed，SAO full
prepared 在五个 planned CPU 上均未通过 SMT 门槛，原目录没有 aggregate；compact
完成了七行 pilot，但 target/control geomean 只有
`0.7793583124707288x / 0.8371215968068197x`。两者均未采用，也没有性能领先结论。**

[report.json](report.json) 是证据重放报告。`complete_replay=true` 表示存档记录全部
核验通过；inline 的 `pilot_complete=false`、`original_aggregate=null` 仍保持原始
事实。compact 的 `pilot_complete=true` 只覆盖七行，两个变体都未完成 144 行接受矩阵。

## 独立 scope 与实际计数

| Scope | 原父 state | 窗口 | Raw children | Qualified 行 | SMT 拒绝窗口 | 原 aggregate |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| batch8-inline | `failed`、`terminal=true` | 16 | 768 | 6 | 10 | 缺失，未补造 |
| batch8-compact revision 2 | `complete`、`terminal=true` | 12 | 576 | 7 | 5 | 完整七行，精确重算一致 |
| 全部存档 | 两个 scope 分开 | 28 | 1,344 | 13 | 15 | 不合并性能均值 |

每个窗口有八个 outer AB/BA paired round，每个 side 每 round 启动三个 child，
因此每窗口 48 个 child。每个 child 保存两对 warmup、六对 measured samples；
本包共核验 **8,064 对 measured samples 与 2,688 对 warmup samples**。
Child 选择使用 Vort+reference 的 combined measured duration 最小值。

保存的窗口 `.exit` 全部为 0，原始 JSON 均通过输出计数、完整输出、64 字节 guard、
输入不变、采样顺序、参考库闭包和实际 probe 身份校验。原父 pilot 主要保存
`state.json`，没有单独写入父进程 `.exit` 文件；本包保留该 schema 和各窗口退出码，
不新增推测的父退出码。inline 的失败原因是
`AssertionError('Some rows remain SMT-unqualified')`。

## Inline：六行有资格，SAO prepared 不得进入完整 aggregate

| 原声明 workload | Qualified candidate / baseline | 状态 |
| --- | ---: | --- |
| SAO full L3 cold | 0.8606014640050793 | Qualified |
| SAO full L3 prepared | — | 五个 planned CPU 均未 qualified |
| Dickens 1 MiB L3 prepared | 0.7625399964500629 | Qualified |
| Mozilla full L3 prepared | 0.7790097638949159 | Qualified |
| NCI 64 KiB L19 cold control | 1.0070046889756004 | Qualified |
| X-ray 64 KiB L3 prepared control | 0.8998106701719908 | Qualified |
| XML 64 KiB L19 cold control | 0.7878180878999455 | Qualified |

SAO prepared 的全部被拒窗口如下。它们保留 raw child、selected draws、完整
conditional bootstrap、原命令和 scalar SMT 百分比；没有选择其中一个填补缺口。

| CPU | Candidate / baseline | 保存的 sibling busy | 资格 |
| ---: | ---: | ---: | --- |
| 11 | 0.8630863785104065 | 1.350522% | 拒绝 |
| 2 | 0.8655270839809536 | 4.350453% | 拒绝 |
| 13 | 0.8620658093068970 | 1.325301% | 拒绝 |
| 4 | 0.8575346620912428 | 1.891397% | 拒绝 |
| 6 | 0.8571700707668134 | 2.039592% | 拒绝 |

不计算七行 target/control 完整均值，也不把“已经测过七个 workload”当作七行
资格完成。六个 qualified 点也不支持采用：多个目标或控制点显著低于 0.98。

## Compact：完整七行 pilot 的负结果

| 原声明 workload | Candidate / baseline |
| --- | ---: |
| SAO full L3 cold | 0.8466430546557991 |
| SAO full L3 prepared | 0.8504730914693093 |
| Dickens 1 MiB L3 prepared | 0.7216859644400339 |
| Mozilla full L3 prepared | 0.7099691877376828 |
| NCI 64 KiB L19 cold control | 0.9949376200963009 |
| X-ray 64 KiB L3 prepared control | 0.8732123135347060 |
| XML 64 KiB L19 cold control | 0.6752272106769931 |

原四个 targets 的 geomean 为 `0.7793583124707288x`，三个 controls 为
`0.8371215968068197x`。六个 qualified 行低于 0.98，SAO 两点也远低于预声明的
1.20 cliff 目标。原 `aggregate.json` 的 `adopted=false` 被精确保留。

原计划仍要求完整 144 行、至少 1.03 whole-matrix geomean、CI 排除 parity、
所有控制行至少 0.98、已声明 SAO cliff 至少 1.20。七行 pilot 的完成没有替代
这些要求，也没有修改 targets/controls。当前负结果应阻止采用此 compact 变体。

## 源码与编译阶段分别绑定

两个候选各自绑定 source patch、freeze、candidate、validation state、原脚本、
source snapshots 与 codegen ready metadata。取证核对了两个候选的原始完整 source
registry，包括新生产模块、测试与两份 fixture，并验证 measured executable 的
SHA256。两个 clean base 的 src/tools/build 输入与冻结 native baseline 相等。

| 身份 | Inline | Compact revision 2 |
| --- | --- | --- |
| Source patch SHA256 | `641695f36340d8aff9c879402d751fa24918dde5112e3a6a9f4906a0d7ebb225` | `96b10339cdefac3bd914f10e33841dc8fba7f896984b814ae0c57cb01e8d6a28` |
| Measured probe SHA256 | `1a0978a3b780d3017f3dbd8f0e8b382f58b30c78157fdd92944267e61992c13a` | `a7202419a624ca3981a3bba85aefca37902e4ced1f417ba9ea28c0d6911e2556` |
| Source registry digest | `27f5c3ce70b7f904231a9e35fa7e66989966d18fa93b10e88b2a2d71d68b4a52` | `7bb55637ea1dd364294cb2ff8ae21a67ce5a6a591f66ed174fea7557688166d6` |
| Focused ReleaseSafe 合约 | 15/15，exit 0 | 16/16，exit 0 |
| ReleaseFast probe build | 11/11 steps，exit 0 | 11/11 steps，exit 0 |

Inline 的源码变更仅为私有 `execute` 从 `fn` 到 `inline fn`。重放将该关键词
还原后与原父模块逐字节比较。Compact 的父模块是此 inline 模块；两者的 source
patch 与 probe 身份没有混用。

Compact revision 1 的首次编译以 exit 1 失败：两处数组参数缺少 `&`，无法转换为
slice。原失败日志、命令、state、source patch、tests 和 freeze 均存档。
Revision 2 只将两处 `expectEqualSlices(u8, original, actual)` 修正为
`expectEqualSlices(u8, &original, &actual)`。重放检查恰好两处、测试除此之外逐字节
不变，production root/module 的 source hash 与 revision 1 一致。
这次编译修正与 compact 的性能退步分别记录。

## Codegen、复制与 record 成本只作关联证据

Inline 的原 ready metadata 表述 per-record execute symbol/call/ABI packing
已消失，checked cold fallback 和 old scalar normalization 保持；记录了 dense
`2,944 bytes / 658 instructions / 156 stack refs`，wide
`2,953 bytes / 661 instructions / 164 stack refs`，prolog 相对 batch v1 未变。
Source record array 仍为 192 字节。

Compact 将 source record 改为 12 字节，八条记录数组为 96 字节，相对父数组少
96 字节。原 ready 表述 compiled prolog 少 96 字节，同时引入 active literal
FSE mapping scan、packing masks 和 rep-op branches。源审计还记录了 keep/swap/push
的 cache-store 数与复制路径 invariants。映射证明覆盖标准 literal 最大值 131071、
18-bit packing 上限 262143、active table 上限 512；两份 fixture 各有 64 个
active LL entries。源码、映射证明及原记录全部保留。

这些 ready/source-audit 成本与各自精确 candidate/source 身份关联。没有独立 raw
disassembly/command 收据，本包没有重新执行 codegen 检查。多个 representation、
scan、mask、分支及复制因素同时变化，现有样本没有分离它们的因果贡献。
**数组减半、execute 消失或编译通过都不是性能收益结论。**

## 生命周期、隔离与证据边界

Baseline native revision 为 `8e9f46beab8d882ebae7aa49990653bcabe65f70`，probe SHA256
为 `f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`；两个候选
base 都是 `e3675c84be80c47b160daaff8cefd9b56c00abd8`。
Pinned libzstd 是 1.6.0，SHA256
`ff67de9643e7cc0ce88265af3a6f4503c09ef107c094186980484751914ac9c8`。

两个 probe 都使用 Zig 0.16.0 ReleaseFast、`x86_64-linux-gnu`、
`skylake+pku+sgx`、一个 codec thread，在 i7-10700K 上比较 matched cold 与 prepared
public API。每 batch 迭代数为 64 KiB/1 MiB/full 对应的 100/20/1。
原重试 CPU 顺序为 `11,2,13,4,6`，observer 为 CPU 0。

原 measure 只保存 `sibling_busy` scalar，未保存 before/after tick counters。
重放只能核对已记录的百分比、拓扑和 1% 选择规则，不能重建或独立确认原始 tick。
所有被拒窗口完整保留。这是 development-host observational pilot，不是 dedicated
host 的全矩阵接受证据。编译日志 MaxRSS 属于编译/测试进程；本包未测 decoder heap、
allocation 或 peak RSS，也未完成全库、移植性、streaming 或整体 Zstd 领先验证。

## Standalone 重放与原文件保持

[raw.tar.xz](raw.tar.xz) 有 **1,550 个文件**，含全部原 partial/complete records、
拒绝窗口、revision 1 编译失败、revision 2 修正、原 producer/measure scripts、
source snapshots、freeze、身份与精确验证模块。未打包 ELF、缓存、库、plain/wire
payload。压缩大小为 **1,367,464 bytes**，SHA256 为
`8e3fd53b7e60c2e90bf0f94a5836500044fd2eccd418b697f276f5bd8a2f4818`。

[archive-index.json](archive-index.json) 逐文件记录 bytes/SHA；
[preservation.json](preservation.json) 核对 **1,548 个原文件**，打包前后全部不变。
另外两个空 baseline-equivalence diff 是本次生成的只读核验结果。

[replay.py](replay.py) 使用存档的精确 validators，关闭 live file verification 并
使用 lexical metadata-path adapter；不需要历史库、binary、corpus 或 source tree。
它检查所有 child、least-delayed winners、paired bootstrap、retry 顺序、被拒窗口、
source/validation/probe 绑定及 partial 状态，完整重放已取得 exit 0。
[negative-tests.json](negative-tests.json) 的 **18 个离线变异**全部被拒绝，包括 raw
hash 漂移、child 缺失、validation 关闭、observer/ELF 身份混用、winner/CI 篡改、
SMT 拒绝窗口晋升、伪造 inline aggregate、控制重分类及 revision 2 测试扩大。

```sh
cd docs/performance/decode/zstd-native-batch8-followup-20261214
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I -B replay.py --check report.json
taskset -c 0 python3 -I -B replay.py --negative-tests --check negative-tests.json
```

[pack.py](pack.py) 从原固定输入取证，拒绝覆盖已有 `raw.tar.xz`。本轮只执行了
CPU 0 的只读身份核验、封包、离线重放与证据变异；没有运行 codec 测试、编译、
timing、signals，没有修改任何原 root/source，也没有 commit 或 push。
