# Deflate default repair a65：原 54 行失败 screen，2026-12-01

本包保存最终 Deflate-only 冻结候选 `a65b205ed9df26673fa3fad5ef9bed22db8623ed8981916dafa4ebbff114da69` 对原 d5 baseline 的 54 行、2 轮 screen。完整 108 pairs / 216 timed children 均正常退出，但 **22/54 行点值低于 0.98**，全行吞吐几何均值为 **0.9754539168309233**。最弱行为 `gzip-fixed-out1-structured`，点值 **0.664338037728285**。CI 保持 `null`；原点门槛明确拒绝，formal 未授权、performance 未接受，未声明 full 接受或速度领先。

这是两轮原始失败证据，便于查找、离线复算以及对照后续修复。没有筛掉弱行、混入旧样本、重试到通过、bootstrap 或修改估计。每行点值使用原两对 `baseline_ns/candidate_ns` 的几何均值；整体几何均值是 54 个行点值的几何均值。`verification-offline.json` 保存全部原 ns、两对 speedup、54 行点值及逐行拒绝状态；原 producer summary 和独立结果也按字节保留在 archive 中。

实验身份：CPU `Intel(R) Core(TM) i7-10700K CPU @ 3.80GHz`，子进程固定 CPU 2，codec 单线程，Zig 0.16.0、ReleaseFast、`x86_64-linux-gnu`、`skylake+pku+sgx`。Baseline 为 `d5d9d8aab3d91d34003e25d3e2c6a3fda6b51388` 的原 length-check ELF，候选为本 epoch 新建 ELF。两侧 probe/provenance 字节一致；构建 affinity 原样保留，baseline 为 1、candidate 为 6,7。三类 fixture 为 structured / opaque / empty，大小 4096 / 4096 / 0，涵盖 raw / zlib / gzip、fixed / best、输出 quantum 1 / 17 / 4096。输入 offer 以 1 / 17 / 4096 循环，保持 offered end 至消耗完并在 chunk 间 drain 到 need_input。

每 timed 子进程在 timer 外做一次完整 owning warm/free，再计时 100 次新建默认 `E.init(allocator)` 的完整 init/feed/finish/drain/deinit，以及 caller 输出收集 allocation/copy、owned wire mix/free。SHA/profile 不在 timer 内。另有完整 108 个 untimed preflight 子进程，保存 54 对 peer wire 全字节相等及 external decode pass / EOF / trailing=0 记录；记录中的 decoder runtime 为 1.2.11。这是兼容性记录，不是对 zlib 的性能比较。复算器不重新执行 decoder。

包内内容：

- `evidence.tar.gz`：原 protocol、原注册 protocol、bindings、d5/a65 source manifests、actual build receipt/stdout/stderr、SOURCE_READY、其对应 final-v1 actual gate receipt/command/log/source-before/source-after，以及完整 108 warm 和 216 timed 子进程的 JSON/wire/stdout/stderr。原 scoped releases、三个输入 plain fixture、probe/provenance source 和独立失败结果也保留。
- `candidate-source.tar.gz`：按字节复制既有 `final-deflate-only-source-v1.tar.gz`，包含 a65 source manifest 注册的全部 2262 个 src/build 文件；每个成员 SHA 与完整 manifest 校验。
- `package-manifest.json`：1339 个 artifact 的精确 original absolute path 到 package member 映射、字节数、SHA256，及 scope/拒绝状态。读者不会以 basename 推测原路径。
- `verify.py`、`contracts.py`、`package_data.py`：仅 Python 标准库的独立验证器，不 import producer 或任何 codec/build/timing 工具。
- `corruption_control.py`：纯内存中将第一对 candidate 的缓存 ns 加 1，并重绑传输 inventory SHA；原 child JSON 不变，必须在 `pair/raw ns mismatch` 语义检查处拒绝。不会修改包或原件。
- `SHA256SUMS`：覆盖包内所有其他文件，包括源码 archive、证据 archive、索引、校验器和结果报告。

在包目录运行：

```sh
taskset -c 6 python3 verify.py
taskset -c 6 python3 corruption_control.py
```

验证器从包内纯数据重新计算 108 pairs / 54 行。它检查全部 child 原 argv、source revision、输入 bytes/SHA、记录的 ELF SHA、target/options/schedule/timer、所有保存文件 SHA、warm peerwire 相等及 external decode 记录，并将 pair 缓存 ns 与原 child JSON 对照。`--root PATH` 可验证离线复制后的包，不需要原 `/tmp` 目录。不要把新输出报告重定向写进已校验包；这样会改变 `SHA256SUMS` 声明的文件集合。

原件仍在本机时，可额外运行：

```sh
taskset -c 6 python3 verify.py --originals
```

该选项将所有 copied artifact 与其固定原路径按 SHA/size 对照，并只读校验原 d5/a65 完整冻结 source trees 和两个 ELF 的实际 bytes，不执行它们。本次 capture 前后与最终 `--originals` 校验均通过，结果见 `verification-originals.json`；离线检查及损坏控制分别见 `verification-offline.json`、`corruption-control.json`。

离线证明范围必须保持明确：包内没有 baseline 的完整 source bytes，也没有两个 ELF 的二进制，不能离线证明这些缺失 bytes，或重建/执行并重新证明记录中的 ELF 身份。离线仅能证明 d5 manifest、build receipt、argv 与 child provenance 之间的记录一致性；a65 注册的 2262 个 source bytes 和三个输入 bytes 可由本包直接验证。原 preparation-closure JSON 被保留，但不包含完整 producer helper closure，不能声称离线重建或完整 helper closure 验证。compiler cache、可执行 bin/wasm 均未复制。

SOURCE_READY 原件中的 `accepted=true` 指 a65 冻结来源的功能 gate；其中 `warm108_passed=false` 是 preflight 前的原快照。本包保持该快照字节不变，依据后续全部 108 warm raw 与 external decode 记录核验 warm，不把这些字段改写成 formal/performance 接受。构建与功能 gate 原 receipt/log 的 original actual0 是保留的历史证据，不由本次只读复算重新签发。所有声明限于本次失败原 54 行 screen。
