# Zstd native kernels：两个独立 seven-row pilot

**Batch v1 拒绝；count-low 仅有 pilot 信号，均不采用。** 原 targets 与 controls
完整保留，没有把 X-ray 的控制行提升为新的验收对象。完整 144-row matrix 由另一个
工作流准备，本包没有其结果，也不声明 parity、leadership 或完整性能验收成功。

| variant | 原 targets geomean | 原 controls geomean | 决定 |
| --- | ---: | ---: | --- |
| native batch8 v1 | 0.7105309768841361 | 0.7931171135769716 | 明确拒绝 |
| Huffman count-low | 1.0204353859916009 | 1.03106581225216 | pilot 信号；完整 144 行尚待验证 |

这里的主指标是每个外层配对中 baseline/candidate **Vort median time** 之比，再取
8 个外层配对的几何均值。`paired_bootstrap` 另外使用 selected child 的 inner
paired log ratios，中心与主 median 指标不完全相同；两者均保留原值，不能互相替换。
原 runner 没有给 target/control geomean 发布整体 CI，本包没有补造它。

## 独立 replay 与完整性

Python 标准库即可运行；可将整个目录复制到其他位置。replay 不需要历史 baseline
或 candidate executable、参考库、语料、checkout 或缓存，不执行任何 producer
入口、decoder、build、perf 或 C oracle。

```sh
taskset -c 0 python3 -B replay.py
taskset -c 0 python3 -B replay.py --negative-tests
sha256sum -c SHA256SUMS
```

`helpers/` 包含原 `tools/decode` 的 **evidence、matrix、fixtures、pmu_evidence**
四个完整模块；所有模块也保存在 raw 包中并逐字校验。`evidence` 对 PMU 模块的依赖
不能遗漏。replay 调用原 `validate_report(..., verify_files=False)`、
`least_delayed_child`、`arguments`、`task_id`、`bootstrap_log_mean`。只读 lexical
Path adapter 用来比较已归一化的原 provenance 路径，阻止历史文件系统解析。

每份 child 重放验证 fixture 大小/SHA、codec/lifecycle/API、reference mapping、
compiler/CPU/target/thread/executable provenance、64-byte alignment/guards、每批
output/count/input-unchanged 标志、warmup/inner pair ID 与 first order、mix、median
和 PMU scope；随后验证准确的 child argv。每个外层配对依据三个 child 的双方总
耗时选择 least-delayed child，不按 ratio 或最快的单侧挑选。原 window 的全部
winner、median ratios、co-timed reference ratios、bootstrap 与 summary 精确比对，
最后重建原 screen 的首个合格窗口与每个 variant 的 aggregate。

| variant | 保存窗口 | 合格窗口 | SMT 被拒窗口 | raw child |
| --- | ---: | ---: | ---: | ---: |
| batch8 | 12 | 7 | 5 | 576 |
| count-low | 7 | 7 | 0 | 336 |
| 合计 | 19 | 14 | 5 | **912** |

样本数由实际文件推导，并与每窗口 `8 outer × 2 roles × 3 children = 48` 校验，
不是预填的估计。912 份 child 各有 6 个 measured pairs、2 个 warmup pairs，合计
5472 measured pairs 与 1824 warmup pairs。19 个窗口共 152 个 outer strata，合格
的 14 个窗口共 112 个 outer strata。raw 包还保存全部 command、exit、日志、
plan、ready、runner、measure、freeze、candidate、codegen 与 source patch。

**SMT 证据边界：**原 measure 只写 `summary.sibling_busy`，未持久化原 before/after
tick counters。因此本包可重放全部 child 与统计、校验原 CPU retry 顺序及首个
`sibling_busy <= 1%` 的选择，却无法重算 SMT fraction 的分子/分母。全部被拒窗口
与其原 scalar 都保留；archive index 与 replay result 显式记录这个缺失，未补造 ticks。

14 项拒绝检查包括 digest drift、missing child、missing PMU dependency、关闭
full-output/guard 验证、probe 移到 observer CPU、替换 executable SHA、丢弃 inner
pair、混入另一 libzstd mapping、改变 least-delayed winner、篡改 paired CI、提升
SMT 被拒窗口、将 X-ray control 提升为 target、改变独立 C oracle 的 repcodes。
除 digest/missing 类外直接测试语义，避免只依赖最外层 SHA。

## 原七行结果与分组

| workload | 固定分组 | Batch v1 median ratio | Count-low median ratio |
| --- | --- | ---: | ---: |
| sao-full-cold | target | 0.7992033434041981 | 1.0405764976916354 |
| sao-full-prepared | target | 0.7934200090581625 | 1.0276283692262904 |
| dickens-1m-prepared | target | 0.5903460807906868 | 1.0023297931837172 |
| mozilla-full-prepared | target | 0.6808711633048459 | 1.011629078134223 |
| nci-64k-cold | control | 0.9950272311386236 | 0.9987330373929719 |
| x-ray-64k-prepared | control | 0.8040653307463885 | **1.105048193629852** |
| xml-64k-cold | control | 0.6235706415062393 | 0.9931812806496676 |

Count-low 的 Sao cold/prepared 分别约 +4.058%/+2.763%；X-ray prepared control
约 +10.505%。目标 geomean 约 +2.044%，尚不足以从 pilot 接受该候选。固定后续
验收仍要求 144 Zstd rows、whole-matrix geomean >=1.03 且 CI 排除 parity、已知
Sao cliff >=1.20、所有控制行 >=0.98；这些 bar 原样保存在 plan 和 aggregate。

5 个被拒窗口全部属于 Batch v1：Sao cold CPU11、Mozilla prepared CPU11/CPU2、
Nci cold CPU11、Xml cold CPU11。保留这些窗口及随后合格的 CPU2/CPU13 窗口；
不能从拒绝窗口中挑更好 ratio。Count-low 七行均在首个 CPU11 窗口满足 SMT scalar 门槛。

## 冻结身份与测量范围

- baseline：native model source revision
  `8e9f46beab8d882ebae7aa49990653bcabe65f70`，probe SHA
  `f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`。
  两个 `native-frozen.json` 原字节完全相同。该 freeze 的 source 字段只记录 revision，
  不包含完整 baseline 文件 registry；另存的两次只读 `git diff` 收据确认 baseline 与
  clean candidate base 在 `src/tools/build/build.zig/build.zig.zon` 输入范围相同。
- 两 candidate 的 clean base 均为
  `e3675c84be80c47b160daaff8cefd9b56c00abd8`，dirty source registry、build argv、
  executable SHA、freeze 与正 gate candidate metadata 全部绑定，不能只拿 base
  revision 代表被测源。装包时每个 candidate 的 2472 个 source registry 文件均
  做了 live SHA 校验；声明的变更 source 文件另存逐字快照。
- Batch v1 source patch SHA：
  `c6fe99d509088555249938ef4fed7aeb496703f84f00e30227349e7b73d53182`。
  Executable SHA：
  `8f3ea23ce7834d642d50b6ecf9ff15430f839ca8aeda05889036bd07c438172b`。
- Count-low source patch SHA：
  `c99f397f909f35e9a2f4fe32333aa56066f84a873dbdae39f2e1ab70640012e6`。
  Executable SHA：
  `3a940e0745557f88c7dd0f6b1c1f9e1b9a54fbd0a6ddf8767562dd25922bbb73`。
- Intel Core i7-10700K、Linux x86_64、Zig 0.16.0、ReleaseFast、
  `skylake+pku+sgx`；每个 probe 单线程且绑一个 benchmark CPU，observer 为 0。
  frozen environment 为 powersave / intel_pstate / turbo enabled，明确属于
  development-host observational baseline，不是 dedicated-host acceptance。
- 参考 libzstd **1.6.0**，冻结的库/header/source/version/compiler/flags 与完整
  Silesia fixture metadata 均保存在 native freeze 中；每份 child 的 loaded mapping
  与 reference identity 校验一致。本包不打包 executable、系统库或 caches。
- warmup 2、measured rounds 6；64 KiB / 1 MiB / full 的 iterations 为 100/20/1。
  每行 8 个外层配对，顺序 AB、BA 交替；每侧 3 个独立 child。
  Bootstrap 固定这 8 个 strata，按 inner first order 分层，2000 resamples、
  seed `0x20261214`；原 `ci95` 是 time ratio，转换为 throughput CI 必须取倒数并
  反转端点。它不估计新语料、不同主机或整体进程间总体不确定性。
- cold API：Vort `decodeFrameInto` / `ZSTD_decompress`；prepared API：
  `NativeFrameDecoder.decodeIntoSlice` / `ZSTD_decompressDCtx;retained-DCtx`。
  这是 native decode pilot，与之前 Source-to-sink 结果属于不同生命周期。
- 没有本轮 runtime RSS、allocation 或 peak-memory 证据；CG 的 stack references、
  stack-frame delta 与 source record 大小不等于运行时内存测量。

## Codegen scope 与 Batch v1 的下一步

`pilot/codegen.json` 与 `ready.json` 保存只读 CG 审计及其 executable SHA，replay
将其与对应 candidate 绑定。Count-low 让 raw u16 entry 直接提供 SHLX shift count；
8-symbol body 的 bytes/instructions/stack refs 从 1177/284/27 到 986/227/20，
但 5-symbol body 的 stack refs 从 13 到 21。这里只描述代码，不据此断言性能因果。

Batch v1 有 8 个 24-byte records，record array 为 192 bytes；CG 记录 dense/wide
stack delta 为 +208/+240 bytes，execute helper 为 513 bytes、144 instructions、
7 stack references。**源与 CG 收据确认每个 record 仍调用 out-of-line execute**。
静态 call-site 数量为四个并不意味着动态调用成本保持不变：batch 内 record loop
会重复调用，还可能引入 publication、调用边界与 register/stack 成本。

因此 inline 版本值得作为一个新的独立候选实验：先确认原输出/state/error-order
合同，再审计最终机器码中的调用与寄存器/栈布局，最后测相同生命周期和完整控制
矩阵。本包没有 inline 的二进制、source patch 或 timing，不把 Batch v1 回退全
归因于 call overhead，也不从静态 instruction/call 数推出端到端性能结论。

## 初始失败与最终正 gate

`validation/attempt-1/` 保留最初的 orchestration 失败：尚无 build events，错误
引用之前 CPU diagnosis 的 PermissionError。后续 validation root 的总体 state
仍为 failed，是因为 Dense32 的初始 contracts 失败；不能把这个总体状态用于否定
两个 native variants 已完成的正 gate。

Batch8 和 count-low 各自有 **15/15 focused tests**，contracts exit 0，以及
**11/11 public probe build steps**，probe-build exit 0。命令、日志、candidate metadata
与 exits 全部保留。这些正 gate 不是 `test check check-wasm` 的完整仓库 gate，
也不是完整 144-row 性能验收。

## Separate Dense32：无 timing

`separate-dense32/` 与 `validation/dense32/` 属于单独 scope，不并入两个 native
variant 的 source patch、screen 或 aggregate。初始 gate 为 13/14 tests、exit 1，
测试期望 final repcodes `[16,256,128]`，实际为 `[16,16,256]`。原失败日志保留。

独立 C oracle 使用 pinned libzstd 1.6.0：先 `ZSTD_decompressDCtx` 验证完整输出，
再读取 `ctx->entropy.rep`。三组 fixtures 的 full output 相同，final reps 均为
`[16,16,256]`。ABI 收据包含 context size 95976、entropy rep offset 26684、初始
reps `[1,4,8]`、header/library version 10600、源码/header/library/binary SHA 与
compile/run commands；C source、原 JSONL 与 proof JSON 都保存，oracle executable
按本包策略省略。

修正后的 revision-2 为 **14/14 tests、contracts exit 0，11/11 public probe build
steps、exit 0**。初始与修订 source patch、test-only correction diff、freeze、fixtures
和状态都在单独目录中。replay 验证 oracle 收据和原 fixtures 身份，不重新编译或
运行 C oracle；Dense32 本包没有 timing、adoption 或 leadership 声明。

## 内容与边界

- `raw.tar.xz`：1116 个 members，13,803,703 raw bytes，795,124 compressed bytes；
  其中 1114 个来自原文件，另 2 个是实际只读 baseline-equivalence git 命令的空
  diff 输出。原文件装包后 SHA 再次核验未变。
- `archive-index.json`、`preservation.json`、`identities.json`：逐 member SHA、原文件
  不变收据、source/build/CG/SMT topology 身份与明确的 omissions。
- `aggregate.json`：两个原 variant aggregate 精确保留，targets/controls 固定；
  Dense32 只有 separate no-timing gate scope。
- `replay.py`、`helpers/`、`replay-result.json`、`mutation-checks.json`：独立验证及结果。
- `scope.json`、`README.md`、`pack.py`、`SHA256SUMS`：结论、装配器与包级校验。

`pack.py` 仅读取原 artifacts，拒绝覆盖已有 raw 包；它不属于 standalone replay 的
路径。未复制 ELF executable/caches；pilot Silesia 的历史 plain/wire 和 reference
库也未复制。replay 重放原 full-output/guard/count/input-unchanged 收据及 mix，
不重新生成 decoder 输出。原 measure 未保存 SMT ticks，raw CG 摘要不提供新的
因果 profile；所有这些证据边界明确保留，不补造缺失数据。
