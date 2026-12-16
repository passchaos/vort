# 原始 Compact cache12 中断证据归档

本包保留独立 LargeCompactCache pilot 的原始冻结输入、功能性回执和中断采样；没有运行新的 codec 样本、native、Zig build、GDB 或 perf。原始 timing 外层确实等待终态并退出 **1**：第65份 native raw 返回后，guard发现外部 Zig活动，保留该 raw并停止，未重启、未补采、未发任何信号。原始 `runner-review.json` 的 `timing_authorized=false` 属于先前静态评审记录；随后独立 managed `authorization.json` 与真实 argv/终态保留授权事实，归档不改写旧记录。

精确边界是65份 raw、64次已验证 native、173个guard快照、212个未变pins。10个完整窗口各有6份raw和1份 `window.json`，合计70个文件；另1个窗口只有5份raw，没有 `window.json`。4个完整窗口通过第一pass的SMT busy≤1%条件，**零行完成两窗口配对**。唯一Target `zstd_nci_1048576_19_prepared` 尚未开始，Target GM/CI95为null，没有官方 `result.json`，不能据此宣称门槛通过、行业领先、生产采用或新fullgate通过。

| 原始完整窗口（全部pass0/epoch0） | CPU | ratio current/combined | sibling busy | qualifies |
| --- | ---: | ---: | ---: | --- |
| zstd_dickens_1048576_3_cold | 11 | 0.9857038731577262 | 0.012605042016806723 | false |
| zstd_dickens_1048576_3_cold | 13 | 1.0081449710222228 | 0.029850746268656716 | false |
| zstd_dickens_1048576_3_cold | 2 | 0.9895998277912277 | 0.04602510460251046 | false |
| zstd_dickens_1048576_3_cold | 4 | 0.9937612916842499 | 0.012711864406779662 | false |
| zstd_dickens_1048576_3_cold | 6 | 0.99603970934333 | 0.064 | false |
| zstd_dickens_1048576_3_prepared | 11 | 0.9247330802570072 | 0.008264462809917356 | true |
| zstd_mozilla_1048576_3_prepared | 11 | 0.7784524765677623 | 0.008620689655172414 | true |
| zstd_nci_65536_19_cold | 11 | 0.9964020608683329 | 0.031746031746031744 | false |
| zstd_nci_65536_19_cold | 2 | 0.9986266407888984 | 0 | true |
| zstd_nci_65536_19_prepared | 11 | 0.9960691825910346 | 0 | true |

这些是保留的单窗口观察值，不是两pass aggregate或target统计。部分窗口为 `zstd_nci_1048576_19_cold/0/0/11`，仅有 `current-{0,1,2}.json` 与 `combined-{0,1}.json`；缺失的combined-2和window没有被生成。第65份raw本身有真实returncode0和完整输出校验，但其guard资格未通过，仍计入“65尝试、64已验证”的原始边界。

## 输入和功能性来源

原始根 `/tmp/vort-zstd-compact-cache-pilot-20261216`、`/tmp/vort-zstd-compact-cache-managed-20261216` 以及源工作树路径在manifest中作为惰性身份元数据；离线验证不会打开这些路径。完整managed argv、stdout/stderr、controller/supervisor真实终态1、两个events、所有guard快照、source before/after、immutable pins、supplement和恢复回执均逐字节保留。已有managed压缩包不重复嵌套；其未压缩记录和evidence manifest被内容寻址归档。

| 身份 | 固定值 |
| --- | --- |
| Compact plan SHA256 | `4b28b42e87626bd63c0795c2955871958c219066d593f4413811c10ece48fa47` |
| Compact public SHA256 | `b068cfb4b1ffc82043a5fe9151085be3290956b1d2fa0ebdb77eaff12e2d61df` |
| Candidate ELF SHA256 | `305f01ecb5357beaa638e6415368fce9effaf6c6e91e27ff984074d75662eeb7` |
| Readonly baseline ELF SHA256 | `826521879408888ba24e5fca1d328d1d19299c886b2ae739fa9376694a4370b0` |
| Candidate source digest | `e1fbdc00e32c7dbdac3506955366bd966002f73c268afa9d79794df600c43a85` |
| Original source revision | `4097044eb6a18bf54d2b8d6682c46c0c6e9e9e0a` |
| Reference | default-asm libzstd1.6.0; `8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b` |

当前baseline/Compact完整inventory分别3319/3325项，Vail各18项，允许的七文件差异和最终source snapshots完整保留。候选不混入Dense、shortcopy或HUF overlay。原始worker的baseline-x86_64与skylake ReleaseSafe gate各真实退出0，discovery各22个名称、8个新contract；测试ELF、准确名称、source before/after、argv及raw stdout/stderr全部归档。原始唯一ReleaseFast build的实际0回执和ELF也保留。这些是历史有限功能性证据，不能替代新fullgate。

Compact public fresh candidate144项实际退出0，baseline144项仅重放原始readonly回执；public durations全部ineligible。Compact与canonical Medium各使用72个Zstd fixture记录/144 task，对应**108个原始plain/wire路径（36个plain、72个wire）**；所有108条路径的内容均从canonical共享，离线provider核查全部canonical成员和源/fixture/reference绑定。记录数和路径数在验证结果中分别标明。

## 内容寻址分发

新增delta压缩整包为7,206,852字节，SHA256 `f03375f2fc6b088cd3342fba0bb6ddc626099b9aca9b5fd5af2ae219104e8801`。分发只有 `raw.tar.xz.part000`，每卷上限64MiB；整包只位于scratch `/tmp/vort-compact-delta-f03375f2fc6b.tar.xz`，不属于仓库分发。内部artifact index包含499项，加上index自身共500个regular tar成员；manifest保留710个logical文件、498个新增blob（未压缩43,666,383字节）和3596个共享blob。源文件、fixture和reference不会复制到新增blob，若canonical已提供同SHA内容则引用它。

共享依赖是同级 `zstd-medium-adoption-20261216` 的四分卷canonical archive，整包SHA256固定 `c61cd6d8907e34e9625bd7d559e35fbe687472ec23e3e1bd27603f318341e386`，bytes=222,566,528。`archive.json` 同时固定依赖metadata/index SHA和每个所需shared blob的内部member/bytes/SHA。`pilot-dependency.py` 逐字节沿用成熟Dense归档的provider：流式验证所有canonical压缩分卷、内部index和25,501个indexed成员，只暂存需要的blob；不会导入或执行依赖包中的Python/native。所有验证临时展开内容在终态后自动删除，不保留可重建的大cache。

## 纯离线复核

```sh
taskset -c 0 /usr/bin/python3 -B verify-launch.py verify
```

运行地点为本包目录；相邻canonical Medium包必须存在。`verify.py` 每次创建全新temporary目录，先安装audit，拒绝live项目、原tmp根、`/proc`、`/sys`读取，以及native/subprocess、exec/fork、网络和任何signal调用。它核对Compact分卷、整包、tar-index、manifest、每个local/shared/original blob、源inventory、ELF、reference、fixture及212 pins。随后只抽取冻结Python中的指定函数AST，确认Compact与original的 `run_window`/`ci` AST相同，以 `replay=True` 调用原 `run_window` 重算全部10个完整窗口，比较保存的before/after、选中child、ratio、busy、qualifies和ordering；5份partial raw独立执行原 `verified_child`/完整report validator，没有创造缺失窗口。所有native分支被禁用，完整source原路径仅用于绑定哈希。

外部 `verify-launch.py` 只启动CPU0 Python verifier并真实等待终态，将argv、stdout/stderr SHA、script/recorder SHA、实际退出码和零native/零sample/零signal范围写到 `verify-terminal.json` 与 `verify.exit`。`pack-terminal.json` 同样记录本轮Python打包的实际退出0。最终复核结果在 `verification.json`，raw输出在 `verify.stdout`/`verify.stderr`；`SHA256SUMS`覆盖本包所有分发文件，排除其自身。

原始设计的后续前提仍是独立新epoch，在当前源码rebase后重新fresh144和完整 `test check check-wasm`，再取得完整原采样范围结果。本轮仅完成docs证据保存，不执行这些后续动作。

## 独立逻辑量补充

`supplement/compact-logical-relocation/` 原样保留独立审计的37个checksum-listed文件和清单自身，共38文件；结果SHA256为 `e7b0200d5cac14634cd29b5a335d3de733d98ed6b2eebef3ac8e51caab717308`，原SHA清单为 `3163398a8b94c440c90eb7619e57cac000b164ac3d4addd7a89464849c98b715`。补充目录没有加入或重封原timing delta/canonical Medium。

该审计按固定预算模拟重复同一帧161次，只报告元数据和源码推导的逻辑query、store、eviction、pool relocation字节数；SAO实际prepared生命周期为9次且走ordinary。它没有测量真实内存流量、CPU周期、吞吐或时延，不能把逻辑搬移量解释为原单窗口ratio的完整归因。独立Ring差分/ReleaseSafe/256KiB栈回执是既有功能性证据，未重跑，不表示性能收益。

补充内原 `audit.py`/`verify.py` 的历史命令按原路径验证live只读输入。统一包校验通过 `verify-supplement.py` 使用已有archived source/wire blob映射读取原路径，只抽取原模型函数AST重算并要求result/stdout逐字节相同，再执行原verifier在subprocess前的纯验证段，核对322个census前缀和4个Ring终态（含2个差分回执）。原模型和原文件未改写；新复核没有live输入读取、native或Python subprocess。统一 `verify-terminal.json` 的实际终态同时覆盖此补充。

本包最终CPU0双包及逻辑supplement复核的实际终态为0，stderr为空；canonical共25,501个indexed成员/25,502个tar成员全部验证，10个原完整窗口和5份partial raw均复核。logical supplement的37个原checksum、322个旧census前缀、4个Ring终态/2个差分回执及原模型逐字节重放通过。临时cache已删除。两个早期verifier schema诊断单独保留于 `verify-attempt*`，不属于codec或timing采样。
