# Compact12 FIFO relocation metadata audit, 2026-12-17

本包只在 CPU0 读取四条冻结 wire、旧源码和已有 receipts，并新建本目录内的证据文件。没有运行 native codec、Zig、GDB、perf 或新计时，没有修改旧源码、脚本、wire 或 ELF。

结果是源码和格式元数据推导的逻辑工作量，不是测得的内存流量、CPU 周期、性能收益，不能用于归因全部降速。Compact12 原作用域因 foreign overlap 退出 1；complete=false、performance_claim_eligible=false、target_started=false，target GM/CI 均为 null，two_window_complete_rows=0。Dickens 0.9247330802570072 与 Mozilla 0.7784524765677623 各来自一个合格的第一遍控制窗口，不能称为完成回归。原摘要完整保存在 provenance/managed-execution-summary.json。

审计命令（本次真实运行，两个终态均 exit_code=0，stderr 为空，CPU affinity=[0]）：

```sh
taskset -c 0 /usr/bin/python3 -B /tmp/vort-zstd-cache-relocation-audit-20261217/audit.py
taskset -c 0 /usr/bin/python3 -B /tmp/vort-zstd-cache-relocation-audit-20261217/verify.py
```

audit.stdout.json 为完整原始 stdout，与 result.json 字节一致；audit-terminal.json 保存实际 argv、exit_code 和 stdout/stderr SHA。verification.stdout.json 与 verification-terminal.json 保存独立校验终态。verify.py 确认 NCI/Dickens/SAO 共 322 个旧 census 前缀的 count、mode、长度、SHA、端点和各通道描述长度/log 逐项一致，并重跑一次纯元数据程序，stdout 字节完全一致。Mozilla 是同一归档解析器补充的完整 census。

归档后可从包目录运行 taskset -c 0 /usr/bin/python3 -B ./audit.py 和 ./verify.py；代码按自身目录加载原样保存的解析器。四条 wire 仍从 inputs.json 中的原冻结绝对路径只读加载并验证 SHA；本包没有复制或再生成 wire。生产源码路径与 SHA 在 parameters.json 中，程序运行时再次只读验证。

原归档解析器和 census 的来源 SHA（精确副本，不执行旧 census driver）：

| 文件 | SHA256 |
|---|---|
| parser/wire_headers.py | d61801e268fc070229b12de8840670344239601dd162c19f967de5f931e5a00f |
| parser/verify_widths.py | db3db22d11e67f7c5cc702f10e0df6cba76f6f779304ca3de67f2fcf95c1cc0a |
| provenance/original-census-driver.py | 32e1ebb4c3be4dcdd2bf190bf514b5e1b45b2e1056cb129063df49acf9006a62 |
| provenance/original-census.json | 421157fad0a840c01761781ef803f17021dc67a56cd61dd65ac0ff3b5bddaa46 |
| audit.py | fd240c584a95a3d5babb35451ce10f03b448091000f64b8b38623371ba20781c |

原 parser archive SHA256: 6cca13998281f1d13aac3d39d7a0e3eb3d32fc140268e6845955873b1f4038b0；原 census 读取源码 revision: 4097044eb6a18bf54d2b8d6682c46c0c6e9e9e0a，src/zstd.zig SHA256: ad826734655182a44113b82651fc206dd5dc13a3ad6fa9f1a3584ddc56c09724。新 census 使用从冻结 Compact12 src/zstd.zig 提取的同类 base/extra 数组，来源完整 SHA 与提取 SHA 分开记录，生产 FSE builder 原样保存供边界核对。

四条冻结 wire 的实际 frameKind 与 SHA：

| Fixture | FCS | 当前 Compact12 frameKind | Wire SHA256 |
|---|---:|---|---|
| zstd/nci/1048576/19 | 1048576 | compact | 52ed7ac2f3989673dba5116890c7b13ee07a0eef93cb0cb005ddd24a16a80e6c |
| zstd/dickens/1048576/3 | 1048576 | compact | 63a08d72c5939521c35592fed3e28b1be9c93fd8a8d5769f1efe46960e3941e7 |
| zstd/mozilla/1048576/3 | 1048576 | compact | 7b9c06a9a419ed0171ad4e2876d4083ea8635c0ab910b02a5e7368282440599a |
| zstd/sao/full/3 | 7251944 | ordinary | ec78b8b8e9b0beb9c61083f508f10a193555e99fc77e87b137434892eb47d9f8 |

模型使用实际 Compact12 的 48 KiB 表池、1024 B 描述池、8 槽、FIFO、命中不刷新顺序、完整 raw prefix + sequence count key；同种 kind 的帧边界保留缓存。首次从空缓存开始重复同一 frame 161 次。三个 1 MiB child 的真实生命周期为 1 次 priming + 2×20 warmup + 6×20 recorded；已有 prepared-child receipt 验证这个计数。SAO full 的真实 manifest 是 1+2×1+6×1=9 次；表格对它也给出统一 161 次模型，但它始终走 ordinary，Compact 工作量全为零。没有把 SAO 的假想 compact 成本混入当前 305f。

| Fixture | Hits | Stores / evictions | Packed table B | Logical table relocation B | Logical description relocation B |
|---|---:|---:|---:|---:|---:|
| zstd/nci/1048576/19 | 960 | 6 / 0 | 41,472 | 0 | 0 |
| zstd/dickens/1048576/3 | 0 | 1,288 / 1,281 | 8,902,656 | 53,125,632 | 391,013 |
| zstd/mozilla/1048576/3 | 0 | 4,025 / 4,017 | 8,840,832 | 61,672,960 | 1,334,765 |
| zstd/sao/full/3 | 0 | 0 / 0 | 0 | 0 | 0 |

NCI 六个 fresh A8 描述各对应 6,912 B 表，总 41,472 B，能够驻留；后两个 AC 含 ML Repeat，保持普通 Repeat 解析。Dickens 八个 6,912 B 表总 55,296 B，只能同时保留七个，所以其周期性访问在当前 FIFO 中持续零命中。Mozilla 81 个总块中有 54 个正序列块（25 A8、16 mode20、13 mode00），全部非 Repeat 且 count>1；每帧 Choice.store 调用 54 次，其中 25 次成功入库，29 次早期拒绝。

result.json 的 blocks 包含每个实际块的 count、mode、各通道 fresh/resolved logs、描述 bytes/hex/SHA/端点与 compact table bytes。raw/RLE 块没有序列段时 count/mode 为 null；非 A8 的 compact_table_bytes=0。SAO 的 compact_eligible 表示单块元数据满足 compact store 形状，不能覆写整帧 ordinary 路由。逻辑 queries 是每个正序列块一个模型查找，不计 terminal/Huffman 借用快路的额外探测。

成功 store 的 eligibility 扫描与打包是两个完整单元遍历。对这些有效 parser 生成的符号，固定 base/extra 数组、accuracy log 范围及 fse_builder 的 next_state/state_bits 构造证明字段落在 Compact mask 内；本 Python 程序没有构造 FSE 表或执行 generic eligibility 循环。搬移 B 是 copyForwards 长度，不将读写翻倍，元数据项搬移单独记录，亦不计缓存行和栈访问。

Ring 的已有验证作为独立证据引用：同 FIFO、同 48 KiB + 1 KiB / 8 槽预算下，两个既有 ReleaseSafe 差分测试的 stderr 第 3 行完全一致：

```text
ring differential: stores=4096 evictions=4089 table_wraps=233 description_wraps=513 oracle_relocated_tables=70893792 oracle_relocated_descriptions=3141469 ring_relocated=0
```

这 4,096 次 store / 4,089 次 eviction、233 次表池 wrap、513 次描述池 wrap、oracle 70,893,792 B 表搬移与 3,141,469 B 描述搬移、ring_relocated=0，是既有差分测试计数；不是本静态模拟执行 Ring 得到的结果，也不是性能测量。两个实际 terminal 均 exit_code=0，stderr SHA 与 source-before/after 完全核对。

权威 Ring source digest: 55f8a8a303fcc26e601195fa6b5005fc7d5d2275d416b3a55a940bba346d9681；ring_decode_cache.zig SHA256: 190762b34c209b2170f8c4e3cb9c9da10a8f25ad22d1feae94c6fefc11d2bb05；ring_decode_cache_tests.zig SHA256: 136d6a75c8cf372e977ee73b8772facf18322bac17c0e742b59d5565b6eda0e0。

既有 release 构建 terminal 实际 exit_code=0，ELF SHA256 d78607bfd69bc27be25de86b883863a0b59415dd9a46c569c64d52bb2bc9a24e。既有 stack-256k terminal 实际 exit_code=0、5 个测试 status=0；这证明列明测试在 262,144 B Linux 栈限制下完成，不是最大栈深度测量。所有原路径、terminal、stderr 与 source pins 保存在 ring-receipts.json 和 ring/，本包没有重跑这些原命令。

建议只保留两个后续方向：

1. 在相同有界预算内，用当前解析已经得到的容量/复用信息控制准入，减少零命中周期中的扫描与打包；不能以八个槽代替字节容量判断，也不能加入未计入生命周期的预解析。
2. 使用同预算、同 FIFO 的环形池或减少压实次数，停止淘汰时搬移存活表数据；wrap、错误与资源边界仍需由实际 decoder 验证。

两项都必须保留 ordinary OOM fallback、既有 small 借用路径、Repeat 解析、count key、完整 prefix 与 bitstream offset 校验、错误/状态发布顺序及 workspace≤64 KiB。后续 Ringpublic 与计时作用域由父任务管理，本包不改变它们。

SHA256SUMS 覆盖本包所有证据文件，排除清单自身及生成清单后才创建的 checksum.stdout、checksum.stderr、checksum-terminal.json。摘要可直接从 summary.json 读取；原始全块证据在 result.json。
