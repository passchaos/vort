//! Brotli WBITS grammar shared by whole-buffer and incremental readers.
const core = @import("../../core.zig");

pub const Info = struct {
    bits: u5,
    large: bool = false,
};

pub const State = enum {
    first,
    low,
    tail,
    large_marker,
    large_bits,

    /// Preserve the next field across incomplete input.
    pub fn read(self: *State, reader: anytype, allow_large: bool) core.Error!Info {
        while (true) switch (self.*) {
            .first => {
                if (try reader.readBits(u1, 1) == 0) return .{ .bits = 16 };
                self.* = .low;
            },
            .low => {
                const low = try reader.readBits(u3, 3);
                if (low != 0) return .{ .bits = @as(u5, low) + 17 };
                self.* = .tail;
            },
            .tail => {
                const tail = try reader.readBits(u3, 3);
                if (tail != 1) return .{ .bits = if (tail == 0) 17 else @as(u5, tail) + 8 };
                if (!allow_large) return error.CorruptFrame;
                self.* = .large_marker;
            },
            .large_marker => {
                if (try reader.readBits(u1, 1) != 0) return error.CorruptFrame;
                self.* = .large_bits;
            },
            .large_bits => {
                const bits = try reader.readBits(u6, 6);
                if (bits < 10 or bits > 30) return error.CorruptFrame;
                return .{ .bits = @intCast(bits), .large = true };
            },
        };
    }
};

pub fn read(reader: anytype, allow_large: bool) core.Error!Info {
    var state: State = .first;
    return state.read(reader, allow_large);
}

pub fn admit(info: Info, maximum: ?u5) error{ InvalidBlockPlan, OutputLimitExceeded }!void {
    const limit = maximum orelse return;
    if (limit < 10 or limit > 30) return error.InvalidBlockPlan;
    if (info.bits > limit) return error.OutputLimitExceeded;
}
