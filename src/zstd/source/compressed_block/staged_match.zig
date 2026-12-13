//! Resolve matches while the current block is separate from the history ring.
const std = @import("std");
const core = @import("../../../core.zig");
const history_workspace = @import("../../decode/history_workspace.zig");
const match_copy = @import("../../sequence/match_copy.zig");

pub const Block = struct {
    bytes: []u8,
    history: *const history_workspace.Binding,
    dictionary: []const u8,
    frame_decoded: core.StreamCount,
    start: usize = 0,

    pub inline fn copyMatch(self: Block, window: usize, written: *usize, distance: usize, len: usize) core.Error!void {
        if (self.dictionary.len == 0 and distance != 0) {
            if (distance <= written.*) {
                // Block admission bounds the staged prefix by the window.
                std.debug.assert(written.* <= window);
                match_copy.append(self.bytes, written, written.* - distance, len);
                return;
            }
            if (distance <= window) {
                const back = distance - written.*;
                const seed = @min(len, back);
                try self.history.copyBack(back, self.bytes[written.*..][0..seed]);
                written.* += seed;
                if (seed < len)
                    match_copy.append(self.bytes, written, 0, len - seed);
                return;
            }
        }
        const available = try self.history.availableLenWithCurrent(self.dictionary.len, self.frame_decoded, written.*);
        _ = std.math.add(usize, available, len) catch return error.IntegerOverflow;
        if (distance == 0 or distance > available) return error.InvalidMatch;
        try self.history.copyMatch(self.dictionary, self.bytes, written, 0, self.frame_decoded, distance, len);
    }
};
