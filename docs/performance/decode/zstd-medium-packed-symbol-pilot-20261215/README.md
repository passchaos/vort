# Zstd Medium packed-symbol diagnostic, 2026-12-15

**未采用。** 固定八行筛选已完整结束，两个 NCI 目标提升 **18.1451% / 18.0891%**，
均未达到预声明的各行 20% 修复门槛。目标几何均值 **1.1811710796462966**，
六个 controls 几何均值 **0.9997527331309503**，全部 controls 高于 0.98。
生产源码没有合入改动，没有启动 full144/cross-platform 门禁，长期目标仍 active。

这是一个冻结候选的两目标/六控制诊断。不能从这八行推断全矩阵提升、libzstd
整体平价或业界最佳。原 Medium、state-only、prepared 与本轮的测量分别对 native
f49 baseline，不能把不同轮次的 ratio 相除宣称 packed-word 增量收益。

## 固定八行与原始窗口

| 行 | Candidate / native baseline | Conditional paired-log CI95 | CPU |
| --- | ---: | --- | ---: |
| nci-64k-cold | 1.181451356 | [1.175897425, 1.180985647] | 2 |
| nci-64k-prepared | 1.180890870 | [1.179394106, 1.184719360] | 11 |
| sao-full-cold | 0.999652087 | [0.990525821, 1.002488815] | 11 |
| sao-full-prepared | 1.000936674 | [0.994474257, 1.005427281] | 13 |
| dickens-1m-prepared | 0.997697205 | [0.991419802, 0.997709107] | 11 |
| mozilla-full-prepared | 1.000140028 | [0.996149412, 1.003656920] | 11 |
| x-ray-64k-prepared | 0.997568745 | [0.994428726, 0.999888503] | 4 |
| xml-64k-cold | 1.002530799 | [0.999072931, 1.006901567] | 11 |

表中点估计是八个 outer 选中 child 的 median 吞吐比几何均值；CI 来自 measured
pairs 的 paired-log bootstrap，统计量不同，点估计不必落在该 CI 内。CI 固定
语料、已选窗口/child、seed `0x20261214`、2,000 resamples，不覆盖 corpus/ASLR
selection uncertainty，也没有新的全局 acceptance CI。

本候选 NCI cold/prepared 相对 co-timed libzstd 的吞吐比为
**0.7704643026427945 / 0.9047299484945128**，来自各 qualified 窗口八个选中
trial outer draws；不是当前主线或全144行结果。完整逐行 MiB/s 与比值保存在
[replay-result.json](replay-result.json) 的 `matched_reference`。

共 **14 windows / 672 raw children / 8 qualified / 6 rejected**。NCI cold 的
CPU11窗口因 SMT busy 被拒绝，CPU2合格；SAO prepared 的 CPU11/2 被拒绝后
CPU13合格；Xray的 CPU11/2/13 被拒绝后 CPU4合格。其余五行的 CPU11首窗口
合格。阈值仍为 sibling busy ≤1%，顺序 `11,2,13,4,6` 不变，没有根据速度筛选。
全部窗口、拒绝 ratio、八项 `/proc/stat` before/after ticks、命令/日志/退出码保留。

每窗口8个 outer AB/BA、双方各3个child，每child2对warmup/6对measured pairs，
合计 **1,344 warmup / 4,032 measured pairs**。沿用原 least-delay selection。
目标 GM≥1.03、两个NCI各≥1.20、controls各≥0.98 的推进规则没有改变；
full144/3%/CI/SAO20%/all-floor gate继续保留。吞吐期间没有并发构建，分析和
归档固定 CPU0。运行已 terminal exit0，不能混为仅静态预检成功。

## 源码增量与正确性

在冻结 prepared candidate 之后，仅给 Medium Support 增加既有 word accessor
别名，并将私有 `dense_prepared.runImpl` 的三项符号读取改成现有
`SequenceFseTable.symbolWordUnchecked`。宽度用于原有分组判断；源代码将 base
与 next-state 提取放在各自原使用位置。没有改表布局、dispatcher、容量、复制、
noalias/domain 或 public API。

Layout 仍为8-byte SequenceSymbol：base u32、next_state u16、additional_bits u8、
state_bits u8；使用现有 little-endian accessor 与静态 size/offset assertions，
没有扩大表读取范围。原 Group/ungrouped field顺序、terminal expectEnd在resolver
之前、即时repcodes、partial output、最终reader/FSE/frame/table发布顺序保留。
旧 dense_execute、wildcopy 与 exact Medium cold callback 字节不变，原耗尽literals
后 L0/短match 的完整缓冲区尾部反例没有放宽。

测试新增完整初始化的LL/ML512、OF256表、高next_state、LL/ML16与OF31宽度，
覆盖 total56/57/64/89、reader63/64/65、合法成功35/40bytes与终态next_state+0。
额外检查缺1bit、余1bit、OutputTooSmall及grouped-final surplus。现有compare
核对完整 State/Frame/输出 backing buffer、active tables/tree、guards、immutable
Spec与NCI独立摘要。已有Repeat/undefined State/HUF早退与retention对照保留。

本候选 ReleaseSafe **15/15 tests、5/5 steps** 与 ReleaseFast probe-build
**11/11 steps** 均 terminal exit0；不是 full-library/cross-platform 验证。
完整 source patch **74,114 bytes**，SHA256
`eb29112280efbb5f4c00203dea21f9750924f93260580c9618421b1333075201`。
4个冻结变化文件、preimages、实现/测试增量、静态顺序审计和设计政策均保留；
3,317-file source digest 为
`6250c5217786977a61cbcce6a4f833071840854c18658293c61948e58dc534c8`。

## 实际生成代码与三种对照身份

同一 verbose probe compile command 仅追加 emission flags，emit-ir terminal0。
actual LLVM中 ll66/of67/ml68 各有一条 i64 load，通过 !dbg/inlinedAt/scope/DIFile
链绑定源文件和行；归档保留实际IR、用到的metadata子集和word-CG原始检查。
metadata/IR切片用于重放检查，不是独立可编译的完整LLVM模块。

独立重放重建三条load与规范化kernel不相等的事实。Spec/State两个noalias参数及
span的指针/长度scalar lowering沿用原边界。source lifetime声明与实际 load证据
分开；不能声称所有机器字段提取均被延迟，更不能从静态计数推断动态收益。

| 静态函数 | Bytes | Instructions | Conditional branches | Stack refs |
| --- | ---: | ---: | ---: | ---: |
| 成熟 Medium（c4f9…） | 3298 | 739 | 70 | 188 |
| 原 prepared kernel（b286…） | 3026 | 685 | 64 | 161 |
| Packed kernel（d6a3…） | 2920 | 680 | 63 | 142 |
| Prepared/Packed wrapper | 259 | 75 | 6 | 17 |

Packed两函数合计3179bytes；wrapper的actual code bytes与原prepared相同。
rsp reservations、静态stack references不能当作整段stack high-water或RSS。
成熟Medium/原prepared只作为static/source对照，不替代本轮native timing baseline。

## 匹配条件与原始证据

Primary native baseline `8e9f46beab8d882ebae7aa49990653bcabe65f70`，probe
`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`。
Clean candidate base `1c0625b0cfc1b6cce8d1f0d15bd646f65bcf5fbe`，production
inputs等于native baseline/currentmain。Actual packed probe：
`d6a3e2c8cae609014a1aec7c5a08c0c1cdb05245926435d54823438310ad5723`。
原prepared为`b2860adf…`，成熟Medium为`c4f9fccb…`；三个CG角色和f49主分母
独立绑定，没有混用。设计artifact中mature denominator建议没有采纳。

Zig0.16.0、ReleaseFast、x86_64-linux-gnu、skylake+pku+sgx、i7-10700K、单线程；
相同wire/caller-output/cold或prepared lifecycle。Pinned libzstd1.6.0 revision
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`，GCC11.4 `-O3 -DNDEBUG -march=skylake`，
lib SHA`ff67de9643e7cc0ce88265af3a6f4503c09ef107c094186980484751914ac9c8`。
NCI明文65,536B/wire3,884B，SHA分别为
`b01b411ac3b5ce2fbf37242c0c59d2d236d2f7039937c1b1a0f18f4cc02549fe` 与
`05ecd96dfb0067880698eacef78176eae7ee1da9ccfb16ea0729c9fb584b71ec`。

[raw.tar.xz](raw.tar.xz) 保留全部raw、源码、commands/logs/exits、CG/code/IR、
工具及失败/成功预检收据，不含 executable/cache/corpus payload。
首次工具预检因ready字段已改成word_cg_screen而失败，修正后的预检通过；
该 schema 适配问题及当时工具副本保存在 tools-preflight，不是decoder失败。
[replay-result.json](replay-result.json) 从归档独立重建完整八行；
[negative-tests.json](negative-tests.json) 保存语义突变拒绝；
[verification.json](verification.json) 保存最终及变基复验终态。
[SHA256SUMS](SHA256SUMS) 绑定最终包文件。原冻结binary/source/raw均未修改。

## 后续方向与全目标

本轮只优化Medium，仍未达到进入full144的条件。下一轮优先审查同一word/字段
设计在Dense/Wide主要序列路径的适用性，并对短距离精确复制取得真实eligible
分布。独立候选仍须保留全部错误/partial/alias/retention/whole-buffer约束，不能
靠缩小targets或放松20%/0.98门槛通过。

既有[Count-low full144](../zstd-native-count-low-full-20261214/README.md)仅提升
1.2343%，[Generic grouped full144](../zstd-native-generic-grouped-20261214/full/README.md)
仅提升0.3151%，均未采用。它们作为既有负面证据限定后续搜索，不能替代本轮或
后续完整矩阵，也不能把各轮ratio相乘当组合候选性能。长期目标保持整体Zstd
解码业界最佳，局部18.12%或一次绿色门禁不构成完成。

本轮为 development-host observations：`intel_pstate`、`powersave`、turbo enabled。
没有 dedicated-host acceptance 或行业领先结论；未测 codec allocation/heap/RSS/
stack high-water，日志MaxRSS仅描述测试/编译进程。

归档核对 **930 raw members / 3,637,912 bytes**，raw SHA256
`05bbdb3f996725e00b1a57e73bbf2030201ea947e2f230dea1e99cfc8c0b7d9c`。
实际 standalone replay 与 **28 项负向突变**均 terminal exit0，原始失败/成功
工具预检及其完整工具副本也已保存。

远端同步后按已发布结果精确复验：replay/negative两项均terminal exit0。
全部Python模块语法及whitespace检查通过，最终文件由SHA256SUMS绑定。
