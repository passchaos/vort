//! Runtime x86 feature detection, read once per process and cached. The
//! comptime target features are consulted first so a `-mcpu` build that
//! already carries a feature never executes CPUID for it. A baseline build
//! reaches hardware the host has without a separate object when the
//! instruction itself is baseline (rep movsb); feature-gated instructions
//! still need a kernel object compiled with the feature.
const std = @import("std");
const builtin = @import("builtin");

const x86_64 = builtin.cpu.arch == .x86_64;

/// 0 unknown, 1 absent, 2 present.
const Feature = struct {
    leaf: u32,
    /// ECX for leaf 1, EBX for leaf 7.
    register: enum { ecx, ebx },
    bit: u5,
    state: std.atomic.Value(u8) = std.atomic.Value(u8).init(0),

    fn present(self: *Feature, comptime compiled_in: bool) bool {
        if (comptime !x86_64) return false;
        if (comptime compiled_in) return true;
        const cached = self.state.load(.acquire);
        if (cached != 0) return cached == 2;
        const value = self.read();
        self.state.store(if (value) 2 else 1, .release);
        return value;
    }

    fn read(self: *Feature) bool {
        // Leaf 7 only exists when the maximum leaf reports it; an older CPU
        // returns the maximum leaf in EAX and leaves the other registers
        // undefined, so the feature is absent rather than unknown.
        if (self.leaf >= 2 and maxLeaf() < self.leaf) return false;
        var eax: u32 = undefined;
        var ebx: u32 = undefined;
        var ecx: u32 = undefined;
        var edx: u32 = undefined;
        asm volatile ("cpuid"
            : [eax] "={eax}" (eax),
              [ebx] "={ebx}" (ebx),
              [ecx] "={ecx}" (ecx),
              [edx] "={edx}" (edx),
            : [leaf] "{eax}" (self.leaf),
              [subleaf] "{ecx}" (@as(u32, 0)),
        );
        const register_value = switch (self.register) {
            .ecx => ecx,
            .ebx => ebx,
        };
        return (register_value & (@as(u32, 1) << self.bit)) != 0;
    }
};

var max_leaf_state = std.atomic.Value(u32).init(0);

fn maxLeaf() u32 {
    const cached = max_leaf_state.load(.acquire);
    if (cached != 0) return cached;
    var eax: u32 = undefined;
    var ebx: u32 = undefined;
    var ecx: u32 = undefined;
    var edx: u32 = undefined;
    asm volatile ("cpuid"
        : [eax] "={eax}" (eax),
          [ebx] "={ebx}" (ebx),
          [ecx] "={ecx}" (ecx),
          [edx] "={edx}" (edx),
        : [leaf] "{eax}" (@as(u32, 0)),
          [subleaf] "{ecx}" (@as(u32, 0)),
    );
    max_leaf_state.store(eax, .release);
    return eax;
}

fn compiled(feature: std.Target.x86.Feature) bool {
    return x86_64 and std.Target.x86.featureSetHas(builtin.cpu.features, feature);
}

/// Leaf 1 ECX bit 1: PCLMULQDQ.
const pclmul_compiled = compiled(.pclmul);
var pclmul_feature = Feature{ .leaf = 1, .register = .ecx, .bit = 1 };
/// Leaf 1 ECX bit 20: SSE4.2.
const sse42_compiled = compiled(.sse4_2);
var sse42_feature = Feature{ .leaf = 1, .register = .ecx, .bit = 20 };
/// Leaf 7 EBX bit 9: enhanced REP MOVSB/STOSB.
const ermsb_compiled = compiled(.ermsb);
var ermsb_feature = Feature{ .leaf = 7, .register = .ebx, .bit = 9 };

pub fn pclmul() bool {
    return pclmul_feature.present(pclmul_compiled);
}

pub fn sse42() bool {
    return sse42_feature.present(sse42_compiled);
}

pub fn ermsb() bool {
    return ermsb_feature.present(ermsb_compiled);
}

test "x86 feature probes resolve to a stable answer" {
    if (comptime !x86_64) return;
    // Every probe gives the same answer on repeated calls.
    try std.testing.expectEqual(ermsb(), ermsb());
    try std.testing.expectEqual(pclmul(), pclmul());
    try std.testing.expectEqual(sse42(), sse42());
    // A feature compiled into the target answers from comptime and never
    // touches the cache; one that is not compiled in resolves exactly once
    // and leaves the resolved state behind.
    if (!ermsb_compiled) try std.testing.expect(ermsb_feature.state.load(.acquire) != 0);
    if (!pclmul_compiled) try std.testing.expect(pclmul_feature.state.load(.acquire) != 0);
    if (!sse42_compiled) try std.testing.expect(sse42_feature.state.load(.acquire) != 0);
    // A CPU that reports leaf 7 at all reports a maximum leaf of at least 7.
    if (maxLeaf() >= 7) try std.testing.expect(max_leaf_state.load(.acquire) >= 7);
}
