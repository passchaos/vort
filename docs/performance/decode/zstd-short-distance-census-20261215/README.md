# Zstd short-distance shape census, 2026-12-15

**不作为下一优化重点。** 对全部72条冻结Zstd wire完成前置公开解码验证后，
精确解读sequence，统计offset8..15且match length8..64的联合分布。全语料
**41,690/30,673,388 sequences**（0.135916%），
对应 **445,451/393,332,084 match bytes**（0.113251%）。
NCI64KiB/L19只命中 **3/1,342 sequences、37bytes**。该范围覆盖很低，
不预测收益，不从频率推导cycles或性能上限。

该诊断没有编码、吞吐计时或生产executor/copy-branch hit tracing。先执行
`decodeFrameInto`并比较全部明文/count/64-byte guards与借用输入不变，再由
`benchmarkNativeSequenceCopyProfile`解读无输出写入的sequence形状。某些符合
形状的match可能已有其他copy kernel，不能把每条eligible都算成可省的generic copy。

## 精确分布与语料范围

| NCI wire | Sequences | Eligible | Eligible bytes |
| --- | ---: | ---: | ---: |
| 65536 / L3 | 2006 | 3 | 31 |
| 65536 / L19 | 1342 | 3 | 37 |
| 1048576 / L3 | 36412 | 21 | 216 |
| 1048576 / L19 | 22698 | 11 | 113 |
| full / L3 | 1085359 | 354 | 3864 |
| full / L19 | 491159 | 94 | 1076 |

全部12个Silesia文件、64KiB/1MiB/full、L3/L19，共72条独立wire。
16条wire没有eligible形状，明确zeroEligible=true。Aggregate中input_bytes
450,615,848、encoded_bytes129,093,345是72条wire的逐行合计（同明文在不同level
重复计入），不是唯一语料体积。

每条wire保存8×57 joint_counts/joint_bytes，行轴offset8..15、列轴length8..64。
每格bytes==count×length、矩阵总和==eligible totals、aggregate==全部72行之和，
由standalone replay独立核对。Histogram/序列统计没有转换成吞吐接受证据。

## 输入身份与实际解码验证

使用原冻结manifest，SHA
`637badafeff53f983b3acdf6337ac43321f28127a1ff2f4db3b511f4e57a2263`。
原路径在medium/native-frozen.json，实际fixtures的generator是`ZSTD_compress`
1.6.0；名称native代表清单，不代表Vort encoder。所有72条wire借用原文件，
没有重新编码。Per-row保留key/level/size/path/input/encoded SHA、大小与首字节。

逐wire前置公开decode完成后才profile；完整输出等于冻结plain，written等于
input bytes，两侧64-byte guards和输入SHA保持。解析/表/读位错误直接传播。
报告complete=true，72行、72独立wire；115个before/after source/executable/
manifest/fixture watches不变。

NCI64KiB/L19明文SHA
`b01b411ac3b5ce2fbf37242c0c59d2d236d2f7039937c1b1a0f18f4cc02549fe`，
wire3,884bytes，SHA
`05ecd96dfb0067880698eacef78176eae7ee1da9ccfb16ea0729c9fb584b71ec`。

## 源码与失败修正

只在diagnostic NativeSequenceCopyProfile及其无输出profile循环增加两个
[8][57]矩阵和eligible totals；生产decoder、encoder、copy代码没有修改。
新small tool和build注册处在隔离实验tree，源码以patch/snapshots保存，没有
合入主线库。所有操作在CPU0分析、CPU6构建/诊断；吞吐采样前全部结束。

首次build terminal0，第一次run terminal1：StreamTooLong。工具错误是两处
readFileAlloc limit用了exact declared size。Zig0.16上限为reached-or-exceeded，
合法65536-byte文件也触发。两处改为checked declared+1作EOF余量，保留严格
length equality、SHA、decode/guards/profile校验。旧run/旧source/旧binary身份
完整保存；修正build与run均terminal0，没有覆盖首次失败收据。

三种source patch从原基线和快照独立重建：

- 原`bd13db63489b5ad25f1f7eccaab38448f79aec8fb0b49bb57883843f3e830a1d`。
- 修正完整`08f83a1c34e8ae8dc7c9d2e40204a270caf0f46e70f351f9c2ed4f21a8df3b07`。
- 边界增量`47be614dba3acc4bb5bed2f95ae34ec2eb8152c419928eae63bbd81459724f12`。

原binary `de3ee456b2f2c7fab5920f08098ea1f1d13ec415f037c929a7ad80b51809c8c7`
从原cache独立保留；修正binary和当前source独立绑定，未用旧hash标新exe。
实际driver与Vort CLI library均ReleaseFast（verbose module flags）；部分辅助
object按requested ReleaseSafe构建。此诊断不作ReleaseSafe或性能接受声明。

## 资源与重放

读取单文件上限256MiB、manifest上限4MiB，检查declared plain+wire+guarded output
总量≤256MiB；本语料最大120,668,384bytes。该数是声明的live fixture buffer范围，
不含manifest/report/decoder stack或全部allocator峰值；不是codec RSS测量。
`--json`独占创建，已有目标不会被截断。没有线程创建或全局mutable统计。

[raw.tar.xz](raw.tar.xz)有49个成员；最终SHA与byte size见verification和SHA256SUMS。
保留原/修正source/commands/logs/exits、manifest、完整row矩阵和identity，
不含binary或corpus payload。首次失败、修正前后snapshot/std-library boundary
说明均保留。

[replay-result.json](replay-result.json)、[aggregate.json](aggregate.json)由纯重放
生成，[negative-tests.json](negative-tests.json)的6项语义突变全部拒绝，0意外接受。
重放不调用decoder/probe/编码器，不读取历史corpus。实际pack/replay/negative
均terminal0；[verification.json](verification.json)保存变基复验终态，
[SHA256SUMS](SHA256SUMS)绑定最终文件。

这份证据与[Dense/Wide字段筛选](../zstd-dense-wide-words-pilot-20261215/README.md)
共同改变下一优先级：停止继续这组字段改写和低覆盖短复制实验，转向完整解码
操作的重复工作与调度热点。完整Zstd功能/性能业界最佳目标仍active。

远端同步后standalone replay与negative精确复验均terminal exit0；所有Python模块
语法检查通过。最终package文件由SHA256SUMS绑定，未修改生产代码。

提交检查拦下source_proof.py末尾额外空行。原始49-member包和完整最小
standalone工具保存在pre-whitespace-standalone.tar.xz；仅修正发布工具EOF，Python AST不变，
新的raw只同步tools/source_proof.py副本，其余48个原始member字节不变。
whitespace-correction.json记录新旧SHA和变换；诊断source/数据/失败收据未修改。
