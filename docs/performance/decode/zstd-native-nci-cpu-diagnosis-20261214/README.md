# NCI 64 KiB L19：三个固定 raw sample-IP CPU diagnosis draws

本包保存三个已完成的 CPU profiling draw：原 `run.exit=0`、state complete，
draw 0/1/2 的 capture、JSON validation 与日志 exit 全部为 0。它们使用固定
5,000 iterations、两对 warmup、六对 measured pairs、CPU 11/observer 0，
**没有 retry、best-draw selection 或性能接受资格**。

[summary.json](summary.json) 由已有 perf data 的以下 readonly 解码产生，并可完全
从保存文本纯重算，不需要历史 binary/perf/library/corpus：

```text
perf script -G -i DRAW.data -F period,ip,sym,dso
```

`-G` 去掉 LBR callchain，保留 **raw sample IP**。较早 first-LBR-frame 解析把 symbol
starts 当 sample PCs 的版本不采用；其 inclusive/ancestor 归因不能用于此摘要。
所有 numerator 均是 self sample periods，分母是**全部 Vort binary periods，包含
harness**。Reference、libc、loader 与 unknown DSO 独立保留。

## 三 draw 的实际样本与 self period shares

| 分类 | Draw 0 | Draw 1 | Draw 2 |
| --- | ---: | ---: | ---: |
| 全部 DSO raw samples | 1501 | 1467 | 1468 |
| Vort binary self samples | 913 | 898 | 896 |
| Vort binary periods | 4,332,147,217 | 4,333,947,820 | 4,328,468,052 |
| Medium self share | 70.419923%（642） | 69.252862%（621） | 68.594465%（613） |
| FSE table build | 6.765644%（62） | 8.777300%（79） | 8.050643%（72） |
| Huffman consumption | 8.572210%（78） | 8.711545%（78） | 10.157918%（91） |
| Huffman tree | 2.749710%（25） | 1.883068%（17） | 2.226898%（20） |
| Huffman lookup build | 1.101632%（10） | 0.667662%（6） | 1.010416%（9） |
| Vort memcpy self，未拆调用源 | 2.865957%（26） | 3.001874%（27） | 2.010016%（18） |
| Visible harness | 3.349702%（32） | 3.121929%（29） | 3.163367%（30） |
| DW self samples | 0 | 0 | 0 |

括号为样本数。已命名组没有强制覆盖所有 Vort symbols；剩余 parse/clear/swap 等
也留在分母和完整 symbol/IP tables 中。所有三个 draw 均保存，没有以 share 或
throughput 选择“最好”一次。

| 外部 DSO samples | Draw 0 | Draw 1 | Draw 2 |
| --- | ---: | ---: | ---: |
| Pinned libzstd | 580 | 562 | 561 |
| libc | 2 | 2 | 5 |
| loader | 4 | 4 | 4 |
| unknown | 2 | 1 | 2 |

Unknown 的高地址仍记为 unknown DSO，不解释为 kernel。Vort binary 的所有
per-symbol period counts 与 **383/385/390 个 distinct sampled IP+symbol weights**
都保存；原 top-12 IP 表逐字段重算一致。

## Census 与解释边界

唯一 compressed block：literal bytes **2200**、encoded literals **1221**，
Huffman width **9**、four streams，sequences **1342**，mode **0xa8**、FSE logs
**8,8,8**。原 metadata 为 `medium_eligible=true`、`predicted_route=medium`。
`dw_dispatch_eligible=true` 只是 eligibility 字段；不能把这个 row 归类为 DW，
实际三 draw 的 DW self samples 为 0。

Medium 的 613–642 self samples 指出下一步应审查 whole sequence execution 的
位置。保存的 recurring PCs 包括 `0x12c1393/0x12c13a1/0x12c13ad` 的 vector
match-copy loop，以及 `0x12c1330/0x12c1341/0x12c1352` 的 FSE state-field stack
reloads。它们是采样位置与 period 权重，不是这些指令的因果 cycles、IPC 或预计
优化收益。Memcopy 2–3% 尚未按具体调用源拆分。

Sibling CPU 3 的八项 tick deltas 分别为 `[6,0,0,197,0,0,0,0]`、
`[0,0,0,201,0,0,0,0]`、`[0,0,1,201,0,0,0,0]`，busy fractions 为
**2.955665% / 0% / 0.495050%**。第一 draw 不满足常用 1% 门槛，但本诊断没有
接受资格、retry 或筛选规则，因此仍完整保留。原 parent 并发时序说明也保留，
不能从 perf records 独立重建整个 host isolation。

## 身份、原记录与纯重放

Probe 为 native frozen baseline
`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`；
reference 是 pinned libzstd 1.6.0
`ff67de9643e7cc0ce88265af3a6f4503c09ef107c094186980484751914ac9c8`。
Input/wire SHA 为
`b01b411ac3b5ce2fbf37242c0c59d2d236d2f7039937c1b1a0f18f4cc02549fe` /
`05ecd96dfb0067880698eacef78176eae7ee1da9ccfb16ea0729c9fb584b71ec`；
原 identity-before/after 完全相等。

原 perf recording 参数是 `cycles:u`、frequency 997、LBR call graph，single codec
thread。归档只读取三份已有 `.data`，没有调用 record 或执行 decoder。
原 `.data`、commands、draw JSON、logs/exits、plan、state/census、identity receipts，
权威 final exact-self artifact、`-G` 解码全文与命令全部保存。

[raw.tar.xz](raw.tar.xz) 含 **41 个文件**，大小 **152,512 bytes**，SHA256：
`ca97753ed91deeaca60ec0c7b07dd7ec1e19b0acabe328697e26704c752e24d6`。
没有 ELF/cache/corpus payload。[archive-index.json](archive-index.json) 逐文件核验
bytes/SHA，[preservation.json](preservation.json) 保存原字节保持记录。

[replay.py](replay.py) 用保存文本重建每个 DSO、symbol、group、raw IP 的 self
periods，并与权威 final JSON 的三个 draw 完全一致；原 benchmark report 的 count/
output/guard/CPU/身份也用 exact archived validators 复核。最终 terminal exit 为
**0**，不需要 perf 或旧 binary。Preliminary adapter 的 float 算术次序诊断单独
保留；修正为原 `100 * periods / denominator` 后精确通过，不影响原 profile。

```sh
cd docs/performance/decode/zstd-native-nci-cpu-diagnosis-20261214
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I -B replay.py --check summary.json
```

本包没有新吞吐排名、IPC、memory 或因果结论；也不是性能接受/industry leadership。
本轮所有 heavy work 固定 CPU 0，没有 build/new sampling/signals/source edits，
没有扩大测试框架，也没有 commit 或 push。
