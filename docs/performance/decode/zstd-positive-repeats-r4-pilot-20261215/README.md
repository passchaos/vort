# Positive repeats R4：七行 diagnostic 完成，固定推进门槛失败

原 R4 pilot 的 `run.exit=0`、`state.phase=complete`、`terminal=true`，固定七行全部
取得资格。**Target geomean 为 0.9980237005721988x，control geomean 为
0.994573811522164x**。所有 controls ≥0.98，但 target ≥1.03 和两个 SAO ≥1.20
均失败。原 [aggregate.json](aggregate.json) 保持 `screen_can_advance=false`、
`adopted=false`，没有继续 timing 或 full144 campaign。

## 七行结果与原 tick qualification

| 原声明 workload | Candidate / baseline | Qualified CPU | Sibling busy |
| --- | ---: | ---: | ---: |
| SAO full L3 cold | 1.0042803799501223 | 11 | 0.878378% |
| SAO full L3 prepared | 0.9934324330820539 | 2 | 0.503145% |
| Dickens 1 MiB L3 prepared | 0.9905639527840899 | 11 | 0.973654% |
| Mozilla full L3 prepared | 1.0038933718829772 | 11 | 0.814560% |
| NCI 64 KiB L19 cold control | 0.9952302656239131 | 11 | 0.300300% |
| X-ray 64 KiB L3 prepared control | 0.9845054310372332 | 11 | 0.320513% |
| XML 64 KiB L19 cold control | 1.0040824296052244 | 11 | 0.333333% |

总计 **8 个窗口、384 个 raw children、7 个 qualified、1 个 SMT reject**。
唯一 reject 是 SAO prepared CPU 11：`0.9913564642551015x`，busy
`2.670807453416149%`；之后 CPU 2 的独立窗口 qualified。该原 reject、所有 raw
draws、命令/exit/log/summary 原样保留，没有选最快 ratio 或覆盖旧窗口。

每窗口八个 interleaved outer AB/BA round，每个 role/order 三个独立 child，
每行 48 个 child。每 child 两对 warmup、六对 measured pairs，合计
**768 warmup pairs / 2,304 measured pairs**。Winner 使用 combined Vort+reference
measured duration 最小值；所有三份 child draws 都保存。

原 `sibling_ticks_before`/`sibling_ticks_after` 八项 `/proc/stat` 字段完整保留。
Pure replay 重新计算 delta、busy/total 和 1% qualification，并重建固定重试顺序
`11,2,13,4,6`。Measure 与 dense32 的已验证 raw-eight-tick template 逐字节相同；
run 只调整 variant/source inputs 与 scope，原 template 本身单独存档。

| 预声明 gate | 实际结果 |
| --- | --- |
| 七个 diagnostic 行 qualified | 通过 |
| 四 targets geomean ≥1.03 | 失败：0.9980237005721988 |
| SAO cold/prepared 各 ≥1.20 | 失败：1.00428037995 / 0.99343243308 |
| 三 controls ≥0.98 | 通过，最低 X-ray 0.98450543104 |
| `screen_can_advance` | false |
| Full 144-row acceptance / leader / adoption | 未完成 / 无此结论 / false |

原 full acceptance 仍要求完整 144 行、至少 3% whole-matrix geomean、CI 排除
parity、预声明 SAO cliff 与每行 floor。七行完成没有替代这些要求。Row bootstrap
固定原 corpus/order，seed `0x20261214`、2,000 resamples，并条件于 selected child；
它不覆盖 corpus/child-selection 不确定性。

## 精确 R4 测量身份与 proof domain

- Baseline native revision：`8e9f46beab8d882ebae7aa49990653bcabe65f70`。
- Baseline probe：`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`。
- R4 clean base：`959be7de389f0d0507ef92d2cd6541c902f8b7f7`，production inputs 与 baseline 相等。
- R4 patch：`ad0f2bd2ed190cb80d490bfa722bc3d83e0c142d3524914d07a6defbd81f3519`，31,189 bytes。
- R4 actual install4 probe：`54b2efc2ca0c908a632a420e4674d5afb9d1666e05b8058748337621da1b43ca`。
- Full 3,316-file source fingerprint：`26c36a63fdcc477e50ac1bd6ef31cae68384370ea3225e9cce570368d0435498`。

私有 native D/W proof 仅在**原始 mode byte 0xa8、private standard mapper、三个
entry reps 全 >0** 的域中启用。False、Repeat 或任意 zero entry rep 继续走原 shared
路径；policy inline 到 caller，kernel runtime ABI 与 old Native 相同。
Known fake Prepared domain counterexample、原 admission/offset/error-order tests 与
三个源文件的 snapshots/patch/preimages 保存，不能把该 proof 扩展为任意人工
Prepared mapping 的性质。

R4 相对 R3 只修改 Wide OF0/positive-literal 分支：proof=true 直接读取 rep0，
proof=false 保留旧 checked helper。Pure replay 核对只有一个位置变化（另一个旧
helper site 保持），module/tests 与 R3 逐字节相同。没有改变原 hit counter、raw3
check、fields/copy/publication/order，Dense 与 R3 kernel/dispatcher scope 保持。

## R1–R4 stages 分别保存，旧 CG 不当动态结果

| Stage | Source patch SHA256 | 独立阶段事实 |
| --- | --- | --- |
| R1 | `d7f3cdd65b680eee1e91152f433143f1971e4fe0bfa558c86caba6ae51a81d6f` | 原 standard mapping positive proof；初次 sparse 漏 build.zig 未启动编译；同源修复后 14/14 + 11/11 |
| R2 | `269d044e05667839bc7c8327edda69e2e595c20eec7a40b174f1abd5a92db4c5` | 恰好四处 swap 强制 always-inline；root/tests 与 R1 相同；14/14 + 11/11 |
| R3 | `25091c7183e770f069c6ca887ae5f1374dc46a71dd0caaef7f13dfd860d9e3ab` | policy 移到 inline caller，kernel ABI 回到原 ordinary signature；module/tests 与 R2 相同；14/14 + 11/11 |
| R4 | `ad0f2bd2ed190cb80d490bfa722bc3d83e0c142d3524914d07a6defbd81f3519` | 单个 Wide rep0 proof shortcut；module/tests 与 R3 相同；14/14 + 11/11；只有本阶段做本包七行 timing |

R1 `attempt-1` 的 `no build.zig file found` 日志、退出、错误 sparse patterns 与
repair record 完整保存。Repair 的 before/after source hashes 相同，compiler
没有在该初次失败中运行。R3 `launch-attempt-1.json` 保存错误 wxw 临时路径、
exit 2、`no build started`、source unchanged；实际 R3 positive gates另有正确路径。

每个版本独立保存 origin、validated snapshots、registry、source patch/delta、
positive gate 命令/日志/exit、历史 CG 文本/JSON 和父 receipt。R1 原旧 install
binary identity、R2 install2、R3 install3 都保留且 before/after hashes 不变，
但没有把 R1–R3 static CG 或旧 validation 当成本包的 dynamic measurement。

R1 的 out-of-line swap 与 stack 风险是原 parent audit metadata；R2/R3 的
preliminary CG 真/假 body mapping 与 anon identities 仍有其原 limitation。
原文件按 scope 保留，不补造缺失的旧 asm，也不声称它们提供 full gate。

R4 CG 与 actual install4 SHA 绑定，四个 whole kernel 的静态 counts 为：

| 原 R4 symbol suffix / kind | Instructions | Conditional branches | Stack refs | Swap calls |
| --- | ---: | ---: | ---: | ---: |
| Dense `anon_55820` | 343 | 27 | 108 | 0 |
| Dense `anon_57662` | 500 | 44 | 127 | 0 |
| Wide `anon_57664` | 575 | 55 | 143 | 0 |
| Wide `anon_55841` | 675 | 69 | 151 | 0 |

这些是包括 admission/fallback 的原 static kernel scope；anon 编号不自动证明
semantic true/false pairing。零 swap calls、ABI/stack/static counts 不构成动态性能
收益。原 raw asm、source fingerprint、candidate metadata 全保存。

## Standalone replay 与原字节保持

[raw.tar.xz](raw.tar.xz) 包含 **615 个文件**，大小 **2,283,428 bytes**，SHA256：
`1b7ca5eb613e7df4451cb8da6426e5c32a2598cbb9083ce82ede5bc4203115c2`。
所有 R4 raw/interleaved draws、source/control/encoded metadata、ticks、源码阶段、
positive gates/失败编排/CG/template 都保持原 schema 和字节。ELF、cache、corpus
payload 不打包，身份保留。

[archive-index.json](archive-index.json) 逐文件记录 bytes/SHA。
[preservation.json](preservation.json) 核验 **611 个原输入**封包后不变；另外四个
文件是生成的三个 baseline preimages 与 empty baseline-equivalence diff。
[identities.json](identities.json) 保存 **3,430 个 source/bin/lib/fixture** 身份的
before/after hashes，全部一致；四个 exact helper 副本独立保存。

[replay.py](replay.py) 使用存档 exact validators 与 lexical metadata-path adapter。
它重算每个 child、least-delay/paired bootstrap、八项 ticks/SMT qualification、
固定七行 aggregate 与 gate，检查所有 R1–R4 source/positive stages。
**最终 pure replay terminal exit 0**，无需历史 binary/library/corpus/source tree。
[negative-tests.json](negative-tests.json) 的 **13 个既有 semantic mutations**全部
拒绝，包含 digest/缺 child、ticks/scalar、SMT 晋升、control 重分类、output/guard/
CPU/executable、winner/CI。没有扩展 negative framework。

Preliminary adapter 对“两处旧 helper 只改一处”的假设失败与原 exit/log/command
单独保存；修正后 final 通过另存，未混成 R4 source 或原 pilot 的失败。
全库、cross-platform、完整 144 行和 performance leadership 尚未证明完成。

```sh
cd docs/performance/decode/zstd-positive-repeats-r4-pilot-20261215
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I -B replay.py --check replay-result.json
taskset -c 0 python3 -I -B replay.py --negative-tests --check negative-tests.json
```

本轮所有 heavy work 固定 CPU 0，没有 build/timing/signals/source edits/commit/push；
原 root/raw、Medium 新树和其他 worker 的 source/docs 不动，R4 拒绝后未继续 timing。
