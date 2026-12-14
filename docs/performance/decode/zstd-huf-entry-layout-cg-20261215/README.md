# CompleteEntry 字节顺序：重复旧 count-low 的机器码，停止计时

本轮简单交换完整 Huffman 表项的内部字段，令 `bit_count` 位于低字节、
`symbol` 位于高字节。实际生成代码消除了查表到消费之间的 `shr 8`，但它与
已经完成 full144 且未达门槛的旧 count-low 内核相同：归一化内部分支地址和
一处经验证的常量重定位后，全部指令一致。因此 **REJECT_NO_TIMING**，
没有新性能采样、没有采用或合入生产源码。

旧 [count-low full144](../zstd-native-count-low-full-20261214/README.md)
整体仅为 `1.0123426217662728x`，SAO full/L3 cold/prepared 为
`1.0282841152828640 / 1.0401742180542723x`，未达到整体 3% 和弱行 20%
门槛。本轮结果不会替换这些既有计时，也不由静态指令数推算吞吐。

## 独立源码与合同

候选树 `/home/passchaos/project-z/vort-zstd-huf-count-low-20261215`，分支
`exp/zstd-huf-count-low`。主线基于 `331f1b6`；具体完整 Git 身份和源码
哈希见 raw 中的 `registry.json`，完整构建输入为 3,315 文件。

生产增量仅在 `src/zstd/literals/huffman_lookup.zig` 交换两个 `u8` 字段并
更新注释。`packed struct(u16)`、表容量、具名字段填充、范围及完整覆盖证明
保持不变；没有转换或额外表。`src/zstd.zig` 仅新增测试绑定和两个入口。
新测试 helper 单独保存，生产循环、reload、终止标记、错误与状态发布未改。

只读全仓审查未发现依赖旧 CompleteEntry 原始数值或字节序的消费者。
宽表、窄表、source、cache、portable/WASM 消费都使用具名字段；X2 ABI 不传
该表。新简单方案扩大了内部布局影响范围；旧 count-low 仅选择私有 x86_64
四流 X1 路径。不能把它描述成另一条新的优化路线。

新增合同使用独立旧布局 oracle，覆盖 CompleteTable(7/9/11) 全部前缀、
位数 1..11、`00/7f/80/ff` 符号、raw u16、直接填充及完整构建拒绝边界。
四流验证使用逐位 reader 对照 width 1..11、marker 0..7、短第四输出、
各独立最短输入、实际批次 positions/remaining_bits、完整 backing/guards、
错误和部分输出，包括写满输出后仍有八位残余的精确终止拒绝。

## 实际机器码

| 完整 native reservoir 函数 | Bytes | Instructions | Conditional branches | Stack references | `sub rsp` |
| --- | ---: | ---: | ---: | ---: | ---: |
| frozen f49 | 2919 | 698 | 21 | 100 | 0x38 |
| 旧 scoped count-low | 2606 | 621 | 21 | 95 | 0x18 |
| 本轮简单字段交换 | 2606 | 621 | 21 | 95 | 0x18 |

三者均无函数调用。这些是完整函数静态计数，不是动态指令、cycles 或栈高水位。
旧和简单方案的原始 code SHA 不同；差异只在 offset 545 开始的四字节 RIP
位移，其中实际不同字节为 545/546。两个目标地址的八字节常量实际均为
`01030507090b0d0f`，其 SHA 为
`1e721292812bebc86e658204b7855cfa87a40706629ef4efad54f708ccb43608`。
消去这一已验证重定位后 raw code 完全一致。ASM、code、地址、完整计数和
逐条归一化差异保存在 raw 中，不声称原始 ELF 或全部其他函数相同。

Vort 的原布局用 `load → shr 8 → shlx` 消费；低 count 布局直接用 word 作
SHLX count、AH/BH/CH 输出符号。后者仍有输出基址重载。上游 fast C 与 AMD64
汇编使用不同寄存器安排，下一轮应验证输出符号提取与基址驻留的取舍。
这一观察支持新实验设计，不是动态因果或收益预测。

## 验证与证据边界

最终 ReleaseSafe 合同、reservoir 和现有真实解码控制，以及 ReleaseFast
探针构建收据均封存：分别为 14/14、12/12、39/39 测试与 11/11 构建步骤，
全部终态 exit 0。实际计数及退出码由 `replay-result.json` 重算。
初次探针先冻结生产字段交换，测试绑定/helper 在编译启动后添加；最终探针
从完整冻结源码重新构建，早期构建范围另存在 `initial-probe-build/`。
最初 registry 准备因稀疏树缺少根构建文件失败，明确保存为 setup 收据，
显式检出入口后修正；该失败期间没有 build 或 timing。

纯重放修复过两个工具假设：第一次把保留初次 probe 构建的五项收据误当成
只能有四项；第二次 CLI 在包装负向结果前执行 `--check`。两个原始脚本、
命令、失败 exit 和诊断分别存在 `first-replay/` 与 `negative-check-failure/`。
原 raw/registry/构建收据未修改；最终两个真实 `--check` 入口和 19/19 项
重封签语义篡改拒绝均通过，结果不包含新的 codec/perf 执行。

Zig 0.16.0、ReleaseFast/ReleaseSafe、`x86_64-linux-gnu`、
`skylake+pku+sgx`，构建固定 CPU 6，观察和打包固定 CPU 0，单 codec thread。
参考源码为 libzstd 1.6.0 的
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`。本轮没有新的 full144、
便携目标接受、allocation/RSS 或性能领导证据。完整 Zstd 目标仍 active。

```sh
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I -B replay.py --check replay-result.json
taskset -c 0 python3 -I -B replay.py --negative-tests --check negative-tests.json
```

`raw.tar.xz` 不含 ELF、库、构建缓存和语料；内部 SHA 绑定所有 source、
正确性收据和机器码记录。纯重放不构建、解码或运行 perf。
