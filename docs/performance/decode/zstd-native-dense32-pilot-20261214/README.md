# Native dense32：七行 diagnostic 完成，未通过推进门槛

本次 frozen dense32 candidate 的七行 pilot 完成，原 `run.exit=0`、
`state.phase=complete`、`terminal=true`。Target geomean 为
**1.008828352610056x（+0.882835%）**，control geomean 为
**0.9994410469248383x**。SAO full L3 cold/prepared 分别为
**1.0128349590839663x / 1.0133838316782247x**。

三个 controls 都通过 0.98 floor，但 target 1.03 与两个 SAO 1.20 门槛失败。
原 [aggregate.json](aggregate.json) 的 `screen_can_advance=false`、
`adopted=false` 精确保留。这是七行 diagnostic 的负结果，不是完整 144 行接受、
全库/移植性完成或业界领先结论。

## 原目标、控制与窗口全部保留

| 原声明 workload | Candidate / baseline | Qualified CPU | 保存的 sibling busy |
| --- | ---: | ---: | ---: |
| SAO full L3 cold | 1.0128349590839663 | 4 | 0.816327% |
| SAO full L3 prepared | 1.0133838316782247 | 2 | 0.502197% |
| Dickens 1 MiB L3 prepared | 1.0052973274697560 | 11 | 见 raw |
| Mozilla full L3 prepared | 1.0038340791151430 | 11 | 见 raw |
| NCI 64 KiB L19 cold control | 1.0036728486163802 | 11 | 见 raw |
| X-ray 64 KiB L3 prepared control | 0.9989304890673402 | 11 | 见 raw |
| XML 64 KiB L19 cold control | 0.9957357528781465 | 11 | 见 raw |

总计 **11 个原始窗口、528 个 raw children、七个 qualified、四个 SMT reject**。
SAO cold 的 CPU 11/2/13 窗口被拒，CPU 4 qualified；prepared 的 CPU 11 被拒、
CPU 2 qualified；其余五行都在 CPU 11 qualified。没有覆盖旧窗口或补造 samples。

| 原 SAO 窗口 | Candidate / baseline | 原 ticks 推导的 sibling busy | 资格 |
| --- | ---: | ---: | --- |
| Cold CPU 11 | 1.0087660025867073 | 3.629032% | 拒绝 |
| Cold CPU 2 | 1.0159042796818687 | 3.008021% | 拒绝 |
| Cold CPU 13 | 1.0174973169950539 | 2.086137% | 拒绝 |
| Cold CPU 4 | 1.0128349590839663 | 0.816327% | Qualified |
| Prepared CPU 11 | 1.0354700602773654 | 1.372427% | 拒绝 |
| Prepared CPU 2 | 1.0133838316782247 | 0.502197% | Qualified |

被拒 prepared 窗口的 1.03547 点没有晋升为结果。完整 paired durations、三个 child
draw、least-delay winner、conditional bootstrap 与原源码/脚本/命令/exit/log 均保留。
原 targets/controls、CPU 重试顺序 `11,2,13,4,6` 与门槛保持不变。

| 预声明推进条件 | 本次结果 |
| --- | --- |
| Target geomean ≥ 1.03 | 失败：1.008828352610056 |
| SAO cold/prepared 各 ≥ 1.20 | 失败：1.0128349591 / 1.0133838317 |
| 所有 controls ≥ 0.98 | 通过，最低 XML 0.9957357529 |
| `screen_can_advance` | false |
| Full 144-row acceptance | 没有执行 |

Full acceptance 仍要求完整 144 行、至少 3% whole-matrix geomean、CI 排除 parity、
预声明 SAO cliff 与控制行 floor。这些要求没有被七行 pilot 或 source-capacity
变化替代。原 per-row bootstrap 使用 seed `0x20261214`、2,000 resamples，条件于
原固定 corpus/选中的 child，不覆盖 corpus 或 child-selection 不确定性。

## Timing schema 与可重算的原始 SMT ticks

每个窗口有八个 interleaved outer AB/BA round，每个 role/round 三个独立 child：
每窗口 48 个，共 528 个。每个 child 两对 warmup 与六对 measured pairs，
合计 **1,056 warmup pairs、3,168 measured pairs**。Winner 是 combined measured
Vort+libzstd duration 最小的 child，未采用最快 ratio。

新 measure 只在原 `activity()` 返回值和 summary 中增加
`sibling_ticks_before`/`sibling_ticks_after` 的八项 `/proc/stat` 原字段。
重放去除这两项保存后，与 setup 中原 measure template 逐字节一致。它重新计算：

```text
delta = after - before
sibling_busy = (delta[user] + delta[nice] + delta[system]
                + delta[irq] + delta[softirq] + delta[steal]) / sum(delta[0:8])
```

所有 11 个保存的 scalar busy 与原 ticks 相等；资格阈值为 1%。新 run 只绑定
dense32 source inputs 与固定 advancement gate。原/新 run、原/新 measure SHA
和实际文本 diff 存档；模板只作为代码来源，不带入旧 variant 的数据或身份。

所有原 child JSON 验证 output counts、full output、64-byte guards、input unchanged、
reference version/loaded-library closure、ReleaseFast/CPU/one-thread provenance。
Window `.exit` 均为 0。Observer CPU 0 与采样核分开；没有新的 timing、thread
创建、signals 或 codec execution 由本次归档发起。

## 测量身份与 capacity-only source delta

Baseline native revision 为 `8e9f46beab8d882ebae7aa49990653bcabe65f70`，probe SHA256
为 `f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`。
Dense32 clean base 为 `e3675c84be80c47b160daaff8cefd9b56c00abd8`，其 src/tools/build
输入与 baseline 相等，空 diff/exit 0 单独保留。

- Measured source patch：`48b7e2e231e518bf71ff62346ccc9ceb95586549564312447f07ef0f13ae8b82`。
- Measured executable：`04f12721eb894e165df59ba82a2377e1e630d5cd01fd33942282fa08303665ae`。
- 完整 2,469-file source digest：`ce0774950b7977c71de55c7a820b32310af60321017af8ae222b355dbc4bfcc1`。
- Pinned libzstd 1.6.0：`ff67de9643e7cc0ce88265af3a6f4503c09ef107c094186980484751914ac9c8`。

源码仅增加 32 KiB dense literal-capacity constant 并修改四处 dense capacity
references；compact 16 KiB 与 wide 128 KiB 路径保持。两份 changed source snapshot
包含 production root 和 **65,372-byte untracked dense32 tests**，完整 registry、
dirty patch、freeze 和原设置均存档。

Source dense scratch 从 16,400 到 32,784 bytes，增加 **16 KiB**；这是声明容量，
不是实测 compiled stack、allocation、decoder peak RSS 或吞吐收益。
本次 native pilot 没有新增 RSS/stack/CG 测量，也不从容量变化推导性能因果。
Probe 使用 Zig 0.16.0 ReleaseFast、`x86_64-linux-gnu`、`skylake+pku+sgx`、一个
codec thread，在 i7-10700K 上比较 matched cold/prepared public APIs。

## 先前 corrected functionality/oracle scope 分开保存

本次 measured candidate 使用既有 revision 2：focused **14/14 ReleaseSafe tests**
与 **11/11 ReleaseFast probe-build steps**，各自 exit 0。它们不是本次重新执行的
测试，也不证明全库或移植性 gate。

Revision 1 的旧 golden `[16,256,128]` 导致 13/14 通过、exit 1。Revision 2 仅把
该 golden 改为 `[16,16,256]` 并补 oracle 注释；production source hash 不变。
原失败、测试 snapshot、两个 source patches、revision diff 和 freeze 均保留。

旧独立 C oracle 使用 pinned libzstd 1.6.0 的 `ZSTD_decompressDCtx` 后
`ctx->entropy.rep`，验证 16,385/32,768/32,769 literal fixtures 的 full output，
三条 final reps 都为 `[16,16,256]`。原 headers/decoder-source hashes、ABI 检查
（context 95,976 bytes、entropy rep offset 26,684）、编译/执行命令与 exit 0、
stdout/records 和 C source 全部保留。**本次没有重跑 oracle，也没有把这些先前
功能验证计入七行 throughput。** 它们还可与较早
[native-kernels-pilot 归档](../zstd-native-kernels-pilot-20261214/README.md) 交叉核对。

## Standalone replay、篡改检查与原输入保持

[raw.tar.xz](raw.tar.xz) 包含 **643 个文件**，压缩大小 **743,584 bytes**，SHA256：
`6595679e7410478a9310b885d6156cf0ea2abaff0b5639866ed9c98ba81ae080`。
其中保留所有新 raw windows/children、before/after ticks、原脚本/plan/validation/
日志/exit、source registry/patch/snapshots 与单独 prior oracle scope；ELF、cache、
corpus plain/wire 不打包，身份 hashes 保留。

[archive-index.json](archive-index.json) 逐文件记录 bytes/SHA。
[preservation.json](preservation.json) 确认 **640 个原输入**封包后未变；另外三个
文件是新生成的 baseline empty diff 与两份 producer text diffs。
[identities.json](identities.json) 保存 **2,605 个 source/bin/header/lib/fixture
身份文件**的 before/after hashes，全部相等。四个 exact helper 副本独立保存。

[replay.py](replay.py) 使用精确 native validators 与 lexical metadata-path adapter，
不需要历史 library、ELF、corpus 或 source tree。它遍历所有 child、重算
least-delay/paired bootstrap、原 tick qualification、scope/source bindings、
七行 aggregate 与失败 gate，**最终 terminal exit 0**。
[negative-tests.json](negative-tests.json) 的 **14 个负向变异**全部按预期原因被拒绝，
包括 tick/scalar 伪造、缺字段、SMT 晋升、旧错误 golden、output/guard/CPU/executable、
winner 与 CI 篡改。开发期 topology adapter 的初次失败与 preliminary 变异报告
单独保留；补齐后重新取得最终通过，未混成原 decoder 或 pilot 失败。

```sh
cd docs/performance/decode/zstd-native-dense32-pilot-20261214
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I -B replay.py --check replay-result.json
taskset -c 0 python3 -I -B replay.py --negative-tests --check negative-tests.json
```

[pack.py](pack.py) 从原固定 inputs 取证并拒绝覆盖已存在 raw archive。本轮所有
heavy work 固定 CPU 0，没有 source edits、build、timing、signals、commit 或 push；
其他 root/source/raw 与其他 worker 文件保持不动。
