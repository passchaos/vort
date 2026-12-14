# Native Zstd：两条 wire 的静态路由普查

SAO full L3 的 115 个 generic all-FSE 块被 `preferSplit` 的门槛挡住，没有尝试
D/W 入口：sequence_count < 1024 且 literals < 16384。它们全部能放入现有 dense
16 KiB scratch，也全部是四流、0xA8 新 all-FSE 描述。这解释了具体的慢路径来源，
但不能直接降低阈值：generic 与 D/W 的错误顺序、部分状态和表发布语义不同。

本包只解析压缩元数据，并按当前源码预测路由。没有执行 sequence payload、
观察 executor hit/decline、构建候选或测量吞吐。`executor_decline_observed=null`
始终保留。吞吐和 CPU 计数应继续引用
[双边 PMU 诊断](../zstd-native-reference-pmu-gap-20261214/README.md)。

## SAO 与 Dickens 的具体几何

| SAO full L3 预测路径 | 块数 | sequences | literals | literals 范围 | sequence 范围 |
| --- | ---: | ---: | ---: | --- | --- |
| generic all-FSE | 115 | 77,836 | 807,485 | 4,832–10,630 | 442–1,020 |
| dense | 82 | 119,059 | 1,231,283 | 10,095–16,172 | 1,032–1,539 |
| wide | 109 | 232,944 | 2,426,029 | 19,080–87,360 | 1,821–7,472 |

306 块全部为四流、0xA8 all-FSE。generic 的压缩块大小为 6,094–13,093 bytes，
因此不满足 medium 的 4 KiB compressed-block 条件。generic Huffman width 为
10：76 块、9：37 块、11：2 块；FSE logs 为 6/6/6：66 块、7/7/7：49 块。
全部保存的 Huffman metadata 都覆盖完整 11-bit lookup 空间。

Dickens 1 MiB L3 有 8 块：7 dense＋1 wide，共 122,409 sequences，没有 generic。
全部为四流、0xA8、Huffman width 11、FSE logs 9/8/9。
因此 Dickens 的额外执行成本不能由这条 generic 门槛解释。

SAO 有 306 个不同的新 Huffman 描述和 306 组不同的 normalized-table triplets。
Dickens 有 6 个不同的新树、2 个 treeless 块和 8 组不同的 table triplets。
未找到同一 wire 内完全相同的树或整组 sequence 表反复准备。
此唯一性结论只比较保存的描述 SHA；不证明不同描述无法共享某些工作。

## 不能直接复用 D/W 的合同边界

当前源码为 959be7d，production/src/tools/build 与冻结基线 8e9f46 相同。
[记录](census.json)逐块保存 offsets、literal/stream geometry、Huffman 描述 SHA、
FSE logs/normalized-header SHA、模式、预测路径和拒绝原因。

源码审计发现以下区别，尚未在本包运行新的 malformed fixtures：

- generic `readModeSequence` 先解析 offset，再读 transitions 或末尾 `expectEnd`；
  dense/wide 顺序相反。无效 repeat 同时遇到残余 bits 或 transition 截断时，
  generic 可先返回 InvalidMatch，D/W 可先返回 CorruptFrame 或 TruncatedFrame。
- generic 每个字段推进 reader，随后修改 remaining/FSE；D/W 将这些状态保存在
  局部并在成功时发布，repcodes 则即时修改。较晚错误后的状态不能简单互换。
- generic 在 followed 时无条件保存 tables；D/W 由 caller 按 retain flag 保存，
  普通与 workspace caller 的 terminal/followed 条件又不同。
- 错误发生后重置 written 并回退 generic 不足以恢复 reader、repcodes 和已写输出。

原 generic 入口应继续作为参考，新的执行路径需要显式保留这些可见合同。
当前 dense32 capacity 试验不改变门槛；这 115 块原本就满足 16 KiB 容量。
[完整七行 dense32 筛选](../zstd-native-dense32-pilot-20261214/README.md)另行记录，
不属于本包的性能结果。

## 后续 proof 域

另一个独立的源码证明是：标准 OF 映射加入口三项 repcodes > 0，所有成功更新
都保持三项为正。OF0 只选择 0/1；OF1 的标准 base=1、extra=0/1 与 LLzero
只产生 raw1/2/3；raw3 必须保留 rep0==1 的 InvalidMatch；OF>=2 的直接 offset
位于 1..2^32-4。该证明可用于候选的 block admission，尚无 CG 或吞吐结果。

仅检查空 dictionary history 不足以证明标准表来源：public prepared dictionary
可携带非标准的 Repeat 表。首轮候选必须限定原始 0xA8 新解析模式，并让其他
模式或零入口 ring 委托同一个旧 D/W 入口。不能只看 resolve 后的 compressed
标签，也不能将旧 D/W fallback 改为 generic。这个 proof 不改变本包的路由预测。

## 重放与证据限制

[replay.py](replay.py)离线核验全部 314 条保存记录的几何、模式、split/capacity
条件、拒绝原因、输入身份和所有路由汇总；重新计算描述唯一性。
它不从缺失的 compressed payload 重新解析 Huffman/FSE，更不解码 sequence。
[fixture-identity.json](fixture-identity.json)来自已冻结 PMU capture，绑定两条 wire
的大小和 SHA。[negative-tests.json](negative-tests.json)记录九项路由、几何、
输入身份及未观察 hit 状态变异全部被拒绝。

```sh
cd docs/performance/decode/zstd-native-routing-census-20261214
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I replay.py --check summary.json
taskset -c 0 python3 -I replay.py --negative-tests --check negative-tests.json
```

`census.json.replay_python` 保留原纯 Python 元数据解析器。它需要原 wire 和
PMU metadata 路径，并由调用者把该字符串绑定到变量 source 后再执行；不能直接
把字符串保存成一个没有 source 变量的脚本运行。原 live 重放在 CPU 0 取得一致
结果，源 SHA 为 0b9b6bb4c4c23a50fad523b7a66ead8d0f4655a65e9619bf6d3d9691f3e66286。
原 JSON SHA 为 12c77424d89c525db2a6cb387faf7097a8ea78a9744f1ba251352cfd0ee44318。
离线重放只检查保存的元数据，不独立证明原解析器、wire consumption 或 decode。
