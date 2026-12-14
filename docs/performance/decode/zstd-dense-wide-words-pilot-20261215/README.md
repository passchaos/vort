# Zstd Dense/Wide word fields: rejected screen, 2026-12-15

**未采用。** 独立 Dense/Wide 字段候选的固定八行筛选完整结束。四目标几何均值
**0.9885394548608318**（-1.1461%），四控制几何均值 **0.9842805695193603**
（-1.5719%）。XML控制为 **0.9440599835725224**，低于0.98下限；Mozilla与Office
两个目标也约0.9798。没有合入生产、没有启动full144/跨平台门禁，长期目标仍active。

该候选从main `b0c0870` 的生产基线独立构建，没有叠加未采用的Medium候选。
目标沿用此前Dense/Wide实验的SAO full cold/prepared、Mozilla full prepared、
Office full prepared；原三控制加NCI prepared形成四控制。分类在代码实现与
measurement之前声明，不把Medium的18.12%结果升级成已采用改动。主分母仍为f49，
完整144行/3%/SAO20%/all-floor约束保留。

## 完整八行及条件统计

| 行 | Candidate / native baseline | Conditional paired-log throughput CI95 | CPU |
| --- | ---: | --- | ---: |
| sao-full-cold | 0.999849877 | [0.995210755, 1.004546267] | 11 |
| sao-full-prepared | 0.994855172 | [0.991010864, 1.002456965] | 11 |
| mozilla-full-prepared | 0.979786157 | [0.979073234, 0.985689918] | 11 |
| ooffice-full-prepared | 0.979828510 | [0.977628433, 0.985740006] | 11 |
| nci-64k-cold | 0.998905373 | [0.997653229, 1.001933567] | 11 |
| nci-64k-prepared | 0.997541281 | [0.993498632, 0.997120265] | 13 |
| x-ray-64k-prepared | 0.997747922 | [0.989245688, 0.998925630] | 11 |
| xml-64k-cold | 0.944059984 | [0.940480258, 0.945540392] | 11 |

目标的32个固定strata（4目标×8个选中outer child），按AB/BA顺序对内部measured
pairs进行bootstrap，time-ratio CI为 **[1.0076488508411294, 1.0122817921922063]**，
throughput中心 **0.9901984068034393**，throughput CI为
**[0.9878672200893699, 0.9924092099795037]**。CI在变慢一侧，不满足增益CI排除持平。
点估计是outer median-ratio GM，CI是paired log-mean，统计量不同，不互相替代。
Seed `0x20261214`、2,000 resamples，固定corpus/outer draw/selected child；
不覆盖corpus选择或ASLR-selection uncertainty。

预声明推进条件为目标GM≥1.03、目标paired CI在增益一侧排除持平、两个SAO各≥1.20、
四控制各≥0.98。本轮各相关条件均失败。XML没有独立重测；此候选的目标和SAO
门槛已经失败，不能把后续重新测到通过当作采用理由。

共有 **10 windows / 480 raw children / 8 qualified / 2 rejected**。NCI prepared
CPU11/2窗口因SMT busy>1%被拒绝，CPU13合格；其他七行CPU11首窗口合格。
重试顺序仍为11,2,13,4,6；所有拒绝样本、八项/proc/stat ticks、commands/logs/exits
保留。每窗口8 outer AB/BA，双方各3 child；每child2 warmup、6 measured pairs，
合计 **960 warmup / 2,880 measured pairs**。沿用原least-delay selection，
吞吐期间没有并发构建，observer/analysis固定CPU0。

## 实现及硬约束

Dense native x86_64使用171行 `dense_word_execute.zig`，从原Impl提取3个8-byte
symbol word并在逻辑使用位置取base/next-state。原Impl/Portable保留为reference。
Wide原本就使用word，本轮只增加私有编译期late-fields specialization，两个原生产
调用点选Words wrapper；旧Wide/shared/compact/generic配置仍选false。
其他native架构和WASM保持旧实现，没有新runtime CPU checks/noalias/API承诺。

保持原Spec/State ABI、16KiB/128KiB容量、Group/ungrouped读位、terminal检查在
resolver前、即时repcodes、所有copy/错误/partial output/成功发布顺序。Dense与Wide
各自不同的frame/FSE发布顺序也保持。33项source审计从冻结源码独立重算。

核心契约 **14/14**、旧Dense控制 **14/14**、旧Wide控制 **15/15**、ReleaseFast
probe-build **11/11 steps**、emit-IR均terminal0；这不是全库/跨平台通过。
测试保留整backing输出/guards、state/reader/FSE/repcodes、frame tables/tree、
immutableSpec；覆盖真实JSON/sparse Dense、cached/Repeat、retention、wildcopy开关、
高state、LL/ML16与OF31、56/57/63/64/65/89边界及各种错误/partial进度。

真实Wide测试资产是Office full L3的**不完整帧前缀**：71,902bytes，first block
payload71,889bytes，literals57,007、sequences9,197、raw0xA8、four streams。
原wire/plain身份、prefix构造和独立明文前131,072bytes的SHA保留。该prefix作为
有界源测试资产入包，不能混成性能corpus或完整frame。Full Git binary patch及其
literal payload在standalone replay中重建全部5个源快照。

## 实际CG及限制

Four compiled variants每个包含3个std.mem.readInt symbol-value i64 load；同一source
word的integer trace还包含3个table.len的inlined assert假设加载。metadata独立重建
并分开分类，不能说每条sequence执行了6次symbol load。source lifetime声明不等于
全部机器字段提取延迟，static counts也不是动态因果或实际stack高水位。

| 编译变体（按symbol排序） | baseline bytes/instr/stack refs | candidate bytes/instr/stack refs |
| --- | --- | --- |
| Dense 1 | 1615 / 359 / 109 | 1635 / 390 / 95 |
| Dense 2 | 2204 / 512 / 127 | 2165 / 508 / 121 |
| Wide 1 | 2857 / 675 / 147 | 2986 / 711 / 151 |
| Wide 2 | 2506 / 587 / 127 | 2523 / 576 / 110 |

四函数sum9182→9309bytes（+1.38%），结果混合。Zig comptime函数带`__anon_`suffix；
首次CG匹配遗漏该suffix而失败，旧script/receipt保留，修正后四变体均核对。
这不是decoder或build失败，不改变性能判断。

## 身份及可重放证据

Actual candidate SHA `cfea95f6a2e9e60122f7a6815ff13d1faa542ee1cd82799c0caf46598c7ca185`，
clean base `b0c0870a7ab284836ba246bc9d3e8589a0c22745`，production inputs等于
native baseline `8e9f46beab8d882ebae7aa49990653bcabe65f70`。Native probe SHA
`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`。
Fullpatch151,018bytes，SHA `469c9ce55c4297ca6b5607089c38213032b4ef4b47d46042518d8e534f125129`；
3,318-file source digest `2aee9c5ea3b24c07103e907cfdde636668447b572d98b1af89d829fcd44edfba`。

Zig0.16.0/ReleaseFast/x86_64-linux-gnu/skylake+pku+sgx/i7-10700K/单线程。
同wire和cold/prepared caller-output生命周期；pinned libzstd1.6.0 revision
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`，GCC11.4 -O3 -DNDEBUG -march=skylake，
lib SHA`ff67de9643e7cc0ce88265af3a6f4503c09ef107c094186980484751914ac9c8`。
本轮为development-host observations（intel_pstate/powersave/turbo enabled），
不构成dedicated-host接受或行业领先结论；未测codec heap/allocations/RSS/stack高水位。

[raw.tar.xz](raw.tar.xz)保留全部raw/source/CG/IR/metadata/command/log/exit与有界
source prefix，排除binary/cache/full corpus。[replay-result.json](replay-result.json)
独立重算全部报告、selection、bootstrap、ticks、target32strataCI和gates。
[negative-tests.json](negative-tests.json)保存语义突变检查；
[verification.json](verification.json)记录终态与变基复验，[SHA256SUMS](SHA256SUMS)
绑定最终包。原冻结source/binary/raw未修改。

本轮停止继续叠加这组字段改写。与[短距离联合普查](../zstd-short-distance-census-20261215/README.md)
共同限定后续方向：该复制范围在NCI64KiB/L19只命中3条sequence/37bytes，
不作为下一重点；优先审查完整操作的重复工作和序列执行调度，保留全部硬约束。

远端同步后standalone replay与negative精确复验均terminal exit0；所有Python模块
语法检查通过。最终package文件由SHA256SUMS绑定，未修改生产代码。
