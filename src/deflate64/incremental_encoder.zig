const std = @import("std");
const core = @import("../core.zig");
const stored_encoder = @import("../deflate/incremental/encoder/stored.zig");
const blocks = @import("stream_blocks.zig");

pub const Error = core.Error || std.mem.Allocator.Error;

const Codec = struct {
    pub const Error = incremental_encoder.Error;
    pub const max_block_len: usize = std.math.maxInt(u16);

    pub const State = blocks.State;

    pub fn deinitState(_: *State, _: std.mem.Allocator) void {}

    pub fn resetState(state: *State) void {
        state.* = .{};
    }

    pub fn writeBlock(
        allocator: std.mem.Allocator,
        out: *std.ArrayList(u8),
        state: *State,
        block: []const u8,
        final: bool,
    ) incremental_encoder.Error!void {
        if (block.len > max_block_len) return error.InvalidBlockPlan;
        const required = blocks.pendingBytes(state.*, blocks.storedBits(state.*, block.len), false);
        try out.ensureUnusedCapacity(allocator, required);
        var writer: blocks.Writer = .{ .state = state.*, .output = out.unusedCapacitySlice()[0..required] };
        blocks.writeStored(&writer, block, final);
        std.debug.assert(writer.len == required);
        out.items.len += required;
        state.* = writer.state;
    }

    pub fn writePartialFlush(
        allocator: std.mem.Allocator,
        out: *std.ArrayList(u8),
        state: *State,
    ) incremental_encoder.Error!void {
        try writeBlock(allocator, out, state, "", false);
    }

    pub fn writeSyncFlush(
        allocator: std.mem.Allocator,
        out: *std.ArrayList(u8),
        state: *State,
    ) incremental_encoder.Error!void {
        try writeBlock(allocator, out, state, "", false);
    }
};

const incremental_encoder = @This();
pub const Encoder = stored_encoder.Encoder(Codec);
