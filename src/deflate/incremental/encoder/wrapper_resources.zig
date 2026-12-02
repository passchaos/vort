//! Raw and wrapped bytes use one stream owner. The marker only records that
//! the wrapper list has joined a real ledger; default untracked capacity must
//! still be adopted when a policy is enabled later.
const std = @import("std");
const budget = @import("resource_budget.zig");
const borrows = @import("step_borrows.zig");
const shared = @import("../../../io/requested_heap_budget.zig");
const identity = @import("../../../io/requested_heap_budget/identity.zig");

pub fn allocator(encoder: anytype) std.mem.Allocator {
    return encoder.raw.resources.allocator(encoder.allocator);
}

/// Inline so a default untracked step pays only its policy reads and the
/// caller record; the managed body stays an ordinary call.
pub inline fn begin(encoder: anytype, input: []const u8, output: []const u8) budget.Error!void {
    // Default untracked streams have nothing to admit, adopt or synchronize.
    // Only the raw owner records its caller, exactly as its own step does.
    if (defaultUntracked(encoder)) {
        encoder.raw.resources.base = encoder.raw.allocator;
        encoder.raw.resources.applied = .{};
        return;
    }
    const policy = try resolvedPolicy(encoder);
    return admitResolved(encoder, policy, input, output);
}

/// No lease, no cap or observer on either side, and no tracked raw allocator.
/// The four policy reads combine into one branch so a default drain adds as
/// few predictable branches as possible to the caller's loop.
pub inline fn defaultUntracked(encoder: anytype) bool {
    const raw = &encoder.raw;
    const no_policy = (raw.options.compression.max_total_working_memory == null) &
        (raw.options.compression.memory_profile == null) &
        (encoder.options.raw.compression.max_total_working_memory == null) &
        (encoder.options.raw.compression.memory_profile == null);
    return raw.resources.lease == null and no_policy and !shared.isTracked(raw.allocator);
}

fn admitResolved(encoder: anytype, policy: budget.Policy, input: []const u8, output: []const u8) budget.Error!void {
    try admit(encoder, policy, input, output);
    policy.writeCompression(&encoder.raw.options.compression);
    policy.writeCompression(&encoder.options.raw.compression);
}

pub inline fn resolvedPolicy(encoder: anytype) budget.Error!budget.Policy {
    return budget.Policy.resolve(
        budget.Policy.fromCompression(encoder.raw.options.compression),
        budget.Policy.fromCompression(encoder.options.raw.compression),
        encoder.raw.resources.applied,
    );
}

pub fn profileFor(encoder: anytype, policy: budget.Policy) ?*budget.MemoryProfile {
    const lease = encoder.raw.resources.leaseHandle();
    if (lease != null and lease.?.coordinator) return policy.profile;
    return policy.profile orelse borrows.inheritedProfile(allocator(encoder));
}

pub fn admit(encoder: anytype, policy: budget.Policy, input: []const u8, output: []const u8) budget.Error!void {
    try borrows.validateProfile(encoder, policy.profile, input, output);
    const lease = encoder.raw.resources.leaseHandle();
    if (lease == null or !lease.?.coordinator)
        try borrows.validateProfile(encoder, borrows.inheritedProfile(allocator(encoder)), input, output);
    const existing = if (lease == null and (policy.limit != null or policy.profile != null)) try budget.retained(&encoder.raw) else 0;
    const pending_allocator = if (encoder.resource_admitted) allocator(encoder) else encoder.allocator;
    _ = try encoder.raw.resources.beginAdopting(
        encoder.raw.allocator,
        policy,
        existing,
        pending_allocator,
        if (encoder.resource_admitted) 0 else encoder.pending.capacity,
    );
    encoder.resource_admitted = encoder.raw.resources.snapshot().available;
}

pub fn cloneAdmission(encoder: anytype, target: std.mem.Allocator, profile: ?*budget.MemoryProfile) budget.Error!void {
    try borrows.validateProfile(encoder, profile, "", "");
    try borrows.validateProfile(encoder, borrows.inheritedProfile(target), "", "");
    const source = allocator(encoder);
    const active = borrows.inheritedProfile(source) orelse encoder.raw.options.compression.memory_profile;
    if (profile != null and profile == active and
        (!shared.isTracked(target) or !identity.equal(source, target))) return error.InvalidBlockPlan;
}
