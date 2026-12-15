const std = @import("std");
const controls = @import("../encode/controls.zig");
const history_limit = @import("history_limit.zig");

pub const Record = struct {
    literal_len: usize,
    distance: usize,
    match_len: usize,
    match_end: usize,
    /// Exact optional wire offBase chosen by the HQ price/state search. Null
    /// keeps the established distance-to-offset selection for legacy records.
    offset_value: ?usize = null,
};
pub const Parameters = struct {
    strategy: controls.Strategy,
    acceleration: u32 = 1,
    fast_long_matches: bool = false,
    search_budget: usize = controls.legacy_search_budget,
    initial_repeated_offsets: [3]usize = .{ 1, 4, 8 },
    profile: ?*controls.Profile = null,
    hq: ?controls.HqOptions = null,

    pub fn resolvedHq(self: Parameters) controls.Error!controls.HqOptions {
        if (!controls.isHq(self.strategy) or self.acceleration != 1 or self.search_budget != controls.legacy_search_budget)
            return error.InvalidBlockPlan;
        if (self.hq) |hq| {
            try hq.validate();
            return hq;
        }
        return controls.resolvedHqDefaults(self.strategy, null);
    }
};
pub const Match = struct { length: usize = 0, distance: usize = 0 };
pub const Origin = enum { dictionary, history, block };

/// Dictionary suffix and completed-frame history are adjacent logical bytes
/// before the current block. No combined-prefix allocation is required.
pub const Source = struct {
    dictionary: []const u8,
    history: []const u8,
    block: []const u8,
    window_len: usize,

    pub fn init(dictionary: []const u8, history: []const u8, block: []const u8, window_len: usize) Source {
        const retained_history = history[history.len - @min(history.len, window_len) ..];
        const dictionary_len = @min(dictionary.len, window_len - retained_history.len);
        return .{ .dictionary = dictionary[dictionary.len - dictionary_len ..], .history = retained_history, .block = block, .window_len = window_len };
    }
    pub fn prefixLen(self: Source) usize {
        return self.dictionary.len + self.history.len;
    }
    pub fn totalLen(self: Source) usize {
        return self.prefixLen() + self.block.len;
    }
    pub fn checkedPrefixLen(self: Source) error{IntegerOverflow}!usize {
        return std.math.add(usize, self.dictionary.len, self.history.len) catch error.IntegerOverflow;
    }
    pub fn checkedTotalLen(self: Source) error{IntegerOverflow}!usize {
        return std.math.add(usize, try self.checkedPrefixLen(), self.block.len) catch error.IntegerOverflow;
    }
    pub fn checkedBlockPosition(self: Source, position: usize) error{ IntegerOverflow, InvalidBlockPlan }!usize {
        if (position > self.block.len) return error.InvalidBlockPlan;
        return std.math.add(usize, try self.checkedPrefixLen(), position) catch error.IntegerOverflow;
    }
    pub fn initChecked(dictionary: []const u8, history: []const u8, block: []const u8, window_len: usize) history_limit.Error!Source {
        // Prove the retained geometry from lengths before forming any suffix
        // slice. Arithmetic errors retain priority over format/window bounds.
        const history_len = @min(history.len, window_len);
        const dictionary_len = @min(dictionary.len, window_len - history_len);
        const prefix = std.math.add(usize, dictionary_len, history_len) catch return error.IntegerOverflow;
        _ = std.math.add(usize, prefix, block.len) catch return error.IntegerOverflow;
        _ = try history_limit.validate(window_len, prefix, block.len);
        const source = init(dictionary, history, block, window_len);
        try source.validate();
        return source;
    }
    pub fn validate(self: Source) history_limit.Error!void {
        const prefix = try self.checkedPrefixLen();
        _ = try self.checkedTotalLen();
        _ = try history_limit.validate(self.window_len, prefix, self.block.len);
    }
    pub fn byteAtChecked(self: Source, position: usize) error{ IntegerOverflow, InvalidBlockPlan }!u8 {
        if (position >= try self.checkedTotalLen()) return error.InvalidBlockPlan;
        return self.byteAt(position);
    }
    pub fn byteAt(self: Source, position: usize) u8 {
        if (position < self.dictionary.len) return self.dictionary[position];
        const after_dictionary = position - self.dictionary.len;
        if (after_dictionary < self.history.len) return self.history[after_dictionary];
        return self.block[after_dictionary - self.history.len];
    }
    pub fn origin(self: Source, position: usize) Origin {
        if (position < self.dictionary.len) return .dictionary;
        if (position < self.prefixLen()) return .history;
        return .block;
    }
    /// Eight bytes of the virtual dictionary|history|block stream starting at
    /// `position`. The caller proves `position + 8 <= totalLen`; the scalar
    /// path only runs near a segment boundary.
    fn readVirtualWord(self: Source, position: usize) u64 {
        if (position < self.dictionary.len) {
            if (self.dictionary.len - position >= 8)
                return std.mem.readInt(u64, self.dictionary[position..][0..8], .little);
        } else if (position < self.prefixLen()) {
            const offset = position - self.dictionary.len;
            if (self.history.len - offset >= 8)
                return std.mem.readInt(u64, self.history[offset..][0..8], .little);
        } else {
            return std.mem.readInt(u64, self.block[position - self.prefixLen() ..][0..8], .little);
        }
        var value: u64 = 0;
        inline for (0..8) |i| value |= @as(u64, self.byteAt(position + i)) << (i * 8);
        return value;
    }
    /// Input lookahead also proves overlapping copies: bytes beyond the match
    /// start must equal their earlier recurrence in the caller's immutable block.
    /// Whole vectors (or eight-byte words across the virtual prefix) replace
    /// the former byte loop, which dominated encode time on long matches.
    pub fn match(self: Source, block_position: usize, candidate: usize, minimum: usize) Match {
        if (block_position > self.block.len or minimum > self.block.len - block_position) return .{};
        const prefix = self.prefixLen();
        const position = prefix + block_position;
        if (candidate >= position or position - candidate > self.window_len) return .{};
        const limit = self.block.len - block_position;
        var length: usize = 0;
        if (candidate >= prefix) {
            // Both sides live in the current block, so the three-way `byteAt`
            // dispatch is redundant and the comparison vectorizes.
            const candidate_block = candidate - prefix;
            const compared = self.block[candidate_block..];
            const lookahead = self.block[block_position..];
            const Vector = @Vector(16, u8);
            while (length + 16 <= limit) : (length += 16) {
                const lhs: Vector = compared[length..][0..16].*;
                const rhs: Vector = lookahead[length..][0..16].*;
                const differing: u16 = @bitCast(lhs != rhs);
                if (differing != 0) {
                    length += @ctz(differing);
                    break;
                }
            } else {
                while (length < limit and compared[length] == lookahead[length]) : (length += 1) {}
            }
        } else {
            while (length + 8 <= limit) : (length += 8) {
                const diff = self.readVirtualWord(candidate + length) ^
                    std.mem.readInt(u64, self.block[block_position + length ..][0..8], .little);
                if (diff != 0) {
                    length += @as(usize, @intCast(@ctz(diff) >> 3));
                    break;
                }
            } else {
                while (length < limit and self.byteAt(candidate + length) == self.block[block_position + length]) : (length += 1) {}
            }
        }
        if (length < minimum) return .{};
        return .{ .length = length, .distance = position - candidate };
    }
};

test {
    _ = @import("controlled_source_tests.zig");
}
