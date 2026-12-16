# Repeated fresh FSE key: valid Zstd compatibility repro

本包保存一个有效的 **1 MiB single-segment Zstd frame**，用于说明按 fresh-table occurrence 计费会保守拒绝一个实际只需单个 exact cache key 的 frame。它是兼容性复现与容量模型证据；后续 distinct-key 缓存规则属于新的源码实验。

The bundle preserves a valid 1 MiB Zstd frame with sixteen identical fresh FSE descriptions. It supports an exact-distinct-key budget experiment. All timing fields are **INELIGIBLE**; no performance gain or measured cache-hit claim is made.

## Result and scope

十六个 block 都使用冻结 `nci.65536.zstd.19.wire` 中同一份 3874 B compressed payload。新 frame 为标准 magic、descriptor `0xa0`、u32 FCS `1048576`，关闭 checksum；前十五块 last=0，最后一块 last=1。原 compressed payload 和 repcodes 完整保留。

原始 pinned libzstd **1.6.0** 的一次 `ZSTD_decompress` 返回 **1,048,576 B**。实际 plain 已包含在归档中；由于 history/repcodes 跨块保留，它与原 64 KiB plain 的十六次拼接不同。

唯一 admission **e319…** CLI 调用使用 CPU0、Zstd prepared、iterations1/rounds2/warmup0，每实现 prime1+recorded2。原始终态为 **exit 0**，完整输出、guards、输入不变性与大小检查通过。运行期间记录的 source3333、Vail18、ELF、参考库与 plain/wire 身份前后一致。

复用两份冻结 pure metadata parser，十六块均为 original `0xa8`、positive count **1342**，完整 self-delimiting descriptor 均为 **64 B**。实际 LL/OF/ML logs 为 **8/8/8**，一个 exact count+descriptor key 仅需 **4352 B** 表数据。每个前缀均通过 isolated、`00` suffix、`ff` suffix 的终点一致检查。

一个 distinct key 放得进 49152 B 表池、1024 B 描述池和八条 metadata。原 occurrence 模型会饱和为 **occurrences9/table49153/description1024**，发布 blocked。该模型不包含测得的 cache hits；原 CLI 没有报告这些 counters。原 report 也未提供 RNG seed 字段；本包保留固定 pair0/1 顺序和原 argv，未补造 seed。

## Portable evidence

`raw.tar.xz` 是单个小于64 MiB的独立归档，无共享包依赖。它含 **41 个 payload，加一个内部 index**：

- 原复现的37份 records，逐字保留原 SHA256SUMS 所列内容。
- 原 checksum list、stdout、真实 terminal 三份回执。
- 一份 supplemental 冻结 source-state JSON，用来验证 source digest、3333项 source map 和 Vail18。

归档包含原 plain64KiB、实际 reference plain1MiB、新 wire62041B、payload3874B、两个 pure parser、16块 metadata proof、原 CLI JSON/stdout/stderr/argv/terminal、完整 before/after identity maps 和六份选定 source 文件。历史绝对路径是来源标签，离线验证器不会打开它们。

| Identity | SHA256 |
|---|---|
| Synthetic wire | `955cd783f19d3c21caf6d98524f798e3d2f0dda63ceb2079b673c22d0da67c18` |
| Actual reference plain | `ec498b089753acbfbf549a594cf3ed006c705c010a864064ee0ccd5aa6bf6819` |
| Original 64 KiB wire | `05ecd96dfb0067880698eacef78176eae7ee1da9ccfb16ea0729c9fb584b71ec` |
| Admission ELF | `e3197446612a1fefaca8297e15f9a6a9f84c1b742a93fe5effe15f243c806d5c` |
| Source state | `7f298cc686e10053bfefbf168c7de98f87600687188aec459c52cba1a0ffd0f6` |

ELF 与 reference shared library 的完整字节未收录，只保存其原 SHA/大小/路径及 loader、source、运行回执。3333个 source 与 Vail18 是完整身份记录；实际 source 字节仅包含明确列出的六文件。本包不构成完整实现源码归档。

## Offline verification

```sh
sha256sum -c SHA256SUMS
python3 -B verify.py --package .
```

`verify.py` 校验所有 payload 字节和原37份 checksums，重组十六个 header 与原 payload，读取原/新 frame 的 FCS 与精确 endpoints，运行两份 pinned pure metadata reader，并核对 native-reference/CLI 原始回执、full-output/guards 声明、source3333/Vail18、e319、before/after、解码预算和全部 duration 的 INELIGIBLE 标签。审计 guard 拒绝历史路径读取及 subprocess/network/signal/ctypes 事件。

验证器只执行两份 pure metadata helper 的非 `__main__` 路径；不会执行归档内的 repro/capture/CLI 脚本，不启动 native decoder，也不重算任何性能结果。

The offline check validates exact archived bytes and the original successful decode receipts. It does **not** rerun a decoder or verify omitted binary/full-source bytes. The actual reference output is included and hashed, while its correctness remains backed by the recorded native run.

`verification.json`、`verify-terminal.json`、stdout/stderr 保存 fresh standalone 离线验证结果。归档、index、manifest 和工具均由 `SHA256SUMS` 覆盖。后续应在新的源码分支验证 exact-distinct-key admission，并单独建立匹配 lifecycle 的性能证据。
