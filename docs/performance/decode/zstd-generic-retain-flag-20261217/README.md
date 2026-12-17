# Zstd Generic sequence-table retention flag

This package preserves complete functional evidence for the Generic Huffman sequence executor's table-retention guard. The production function adds exactly one nested condition before publishing previous sequence tables; continuation handling and repeated offsets retain their original bytes.

本包记录 Generic executor 按 `frame_state.retain_sequence_tables` 决定是否发布 previous tables 的功能变化。它包含完整 source3339、Vail18、实际验证镜像、native/WASI/RF 原回执与新 public156；没有性能收益或采用结论。

## Source and identity

构建来源为 worker HEAD `5fef87336199866cb6ec7b02df7b72787ba3f9a6`。custom build manifest 的 digest 为 `6fd8b654e688459639d51fe7bf4dd2dc5c69dcffde2878a82ccb5952228bbcc5`；包含 root/index/staged/unstaged 的 full Git source-state digest 为 `d479208a8a1c7cfffbb746fd378c99365f149d938f68254447a09c130ce572d0`。

两个 provenance schema 逐字保留，各自 digest 独立核对；验证器证明其 sha2563339、Vail18 与 base/revision 对应相同源码字节。父线程报告的本地 checkpoint `4724a92` 尚未发布，作为来源说明保存；不会替换原 worker HEAD 或原 source-state。

归档收录全部3339个 build source 文件（51,730,452 B）、Vail18，另含 selected Census `src/zstd.zig` 对照。原 Generic body SHA 为 `cd5fa0f692892448741954bd110d28bf1ee588d9b817d637e073fe1182695f8c`，新 body SHA 为 `0c8f9ccae31a62685c0bcf647decf31c78ecc58b5fa19d009e01481fb744c329`。移除真实 one-line nested guard 后，新 body 与原 body/Census 对照逐字相同。

## Functional results

- x86_64 baseline 与 Skylake ReleaseSafe：各 **22/22、actual exit0**，六个具名 root tests 与16个匿名 tests 的实际 name blob、来源行与两组 ELF bytes 均保留。
- WASI：**22/22、0 skip、actual exit0**，WASM、compiled names、22个 runtime statuses、原 Node/WASI 回执及 source/external 前后身份全部保留。
- 唯一 ReleaseFast：**11/11、actual exit0**；RF image 为 **10,276,592 B**，SHA `72ece7f42e484ae4918b617cea1afff59bc546aa94efa601beeb0c2baec9a07a`。
- 新 public：**normal144 + short6 + repeated6 =156**，三个原 supervisor terminal 及 post reconciliation 均 actual0。全部按真实单一 `vort.decode-compare.v1` 验证，不虚报第二 native report schema。

public 原 argv、stdout/stderr、full-output/guards/input/count 声明、libzstd1.6.0、CPU0 与实际 image SHA 均被离线核对。normal 与 diagnostic 使用 iterations1/rounds2/warmup0；prepared 自带 prime1、cold 无 prime。short 使用 rounds6，prepared 总计7次；diagnostic cold2/prepared3。没有额外 priming 或原 scope 重放。

诊断用62041 B wire 与实际 reference plain1MiB 完整收录，SHA 分别为 `955cd783f19d3c21caf6d98524f798e3d2f0dda63ceb2079b673c22d0da67c18` 和 `ec498b089753acbfbf549a594cf3ed006c705c010a864064ee0ccd5aa6bf6819`。Main/Census/Generic 三角色对应的实际 RF images 也收录。

完整108 public fixture 集合及系统/reference shared libraries 保存 SHA/路径/loader 与原运行回执，未完整收录其字节。离线验证不会打开历史路径或重新运行 decoder；对未收录 bytes 的兼容性结论以原 actual0 回执为依据。

## Independent ended timing supplement

`timing-supplement.tar.gz` 是 Ring owner 已完成的 **13,802,402 B** 原 gzip 归档，只复制字节，未重新压缩。SHA 为 `eaa35579973ee91ef0bba4b28e6859712a91c83635ceff7cbd9cc48f20389dde`。它独立于 `raw.tar.xz` 功能包。

原 timing scope 真实 **exit1** 且永久结束：399 raw，398 last verified，44完整 windows/396 children，加partial3；4 qualified，0 aggregate rows，diagnostic2 未启动，无 second pass。GM、CI 与 control floor 保持 null，acceptance 不可计算。原首次 post actual1 与后来 metadata-only post actual0 分别保留，后者没有重放 window/child。

supplement 保存9881个成员，source/266 pins、owned3 processes/37 threads 与恢复回执。owned/affinity checkpoints 各3552，pure context1776；foreign2595752的退出未观察，没有等待或发送 foreign signal。本包只对归档逐成员流式 hash，并核对原 summary/terminal；不重放选样，不计算新的 GM/CI。

## Portable verification

```sh
sha256sum -c SHA256SUMS
python3 -B verify.py --package .
python3 -B verify_timing_supplement.py --package .
```

`raw.tar.xz` 单 part 为19,906,728 B，包含3662个 payload与内部 index。`manifest.json` 覆盖完整源码、Vail、镜像及所有 worker/public/post records。原 source、terminal、argv、stdio 与 checkpoints 都保留其自身状态和路径；历史绝对路径只作为标签。

`verification.json` 与 `verify-terminal.json` 保存最终 fresh standalone 功能验证；`timing-verification.json` 与 `timing-verify-terminal.json` 保存独立 supplement 的 fresh 流式验证。验证器不执行归档脚本或镜像，不调用 native/reference decoder，不发送信号，也不访问旧 live scopes。

All original functionality durations remain **INELIGIBLE**. The timing supplement remains incomplete and permanently ended. Full Generic gate is pending in this captured evidence; no adoption, performance gain, or leadership is proven. A later full-gate result must be recorded separately without rewriting these original receipts.

下一步由父线程审查本包与独立 supplement、核验后续 full gate，再决定源码与文档提交；继续优化需新的当前源码功能/性能证据。
