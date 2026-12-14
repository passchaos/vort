# Huffman five-pointer：static CG stop，REJECT_NO_TIMING

冻结 five-pointer candidate 的 focused validation 为 **14/14 tests**，覆盖原
**7,168 geometry cases、210 eight-body controls 与一个 real X1 fixture**；
public probe build 为 **11/11 steps**，两者 exit 0。静态 CG 检查触发原 stop：
编译器仍保留 common RCX induction，并把 end limit spill 到栈后逐轮加载比较。
**Decision 为 `REJECT_NO_TIMING`，没有 timing、adoption 或 full-gate 结论。**

[summary.json](summary.json) 用保存的精确 asm 与 source patch/preimages 重算，
不需要旧 binary、objdump、库或 source checkout。六个范围全部复核通过。

| 静态范围 | 指令数 baseline→candidate | 条件分支 | Stack refs | Calls |
| --- | ---: | ---: | ---: | ---: |
| Whole function | 698→721 | 21→23 | 100→100 | 0→0 |
| Five-symbol loop body | 180→177 | 5→5 | 14→10 | 0→0 |
| Eight-symbol loop body | 293→293 | 5→5 | 28→28 | 0→0 |

Counting 使用给定 final JSON 的规则：包含 padding instructions；条件分支排除
`jmp`；stack ref 是带显式 `[rbp...]`/`[rsp...]` memory operand 的 instruction；
loop body 从 entry 到 conditional backedge，排除 exit publication。

## 具体 compiler mechanism 与 stop

旧 five body 的 remaining counter 在 `[rbp-0x68]`：
`0x12b2f2f` load、`0x12b2f33` add -5、`0x12b2f37` store、
`0x12b2f3b` compare register against 4。该原 counter sequence 在新 five body 消失。

但 compiler 将四个 output-pointer 操作折叠为 common RCX induction 与 stream bases：
代表 stores 在 `0x12b2c95/0x12b2cb3/0x12b2cd2/0x12b2ceb`，
`0x12b2f37` 仍为 `add rcx,5`。End limit 在 `0x12b2c02` 保存到
`[rbp-0x88]`，`0x12b2f3b` 每轮 `cmp rax,[rbp-0x88]`。
此外 stream bases 与 reader remaining 有不同 register/spill placement。
Whole stack-ref 数未增加不代表这个新 spill 不存在。

Eight-symbol branch 的 source 保持，静态 counts 也相同，但 generated register
allocation 与 spill-slot mapping 不同。这里**没有 machine-byte 或 compiled-body
identity claim**。Five body 少三条 instructions 与四个 stack refs 没有满足原 pointer
mechanism 目标，也不作为吞吐、latency、stack/RSS 或因果收益证据。

## 精确身份与 focused scope

- Frozen base：`959be7de389f0d0507ef92d2cd6541c902f8b7f7`。
- Source patch：`8f3a09fed0ce15909c5f210ab1b23314a6fdbc18671a1a918e7f6ff73668c75a`，48,790 bytes。
- Baseline probe：`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`。
- Candidate probe：`5c57c576d0543a537720f57e0ec19ba1d70c1da6370c981cb011a3b7548436c4`。

三个 changed source snapshots、三个 preimages、dirty patch、source audits、fixture
provenance、freeze、原 validation scripts/commands/logs/exit 都保存。Pure replay
应用精确 patch 并比较每个源文件。冻结 source 与 validation source bytes 相同。
Real fixture 的 X1 强制路径与 checked tail 按原 scope 保留；没有新 decoder 运行。

本包只保存此冻结 candidate，未修改或引用后续 positive R3 ABI/WideRep0 修正作为
本次源码或 CG 身份，也未触碰 medium 新树。Focused tests/build 不是 full library、
移植性或性能接受证明。

## 原始文本与最小重放

[raw.tar.xz](raw.tar.xz) 包含 **51 个文件**，包括精确 whole baseline/candidate asm、
各自 five/eight ranges、instruction tables、counting rules、source/preimages 与全部
positive gates。大小 **762,232 bytes**，SHA256：
`dd61cbc8caff251e6ffa764307a9d9cb5a0f69f34342904fb0b813bdc2e564c5`。
ELF/caches/corpus 没有打包，原 binary SHA 保留。原始 objdump 文本包含行末空格；
对应 `.asm` 在 Git 中按原始数据保存，字节和归档校验和不作格式化修改。

[archive-index.json](archive-index.json) 逐文件验证 bytes/SHA，
[preservation.json](preservation.json) 记录取证前后原文件不变。
[replay.py](replay.py) 的最终 terminal exit 为 **0**；preliminary adapter 的 compare
operand 假设失败日志单独保留，修正后按原真实 instructions 验证，不混成候选失败。

```sh
cd docs/performance/decode/zstd-huffman-five-pointer-cg-20261214
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I -B replay.py --check summary.json
```

本轮只做 CPU 0 的 readonly objdump、封包与纯重放，没有 build、timing、new sampling、
signals、source edits、commit 或 push。
