//! Requested-heap policy for the two progressive Brotli decode facades.
const std = @import("std");
const alias = @import("../decode/alias.zig");
const total = @import("../decode/budget.zig");
const Attachments = @import("dictionary_attachments.zig").State;
const WorkingAllocator = @import("../../io/working_allocator.zig").WorkingAllocator;

pub const Profile = total.DecodeMemoryProfile;
pub const withoutPolicy = total.forward;
pub const observeNoHeap = total.noHeap;

pub fn profile(decode: anytype) ?*Profile {
    return total.config(decode).profile;
}

pub fn profileBytes(observer: ?*Profile) []const u8 {
    return if (observer) |p| std.mem.asBytes(p) else &.{};
}

pub fn ownedLimit(options: anytype) ?usize {
    const limit = total.config(options.decode).limit;
    return if (options.max_working_memory == std.math.maxInt(usize))
        limit
    else
        @min(options.max_working_memory, limit orelse std.math.maxInt(usize));
}

pub fn nextDecodeOptions(previous: anytype, requested: @TypeOf(previous)) @TypeOf(previous) {
    var next = requested;
    if (@hasField(@TypeOf(previous), "max_total_working_memory")) {
        if (previous.max_total_working_memory) |limit|
            next.max_total_working_memory = @min(limit, requested.max_total_working_memory orelse limit);
    }
    if (@hasField(@TypeOf(previous), "memory_profile"))
        next.memory_profile = requested.memory_profile orelse previous.memory_profile;
    return next;
}

pub fn validateProfile(observer: ?*Profile, decode: anytype, attachments: ?*const Attachments, spans: []const []const u8) error{InvalidBlockPlan}!void {
    const target = std.mem.asBytes(observer orelse return);
    for (spans) |span| if (alias.overlaps(target, span)) return error.InvalidBlockPlan;
    if (@hasField(@TypeOf(decode), "shared_dictionary")) {
        const configured = decode.shared_dictionary;
        // Let the codec report malformed dictionary geometry, including
        // descriptors whose declared lengths overflow before any byte access.
        configured.validate() catch return;
        const active = if (attachments) |all| all.view(configured) else configured;
        active.validate() catch return;
        if (alias.overlaps(target, std.mem.sliceAsBytes(configured.raw_prefixes))) return error.InvalidBlockPlan;
        for (active.raw_prefixes) |prefix| if (alias.overlaps(target, prefix)) return error.InvalidBlockPlan;
        if (active.serialized) |view|
            if (alias.serializedDictionaryOverlaps(target, view)) return error.InvalidBlockPlan;
    }
}

pub fn validateProfileChange(previous: ?*Profile, next: ?*Profile) error{InvalidBlockPlan}!void {
    const old = previous orelse return;
    const replacement = next orelse return;
    if (old != replacement and alias.overlaps(std.mem.asBytes(old), std.mem.asBytes(replacement)))
        return error.InvalidBlockPlan;
}

/// An outer shared ledger owns its profile. The inline working allocator still
/// accounts for this decoder's own retained history and header buffers.
pub fn validateInherited(allocator: std.mem.Allocator, decode: anytype) total.Error!void {
    if (!total.requested(decode) or !total.isTracked(allocator)) return;
    const settings = total.config(decode);
    var lease = try total.Lease.init(allocator, settings.limit, settings.profile, 0);
    lease.deinit();
}

pub fn localProfile(allocator: std.mem.Allocator, decode: anytype) ?*Profile {
    return if (total.isTracked(allocator)) null else profile(decode);
}

pub fn observeOwned(observer: *Profile, budget: *const WorkingAllocator, limit: ?usize) void {
    observer.merge(.{
        .available = true,
        .live_requested_bytes = budget.live,
        .peak_requested_bytes = budget.peak,
        .limit = limit,
    });
}

pub fn mapOwnedError(budget: *const WorkingAllocator, err: anytype) @TypeOf(err) {
    if (err != error.OutOfMemory) return err;
    if (budget.last_failure_was_limit) return error.WorkingMemoryLimitExceeded;
    var inherited = (total.Lease.fromAllocator(budget.backing) catch return err) orelse return err;
    defer inherited.deinit();
    return if (inherited.snapshot().last_failure_was_limit) error.WorkingMemoryLimitExceeded else err;
}

pub fn growthHeadroom(budget: *const WorkingAllocator) usize {
    const local = budget.limit -| budget.live;
    var inherited = (total.Lease.fromAllocator(budget.backing) catch return local) orelse return local;
    defer inherited.deinit();
    const view = inherited.snapshot();
    const shared_limit = view.limit orelse return local;
    return @min(local, shared_limit -| view.live_requested_bytes -| view.reserved_bytes);
}
