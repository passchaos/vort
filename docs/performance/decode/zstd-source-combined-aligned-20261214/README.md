# Zstd Source combined-aligned：完整验收未通过，保留负面证据

本轮候选不采用。原始 48 个目标点的几何均值为 **1.0564953693×**，条件 CI95 为
**[1.0533814402, 1.0594629500]**，满足继续 controls 的门槛；5 组 controls 和必要
retime 全部完成，编排返回 0，但 `resident-history` 的
`wrapped-full/65536/zstd/osdb/full/19` 独立 retime 为 **0.9655284293×**，CI95 为
**[0.9489354998, 0.9814001324]**，仍低于 0.98 控制门槛。
`acceptance_complete=false`。本包没有第三次为过线而复测，也不声明性能领导地位。

所有比值均为 candidate / baseline 的吞吐比，越大越快。初始结果与 retime 分别保存，
retime 不替换初始矩阵、不改变原目标联合估计。这里保留的是开发主机上的观测与条件
不确定性；固定性能主机上的接受门槛仍需独立满足。

## 可复现的独立 replay

只需要 Python 标准库。目录可整体复制到其他位置；replay 不读取历史可执行文件、
libzstd 或语料文件，不启动 decoder、benchmark、构建或原 producer 的 `main`。

```sh
taskset -c 0 python3 -B replay.py
taskset -c 0 python3 -B replay.py --negative-tests
sha256sum -c SHA256SUMS
```

`replay.py` 校验包级 SHA 与每个 tar member，再从存档中的原 producer 提取纯函数，
在只读的内存路径上重放 fixture schedule、raw child、command/sidecar/RSS 绑定、
full-byte/guard/count 验证字段、配对顺序、callback/retained-memory 合同、SMT ticks、
第一个合格窗口选择、每行吞吐与 CI，以及完整 aggregate。原 producer 的 live-file
校验、capture 分支与入口不执行。历史绝对路径保留为原始 provenance 字符串，比较
这些字符串不需要其对应文件存在。

本包验证覆盖 **8067 个原字节文件、1808 份 raw child、85 个 raw 窗口**；其中
**31 个窗口因 SMT sibling busy fraction > 1% 被拒**，这些窗口与合格窗口均完整保存。
合格点包括原目标 48、controls 168、retime 18，共 **234 点**。48 个原目标使用
96 个 outer-order strata。全部记录中的 raw child 都有对应 `row.json`，未发现缺失。

10 项变异检查拒绝：raw digest 漂移、缺失 child、关闭 full-byte 验证、关闭 guard
验证、probe 移到 observer CPU、替换 executable SHA、丢弃 inner pair、改变 callback
输出计数、把被拒 SMT 窗口提升为 selected、改变已完成目标 ledger。后 8 项直接检查
语义，避免仅依赖最外层 SHA；结果见 `mutation-checks.json`。

`pack.py` 是一次性的归档装配器，读取原 campaign root 并拒绝覆盖已有 raw 包；它
不属于可移植 replay 的运行路径，也没有 build、sampling 或修改输入的动作。

## 完整结果

| lane | 合格行 | 初始 geomean | 条件 CI95 |
| --- | ---: | ---: | --- |
| ordinary-staged，目标 | 24 | 1.087137703 | [1.082340209, 1.091791506] |
| buffered-history，目标 | 24 | 1.026716728 | [1.023211203, 1.030469320] |
| ordinary-prefixes | 48 | 1.037036268 | [1.035412210, 1.038759122] |
| ordinary-arena | 24 | 0.987333171 | [0.982638951, 0.991501468] |
| buffered-staged | 24 | 1.032553658 | [1.027650708, 1.037241812] |
| buffered-prefixes | 48 | 1.026861967 | [1.025302820, 1.028314607] |
| resident-history | 24 | 0.994149283 | [0.988842388, 0.999457566] |
| stability-ordinary-prefixes | 3 | 0.985424229 | [0.982134956, 0.988627602] |
| stability-ordinary-arena | 8 | 0.996190301 | [0.991866010, 1.000459098] |
| stability-buffered-prefixes | 1 | 0.993027892 | [0.987214628, 0.998809084] |
| stability-buffered-history | 2 | 1.001660700 | [0.992739873, 1.010088479] |
| stability-resident-history | 4 | 1.001279361 | [0.993531294, 1.010146711] |

resident osdb L19 的初始比值为 0.9464277996×、CI95
[0.8992876133, 0.9813882986]，benchmark CPU 6；独立 retime 为 0.9655284293×、CI95
[0.9489354998, 0.9814001324]，benchmark CPU 7。初始 co-timed libzstd 进程比为
0.9400959449，retime 为 0.9741603880；存在进程间波动，因此这里不把初始回退全归因
于候选。独立 retime 仍未达到控制门槛，最终决定保持不采用。

全部 controls/retime 的 `exit=0` 说明编排和原始验证完成，不代表性能门槛通过。
所有初始 low 行都按既定规则获得独立 retime；唯一剩余 `<0.98` 的控制行为上面的
resident osdb L19，未选择性丢弃该行。

## 身份、生命周期与统计范围

- Baseline source revision：`b7e31df877e1fe5e33239e8b93bd3ef1c1ad6ab6`。
  Candidate build base revision：`7193fe94d6d587cf6091f2d736da702b445c4c7d`，包含存档的
  dirty source patch；不能只用 base revision 代表被测源。
- 每个 executable 的完整 SHA、build argv、source registry、patch SHA 与日志在
  `raw.tar.gz` 的 `original/baseline-build/`、`build-candidate/` 内；每个窗口 manifest
  的 executable/source/helper 身份与它们逐一匹配。
- CPU：Intel Core i7-10700K，Linux x86_64；Zig 0.16.0，ReleaseFast，目标特性
  `skylake+pku+sgx`，probe affinity 为一个逻辑 CPU，benchmark/codec 线程数均为 1。
  主机记录为 powersave / intel_pstate / turbo enabled，provenance 明确属于
  development-host observational baseline。
- 参考：libzstd **1.6.0**，source revision
  `01b7154f1172432f8abe9b3bb9909e14a1176b7d`，GCC 11.4.0、
  `-O3 -DNDEBUG -march=skylake`。每份 child 验证映射的 libzstd 路径与 manifest 相同。
- 语料：冻结的 Silesia 12 文件，Zstd levels 3/19，64 KiB、1 MiB 与 full。
  输入/压缩大小、完整 SHA、level 和 generator 保存在 frozen manifest 与各行 CSV。
- API：retained-workspaces；Vort `ZstdSourceSinkDecoder.init+pump` 对
  `ZSTD_DCtx_reset(session_only)+ZSTD_decompressStream`。group 在历史 fixture schedule
  中固定 history-as-output、callback cap、block-input 和 resident 生命周期。
  baseline/candidate 在每次配对内使用相同设置。
- Warmup 2、measured rounds 6；64 KiB/1 MiB/full 的每批 iterations 为 32/8/1。
  初始矩阵使用 AB/BA 两个外层顺序，retime 使用 AB/BA 至 AB4/BA4 八个顺序。
- 联合 bootstrap 使用原 `bootstrap_log_mean`：fixed rows、每个 outer order 内按
  Vort/libzstd 的 first order 分层重采样，2000 resamples、seed `0x20261214`。
  CI 是固定语料与测得 child processes 条件下的抽样不确定性；它不估计语料变化或
  一个 outer order 只有一个 child draw 时的进程间总体不确定性。
- 内存：保留 decoder/history/staging/literal-page/sequence-page 与参考 context/pages
  的字节计数；每对 reference retained/callback 一致，Vort pages/history/staging
  一致，decoder delta 为 0、callback delta 为 0。RSS 是每个独立 child 的峰值，包含
  fixture 与验证缓冲区，不是 decoder-only RSS；所有 sidecar 原值都保留。

## 编排失败、透明修复与不可变证明

原 queue 的 `campaign.py full` 返回 0，48 目标已经完成。旧 report 把
`len(combined_strata)==48` 当作联合汇总条件；实际 48 行有 96 strata，所以旧
`target-result.json` 缺 `joint-target`，queue 以 `KeyError` 失败。旧 queue、日志、
target-result 与 ledger 原字节保存在 `original/`；原失败没有被覆盖。

v1 等待 dense/wide queue 和已核验的 gate pidfd 后启动 controls，但 observer `{0}`
被继承到 producer 的 benchmark-CPU sanity check，返回
`Benchmark CPU is outside available affinity`；实际尚未 timing。v1 的完整常规文件、
空目录记录、旧 symlink target 与失败 metadata 保存在 `v1/` 和 archive index。

v2 在 CPU 0 导入字节完全相同的 producer，只在 `run` 初始化前暂时允许
`{0, selected_cpu}`。原 producer 随即 bind observer 0，之后才做 source hashing、
编排和统计；实际 probe 的原 `taskset -c selected_cpu` command 不变。新 isolate
shim 不发送任何进程信号。`v2/shim.patch`、`v2/shim-sha256.json`、逐 attempt affinity
sidecar、真实 worker affinity 和 queue pidfd fdinfo receipts 都在 raw 包中。
真实 `--plan` preflight 通过，未启动 probe；当时实际 matrix worker affinity 为 `{0}`。

`protection.json` 校验 v1 初始 checkpoint 中的 **30 个原保护文件**、v2 保存的
**30 项 v1 文件/link 快照**；原目标 ledger entry 精确不变。raw child 的 SHA 与
原 `row.json`、batches/manifest 绑定重新校验，目标的每行原估计及 by-group 结果
与旧发布结果精确相同。v2 的 retime 只新增独立证据，不修改原 48 行。

## 三种 exit/gate 的 scope

1. `original/full.exit=0`：原 queue 的 **目标 campaign**，日志只有三次 attempt 的
   qualified-row 状态；不是 `zig build test check check-wasm` 的成功收据。
2. `gates/source-release/whole-repository.exit=0`：**独立 dual-page Source** 的
   ReleaseSafe `zig build -j2 test check check-wasm`；日志最终为
   `572/572 steps succeeded; 6541/6543 tests passed (2 skipped)`。命令、日志、revision
   与 queue 收据均保存。它不验证本轮 combined-aligned 的完整 dirty source。
3. `gates/noalias-debug/full.exit=1`：另一个 mediumNoAlias 候选完整矩阵仅
   `1.0019059955×`，未采用，其 Debug full gate 被明确取消。ownership/pidfd 与取消
   记录在 `debug-cancel.json`；没有该 gate 的 full-success 声明。

本包没有证明 combined-aligned 候选的完整生产 build gate 成功；它证明 raw 验证及
本轮完整性能验收的结果。二者不能混用。

## 下一轮唯一建议：隔离共享 fused-wrap 的 alignment 影响

raw 记录证明 osdb 行采用 wrapped history / resident input，baseline 与 candidate 的
callback 和 retained memory 一致。源码的 short-vector 分支只在 `.staging` 激活，
`.wrapping` 在 `driveSequences` 中转入 `driveWrapped`；resident history 的 fusion
路径还会调用共享 `fused_wrap.execute`。源码快照对比显示该共享 helper 的函数体
完全相同，差异仅为新增 **`align(32)`**。

下一轮做一个新的单变量 candidate：只把该 helper 恢复默认 alignment，其余
combined-aligned 源保持完全相同；记录 wrapping/staging 实例的地址、代码大小与
按结构条件统计的 fusion 调用次数，再做完整矩阵与控制行 A/B。条件来自 output
history mode、literal mode 与 resident backing，禁止按语料名字改变 dispatch。
这不是继续复测同一个失败候选。当前没有 per-block dispatch counters，不能证明
osdb 的全部块进入该 helper，也不能断言 alignment 是回退原因。本轮未构建或采样
这个建议。细节与具体源码位置见 `diagnosis.json`、`source-audit.json` 和 raw 中的
`source-audit/` 快照。

## 文件

- `aggregate.json`：v2 原始完整汇总，保持原字节。
- `raw.tar.gz`、`archive-index.json`：原字节、逐文件 SHA、所有窗口、虚拟内部 links
  与被省略的历史 symlink targets。
- `replay.py`、`replay-result.json`：独立重放器与完整验收覆盖结果。
- `mutation-checks.json`：10 项拒绝检查结果。
- `protection.json`：原文件、v1 快照与原目标不可变证明。
- `scope.json`、`diagnosis.json`、`source-audit.json`：结论、gate scope 与只读修复假设。
- `pack.py`、`SHA256SUMS`：装配器与包级完整性清单。

刻意未复制历史可执行文件、libzstd 或 plain/wire payload；replay 不需要它们。
原 child 的 full-byte/guard/count 标志、计数与 SHA 被重放验证，但这里没有重新
运行输出字节比较。没有 per-block dispatch profile，也没有 fixed-host 接受证据。
这些是明确的证据边界，不补造缺失数据。
