# Source default alignment：完整八行 direct A/B，未通过恢复门槛

这次 direct A/B 的八行与 **384 个 child** 全部完成，八个窗口 qualified，
**零 SMT 拒绝**，原 `direct.exit=0`、`queue.exit=0`。但预声明 primary
`wrapped-full/65536/zstd/osdb/full/19` 的 candidate/aligned 为
**0.9950397336147624x**，conditional CI 为
**[0.9884524502493858, 1.00151465304876]**，未达到 **1.02x 且 CI lower > 1**。
七个 non-regression 行全部通过 0.98 floor。

[aggregate.json](aggregate.json) 保留原结果：
`eligible_to_prepare_fresh_acceptance=false`、`adopted=false`、
`full_root_gate_completed=false`。这次 direct screen 被拒绝；没有启动 fresh
acceptance，也没有整体 Source 功能完成或 Zstd 性能领先结论。

## 固定的 direct gate 与 fresh product bar 分开

| Gate | 本次事实 |
| --- | --- |
| 八个预声明 direct 行完成 | 8/8，384 children |
| Primary candidate/aligned ≥ 1.02 | 未通过：0.9950397336147624 |
| Primary conditional CI lower > 1 | 未通过：0.9884524502493858 |
| 其余七行 ≥ 0.98 | 全部通过 |
| 准备 fresh acceptance 的资格 | false |
| Fresh fb7 48-target + 168-control campaign | 没有启动 |
| 全库/root gate | 未证明完成 |
| Adoption | false |

Direct 的 2% primary 恢复门槛仅用于判断是否值得准备新的接受 campaign。
它不替代产品默认的至少 3% whole-operation geomean、CI 排除 parity、明确控制行
及正确性/资源约束。若开展 fresh acceptance，必须使用新 root 和独立 baseline
`fb7f6fd34aada80b773736223c5fd9df906da08a640dc2f4cdb50e929e5ebf58`，固定
48 targets + 168 controls；本包没有把 direct 八行扩写为该完整矩阵。

八行联合 paired-log throughput center 为 `0.9999515717939795x`，对应 time-ratio
CI 为 `[0.9978910467364527, 1.0023310800540053]`。联合结果没有替代 primary gate。
区间固定原 corpus 与 outer order，并条件于选中的 child 地址布局；不涵盖 corpus
或 child-selection 不确定性。

## 八个行点估计

| 结构组 / 原 fixture | Candidate / aligned | Candidate retained bytes |
| --- | ---: | ---: |
| Resident history：OSDB full L19，primary | 0.9950397336147624 | 8,932,032 |
| Resident history：MR full L19 | 1.0088407886730800 | 8,932,032 |
| Resident history：Samba full L19 | 0.9939643137813167 | 8,932,032 |
| Resident history：SAO full L3 | 0.9979289981920872 | 2,640,576 |
| Ordinary staged：X-ray full L19 | 1.0002400721512357 | 8,669,888 |
| Ordinary staged：SAO full L3 | 0.9943635665685615 | 2,378,432 |
| Buffered history：MR full L19 | 1.0053084454718793 | 8,932,032 |
| Buffered history：SAO full L19 | 1.0040364143415108 | 7,795,368 |

所有行的 baseline/candidate retained schemas 与总字节数相同，每行的 callbacks
与 retained fields 在两个 role、三个 child draw 和八个 outer order 间逐字节
一致。完整字段、raw child RSS 与 CI 保存在 aggregate 和 raw records。

Primary 的 Vort throughput 为 aligned `994.8853721215395 MiB/s`、candidate
`989.9504756530404 MiB/s`。各自 co-timed libzstd 为
`1303.9103926634864 / 1313.4102402783653 MiB/s`，candidate/libzstd 为
`0.7537252606186695x`。两个 role 的 retained 为 8,932,032 bytes，history 为
8,650,752 bytes。Primary child peak RSS 为 aligned 56,440 KiB、candidate
56,320 KiB；RSS 包含 fixture、decoder/reference contexts 与完整 validation buffers，
不作为 decoder heap、allocation 或 compiled-stack 改善证据。

## 源码 epoch、patch 与较早 root 锚分别保留

实际 timing 只比较以下两个 Source probe：

| 身份 | Old aligned | New default alignment |
| --- | --- | --- |
| Clean source base | `7193fe94d6d587cf6091f2d736da702b445c4c7d` | 同一 clean base |
| Measured executable SHA256 | `442c22c9168ecd8d354f2d68fbc9fd1a334547f1b0b95b4bbba65e1eb30a6f3a` | `8eeeb3ddd7bc21905b240784df31334ad899831b6a38e221f28690115c1a05e6` |
| Measured dirty patch SHA256 | `82bbed0176d3c8bffd7e71482399f7f81d39395f1266a86131bc04acfafc21d7` | `7645b364db6f14cee671ee38a127131d32e97437c67186e2eeee87a0467feca0` |
| Complete 2,504-file source digest | `673cea5343060de8a84e5475452df6c8f27c884ca8ee2e8317645a9658091826` | `bc94a261623870a445fb19e9f42879fe9b8a9e30c81c8974d534d6868ace6b12` |

重建的 old measured epoch 在编辑前与 2,504 项 source registry 全部一致。
编辑只删除 `src/zstd/source/compressed_block/fused_wrap.zig` 声明中的十字节
` align(32)`；其他 2,503 项 hash 相同，函数正文不变。原声明、修改后源码、
single-variable proof、source registries 和两份 dirty patches 均存档。

从 old 到 new 的 `alignment-only.patch` 是另一个 501-byte 局部 diff，SHA256
为 `a57449f6ce31e9aafb6e02985202c9079ce97b0b86acca6237de6e8928dfdd0b`。
它与 12,284-byte candidate dirty patch 的 `7645b…` 身份分别保留。

较早大型 root 的引用锚为 commit
`b7e31df877e1fe5e33239e8b93bd3ef1c1ad6ab6`，其独立 patch metadata SHA256 是
`ccfc3d4812d77b5a549df0057ce3e07b75e63a1312a478dc90281389542ecf2f`。
这两个较早引用不是本次的 clean base、old measured patch 或 candidate patch；
它们不证明组合后的 fresh/full-root gate 已完成。

## Focused Source gate 与第三资格对象

本次 new alignment 的实际 focused receipts 是 **Source 101/101 ReleaseSafe tests**
与 **11/11 ReleaseFast public-probe build steps**，各自 exit 0。
Focused state 与 `candidate-build.json` 使用同一 new source digest/probe SHA。
这是单个新 alignment 的 focused 验证，不替代全库、全部 Source 功能、移植性
或大型 root gate。

Queue 另核验 compact dependency
`a7202419a624ca3981a3bba85aefca37902e4ced1f417ba9ea28c0d6911e2556` 的 source/bin
资格与已终止状态；它没有进入任何 timing role。原 queue 保持
`compact_success_inferred=false`、`compact_timing_stopped=true`、
`fresh_acceptance_started=false`。其 metadata/source registry、preflight-three、
live pidfd snapshot、queue 及 checkpoint 全部保留。

## Sampling、隔离与 CG

固定三条 lane：resident-history 四行、ordinary-staged 两行、buffered-history
两行。Group、history-extra-blocks、block-input 与 64 KiB pages 均保留原几何；
这些 benchmark 名称不改变 production dispatch。

每行八个 outer order（AB/BA 至 AB4/BA4），每 role/order 三个独立 child，
因此每行 48 个、合计 384 个 child。每 child 两对 warmup、六对 measured pairs，
合计 **768 warmup pairs、2,304 measured pairs**。每个 child 有原命令/exit、
stdout/stderr、RSS 和 owned-pidfd sidecars；选择最小 combined Vort+reference
measured duration。原 resident_matrix 验证完整输出、guards、每次 decode 的
count、input/encoded metadata、matched retained-workspace API 和参考库闭包。

Probe 是 Zig 0.16.0 ReleaseFast、`x86_64-linux-gnu`、`skylake+pku+sgx`、一个 codec
thread。Observer 固定 CPU 0，probe CPU 11、SMT sibling CPU 3。所有窗口保存
start/row/end 原始 tick vectors 与竞争进程快照；独立重放重建 qualification，
得到八个 qualified 窗口、零 reject。原 affinity sanity shim 暂时允许 `{0,11}`，
随后回到 observer 0；实际 probe 仍由 `taskset -c 11` 绑定。

原两组 fused-wrap 实例大小仍为 `3054 / 2543 bytes`，instructions 仍为
`707 / 597`。地址从 `0x135c7e0 / 0x135f120` 到
`0x135c7d0 / 0x135f110`，均移动 -16，mod32 从 0 到 16；整个 `.text` 从
795,705 到 795,689 bytes。CG 绑定各自完整 executable SHA，原 ELF/nm/objdump
命令、输出与 disassembly 均保存。匿名编号不是稳定语义配对；这些大小/定位
事实没有提供动态 latency、runtime stack、RSS 或性能因果证明。

## 归档、纯重放与原文件保持

[raw.tar.xz](raw.tar.xz) 有 **2,033 个文件**，包含全部八个窗口/384 children、
source/probe identities、原 framework/shims/plan、RSS/callback/retained records、
CG 与 queue/live pidfds、focused gates 和原 aggregate。ELF、library、corpus 与
cache payload 未打包；三个原 `exec-probe` symlink 的目标字符串单独保留，重放
不读取它们。压缩大小 **1,218,192 bytes**，SHA256：
`7a1c3577a9dce132a46c3533f24fea3012fa4463be26c5aee441e676ba3e631b`。

[archive-index.json](archive-index.json) 逐文件记录 bytes/SHA。
[preservation.json](preservation.json) 复核 2,033 个取证输入，原字节全部未变。
原 `SHA256SUMS` 与 `RAW-SHA256SUMS` 也逐项通过；它们作为原输入保留。

[replay.py](replay.py) 提取存档 exact producer 的 pure functions，并使用只读
in-memory BlobPath 与三-child adapter；不运行 producer main、capture、Source
probe、build、signal 或历史文件检查。它重算每个 child、pidfd/exit、least-delay
winner、footprint invariant、SMT 资格、row CI、原 aggregate 及 direct gate，
**最终取得 terminal exit 0**，无需历史路径、库或 source checkout。
最初 standalone adapter 缺少 `json` namespace 的开发期失败日志单独保留；
修正后重放通过，它不是原 Source benchmark 的失败。

```sh
cd docs/performance/decode/zstd-source-default-align-ab-20261214
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I -B replay.py --check replay-result.json
```

[pack.py](pack.py) 只封存原固定 root，拒绝覆盖已有 raw archive；取证后检查所有
原字节仍相同。本轮只执行 CPU 0 的封包、身份核对与离线重放，没有第三次 timing，
没有修改原 source/root/cache/data，没有编译、signals、commit 或 push。
