# Dense-only logical copy joint census

本包只补真实逻辑覆盖，没有 short-copy、noalias、packed、cache 或 decoder condition/order 优化。新树从4097044复制冻结Dense4/e374/patch209e7。原Dense4、bd609 ELF、Medium/Huf/失败14计划及其HEAD均未改动。

默认生产 root 没有 observer。诊断 root 显式启用预分配 recorder；Dense native entry、每成功 resolved sequence、原literal/history/distance/rounded-capacity admission成功点、fallback及成功end仅累加整数。每symbol无alloc/formatting/thread；JSON只在完整decode和reference验证结束后生成。

| Wire | Dense blocks | Dense resolved | Admitted | Fallback | 17–32 eligible | 33–48 eligible | Eligible sequences | Eligible bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| NCI1MiB/L19 |8|22698|22612|86|3737|3339|7076 (31.17455%)|196618 (19.48691% matchbytes)|
| MR64KiB/L19 |1|5988|5495|493|69|3|72 (1.20240%)|1730 (2.88362%)|
| Dickens1MiB/L3 |7|107143|107075|68|1302|29|1331 (1.24227%)|26520 (3.03401%)|

以上 cold/prepared 的完整block与joint逐项相同。Dickens分母是7个实际Dense blocks，不能混成全wire122409sequences。Eligibility是真正Dense path∩length17–48∩distance>=16∩原admission，未误用copy8 offset8–15的旧census。

额外4×15 exactoffset1..15 counts/bytes已保存在每block/owner的resolved/admitted/fallback矩阵；原矩阵4×4按length<=16/17–32/33–48/>48与offset<16/=16/17–31/>=32划分。每cell次数/字节均有resolved=admitted+fallback守恒；小offset细分sum等于coarse<16列。Shape literal_len0/1∩OFadditional_bits0分别为NCI2215/3094、MR75/280、Dickens202/166；没有测邻接，不能推导pair机会。

三wire×cold/prepared共6conditions均actualterminal0。Prepared先实际prime并验证，再reset recorder，只capture一次decode。Cold只capture一次。两侧caller output严格为plain长度且64byte guards完整；full bytes/counts/input/hash/reference1.6defaultASM SHA和实际映射均验证。Reference APIs为cold ZSTD_decompress、prepared retainedDCtx decompressDCtx。完整argv/rawstdout/stderr/真实exits、source/Vail/fixture/ELF before-after相同。

最终ReleaseSafe窄filter Dense合约16/16 actual0，包含原Dense差分及独立synthetic/default-off计数；length16/17/32/33/48/49、offset1/2/4/8/15/16/17/31/32、capacity/history/literal门槛、reset/prime/overflow/orphan均覆盖。首版synthetic容量128漏1literal修正为129，原失败完整保留；首版CLI import越module path失败完整保留，改为独立sampling module后最终11/11 ReleaseFast build actual0。

诊断ELF为61297e299ddf1a23c382feb0b8dc6c0419acda0d48e9866e0c14ff56881275d8；source digest a7c35d98434243fef18591612cba531d6182a6dbdc326f2f8698bc700a42382e。原bd609 public144旁证只读复制；其ELF仍不变。

数据只支持下一轮将NCI1MiB/L19作为Dense-only ordered17–48 helper的主要测试对象，MR与Dickens作为低覆盖controls。没有性能上限、吞吐收益或采纳声明。原模型布局、callers、API和预算保持。

本目录的离线验证命令为 `python3 -B verify.py`。它验证原始归档的 71 个
payload 与独立校验索引（共 72 个 tar 成员），在临时目录调用原
`replay_census.py`，核对六个条件的逐 cell 守恒、cold/prepared 一致性和
保存的推导结果。验证不会执行 codec；原始 `capture/coverage-result.json`
和本目录的 `coverage-result.json` 保持同一结果。
