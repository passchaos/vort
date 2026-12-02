//! One stable stream ledger shared by raw encoding and wrapper-owned pending.
//! Free every charged payload before deinit; allocator contexts and active
//! profile storage must outlive the owner. Adoption precedes any publication.
const std = @import("std");
const shared = @import("../../../io/requested_heap_budget.zig");
const identity = @import("../../../io/requested_heap_budget/identity.zig");

pub const Error = shared.Error;
pub const MemoryProfile = shared.EncodeMemoryProfile;
pub const Snapshot = shared.Snapshot;
pub const control_bytes = shared.control_bytes;

pub const Policy = struct {
    limit: ?usize = null,
    profile: ?*MemoryProfile = null,

    pub fn fromCompression(compression: anytype) Policy {
        return .{ .limit = compression.max_total_working_memory, .profile = compression.memory_profile };
    }

    pub fn writeCompression(self: Policy, compression: anytype) void {
        compression.max_total_working_memory = self.limit;
        compression.memory_profile = self.profile;
    }

    pub fn eql(self: Policy, other: Policy) bool {
        return self.limit == other.limit and self.profile == other.profile;
    }

    pub fn resolve(raw: Policy, wrapper: Policy, last_applied: Policy) Error!Policy {
        const raw_changed = !raw.eql(last_applied);
        const wrapper_changed = !wrapper.eql(last_applied);
        if (raw_changed and wrapper_changed and !raw.eql(wrapper)) return error.InvalidBlockPlan;
        return if (raw_changed) raw else if (wrapper_changed) wrapper else last_applied;
    }

    pub fn forClone(self: Policy) Policy {
        return .{ .limit = self.limit };
    }
};

pub const Owner = struct {
    base: ?std.mem.Allocator = null,
    lease: ?shared.Lease = null,
    applied: Policy = .{},

    pub fn init() Owner {
        return .{};
    }

    pub fn allocator(self: Owner, fallback: std.mem.Allocator) std.mem.Allocator {
        return if (self.lease) |lease| lease.allocator() else fallback;
    }

    pub fn leaseHandle(self: Owner) ?shared.Lease {
        return self.lease;
    }

    /// True when this call can neither charge a ledger nor adopt a policy:
    /// no lease exists, the caller asks for no cap or observer, and the
    /// allocator is not a tracked budget. Such a step needs no admission work.
    pub fn untracked(self: Owner, caller: std.mem.Allocator, policy: Policy) bool {
        const no_policy = (policy.limit == null) & (policy.profile == null);
        return self.lease == null and no_policy and !shared.isTracked(caller);
    }

    fn bind(self: *const Owner, caller: std.mem.Allocator) Error!std.mem.Allocator {
        if (self.lease) |lease| {
            const base = self.base orelse return error.InvalidBlockPlan;
            if (identity.equal(base, caller) or lease.isSameAllocator(caller)) return base;
            return error.InvalidBlockPlan;
        }
        if (shared.isTracked(caller)) {
            if (self.base) |base| if (!identity.equal(base, caller)) return error.InvalidBlockPlan;
        }
        return caller;
    }

    pub fn begin(self: *Owner, caller: std.mem.Allocator, policy: Policy, existing_heap: usize) Error!std.mem.Allocator {
        // A default step records its caller exactly like the managed path, so
        // a later tracked switch or clone observes the same base and policy,
        // but touches no ledger, profile or retained-capacity scan.
        if (self.untracked(caller, policy)) {
            self.base = caller;
            self.applied = policy;
            return caller;
        }
        return self.beginAdopting(caller, policy, existing_heap, caller, 0);
    }

    /// caller_pending is the allocator that currently owns the wrapper list.
    /// After success, record the returned allocator as its private allocation
    /// authority. Public allocator fields can stay unchanged. Later adoption
    /// is a same-ledger no-op, including after owner swaps.
    pub fn beginAdopting(self: *Owner, caller: std.mem.Allocator, policy: Policy, existing_heap: usize, caller_pending: std.mem.Allocator, pending_bytes: usize) Error!std.mem.Allocator {
        if (self.lease == null and !shared.isTracked(caller) and policy.limit == null and policy.profile == null) {
            self.base = caller;
            self.applied = policy;
            return caller;
        }
        const base = try self.bind(caller);
        var adoption: usize = 0;
        if (pending_bytes != 0) {
            const counted = if (self.lease) |lease| lease.isSameAllocator(caller_pending) else identity.equal(base, caller_pending) and shared.isTracked(base);
            if (!counted) {
                if (!identity.equal(base, caller_pending)) return error.InvalidBlockPlan;
                adoption = pending_bytes;
            }
        }
        if (self.lease == null) {
            const seed = if (shared.isTracked(base)) adoption else std.math.add(usize, existing_heap, adoption) catch return error.IntegerOverflow;
            var created = try shared.Lease.init(base, policy.limit, policy.profile, seed);
            errdefer created.deinit();
            if (created.snapshot().hit_limit) return error.WorkingMemoryLimitExceeded;
            self.lease = created;
            self.base = base;
            self.applied = policy;
            return created.allocator();
        } else {
            const lease = self.lease.?;
            if (lease.coordinator) lease.beginOperation();
            // Admission and policy binding commit together; a rejected wrapper
            // capacity cannot leave behind an otherwise successful new cap.
            try lease.configureWithExisting(policy.limit, policy.profile, adoption);
        }
        try self.beforePublish();
        self.base = base;
        self.applied = policy;
        return self.lease.?.allocator();
    }

    pub fn beforePublish(self: Owner) Error!void {
        if (self.snapshot().hit_limit) return error.WorkingMemoryLimitExceeded;
    }

    pub fn mapError(self: Owner, err: anytype) (@TypeOf(err) || error{WorkingMemoryLimitExceeded}) {
        if (err == error.OutOfMemory and self.snapshot().last_failure_was_limit) return error.WorkingMemoryLimitExceeded;
        return err;
    }

    pub fn snapshot(self: Owner) Snapshot {
        return if (self.lease) |lease| lease.snapshot() else .{};
    }

    pub fn policyForClone(self: Owner, fallback: Policy) Policy {
        const observed = self.snapshot();
        return .{ .limit = if (observed.available) observed.limit else if (self.base != null) self.applied.limit else fallback.limit };
    }

    pub fn freshClone(_: Owner) Owner {
        return init();
    }

    /// Explicit caller-tracked targets retain parent aggregate authority. The
    /// clone's begin() checks requested profile/limit compatibility separately.
    pub fn validateCloneAllocator(_: Owner, target: std.mem.Allocator) Error!void {
        var authority = try shared.Lease.init(target, null, null, 0);
        authority.deinit();
    }

    pub fn deinit(self: *Owner) void {
        if (self.lease) |*lease| lease.deinit();
        self.* = init();
    }
};

pub fn capacityBytes(list: anytype) Error!usize {
    const Item = @typeInfo(@TypeOf(list.items)).pointer.child;
    return std.math.mul(usize, list.capacity, @sizeOf(Item)) catch error.IntegerOverflow;
}

pub fn retained(raw: anytype) Error!usize {
    var bytes = try capacityBytes(raw.state.bytes);
    inline for (.{ "plan_tokens", "plain", "history", "pending" }) |name| {
        bytes = std.math.add(usize, bytes, try capacityBytes(@field(raw, name))) catch return error.IntegerOverflow;
    }
    const Raw = switch (@typeInfo(@TypeOf(raw))) {
        .pointer => |pointer| pointer.child,
        else => @TypeOf(raw),
    };
    const matcher = if (@hasField(Raw, "match_finder")) "match_finder" else "matcher";
    inline for (.{ "head", "head_epoch", "prev" }) |name| {
        bytes = std.math.add(usize, bytes, try capacityBytes(@field(@field(raw, matcher), name))) catch return error.IntegerOverflow;
    }
    return bytes;
}
