# Generic split retention contract: verified fix, partial screen, 2026-12-15

独立候选修复private generic split遗漏的retention判断，**尚未采用**。相同测试源码的
RED为15/17通过，仅retain=false nil/sentinel两条契约失败；GREEN为17/17通过。
输出、状态、错误和guards先通过，RED不是编译或夹具失败。第一次元组编译错误
作为preflight单独保存，不替代RED。Matched ReleaseSafe17/17和ReleaseFast probe
11/11 steps也terminal0。

性能计划8行中只有7行取得qualified窗口。Office full prepared的五个预声明CPU
全部SMT超限，原runner terminal exit1/phasefailed。没有重试到通过、删除Office、
放松门槛或计算三目标替代几何均值；complete=false、target aggregate/CI未计算、
advance=false。SAO两条qualified窗口仅 **1.0041047942468027 / 1.0084924111626674**，
本身低于20%修复门槛。完整144行/3%/SAO20%/all-floor gate继续保留。

## 部分qualified rows

| 固定行 | Candidate / native baseline | CPU | 资格 |
| --- | ---: | ---: | --- |
| sao-full-cold | 1.004104794 | 2 | qualified |
| sao-full-prepared | 1.008492411 | 11 | qualified |
| mozilla-full-prepared | 0.997251055 | 11 | qualified |
| ooffice-full-prepared | 未计算 | — | 5窗口全部SMT不合格 |
| nci-64k-cold | 1.001234134 | 11 | qualified |
| nci-64k-prepared | 1.004481395 | 11 | qualified |
| x-ray-64k-prepared | 1.000387383 | 11 | qualified |
| xml-64k-cold | 1.003133400 | 11 | qualified |

共 **13 windows / 624 raw children / 7 qualified / 6 rejected**。
SAO cold CPU11拒绝后CPU2合格；Office CPU11/2/13/4/6全部拒绝；其他六行CPU11
首窗口合格。原SMT门槛≤1%，重试顺序固定11,2,13,4,6。每窗口8outer AB/BA、
双方各3child，child2warmup/6measured pairs，共 **1248 warmup / 3744 measured pairs**。
每个child输出/count/guards/input/ref/probe身份均由原exact validator核验。
所有窗口和原始失败退出码保留；缺少Office资格不能解释为完成。

## 唯一生产判断与状态约束

`tryDecodeGenericSplitHuffmanSequences`成功后原代码只检查continuation，
就执行previous_tables=state.spec.tables()；现在该赋值还检查
frame_state.retain_sequence_tables。repeated_offsets保持在新判断外，仍按
continuation保存。Reader、offset resolver、copy、history、caps、Huffman树、
public API和各错误优先级均不变。

测试使用已有libzstd dense/sparse真实块，以及独立预期字节的HUF0/RLE块。
5个新增Root测试执行16成功调用、40错误组合和1拒绝输入；检查完整backing、
written、reader/LLML_OF/remaining/repcodes、Frame table/tree及其错误原始字节。
Retainfalse保持nil或sentinel；retaintrue准确保存Spec；terminal保持原状态。
RED/GREEN测试SHA完全相同，生产差异仅一条判断。

Actual baseline generic CG包含3个0x1010数组copy和1个0x3054赋值copy静态调用点。
Candidate在这些调用之前检查Frame+0x347c布尔字段并跳过copy，随后独立发布
repcodes。调用点与source映射已保存；不是实际复制次数、bytes或callee cycles。
匹配SAO的115个generic staticeligible块均非terminal/retainfalse；不要把它们
直接算成runtime hits，也不要把profile中未归属5.8% memcpy都加到该修复。

## 冻结身份、范围与重放

Source从main b5e75bde4ed06a6c41cdf703db3983dbe4622525独立构建。
Actual candidate SHA
`1a7c5de5b5c724ece123413736b59833105c4965f0c3ac6bba8d6b1a007faa5d`；
source digest `75ede792ecb9542548778b4aa2731ca389580c99666c10a68209fc0c766a0610`。
Native baseline `8e9f46beab8d882ebae7aa49990653bcabe65f70`，probe
`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`。
生产inputs与base/currentmain相等，完整source/测试/红绿/CG/工具/原始窗口均保存。

Zig0.16/ReleaseFast/x86_64-linux-gnu/skylake+pku+sgx/i7-10700K/单线程，同冻结
wire/caller-output/cold或prepared生命周期。Pinned libzstd1.6.0 revision
01b7154f1172432f8abe9b3bb9909e14a1176b7d，GCC11.4 -O3 -DNDEBUG -march=skylake，
lib SHAff67de9643e7cc0ce88265af3a6f4503c09ef107c094186980484751914ac9c8。
Development-host observations，intel_pstate/powersave/turbo enabled，不是
industry-leading或dedicated-host接受结果。未测codec heap/allocations/RSS/stack高水位。

[raw.tar.xz](raw.tar.xz)、[replay-result.json](replay-result.json)保留并独立验证
partial真实状态和全部窗口；[negative-tests.json](negative-tests.json)拒绝伪造
Office资格、缩水targets、修改ticks/raw及source契约的变体。Replay不执行decoder、
旧binary、构建或重新采样，full144/cross-platform未运行。

[verification.json](verification.json)保存变基复验终态， [SHA256SUMS](SHA256SUMS)
绑定最终文件。本条flag契约通过不等于行业最佳或性能门槛通过；长期目标仍active。
与[固定六draw热点](../zstd-sao-cpu-hotspots-20261215/README.md)及HUF调度CG证据
分开，下一轮根据实际热点选择新的结构，而非继续重复同类计数器微调。
