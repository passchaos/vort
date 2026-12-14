# X1 count 低六位布局：基址重载减少，但未通过预声明 CG 门

独立 pack6 候选减少了五符号批次的输出基址重载，**7 → 3**；该循环的
栈引用由旧 count-low 的 **24 → 11**，完整函数为 **95 → 75**。
它仍未达到预先冻结的基址重载最多 1 次，完整函数条件分支为 22，超过
旧候选的 21。因此 **REJECT_NO_TIMING**，没有新性能采样、没有采用。
正确性、静态计数和性能接受是分别核验的范围，静态改善不覆盖失败门。

本实验跟进 [简单字段交换的 CG stop](../zstd-huf-entry-layout-cg-20261215/README.md)，
并使用它保存的上游真实依据：libzstd fast C 先提取高字节 symbol，再用普通
低字节寄存器写入高寄存器基址；手写 AMD64 则固定 legacy 输出基址和 RAX/AH。
这些实现说明高字节存储限制可以通过寄存器安排解决，不构成吞吐预测。

## 独立源范围与先行门槛

候选树 `/home/passchaos/project-z/vort-zstd-huf-pack6-20261215`、分支
`exp/zstd-huf-pack6`。基于 main `331f1b6`，完整 Git 和 3,315 构建输入
身份见 raw 中 `registry.json` 与 `source-identity.json`。旧简单树未修改。

生产仅把完整表项内部布局改为
`packed struct(u16) { bit_count: u6, symbol: u8, padding: u2 = 0 }`，
即 `raw = count | (symbol << 6)`，bits 14..15 为零，并更新注释。
完整覆盖证明保证 count 为 1..11；表仍为两字节每项，没有转换、第二张表
或新 allocation。宽表和窄表都受影响，公共入口、原循环顺序、五/八符号
几何、reload、sentinel、尾部、错误和状态发布保持原文。

`src/zstd.zig` 仅添加相同测试绑定和入口。独立 helper 保留旧 packed 布局
oracle、全部四流/逐位/错误/backing 对照；只调整候选 raw 编码与提取断言，
增加初始化 padding=0，未写项 count 种子从 a5 改为可表示的 25。
buffer/guard 毒值仍为 a5，没有放宽输出后缀或错误断言。

编译前冻结的门见 raw `registry.json.gate`：单 symbol 一次 word load，
count 路径不增加 SHR/AND 或调用/分支，五符号不直接使用高字节寄存器输出，
输出基址栈加载 ≤1，五/八符号栈引用 ≤24/22，完整函数栈引用 ≤95、
`sub rsp` ≤0x18、指令 ≤698、条件分支 ≤21。未通过就不进入计时。
性能门仍是完整144整体≥1.03、CI排除持平、SAO cold/prepared≥1.20、
每行≥0.98；没有缩小目标或事后放宽。

## 实际生成代码

| 完整函数 | Bytes | Instructions | Conditional branches | Stack references | `sub rsp` |
| --- | ---: | ---: | ---: | ---: | ---: |
| frozen f49 | 2919 | 698 | 21 | 100 | 0x38 |
| 旧 scoped count-low | 2606 | 621 | 21 | 95 | 0x18 |
| pack6 | 2683 | 631 | 22 | 75 | 无 |

三者无 calls；无 `sub rsp` 不等于零栈使用或测过栈高水位。原 ASM/code 和
探针 SHA 全部保存，不将这些计数解释成动态 cycles 或端到端收益。

Pack6 native 函数地址 `0x12b2380`。五符号循环半开范围
`[0x12b2a60, 0x12b2d56)` 为 176 instructions / 5 conditional branches /
11 stack references，恰好 20 个 word loads 和 20 个输出 `shr 6`。
每项先用原 entry 作 SHLX，再提取 symbol；20 次输出都用普通低字节，
没有 AH/BH/CH/DH 输出。输出基址仍在三处从栈加载：

| PC | Register | Stack slot |
| --- | --- | --- |
| 0x12b2aa5 | RBX | RBP-0x58 |
| 0x12b2ac3 | R13 | RBP-0xa0 |
| 0x12b2ae4 | R11 | RBP-0xa8 |

八符号循环 `[0x12b25b0, 0x12b29ef)` 为 244 / 5 / 17，32 个 word loads，
没有高字节输出。其 symbol 拼接方式不同，不能用五符号的 SHR6 数解释它。
`loop-facts.json` 与原 ASM 绑定这些精确范围，不能混用其他轮次的计数范围。

五符号基址重载 3>1、完整分支 22>21，两项门明确失败。下一轮应把四个
entry 的预读与输入/输出指针生命周期单独作为调度实验，保持当前几何，
并继续验证 refill 和八符号控制；当前 pack6 不作为已采用基线。

## 验证与重放

完整源码在初次 build 前冻结。ReleaseFast probe **11/11 步**，ReleaseSafe
布局/四流合同 **14/14**、persistent reservoir **12/12**、现有真实解码控制
**39/39**，全部终态 exit 0。没有编译或 decoder 失败，也没有计时窗口。

复制的 CG 提取工具曾保留简单字段交换的旧 scope 标签，修正前 tool/JSON 与
修正收据在 raw `scope-label-correction/`。修正只改变范围文字，三方身份、
ASM/code 和全部计数逐项相同，没有重新 build、decode 或 timing。

Zig 0.16.0，`x86_64-linux-gnu`、`skylake+pku+sgx`，构建固定 CPU 6，
观察/打包固定 CPU 0，单 codec thread。参考版本仍为 pinned libzstd 1.6.0，
f49 probe 身份与旧完整矩阵相同。本轮不提供新的完整矩阵、便携目标接受、
allocation/RSS 或行业领先结论。完整 Zstd 优化目标仍 active。

```sh
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I -B replay.py --check replay-result.json
taskset -c 0 python3 -I -B replay.py --negative-tests --check negative-tests.json
```

`raw.tar.xz` 内含补丁/源码前后快照/完整身份、commands/logs/exits、三方
ASM/code、循环范围与冻结门。内部 SHA 绑定每个成员，不含 ELF、库、
缓存和语料。重放与语义篡改检验只验证封存证据，不运行 decoder 或 perf。

最终两个真实 CLI `--check` 均终态 exit 0，22/22 项重封签语义篡改全部拒绝。
后续独立设计及局部表/共享表边界保存在 `next-experiment.json`；设计尚未实现，
没有预测收益，也没有改变本候选的失败结论。
