//! Admit all caller borrows before a drain, buffer growth, or history update.
//! Capacity tails belong to the encoder even when their logical list is empty.
const std = @import("std");
const alias = @import("../../decoder/output_alias.zig");
const budget = @import("../../../io/requested_heap_budget.zig");
const BudgetState = @import("../../../io/requested_heap_budget/state.zig").State;

const Error = error{InvalidBlockPlan};
const Storage = struct {
    spans: [10][]const u8 = undefined,
    len: usize = 0,

    fn add(self: *Storage, list: anytype) void {
        self.spans[self.len] = std.mem.sliceAsBytes(list.allocatedSlice());
        self.len += 1;
    }

    fn addRaw(self: *Storage, raw: anytype) void {
        // Deflate64 shares the stored core and keeps its bit state inline.
        if (comptime @hasField(@TypeOf(raw.state), "bytes")) self.add(raw.state.bytes);
        self.add(raw.plain);
        self.add(raw.pending);
        if (comptime @hasField(@TypeOf(raw.*), "history")) {
            self.add(raw.history);
            self.add(raw.plan_tokens);
            self.add(raw.match_finder.head);
            self.add(raw.match_finder.head_epoch);
            self.add(raw.match_finder.prev);
        }
        if (comptime @hasField(@TypeOf(raw.*), "resources")) {
            if (raw.resources.leaseHandle()) |lease| {
                if (lease.state) |state| {
                    self.spans[self.len] = std.mem.asBytes(state);
                    self.len += 1;
                }
                return;
            }
        }
        if (budget.isTracked(raw.allocator)) {
            const state: *const BudgetState = @ptrCast(@alignCast(raw.allocator.ptr));
            self.spans[self.len] = std.mem.asBytes(state);
            self.len += 1;
        }
    }
};

/// Output is the countable caller window. The complete input remains a borrow
/// even if output backpressure will make this call consume only a prefix.
pub fn validate(encoder: anytype, input: []const u8, output: []const u8) Error!void {
    const receiver = std.mem.asBytes(encoder);
    if (alias.overlaps(receiver, input) or alias.overlaps(receiver, output) or
        alias.overlaps(input, output)) return error.InvalidBlockPlan;

    const storage = retainedStorage(encoder);
    for (storage.spans[0..storage.len]) |span| {
        if (alias.overlaps(span, input) or alias.overlaps(span, output))
            return error.InvalidBlockPlan;
    }

    // Dictionaries and header metadata remain immutable borrows across reset
    // and member continuation; protect them from every encoder-owned writer.
    if (comptime @hasField(@TypeOf(encoder.*), "dictionary"))
        try validateBorrow(receiver, &storage, output, encoder.dictionary);
    if (comptime @hasField(@TypeOf(encoder.*), "raw")) {
        try validateBorrow(receiver, &storage, output, encoder.raw.dictionary);
        if (comptime @hasField(@TypeOf(encoder.options), "header")) {
            inline for (.{ "extra", "filename", "comment" }) |field| {
                if (@field(encoder.options.header, field)) |bytes|
                    try validateBorrow(receiver, &storage, output, bytes);
            }
        }
    }
}

/// A profile is mutable observer storage. Reject every overlap before the
/// ledger writes it, including unused retained capacity and immutable metadata.
pub fn validateProfile(encoder: anytype, profile: ?*budget.EncodeMemoryProfile, input: []const u8, output: []const u8) Error!void {
    const p = profile orelse return;
    const bytes = std.mem.asBytes(p);
    const storage = retainedStorage(encoder);
    try validateBorrow(std.mem.asBytes(encoder), &storage, output, bytes);
    if (alias.overlaps(bytes, input)) return error.InvalidBlockPlan;
    if (comptime @hasField(@TypeOf(encoder.*), "dictionary"))
        if (alias.overlaps(bytes, encoder.dictionary)) return error.InvalidBlockPlan;
    if (comptime @hasField(@TypeOf(encoder.*), "raw")) {
        if (alias.overlaps(bytes, encoder.raw.dictionary)) return error.InvalidBlockPlan;
        if (comptime @hasField(@TypeOf(encoder.options), "header")) {
            inline for (.{ "extra", "filename", "comment" }) |field| {
                if (@field(encoder.options.header, field)) |borrowed|
                    if (alias.overlaps(bytes, borrowed)) return error.InvalidBlockPlan;
            }
        }
    }
}

/// Call after ordinary borrow admission, which protects the ledger itself from
/// input/output aliases. Null child options still inherit this mutable observer.
pub fn inheritedProfile(allocator: std.mem.Allocator) ?*budget.EncodeMemoryProfile {
    if (!budget.isTracked(allocator)) return null;
    const state: *BudgetState = @ptrCast(@alignCast(allocator.ptr));
    state.enter();
    defer state.leave();
    return state.profile;
}

pub fn validateProfileDictionary(profile: ?*budget.EncodeMemoryProfile, dictionary: []const u8) Error!void {
    if (profile) |p|
        if (alias.overlaps(std.mem.asBytes(p), dictionary)) return error.InvalidBlockPlan;
}

pub fn validateProfileHeader(profile: ?*budget.EncodeMemoryProfile, header: anytype) Error!void {
    const p = profile orelse return;
    inline for (.{ "extra", "filename", "comment" }) |field| {
        if (@field(header, field)) |borrowed|
            if (alias.overlaps(std.mem.asBytes(p), borrowed)) return error.InvalidBlockPlan;
    }
}

/// A completed stream replaces its previous immutable configuration. Admit
/// the new dictionary against every storage region that reset can modify.
pub fn validateDictionaryTransition(encoder: anytype, dictionary: []const u8) Error!void {
    const storage = retainedStorage(encoder);
    try validateBorrow(std.mem.asBytes(encoder), &storage, "", dictionary);
}

pub fn validateHeaderTransition(encoder: anytype, header: anytype) Error!void {
    const storage = retainedStorage(encoder);
    inline for (.{ "extra", "filename", "comment" }) |field| {
        if (@field(header, field)) |bytes|
            try validateBorrow(std.mem.asBytes(encoder), &storage, "", bytes);
    }
}

fn retainedStorage(encoder: anytype) Storage {
    var storage: Storage = .{};
    if (comptime @hasField(@TypeOf(encoder.*), "raw")) {
        storage.addRaw(&encoder.raw);
        storage.add(encoder.pending);
    } else storage.addRaw(encoder);
    return storage;
}

fn validateBorrow(receiver: []const u8, storage: *const Storage, output: []const u8, borrowed: []const u8) Error!void {
    if (alias.overlaps(receiver, borrowed) or alias.overlaps(output, borrowed))
        return error.InvalidBlockPlan;
    for (storage.spans[0..storage.len]) |span| {
        if (alias.overlaps(span, borrowed)) return error.InvalidBlockPlan;
    }
}
