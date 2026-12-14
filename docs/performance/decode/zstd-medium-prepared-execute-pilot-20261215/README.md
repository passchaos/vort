# Zstd Medium prepared/execute diagnostic, 2026-12-15

**未采用。** 完整八行筛选已结束，两个 NCI 目标的吞吐提升分别为 **11.4599%**
与 **10.4216%**，均未达到预声明的各行 20% 修复门槛。目标几何均值
**1.1093956924004256**，六条控制行几何均值 **1.001465903779834**；全部控制行
高于 0.98。没有启动完整 144 行验证，也没有合入生产，长期目标仍 active。

这是精确冻结候选与同条件 native baseline 的诊断筛选，不能代表整个 Zstd
矩阵的提升、libzstd 整体平价或产品领先。上一轮 Medium/state-only 的两组
ratio 与本轮都是分别对 frozen native baseline 测量；不能相除宣称增量收益。

## 八行最终结果

candidate / baseline 表示吞吐比，大于一表示候选更快。CI 为固定选中窗口与
子进程条件下的 paired bootstrap 吞吐区间，不覆盖语料选择或 ASLR 的不确定性。

| 行 | Candidate / baseline | Conditional 95% CI | CPU |
| --- | ---: | --- | ---: |
| nci-64k-cold | 1.114599404 | [1.113374830, 1.117542954] | 11 |
| nci-64k-prepared | 1.104216275 | [1.100548258, 1.109543912] | 11 |
| sao-full-cold | 1.004735961 | [0.998134842, 1.009586726] | 11 |
| sao-full-prepared | 1.003464522 | [0.995019518, 1.007327855] | 11 |
| dickens-1m-prepared | 0.999280105 | [0.996363503, 1.003929610] | 13 |
| mozilla-full-prepared | 1.002183282 | [0.998013903, 1.004472307] | 2 |
| x-ray-64k-prepared | 0.999912607 | [0.996026261, 1.003749497] | 4 |
| xml-64k-cold | 0.999232610 | [0.997014981, 1.000435812] | 11 |

NCI cold/prepared 的选中 trial 相对 co-timed libzstd 吞吐分别为
**0.7182354323252345 / 0.8424153431599863**。这是各合格窗口八个选中 trial
outer draw 的几何均值，完整重放报告另存 MiB/s 与逐行参考比；不是当前主线
性能，也不是全矩阵参考比。

共 **14 个窗口 / 672 个独立 child**：8 个合格窗口、6 个 SMT 拒绝窗口。
Dickens 在 CPU11/2 被拒绝后 CPU13 合格；Mozilla CPU11 拒绝后 CPU2 合格；
Xray CPU11/2/13 拒绝后 CPU4 合格。其他五行的 CPU11 首窗口合格。拒绝样本与
原八项 `/proc/stat` ticks 均保留，窗口资格仍为 sibling busy ≤1%，重试顺序
仍为 `11,2,13,4,6`，没有根据 ratio 选择窗口。

每窗口 8 个 outer AB/BA，双方各 3 个独立 child；每 child 2 对 warmup、6 对
measured pairs，总计 1,344 对 warmup、4,032 对 measured pairs。使用原
least-delay selection、seed `0x20261214`、2,000 resamples。两个 NCI 各 ≥1.20、
target GM ≥1.03、controls 各 ≥0.98 的推进条件没有变；full144/3%/CI/SAO20%/
all-floor 门槛保留。吞吐测量期间没有并发构建，分析及打包固定 CPU0。

## 源码与实际边界

在成熟 Medium dense 候选之后新增私有 `dense_prepared.Root`。原七参数 wrapper
仍先做尺寸、四流、frame start 检查，解码 HUF，补零 16 字节并计数，成功后才读
`state.spec`。独立 noinline kernel 接收 padded literal span、显式 Spec/State、
Progress、frame start/frame state/continuation，仅 Spec 与 State 的对象存储
使用 noalias；没有扩大 input/output 或 borrowed buffer 的别名承诺。

原 post-HUF field/copy loop 经必要的进度存储替换后保持原文。保留 terminal
expectEnd 在 offset resolver 前、即时 repcode 更新、部分写入、最终 reader/FSE
发布与 followed/retain table/frame repcode 发布顺序。原 Medium cold callback
及 L0/耗尽 literals/短 match 的完整缓冲区尾部反例保留。旧 Dense16KiB、portable、
reference 与其他 raw mode 路径保留。

完整补丁 **70,082 bytes**，SHA256
`b9ead5553a8b9afb4e1efccdcc15b0a4fec6278b9338fdf434428a06ec483f88`。
4 个冻结变化文件及 preimages、完整 3,317-file source fingerprint、原设计、实现与
测试增量补丁、静态核对和命令均存入 raw archive。source digest 为
`0518a9c71bceb09300b1c13a42986593a85cf8fcf3c1e6755dec9abf37ba542f`。

## 正确性与生成代码

本候选 ReleaseSafe **15/15 tests、5/5 steps** 与 ReleaseFast probe-build
**11/11 steps** 均 terminal exit0。补测 State=undefined 的早退/错误、四个流各自
非法/空 marker、NCI 独立明文 SHA、Spec 活动表不可变性、实际 fake Repeat modes；
保留 terminal/followed、retain on/off、partial/errors/whole-buffer guards 对照。
这些结果没有扩写成 full library 或 cross-platform gate。

同一 verbose probe 编译命令，仅追加 IR emission flags，emit-ir terminal0。
实际 LLVM kernel 明确含 Spec `%0` 与 State `%1` 两个 noalias 参数；span 降为
指针和长度两个 scalar，入口没有 Section/tree 参数。actual ELF 与 IR 的收据
分别保存。

| 静态函数 | Bytes | Instructions | Conditional branches | Stack references |
| --- | ---: | ---: | ---: | ---: |
| 原成熟 Medium | 3298 | 739 | 70 | 188 |
| 新准备 wrapper | 259 | 75 | 6 | 17 |
| 新 runNative kernel | 3026 | 685 | 64 | 161 |

两新函数总计 3,285 bytes。静态 counts、rsp reservation 与 IR attribute 只证明
实际结构，不能替代动态因果、整段 stack high-water/RSS 或吞吐证据。

## 匹配身份与归档

Native baseline revision `8e9f46beab8d882ebae7aa49990653bcabe65f70`，probe
`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`。
候选 clean base `1c0625b0cfc1b6cce8d1f0d15bd646f65bcf5fbe`，production inputs
与 native baseline/current main 相等。实际候选 probe 为
`b2860adf575faf8be0e7ef4bc0c5bca3f287919dff7ab812a761b660106f1f83`。
静态 CG 对照的原 Medium probe `c4f9fccb...` 独立记录，不能混成 native baseline。

Zig0.16.0、ReleaseFast、x86_64-linux-gnu、skylake+pku+sgx、i7-10700K、单线程；
同 wire、caller output 与 cold/prepared API 生命周期。Pinned libzstd1.6.0 revision
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`，GCC11.4 `-O3 -DNDEBUG -march=skylake`，
lib SHA `ff67de9643e7cc0ce88265af3a6f4503c09ef107c094186980484751914ac9c8`。
NCI 明文 65,536 B、wire **3,884 B**，SHA分别为
`b01b411ac3b5ce2fbf37242c0c59d2d236d2f7039937c1b1a0f18f4cc02549fe` 与
`05ecd96dfb0067880698eacef78176eae7ee1da9ccfb16ea0729c9fb584b71ec`。

[raw.tar.xz](raw.tar.xz) 保存原 raw/commands/logs/exits/source/CG/IR/identity，
不含 executable、cache 或 corpus payload。[replay-result.json](replay-result.json)
由 standalone CLI 从归档重算全部 raw report、selection、bootstrap、ticks、retry
与八行 aggregate；[negative-tests.json](negative-tests.json) 保存语义突变检查。
[verification.json](verification.json) 记录打包、独立重放、变基复验终态；
[SHA256SUMS](SHA256SUMS) 绑定最终文件。原记录和冻结 binary/source 未修改。

## 下一实验

停止继续叠加这一准备边界的 noalias keyword。接下来优先审查已有 packed symbol
word 访问器和 field/base/next-state 的存活期，以减少每条 sequence 的标量加载与
spill；它仍须保持 reader、terminal、repcodes、copy 与错误顺序，并重新经过固定
目标/控制与完整矩阵门禁。参考 local exact libzstd source 的审查作为后续设计
依据单独保存，尚未实现或计时，不预测收益。

[next-experiment.json](next-experiment.json) 与 [next-experiment-notes.txt](next-experiment-notes.txt)
保留 exact upstream 只读审查。其建议的 mature-Medium denominator 尚未采纳；
下一轮主筛选仍保持 frozen native `f49ded7f...`、两个 NCI 各 ≥1.20、
六个 controls ≥0.98，prepared/mature candidate 的增量对照只能单独标注。

本轮证据保存时间：2026-12-15（Asia/Shanghai）。

归档已核对 **885 个 raw 成员 / 3,572,964 bytes**，raw SHA256
`a5425d73ca120d4b218c03ada6ec8a33f83c9126fb9bb406aaaf229bae8dea2c`。
实际 standalone replay 与 **22 项负向突变**均 terminal exit0；变基后再次
按已发布结果精确复验，两项均 terminal exit0。
