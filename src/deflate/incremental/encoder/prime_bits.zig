//! Raw encoder output priming shares the normal pending bytes and bit tail.
const std = @import("std");
const core = @import("../../../core.zig");
const BitWriter = @import("../../../bitstream.zig").BitWriter;

pub fn validate(encoder: anytype, bit_count: u5) core.Error!void {
    if (bit_count > 16) return error.InvalidBlockPlan;
    if (encoder.total_input != 0 or encoder.total_output != 0 or
        encoder.priming_closed or encoder.finishing or encoder.done)
        return error.InvalidStreamState;
}

pub fn append(allocator: std.mem.Allocator, pending: *std.ArrayList(u8), tail: anytype, bit_count: u5, value: u16) (core.Error || std.mem.Allocator.Error)!void {
    var writer: BitWriter = .{
        .bytes = pending.*,
        .scratch = @intCast(tail.scratch),
        .bit_index = tail.bit_index,
    };
    try writer.writeBits(allocator, value, bit_count);
    pending.* = writer.bytes;
    tail.scratch = writer.scratch;
    tail.bit_index = writer.bit_index;
}
