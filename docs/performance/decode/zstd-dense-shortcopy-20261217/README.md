# 原始 Dense Short12 中断证据归档

本包保存独立 Dense shortcopy pilot 的冻结输入、既有功能性回执和中断采样。原始 managed timing 已等待真实终态并退出 **1**：第31份 native raw 返回后，guard 发现两个外部进程，保留 raw 后停止。没有重启、补采或外部信号，运行模式为 `no-owned`。本轮只保存 docs 证据并复核已有字节，没有运行新的 native、codec 样本、Zig build、GDB 或 perf。

准确边界为31份 raw、30次已验证 native、139个 guard 快照和188个未变 pins。`zstd_nci_1048576_19_cold` 在 pass0/epoch0 的 CPU11、CPU2、CPU13 各有一个完整窗口；每窗包含 main/boundary/short 三角色各3份 raw 和一个 `window.json`，合计27份 raw、30个窗口文件。CPU4 仅保留 `main-0.json`、`boundary-0.json`、`short-0.json` 和 `boundary-1.json` 四份 partial raw，没有窗口或缺失 child 的替代记录。

三个完整窗口均未满足 SMT sibling busy≤1% 的资格条件，两 pass 的合格计数为 `[0, 0]`，**零行完成配对**。原先预声明范围为12行、2个 Target、10个 control、两个 pass 和独立 epoch；归档没有 `result.json`、完整矩阵、GM、CI 或采用结论。不能将这些中断窗口用于宣称性能门槛、行业领先或生产采用。

## 输入和功能性来源

原始根 `/tmp/vort-zstd-dense-shortcopy-pilot-20261216`、`/tmp/vort-zstd-dense-shortcopy-managed-20261217`、三个源工作树及 worker 路径只作为 manifest 中的惰性来源身份。原始 plan/public、manager/wrapper/guard、完整真实 argv、stdout/stderr、controller/supervisor 终态1、events、全部 guard、source before/after、immutable pins、恢复回执和原始 partial 字节均已保留。旧 `runner-review.json` 的 `timing_authorized=false` 保持原值；独立 managed supplement 与真实 terminal 保留随后授权事实。

| 身份 | 固定值 |
| --- | --- |
| Short plan SHA256 | `abd34142b38889cd48f5b3ffe1f8d51db5774e71823fc67da1be7a31d1566216` |
| Short public SHA256 | `1b449a8674d85f5f7d15bfab3c8de953f8dee23d868298a1d8b04a95eb8fca04` |
| Short ELF SHA256 | `f500a3b99c54e60266e46cfa283906dad82e949bdd6709fe15eb64ac1423212d` |
| Readonly main ELF SHA256 | `826521879408888ba24e5fca1d328d1d19299c886b2ae739fa9376694a4370b0` |
| Readonly boundary ELF SHA256 | `bd609fbc2d152d9c7ede07c40f447a61edd196d662650a4a30f637f25581f477` |
| Short source digest | `244e0f12117220a7217dce3c307f91176249921237f21d8969fd86abe5bb7718` |
| Six-file patch SHA256 | `af041f01cc6b4e4c5dfb18de1ef02e711ba6f98470b2efd477520ce349682e92` |
| Original source revision | `4097044eb6a18bf54d2b8d6682c46c0c6e9e9e0a` |
| Reference | default-asm libzstd1.6.0 |

main/boundary/short 完整 source inventories 分别为3319/3322/3326项，各18项 Vail 输入一并绑定。相对冻结 boundary 的六文件增量为 `src/zstd.zig` 与 `src/zstd/sequence/` 下的 `dense_prepared.zig`、`dense_shortcopy.zig`、`dense_shortcopy_boundary_tests.zig`、`dense_shortcopy_mature_tests.zig`、`dense_shortcopy_no_short.zig`；最终 overlay、完整 sourceMap、patch 和 worker build bindings 均保留。

原始 baseline-x86_64 与 skylake+pku+sgx ReleaseSafe gate 各有真实0终态、5/5 steps、18/18 tests；两份最终 discovery 各有准确18个名称、test ELF 和 raw stdio。原始唯一 skylake ReleaseFast build 的真实0终态、11/11 steps、source/Vail before-after 及三个 ELF 身份也已归档。以上为既有有限功能性证据，本轮未执行新的 `test check check-wasm`，不能把 Medium 的历史 gate 归到 Short。canonical 中原 full-gate 记录的 `null` 保持不变；coordinator 对原 Medium gate 的单独说明只保留为文字来源，不补写归档终态。

Short fresh public144 的真实0终态和报告完整保留；main144、boundary144 原 readonly 报告与各自 plan、native-frozen、public receipt/terminal/stdio 逐字节共享，共432份 public raw，所有 public durations 均为 ineligible。冻结 corpus 为72条 Zstd fixture记录、144个 task，对应108条原始 plain/wire 路径（36个 plain、72个 wire）；这些字节复用 canonical Medium 的内容寻址 blob，不复制 fixture。

## 内容寻址分发

delta 整包为 **8,302,776字节**，SHA256 **`c112fae3e5459fa99b42f58254dd08075e4c27d4ebc03a696e0cb1a0ced38210`**。仓库分发仅有 `raw.tar.xz.part000`，每卷上限64MiB。507个 indexed 成员加 index 自身共508个 regular tar 成员，manifest 包含756个 logical 文件、506个新增 blob（未压缩48,058,414字节）和3590个共享 blob。原 managed 根中的整包仅为历史 scratch，不属于仓库分发。

共享依赖为同级 `zstd-medium-adoption-20261216` 四分卷 canonical archive，整包222,566,528字节，SHA256 `c61cd6d8907e34e9625bd7d559e35fbe687472ec23e3e1bd27603f318341e386`。`archive.json` 固定其 metadata SHA 和每个共享 blob 的内部 member/bytes/SHA。`pilot-dependency.py` 流式校验所有 canonical 成员，只暂存所需 blob；不执行依赖中的 Python 或 native。最终复核已确认25,501个 indexed 成员和25,502个 regular tar 成员；临时 selected cache 在退出时自动删除。

## 纯离线复核

在本包目录、相邻 canonical Medium 包存在时运行：

```sh
taskset -c 0 /usr/bin/python3 -B verify-launch.py
```

`verify.py` 在全新 temporary 目录验证两个包的分卷、整包、内部 index、每个 local/shared/original blob、完整 source inventories、ELF、fixture/reference 和 immutable pins。`verify-payload.py` 只抽取冻结 Python 的指定函数 AST，要求原 Huf `window` 与 Short `window` AST 完全一致，以 `replay=True` 重算原三个完整窗口；四份 partial raw 独立执行原 report validator，30份 sealed 窗口文件逐字节核对。它还核对两份18/18 gate、11/11 build、public432、139 guards、31/30 counters 和真实 foreign-after-child abort；不调用采样、配对聚合、GM、CI 或 full gate。

payload 验证前安装 audit，限制项目/原 tmp 输入读取并拒绝 subprocess 和 signal 操作。source 原路径仅用于内容绑定，native 分支不执行。外部 `verify-launch.py` 只启动 CPU0 Python verifier 并等待真实终态；`verify-terminal.json` 保存实际 argv、verifier/stdout/stderr SHA、returncode 与 waited_terminal，`verify.exit` 为真实0。最终新目录验证已完成，stderr为空；原始复核输出为 `verify.stdout`，整理后的同一结果及提交文件清单为 `verification.json`。`SHA256SUMS` 覆盖所有分发文件并排除清单自身。

此包可用于来源审阅和中断证据重放。后续性能工作仍需要当前源码 rebase 后的新 epoch、fresh144 和完整 library gate，再完成原声明范围；本轮没有执行这些后续动作。
