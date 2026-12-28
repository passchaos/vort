//! One-slot hash index for the deflate ladder's `fastest` rung.
//!
//! The chain-based `rolling_hash` parser keeps three 32 KiB tables and walks
//! `max_chain` links per position. The `fastest` rung deliberately budgets one
//! table and one candidate: every position hashes its four-byte anchor into a
//! single slot, probes that slot once, and overwrites it. Positions the parser
//! skips (inside an accepted match) are not indexed, which is the same sparse
//! insertion policy the greedy fast parsers use.
//!
//! Absolute positions are stored relative to an `origin` so a 32-bit slot covers
//! a 1 GiB span while the deflate window stays 32 KiB. Crossing the span clears
//! the table once instead of wrapping into a fake recent match, so the index is
//! correct for streams larger than 4 GiB.
const std = @import("std");
const core = @import("../../../../core.zig");
const Count = core.StreamCount;
const count = core.stream_count;

pub const anchor_len: usize = 4;
pub const hash_bits: usize = 15;
pub const slot_count: usize = 1 << hash_bits;
/// Relative positions cover a 1 GiB span. A clear per span keeps the stored
/// low-16 bits unambiguous within one span, so no epoch array is needed.
pub const relative_span: Count = 1 << 30;

pub const Index = struct {
    /// Hash slots holding a relative position modulo 2^16. The deflate window
    /// is at most 32 KiB, so a 16-bit slot covers every reachable distance and
    /// halves the index footprint; an aliased slot can only propose a distance
    /// whose bytes are then verified.
    head: std.ArrayList(u16) = .empty,
    /// Absolute position that relative slot value zero denotes.
    origin: Count = 0,
    /// Absolute position of the first byte that may still be inserted.
    next_absolute: Count = 0,
    initialized: bool = false,

    pub fn deinit(self: *Index, allocator: std.mem.Allocator) void {
        self.head.deinit(allocator);
        self.* = .{};
    }

    /// Logical reset: keep capacity, clear the table lazily on the next block.
    pub fn reset(self: *Index) void {
        self.origin = 0;
        self.next_absolute = 0;
        self.initialized = false;
    }

    pub fn clone(self: *const Index, allocator: std.mem.Allocator) std.mem.Allocator.Error!Index {
        var cloned = self.*;
        cloned.head = .empty;
        errdefer cloned.head.deinit(allocator);
        cloned.head = try self.head.clone(allocator);
        return cloned;
    }

    /// Retained slot count for the encoder's table-size snapshot.
    pub fn retainedEntries(self: *const Index) usize {
        return self.head.items.len;
    }

    /// Prepare the index for a block that starts at absolute position `base`
    /// with `history` bytes preceding it. Only history that is still inside the
    /// search window is seeded.
    pub fn begin(
        self: *Index,
        allocator: std.mem.Allocator,
        base: Count,
        history: []const u8,
        window_len: usize,
    ) std.mem.Allocator.Error!void {
        try self.ensure(allocator);
        const rewound = base < self.next_absolute;
        const span_exceeded = base >= self.origin and base - self.origin >= relative_span;
        if (!self.initialized or rewound or span_exceeded) {
            @memset(self.head.items, 0);
            self.origin = base -| count.fromLocal(@min(history.len, window_len));
            self.next_absolute = self.origin;
            self.initialized = true;
        } else if (self.next_absolute < base) {
            self.insertHistory(history, base, self.next_absolute);
        }
        self.next_absolute = base;
        std.debug.assert(base >= self.origin);
        std.debug.assert(base - self.origin < relative_span);
    }

    /// Claim bytes that were emitted without being indexed, so the next block
    /// continues from the true logical position.
    pub fn claimUntil(self: *Index, position: Count) void {
        std.debug.assert(position >= self.next_absolute);
        self.next_absolute = position;
    }

    /// Relative value of the block's first position.
    pub fn relativeBase(self: *const Index, base: Count) u32 {
        const relative = base - self.origin;
        std.debug.assert(relative < relative_span);
        return @intCast(relative);
    }

    /// Probe and overwrite the anchor slot for `block[pos]`. Returns the
    /// candidate distance, or zero when the slot is empty, stale, or outside
    /// the allowed distance.
    pub inline fn probeAndInsert(
        self: *Index,
        block: []const u8,
        pos: usize,
        relative_position: u32,
        max_distance: usize,
    ) usize {
        std.debug.assert(pos + anchor_len <= block.len);
        const anchor = block[pos..][0..anchor_len];
        const hash = anchorHash(anchor);
        const slot = &self.head.items[hash];
        const candidate = slot.*;
        slot.* = @truncate(relative_position);
        const current: u16 = @truncate(relative_position);
        const distance: usize = @as(u16, current -% candidate);
        if (distance == 0 or distance > max_distance) return 0;
        return distance;
    }

    /// Overwrite the anchor slot for `block[pos]` without probing it. Used for
    /// the positions the parser skips inside an accepted match.
    pub inline fn insert(self: *Index, block: []const u8, pos: usize, relative_position: u32) void {
        std.debug.assert(pos + anchor_len <= block.len);
        const anchor = block[pos..][0..anchor_len];
        self.head.items[anchorHash(anchor)] = @truncate(relative_position);
    }

    fn ensure(self: *Index, allocator: std.mem.Allocator) std.mem.Allocator.Error!void {
        if (self.head.items.len != 0) return;
        try self.head.resize(allocator, slot_count);
        @memset(self.head.items, 0);
    }

    fn insertHistory(self: *Index, history: []const u8, base: Count, from: Count) void {
        const history_base = base -| count.fromLocal(history.len);
        const end = base -| count.fromLocal(anchor_len);
        var position = @max(from, self.origin);
        while (position < end) : (position += 1) {
            const offset: usize = @intCast(position - history_base);
            const hash = anchorHash(history[offset..][0..anchor_len]);
            const relative = position - self.origin;
            self.head.items[hash] = @truncate(relative);
        }
    }
};

pub inline fn anchorHash(anchor: *const [anchor_len]u8) usize {
    const value = std.mem.readInt(u32, anchor, .little);
    return @intCast((value *% 0x9E37_79B1) >> (32 - hash_bits));
}

test "fast hash index probes one slot and rejects stale or distant candidates" {
    const allocator = std.testing.allocator;
    var index = Index{};
    defer index.deinit(allocator);

    const block = [_]u8{ 0, 1, 2, 3, 0, 1, 2, 3, 0, 1, 2, 3 };
    try index.begin(allocator, 0, &.{}, 32 * 1024);
    // The first probe finds an empty slot and only inserts.
    try std.testing.expectEqual(@as(usize, 0), index.probeAndInsert(&block, 0, index.relativeBase(0), 32 * 1024));
    // The same anchor four bytes later is one real candidate.
    try std.testing.expectEqual(@as(usize, 4), index.probeAndInsert(&block, 4, index.relativeBase(0) + 4, 32 * 1024));
    // A narrower window discards the same candidate.
    try std.testing.expectEqual(@as(usize, 0), index.probeAndInsert(&block, 4, index.relativeBase(0) + 4, 2));
    // A repeated anchor replaces the slot, so the second probe sees no chain.
    try std.testing.expectEqual(@as(usize, 4), index.probeAndInsert(&block, 8, index.relativeBase(0) + 8, 32 * 1024));

    index.claimUntil(12);
    // Rewinding below the claimed position reseeds and forgets stale slots.
    try index.begin(allocator, 0, &.{}, 32 * 1024);
    try std.testing.expectEqual(@as(usize, 0), index.probeAndInsert(&block, 0, index.relativeBase(0), 32 * 1024));

    // The retained table is one slot per hash bucket, not a chain.
    try std.testing.expectEqual(slot_count, index.retainedEntries());
}

test "fast hash index seeds caller history for the next block" {
    const allocator = std.testing.allocator;
    var index = Index{};
    defer index.deinit(allocator);

    var history: [8]u8 = undefined;
    for (&history, 0..) |*byte, i| byte.* = @intCast(i);
    // Index the four positions of the first block, then hand the same bytes to
    // the next block as history. The same anchor must resolve to distance four.
    var first = [_]u8{ history[0], history[1], history[2], history[3], history[4], history[5], history[6], history[7] };
    try index.begin(allocator, 0, &.{}, 32 * 1024);
    for (0..4) |pos| _ = index.probeAndInsert(&first, pos, index.relativeBase(0) + @as(u32, @intCast(pos)), 32 * 1024);
    index.claimUntil(4);
    var block = [_]u8{ history[0], history[1], history[2], history[3] };
    try index.begin(allocator, 4, history[0..4], 32 * 1024);
    const probe = index.probeAndInsert(&block, 0, index.relativeBase(4), 32 * 1024);
    try std.testing.expectEqual(@as(usize, 4), probe);
}
