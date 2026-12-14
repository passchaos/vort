# HUF X1 chunk scheduling: two CG stops, 2026-12-15

两个独立源码候选均**未采用、未计时**。固定SAO profile把HUF source context列为
约32%–34% native self periods，参考libzstd采用安全chunk预算；本轮保留原五符号
body验证两个有界控制形状。两版的正确性门均通过，但实际CG新增内层spill及
八符号控制压力增长，触发实现前声明的stop，不以整体分支下降替代该门。

## 源码与独立边界

原chunk每轮计算 K=min((ends[3]-pos3)/5,min四条独立byte_offset/7)，执行K个
完全相同的5symbol×4streams batch后重算。每code≤11bits、padding≤7，单reload
最多前移7bytes；7K≤各独立offset保障输入，5K≤最短第四输出保障所有写入。
本预算改变检查频率，没有扩大输入/output边界，未假设跨stream可共享输入。

End变体仅让K在计算chunk_end=pos3+5K后结束存活，以chunk_end-pos3≥5替代独立
batch倒计时。差值每批减少5，数学批次仍K；五body/reload/oldreference/tests/八分支
保持源码原字节。原与end使用两个sibling树、独立patch和binary，不覆盖彼此。

两版均x86_64选择新schedule，portable/其他native保持old；ABI、lookup编码、ctz、
refill、8symbol/tail/final marker、remainingBits publication、write顺序、partial
errors、in-place与资源契约保留。测试有逐bit oracle、width1..11、全部marker、
offset6/7/13/14/28、独立最短流、第四输出短段、K0/1/multiple、全部截断prefix/
bit mutation与完整backing/remainingBits比较。

## 实际验证与失败收据

原chunk经历两个测试编译错误（runtime comptime_int、optional error peer比较），
仅补usize类型和显式optional解包，断言/production未改变；最初source、两个
失败日志/exit/patch及修正source分别保存在original子范围。之后contracts15/15、
reservoir control12/12、real fixture13/13与probe11/11均terminal0。
End同样15/15、12/12、13/13与11/11全部terminal0；没有把初始编译失败放到end。

固定native f49基线：函数2919bytes/698instr/21cond/100stack refs/rsp0x38。
原chunk：2938/713/17/102/rsp0x40；end：2955/717/17/104/rsp0x40。三者无calls。
这些是完整静态函数，不是动态instructions/cycles或实际stack高水位。

| 精确循环范围 | f49基线 instr/cond/stack refs | 原chunk | End |
| --- | ---: | ---: | ---: |
| Five full loop | 180 / 5 / 14 | 167 / 1 / 12 | 167 / 1 / 12 |
| Eight control | 293 / 5 / 28 | 302 / 5 / 37 | 300 / 5 / 35 |

Source五body相同不代表机器控制相同。原chunk四个input检查确已移到outer，
inner只dec rdx，但每batch新增四output-base重载（2ca3/2cc1/2ce1/2cfe）。
旧base保存在r12/r15/rdx/r14。去掉旧guard/counter后的kernel stack refs11→12；
八控制新增lookup/literal spills，stack28→37。

End仍在2cc0/2cde/2cfe/2d1a重载四base。LLVM把控制lower为r10=5K-5，2cb0存
[rbp-0x30]，2e78重载并carry回跳；没有absolute end-limit memory compare，但
控制值仍spilled。八控制35refs仍比旧28多7。因此两版advance_to_timing=false，
不重采样或降低spill门槛。Half-open范围、完整与kernel-only计数、物理寄存器
角色、原asm/code、branch-normalized文本全部保存，由pure replay独立核对。

## 身份与接受限制

Base main b5e75bde4ed06a6c41cdf703db3983dbe4622525，生产inputs等于
8e9f46beab8d882ebae7aa49990653bcabe65f70。Native baseline probe
`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`。
原probe `4b809e8792851850398ef430fbcdc946f3d8fd2d937c7d822a22bbf03dcf52e0`；
end `26c3c926ab13890c6a8bfdc3de9340c790642f86b338f759c4a77e7ec5c4a6e6`。
Original root SHA56a557c0e7971b5cef54449fa965ef88279b913345e3b4a2acc8360d9d50cf85，
end8c9c7498cb6eb07c5e1c5aa68960a35680e7446f0d8a74d6b0eb00da5a90aa81。
Zig0.16 ReleaseFast x86_64-linux-gnu skylake+pku+sgx；nativeABI unchanged。

本轮没有timing/whole144/cross-platform/alloc/RSS/stack水位接受证据，不能从static
4个branch减少推导吞吐。Profile不同draw/corpus/DSO分母也不用于解释这些新binary。
完整Zstd业界最佳目标仍active；本有界chunk控制组结束，后续应重新评估X1主体
寄存器布局和symbol调度，而不是继续替换同一计数器。

[raw.tar.xz](raw.tar.xz)保存两版source/成功和失败验证/CG/asm/code/snapshots/identity，
不含ELF/cache/corpus；original/end范围明确隔离。[replay-result.json](replay-result.json)
纯重建静态facts/sourceproof/stop；负向变体不调用decoder/perf/build。
[verification.json](verification.json)记录最终与变基复验，[SHA256SUMS](SHA256SUMS)
绑定全部包文件。生产源码保持原状，原冻结source/binary/records均未修改。
