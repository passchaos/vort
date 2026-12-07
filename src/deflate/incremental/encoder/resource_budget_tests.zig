const std = @import("std");
const budget = @import("resource_budget.zig");
const shared = @import("../../../io/requested_heap_budget.zig");
const a = std.testing.allocator;

const Counting = struct {
    backing: std.mem.Allocator = a,
    calls: usize = 0,
    live: usize = 0,
    fn allocator(self: *Counting) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &vtable };
    }
    const vtable: std.mem.Allocator.VTable = .{ .alloc = alloc, .resize = resize, .remap = remap, .free = free };
    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        self.calls += 1;
        const memory = self.backing.rawAlloc(len, alignment, ra) orelse return null;
        self.live += len;
        return memory;
    }
    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }
    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }
    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        self.backing.rawFree(memory, alignment, ra);
        self.live -= memory.len;
    }
};

test "resource budget policy resolves one changed tuple and explicit null clearing" {
    var first: budget.MemoryProfile = .{};
    var second: budget.MemoryProfile = .{};
    const old: budget.Policy = .{ .limit = 10, .profile = &first };
    const raw_new: budget.Policy = .{ .limit = 20, .profile = &first };
    const wrapper_new: budget.Policy = .{ .limit = 10, .profile = &second };
    try std.testing.expect((try budget.Policy.resolve(old, old, old)).eql(old));
    try std.testing.expect((try budget.Policy.resolve(raw_new, old, old)).eql(raw_new));
    try std.testing.expect((try budget.Policy.resolve(old, wrapper_new, old)).eql(wrapper_new));
    try std.testing.expect((try budget.Policy.resolve(raw_new, raw_new, old)).eql(raw_new));
    try std.testing.expectError(error.InvalidBlockPlan, budget.Policy.resolve(raw_new, wrapper_new, old));
    const cleared: budget.Policy = .{};
    try std.testing.expect((try budget.Policy.resolve(cleared, old, old)).eql(cleared));
    try std.testing.expect((try budget.Policy.resolve(old, cleared, old)).eql(cleared));
    try std.testing.expect((try budget.Policy.resolve(cleared, cleared, old)).eql(cleared));
    var compression = struct {
        max_total_working_memory: ?usize,
        memory_profile: ?*budget.MemoryProfile,
        parser_marker: u8,
    }{ .max_total_working_memory = 10, .memory_profile = &first, .parser_marker = 73 };
    cleared.writeCompression(&compression);
    try std.testing.expect(budget.Policy.fromCompression(compression).eql(cleared));
    try std.testing.expectEqual(@as(u8, 73), compression.parser_marker);
    try std.testing.expect(old.forClone().eql(.{ .limit = 10 }));
}

test "resource budget default owner keeps original allocator without control heap" {
    var count: Counting = .{};
    var other: Counting = .{};
    const base = count.allocator();
    const bytes = try base.alloc(u8, 5);
    var owner = budget.Owner.init();
    const calls = count.calls;
    for (0..4) |_| {
        const actual = try owner.begin(base, .{}, bytes.len);
        try std.testing.expectEqual(base.ptr, actual.ptr);
        try std.testing.expectEqual(base.vtable, actual.vtable);
        try std.testing.expect(!owner.snapshot().available);
    }
    try std.testing.expectEqual(calls, count.calls);
    try std.testing.expectError(error.WorkingMemoryLimitExceeded, owner.begin(base, .{ .limit = 0 }, bytes.len));
    try std.testing.expect(owner.policyForClone(.{ .limit = 0 }).limit == null);
    var inherited_profile: budget.MemoryProfile = .{};
    var foreign = try shared.Lease.init(other.allocator(), null, &inherited_profile, 0);
    try std.testing.expectError(error.InvalidBlockPlan, owner.begin(foreign.allocator(), .{}, 0));
    foreign.deinit();
    base.free(bytes);
    owner.deinit();
    try std.testing.expectEqual(@as(usize, 0), count.live);
}

test "resource budget default caller GPA failing allocator and GPA restoration preserve OOM" {
    var count: Counting = .{};
    const base = count.allocator();
    var owner = budget.Owner.init();
    _ = try owner.begin(base, .{}, 0);
    const fault = try owner.beginAdopting(std.testing.failing_allocator, .{}, 0, base, 17);
    try std.testing.expectEqual(std.testing.failing_allocator.vtable, fault.vtable);
    try std.testing.expectEqual(std.testing.failing_allocator.vtable, owner.allocator(std.testing.failing_allocator).vtable);
    try std.testing.expectError(error.OutOfMemory, fault.alloc(u8, 8));
    try std.testing.expectEqual(error.OutOfMemory, owner.mapError(error.OutOfMemory));
    try std.testing.expect(owner.lease == null and !owner.snapshot().available);
    try std.testing.expectEqual(@as(usize, 0), count.calls);
    const restored = try owner.begin(base, .{}, 0);
    const bytes = try restored.alloc(u8, 8);
    try std.testing.expectEqual(@as(usize, 1), count.calls);
    try std.testing.expect(!owner.snapshot().available);
    owner.allocator(base).free(bytes);
    owner.deinit();
    try std.testing.expectEqual(@as(usize, 0), count.live);
}

test "resource budget first policy adopts retained heap through current untracked caller" {
    var count: Counting = .{};
    const original = count.allocator();
    var owner = budget.Owner.init();
    _ = try owner.begin(original, .{}, 0);
    const bytes = try original.alloc(u8, 8);
    var current = std.testing.FailingAllocator.init(original, .{});
    var profile: budget.MemoryProfile = .{};
    const policy: budget.Policy = .{ .limit = budget.control_bytes + bytes.len, .profile = &profile };
    const tracked = try owner.begin(current.allocator(), policy, bytes.len);
    try std.testing.expectEqual(count.live, owner.snapshot().live_requested_bytes);
    try std.testing.expectEqual(count.live, profile.live_requested_bytes);
    try std.testing.expectError(error.InvalidBlockPlan, owner.begin(original, policy, 0));
    tracked.free(bytes);
    owner.deinit();
    try std.testing.expectEqual(@as(usize, 0), count.live);
    try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);
}

test "resource budget lazy ledger seeds old heap and remains stable across warm operations" {
    var count: Counting = .{};
    const base = count.allocator();
    const bytes = try base.alloc(u8, 8);
    var profile: budget.MemoryProfile = .{};
    var owner = budget.Owner.init();
    const policy: budget.Policy = .{ .limit = budget.control_bytes + bytes.len, .profile = &profile };
    const effective = try owner.begin(base, policy, bytes.len);
    const calls = count.calls;
    for (0..5) |_| {
        const again = try owner.begin(base, policy, std.math.maxInt(usize));
        try std.testing.expectEqual(effective.ptr, again.ptr);
        try std.testing.expectEqual(count.live, owner.snapshot().live_requested_bytes);
    }
    try std.testing.expectEqual(calls, count.calls);
    try std.testing.expectError(error.OutOfMemory, effective.alloc(u8, 1));
    try std.testing.expectEqual(calls, count.calls);
    try std.testing.expectEqual(error.WorkingMemoryLimitExceeded, owner.mapError(error.OutOfMemory));
    try std.testing.expectError(error.WorkingMemoryLimitExceeded, owner.beforePublish());
    try std.testing.expectEqual(error.TruncatedFrame, owner.mapError(error.TruncatedFrame));
    _ = try owner.begin(base, policy, 0);
    try owner.beforePublish();
    effective.free(bytes);
    owner.deinit();
    try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);
    try std.testing.expectEqual(@as(usize, 0), count.live);
}

test "resource budget new cap and wrapper adoption admit atomically and charge swaps once" {
    var count: Counting = .{};
    const base = count.allocator();
    var raw_bytes = try base.alloc(u8, 8);
    var old_profile: budget.MemoryProfile = .{};
    var new_profile: budget.MemoryProfile = .{};
    var owner = budget.Owner.init();
    const old: budget.Policy = .{ .limit = budget.control_bytes + 100, .profile = &old_profile };
    const effective = try owner.begin(base, old, raw_bytes.len);
    var wrapper_bytes = try base.alloc(u8, 13);
    @memcpy(wrapper_bytes[0..6], "prefix");
    const occupied = owner.snapshot().live_requested_bytes;
    const calls = count.calls;
    const rejected: budget.Policy = .{ .limit = occupied + wrapper_bytes.len - 1, .profile = &new_profile };
    try std.testing.expectError(error.WorkingMemoryLimitExceeded, owner.beginAdopting(base, rejected, raw_bytes.len, base, wrapper_bytes.len));
    try std.testing.expect(owner.applied.eql(old));
    try std.testing.expectEqual(old.limit, owner.snapshot().limit);
    try std.testing.expectEqual(occupied, owner.snapshot().live_requested_bytes);
    try std.testing.expectEqual(occupied, old_profile.live_requested_bytes);
    try std.testing.expectEqualSlices(u8, "prefix", wrapper_bytes[0..6]);
    try std.testing.expectEqual(calls, count.calls);
    const exact: budget.Policy = .{ .limit = occupied + wrapper_bytes.len, .profile = &new_profile };
    _ = try owner.begin(base, old, 0);
    var reservation = try owner.leaseHandle().?.tryReserveExternal(1);
    try std.testing.expectError(error.WorkingMemoryLimitExceeded, owner.beginAdopting(base, exact, 0, base, wrapper_bytes.len));
    try std.testing.expect(owner.applied.eql(old));
    try std.testing.expectEqual(occupied, owner.snapshot().live_requested_bytes);
    reservation.deinit();
    const detached_old = old_profile;
    const wrapper_authority = try owner.beginAdopting(base, exact, 0, base, wrapper_bytes.len);
    try std.testing.expectEqual(effective.ptr, wrapper_authority.ptr);
    try std.testing.expectEqual(count.live, owner.snapshot().live_requested_bytes);
    try std.testing.expectEqual(count.live, new_profile.live_requested_bytes);
    try std.testing.expectEqualDeep(detached_old, old_profile);
    std.mem.swap([]u8, &raw_bytes, &wrapper_bytes);
    _ = try owner.beginAdopting(base, exact, 0, wrapper_authority, wrapper_bytes.len);
    try std.testing.expectEqual(count.live, owner.snapshot().live_requested_bytes);
    try std.testing.expectEqual(calls, count.calls);
    effective.free(raw_bytes);
    effective.free(wrapper_bytes);
    owner.deinit();
    try std.testing.expectEqual(@as(usize, 0), count.live);
    try std.testing.expectEqual(@as(usize, 0), new_profile.live_requested_bytes);
}

test "resource budget inherited owner shares authority without seeding or clearing sticky quota" {
    var count: Counting = .{};
    var profile: budget.MemoryProfile = .{};
    var other_profile: budget.MemoryProfile = .{};
    var outer = try shared.Lease.init(count.allocator(), budget.control_bytes + 8, &profile, 0);
    const tracked = outer.allocator();
    const bytes = try tracked.alloc(u8, 8);
    const calls = count.calls;
    var owner = budget.Owner.init();
    _ = try owner.beginAdopting(tracked, .{}, std.math.maxInt(usize), tracked, bytes.len);
    try std.testing.expect(!owner.leaseHandle().?.coordinator);
    try std.testing.expectEqual(count.live, owner.snapshot().live_requested_bytes);
    try std.testing.expectEqual(calls, count.calls);
    try std.testing.expectError(error.InvalidBlockPlan, owner.begin(tracked, .{ .limit = budget.control_bytes }, 0));
    try std.testing.expectError(error.InvalidBlockPlan, owner.begin(tracked, .{ .profile = &other_profile }, 0));
    try std.testing.expectEqual(profile.limit, owner.snapshot().limit);
    try std.testing.expectError(error.OutOfMemory, tracked.alloc(u8, 1));
    const references = outer.state.?.references;
    var rejected_owner = budget.Owner.init();
    try std.testing.expectError(error.WorkingMemoryLimitExceeded, rejected_owner.begin(tracked, .{}, 0));
    try std.testing.expect(rejected_owner.base == null and rejected_owner.lease == null);
    try std.testing.expectEqual(references, outer.state.?.references);
    try std.testing.expectError(error.WorkingMemoryLimitExceeded, owner.begin(tracked, .{}, 0));
    try std.testing.expect(outer.snapshot().hit_limit);
    try std.testing.expectEqual(calls, count.calls);
    tracked.free(bytes);
    owner.deinit();
    try std.testing.expectEqual(budget.control_bytes, profile.live_requested_bytes);
    outer.deinit();
    try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);
    try std.testing.expectEqual(@as(usize, 0), count.live);
}

test "resource budget explicit owned null policy detaches profile and keeps stable ledger" {
    var count: Counting = .{};
    var profile: budget.MemoryProfile = .{};
    var owner = budget.Owner.init();
    const base = count.allocator();
    const effective = try owner.begin(base, .{ .limit = budget.control_bytes + 8, .profile = &profile }, 0);
    const bytes = try effective.alloc(u8, 8);
    const old = profile;
    const calls = count.calls;
    const cleared = try owner.begin(base, .{}, 0);
    try std.testing.expectEqual(effective.ptr, cleared.ptr);
    try std.testing.expect(owner.snapshot().limit == null and owner.applied.eql(.{}));
    try std.testing.expectEqual(calls, count.calls);
    effective.free(bytes);
    owner.deinit();
    try std.testing.expectEqualDeep(old, profile);
    try std.testing.expectEqual(@as(usize, 0), count.live);
}

const Token = struct { tag: u8, payload: usize };
const Raw = struct {
    state: struct { bytes: std.ArrayList(u8) = .empty } = .{},
    plan_tokens: std.ArrayList(Token) = .empty,
    plain: std.ArrayList(u8) = .empty,
    history: std.ArrayList(u8) = .empty,
    pending: std.ArrayList(u8) = .empty,
    match_finder: struct { head: std.ArrayList(u64) = .empty, head_epoch: std.ArrayList(u32) = .empty, prev: std.ArrayList(u64) = .empty } = .{},
    dictionary: []const u8 = "borrowed",
    inline_histogram: [256]u32 = undefined,
    fn deinit(self: *Raw, gpa: std.mem.Allocator) void {
        self.state.bytes.deinit(gpa);
        self.plan_tokens.deinit(gpa);
        self.plain.deinit(gpa);
        self.history.deinit(gpa);
        self.pending.deinit(gpa);
        self.match_finder.head.deinit(gpa);
        self.match_finder.head_epoch.deinit(gpa);
        self.match_finder.prev.deinit(gpa);
    }
};

test "resource budget retained helper counts real capacities and excludes borrowed inline data" {
    var count: Counting = .{};
    const gpa = count.allocator();
    var raw: Raw = .{};
    defer raw.deinit(gpa);
    try raw.state.bytes.ensureTotalCapacityPrecise(gpa, 9);
    try raw.plan_tokens.ensureTotalCapacityPrecise(gpa, 3);
    try raw.plain.ensureTotalCapacityPrecise(gpa, 5);
    try raw.history.ensureTotalCapacityPrecise(gpa, 6);
    try raw.pending.ensureTotalCapacityPrecise(gpa, 7);
    try raw.match_finder.head.ensureTotalCapacityPrecise(gpa, 5);
    try raw.match_finder.head_epoch.ensureTotalCapacityPrecise(gpa, 6);
    try raw.match_finder.prev.ensureTotalCapacityPrecise(gpa, 7);
    try std.testing.expectEqual(count.live, try budget.retained(&raw));
    const before = try budget.retained(&raw);
    std.mem.swap(std.ArrayList(u8), &raw.history, &raw.pending);
    try std.testing.expectEqual(before, try budget.retained(&raw));
    var synthetic: Raw = .{};
    synthetic.plan_tokens.capacity = std.math.maxInt(usize);
    try std.testing.expectError(error.IntegerOverflow, budget.retained(&synthetic));
    synthetic.plan_tokens.capacity = 0;
    synthetic.state.bytes.capacity = std.math.maxInt(usize) - 1;
    synthetic.plain.capacity = 2;
    try std.testing.expectError(error.IntegerOverflow, budget.retained(&synthetic));
}

test "resource budget clone detaches ordinary profile and allows explicit tracked aggregate" {
    var count: Counting = .{};
    const base = count.allocator();
    var profile: budget.MemoryProfile = .{};
    var owner = budget.Owner.init();
    const source_allocator = try owner.begin(base, .{ .limit = budget.control_bytes + 8, .profile = &profile }, 0);
    const source = try source_allocator.alloc(u8, 4);
    @memset(source, 0x53);
    const original_profile = profile;
    var cloned = owner.freshClone();
    const clone_policy = owner.policyForClone(.{});
    try std.testing.expect(clone_policy.profile == null and clone_policy.limit == owner.snapshot().limit);
    const cloned_allocator = try cloned.begin(base, clone_policy, 0);
    const copied = try cloned_allocator.dupe(u8, source);
    try std.testing.expect(cloned.leaseHandle().?.state != owner.leaseHandle().?.state);
    try std.testing.expectEqualDeep(original_profile, profile);
    cloned_allocator.free(copied);
    cloned.deinit();
    try std.testing.expectEqualDeep(original_profile, profile);
    try owner.validateCloneAllocator(source_allocator);
    var shared_clone = owner.freshClone();
    const inherited = try shared_clone.begin(source_allocator, clone_policy, 0);
    try std.testing.expect(!shared_clone.leaseHandle().?.coordinator);
    const shared_copy = try inherited.dupe(u8, source);
    try std.testing.expectEqual(budget.control_bytes + 8, profile.live_requested_bytes);
    inherited.free(shared_copy);
    shared_clone.deinit();
    try std.testing.expectEqual(budget.control_bytes + 4, profile.live_requested_bytes);
    source_allocator.free(source);
    owner.deinit();
    try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);
    try std.testing.expectEqual(@as(usize, 0), count.live);
}

test "resource budget control admission and backend OOM retain distinct errors" {
    var failing = std.testing.FailingAllocator.init(a, .{ .fail_index = 0 });
    const base = failing.allocator();
    var profile: budget.MemoryProfile = .{};
    var owner = budget.Owner.init();
    try std.testing.expectError(error.WorkingMemoryLimitExceeded, owner.begin(base, .{ .limit = 0, .profile = &profile }, 0));
    try std.testing.expect(owner.base == null and owner.lease == null);
    try std.testing.expect(!failing.has_induced_failure);
    try std.testing.expectError(error.OutOfMemory, owner.begin(base, .{ .limit = 1024, .profile = &profile }, 0));
    try std.testing.expect(owner.base == null and owner.lease == null);
    try std.testing.expect(failing.has_induced_failure);
    failing.fail_index = std.math.maxInt(usize);
    failing.has_induced_failure = false;
    const policy: budget.Policy = .{ .limit = 1024, .profile = &profile };
    const effective = try owner.begin(base, policy, 0);
    failing.fail_index = failing.alloc_index;
    try std.testing.expectError(error.OutOfMemory, effective.alloc(u8, 11));
    try std.testing.expectEqual(error.OutOfMemory, owner.mapError(error.OutOfMemory));
    try std.testing.expect(!owner.snapshot().hit_limit);
    try std.testing.expectError(error.WorkingMemoryLimitExceeded, owner.begin(base, .{ .limit = budget.control_bytes - 1 }, 0));
    try std.testing.expect(owner.applied.eql(policy));
    try std.testing.expectEqual(policy.limit, owner.snapshot().limit);
    owner.deinit();
    try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);
    try std.testing.expectEqual(failing.allocated_bytes, failing.freed_bytes);
}
