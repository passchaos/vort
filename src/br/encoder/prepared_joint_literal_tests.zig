const std = @import("std");
const block_plan = @import("block_split_plan.zig");
const literal_plan = @import("literal_entropy_plan.zig");
const distance = @import("distance.zig");
const dictionary = @import("../static_dictionary.zig");

fn run(comptime Codec: type, allocator: std.mem.Allocator, recent: bool, modes: [2]u2, direct: u4) !void {
    const S = Codec.BrTestSupport;
    const P = S.PreparedJoint;
    const Command = S.command_plan.Command;
    var input: [144]u8 = undefined;
    @memcpy(input[0..4], dictionary.baseWord(4, 0).?);
    for (input[4..132], 0..) |*byte, i| byte.* = @truncate(i * 37 + (i >> 2));
    input[132] = input[128];
    input[133] = input[129];
    for (input[134..], 0..) |*byte, i| byte.* = @truncate(i * 73 + 19);
    const commands = [_]Command{
        .{ .insert_start = 0, .insert_len = 0, .copy_len = 4, .has_copy = true, .source = .static, .dictionary_address = 0, .dictionary_output_len = 4 },
        .{ .insert_start = 4, .insert_len = 128, .copy_len = 2, .distance = 4, .has_copy = true },
        .{ .insert_start = 134, .insert_len = 10 },
    };
    var lengths = [_]u32{ 45, 47, 46 };
    var types = [_]u8{ 0, 1, 0 };
    const blocks: block_plan.Plan = .{ .lengths = &lengths, .types = &types, .type_count = 2, .estimated_bits = 0 };
    var map: [128]u8 = undefined;
    for (&map, 0..) |*tree, i| tree.* = @intCast((i / 64) * 2 + i % 2);
    var joint = try literal_plan.Plan.initCopy(allocator, blocks, &modes, &map, 4, 138);
    defer joint.deinit(allocator);
    const options: P.Options = .{
        .window_bits = 16,
        .use_recent_distances = recent,
        .optimize_same_last_distance = false,
        .distance_parameters = distance.Parameters.init(0, direct),
        .adaptive_literal_split = &joint.block_plan,
        .literal_entropy_plan = &joint,
    };
    var stats: S.encoder_stats.PlannedEncodeStats = .{};
    const reference = try S.encodeCommandPlanWithOptionsAlloc(allocator, &input, &commands, null, &stats, options);
    defer allocator.free(reference);
    const prepared = try P.prepare(allocator, &input, &commands, options);
    defer prepared.deinit(allocator);
    try std.testing.expectEqual(reference.len, prepared.wire_len);
    const encoded = try P.emit(allocator, &input, &commands, options, prepared);
    defer allocator.free(encoded);
    try std.testing.expectEqualSlices(u8, reference, encoded);
    const decoded = try Codec.decodeStreamAllocExactSize(allocator, encoded, input.len);
    defer allocator.free(decoded);
    try std.testing.expectEqualSlices(u8, &input, decoded);

    var changed = options;
    changed.use_recent_distances = !recent;
    try std.testing.expectError(error.InvalidBlockPlan, P.emit(allocator, &input, &commands, changed, prepared));
    const copy = try allocator.dupe(u8, &input);
    defer allocator.free(copy);
    try std.testing.expectError(error.InvalidBlockPlan, P.emit(allocator, copy, &commands, options, prepared));
    const modes_len = joint.context_modes.len;
    joint.context_modes.len -= 1;
    try std.testing.expectError(error.InvalidBlockPlan, P.emit(allocator, &input, &commands, options, prepared));
    joint.context_modes.len = modes_len;
    const map_len = joint.context_map.len;
    joint.context_map.len -= 1;
    try std.testing.expectError(error.InvalidBlockPlan, P.emit(allocator, &input, &commands, options, prepared));
    joint.context_map.len = map_len;
}

pub fn parity(comptime Codec: type) !void {
    for ([_]bool{ false, true }) |recent| for ([_][2]u2{ .{ 0, 1 }, .{ 2, 3 }, .{ 3, 0 } }) |modes| for ([_]u4{ 0, 15 }) |direct| {
        try run(Codec, std.testing.allocator, recent, modes, direct);
    };
    try boundaries(Codec);
}

fn boundaries(comptime Codec: type) !void {
    const S = Codec.BrTestSupport;
    const P = S.PreparedJoint;
    const allocator = std.testing.allocator;
    var input: [65536]u8 = undefined;
    var commands: [256]S.command_plan.Command = undefined;
    for (&commands, 0..) |*command, i| {
        const start = i * 256;
        const inserted = 240 + i % 15;
        const offset = 1 + (i * 37) % 200;
        for (input[start..][0..inserted], 0..) |*byte, j| byte.* = @truncate(i * 37 + j * 13 + (j >> 3));
        for (inserted..256) |j| input[start + j] = input[start + j - offset];
        command.* = .{ .insert_start = start, .insert_len = inserted, .copy_len = 256 - inserted, .distance = offset, .has_copy = true };
    }
    var lengths: [16]u32 = undefined;
    var types: [16]u8 = undefined;
    var modes: [16]u2 = undefined;
    var map: [1024]u8 = undefined;
    for (&types, &modes, 0..) |*kind, *mode, i| {
        kind.* = @intCast(i);
        mode.* = @truncate(i);
    }
    for (&map, 0..) |*tree, i| tree.* = @intCast((i / 64) * 4 + i % 4);
    for ([_]usize{ 128, 129, 256 }) |command_count| {
        const source = input[0 .. command_count * 256];
        const plan = commands[0..command_count];
        var literal_count: usize = 0;
        for (plan) |command| literal_count += command.insert_len;
        @memset(&lengths, @intCast(literal_count / 16));
        lengths[15] += @intCast(literal_count % 16);
        var joint = try literal_plan.Plan.initCopy(allocator, .{ .lengths = &lengths, .types = &types, .type_count = 16, .estimated_bits = 0 }, &modes, &map, 64, literal_count);
        defer joint.deinit(allocator);
        for ([_]u5{ 10, 16, 24 }) |window_bits| {
            const options: P.Options = .{ .window_bits = window_bits, .use_recent_distances = true, .adaptive_literal_split = &joint.block_plan, .literal_entropy_plan = &joint };
            var stats: S.encoder_stats.PlannedEncodeStats = .{};
            const reference = try S.encodeCommandPlanWithOptionsAlloc(allocator, source, plan, null, &stats, options);
            defer allocator.free(reference);
            const prepared = try P.prepare(allocator, source, plan, options);
            defer prepared.deinit(allocator);
            try std.testing.expect(prepared.common.command_alphabet.len > 4);
            try std.testing.expect(prepared.common.distance_alphabet.len > 4);
            try std.testing.expectEqual(reference.len, prepared.wire_len);
            const wire = try P.emit(allocator, source, plan, options, prepared);
            defer allocator.free(wire);
            try std.testing.expectEqualSlices(u8, reference, wire);
            const decoded = try Codec.decodeStreamAllocExactSize(allocator, wire, source.len);
            defer allocator.free(decoded);
            try std.testing.expectEqualSlices(u8, source, decoded);
            P.resetCounters();
            try std.testing.expectEqual(null, try P.select(allocator, source, plan, &joint, window_bits, wire.len));
            try std.testing.expectEqual(null, try P.select(allocator, source, plan, &joint, window_bits, wire.len - 1));
            const winner = (try P.select(allocator, source, plan, &joint, window_bits, wire.len + 1)).?;
            defer allocator.free(winner);
            try std.testing.expectEqualSlices(u8, wire, winner);
            const counts = P.counters();
            try std.testing.expectEqual(3, counts.prepared);
            try std.testing.expectEqual(2, counts.skipped);
            try std.testing.expectEqual(1, counts.emitted);
        }
    }
}

pub fn failures(comptime Codec: type) !void {
    const Check = struct {
        fn check(allocator: std.mem.Allocator) !void {
            try run(Codec, allocator, true, .{ 2, 3 }, 15);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Check.check, .{});
}

pub fn publicParity(comptime Codec: type) !void {
    const P = Codec.BrTestSupport.PreparedJoint;
    var input: [4096]u8 = undefined;
    for (&input, 0..) |*byte, i| byte.* = @truncate((i * 37) ^ (i >> 4) ^ ((i / 512) * 13));
    P.resetCounters();
    defer P.materialized(false);
    for ([_]u4{ 8, 10, 11 }) |quality| {
        P.materialized(true);
        const reference = try Codec.encodePlannedStreamWithOptionsAlloc(std.testing.allocator, &input, .{ .quality = quality });
        defer std.testing.allocator.free(reference);
        P.materialized(false);
        const counted = try Codec.encodePlannedStreamWithOptionsAlloc(std.testing.allocator, &input, .{ .quality = quality });
        defer std.testing.allocator.free(counted);
        try std.testing.expectEqualSlices(u8, reference, counted);
    }
    const observed = P.counters();
    try std.testing.expect(observed.prepared != 0);
    try std.testing.expectEqual(observed.prepared, observed.skipped + observed.emitted);
}
