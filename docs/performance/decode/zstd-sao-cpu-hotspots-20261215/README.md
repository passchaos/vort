# SAO matched CPU hotspots, 2026-12-15

本包完整保留当前frozen native baseline与libzstd的 **6 个固定draw**：cold与prepared
各3次，按cold0/prepared0/cold1/prepared1/cold2/prepared2执行。所有capture、报告
校验、raw sample-IP解码均terminal0；没有retry、best-draw选择或吞吐接受资格。

实际source context显示，**Huffman是最高优先级的明确组件**；当前样本没有
checksum、treeless或FSE Repeat，因此不通过这些不存在的复用机会解释差距。
GenericSplit另有遗漏retention flag判断，经源码及静态CG确认，独立候选与红绿测试
记录另封存；其收益必须单独测量，不能把memcpy self全部归为该处。

## 固定wire与lifecycle

SAO full L3明文 **7,251,944bytes**，wire **5,527,504bytes**；306个compressed
blocks，checksum=false。明文SHA
`c2d0ea2cc59d4c21b7fe43a71499342a00cbe530a1d5548770e91ecd6214adcc`，wire SHA
`ec78b8b8e9b0beb9c61083f508f10a193555e99fc77e87b137434892eb47d9f8`。
原generator为ZSTD_compress1.6.0，不重新编码。

Native probe `f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`，
source epoch `8e9f46beab8d882ebae7aa49990653bcabe65f70`，当前main生产输入等价。
libzstd1.6.0 revision `01b7154f1172432f8abe9b3bb9909e14a1176b7d`，lib SHA
`ff67de9643e7cc0ce88265af3a6f4503c09ef107c094186980484751914ac9c8`。
两方Zig0.16 ReleaseFast harness、x86_64-linux-gnu/skylake+pku+sgx/i7-10700K/
单codec thread，同wire、caller-output/cold或prepared生命周期。

每draw100 iterations、6 measured pairs、2 warmup pairs。每implementation共
3,600 measured、1,200 warmup decodes。Codec/perf CPU11，observer/分析CPU0。
cycles:u、frequency997、LBR；采样覆盖startup、warmup、validation和harness，
不是只对timed-decoder打开计数。SMT八项ticks全部保留，无按1%门槛筛选draw。
这些是development-host diagnostics，不能作为adoption/industry leadership benchmark。

## Raw sampled IP与source projections

逐drawsample counts **14263 / 14196 / 14270 / 14211 / 14119 / 14179**，总计
**85,238**，与perf stderr准确匹配。`perf script -G -F period,ip,sym,dso`保留
真实sample IP，排除first-LBR-frame误用。Native/libc/libzstd/loader/unknown DSO
分别保留；native所有symbol和IP+self periods不作inclusive祖先累加。

全部 **2,684个unique native PCs**做addr2line inline mapping；21个mapped source
文件与frozen Git blob匹配。原分析因frozen没有完整SHA registry而产生的KeyError、
初始rules及后续修正收据都保留，没有假造旧source fingerprint。

根目录[v2](replay-result.json)为保守source projection，完整原bytes不变。
[v3 secondary projection](v3/replay-result.json)按最近specific inline source选择，
忽略outer fallback-other造成的假冲突；嵌入完整v2 raw/index并先验证v2再重算v3。
[generation-status.json](generation-status.json)区分两者状态。

| v3 source context | 六draw native all-binary self-period范围 |
| --- | ---: |
| HUF | 32.2919%–33.6931% |
| Sequence bits | 14.4464%–15.7888% |
| FSE builder | 4.5805%–5.0311% |
| Literal copy | 2.8328%–3.1645% |
| Match copy | 1.6591%–2.0185% |
| Normalized counts | 1.0062%–1.1424% |
| Other | 28.7837%–30.9214% |

分母是全部native binary self periods，包含harness；decoder-source子集另标注。
这些是source context与sampling weights，不是各组件因果cycles、实际全copy成本
或优化收益预测。compiler_rt.memcpy.memcpyFast约5.8%仍未归属，不能据LBR
ancestor或generic函数将它全部算入一个调用者。

v3的copy份额与v2相同；例0x12b8f2a在v2已计入seq_match_copy，ambiguity只是outer
context注记。v3移除该假歧义，没有扩大copy归因。HUF从other增约0.2923–0.4472pp。
两个projection完整保留，不能混用不同分母或估计量。

## 排除项与独立候选

Source-only匹配wire普查：306 compressed literals、0 treeless、0 FSE Repeat，
各306独立Huffman/normalized triplet，305后继mode0xa8，retainfalse306，checksumfalse。
X2 literal ratio95.28%–98.25%，不满足现有阈值；参考Q15模型也选X1。
这些是静态eligibility，不是执行hit或dynamic work count。

115个块static满足generic_allfse条件且非terminal；GenericSplit actualnative-symbol
self约2.99%–3.30%，但不能把115当实际hits。源码18264赋值漏了retain flag；
static baselineCG确认3个0x1010 table-array memcpy与1个0x3054 assignment memcpy，
source/PC映射和callsizes保留。源码18263–65 self PC samples各draw为0/1/2/4/1/0，
少量source PCs不表示callee没有成本，也不允许把5.8%未归属memcpy全部加到它。

独立generic-retention候选通过17项红绿契约，performance screen部分未完成Office
SMT资格且SAO局部增益低于20%，不宣称采用。另独立HUF chunk候选瞄准已测热点，
以当前libzstd proof-bound批次调度作参考，必须通过相同spill/错误/guard/资源约束。

## 纯重放与原始保留

根v2 pack/replay/negative全terminal0，9项negative mutations通过；v3子代
pack/replay/negative全terminal0，6项通过。raw包含原perf data、完整decoded文本、
source mappings、规则、source snapshots、Git绑定、audit与所有失败/成功收据；
不含executable/cache/corpus payload。重放不执行codec、perf capture、旧binary或
原始absolute source路径，不建立新的因果/leadership结论。

Raw SHA：v2 `b475fa51941bbdb2cbdf2809f0672ff0858f1640091d704408816e6d6466b7d1`；
v3 `c9c7d043ca1e95bca44a758713a965f68d88e7332b60caad28a41b8cdadd8a29`，
v3压缩后4,786,132bytes。原records/source/binaries保持不变。

[verification.json](verification.json)记录终态及变基复验；[SHA256SUMS](SHA256SUMS)
绑定根与v3最终文件。完整Zstd行业最佳目标仍active，profile只改变下一工程优先级。
