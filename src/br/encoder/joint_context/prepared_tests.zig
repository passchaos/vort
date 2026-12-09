const std = @import("std");
const block = @import("../block_split_plan.zig");
const distance = @import("../distance.zig");
const dictionary = @import("../../static_dictionary.zig");

fn compare(comptime Codec: type, allocator: std.mem.Allocator, input: []const u8, commands: anytype, plan: block.Plan, window_bits: u5, recent: bool, direct: u4) !void {
    const S = Codec.BrTestSupport;
    const P = S.PreparedJoint;
    const selected = (try P.chooseModel(allocator, input, commands, plan, .{ .max_tree_count = 4, .iterations = 1 })) orelse return error.TestUnexpectedResult;
    defer selected.deinit(allocator);
    const options: P.Options = .{
        .window_bits = window_bits,
        .use_recent_distances = recent,
        .optimize_same_last_distance = false,
        .distance_parameters = distance.Parameters.init(0, direct),
        .adaptive_literal_split = &selected.plan.block_plan,
        .literal_entropy_plan = &selected.plan,
    };
    var stats: S.encoder_stats.PlannedEncodeStats = .{};
    const oracle = try S.encodeCommandPlanWithOptionsAlloc(allocator, input, commands, null, &stats, options);
    defer allocator.free(oracle);
    const cold = try P.prepare(allocator, input, commands, options);
    defer cold.deinit(allocator);
    for ([_]bool{ false, true }) |shared| {
        const prepared = try P.prepareFromModel(allocator, input, commands, options, selected.model, if (shared) &cold.common else null);
        defer prepared.deinit(allocator);
        try std.testing.expect(prepared.borrowed_model == selected.model);
        try std.testing.expectEqual(shared, prepared.borrowed_common != null);
        try std.testing.expect(prepared.alphabets.ptr == selected.model.alphabetSlice().ptr);
        try std.testing.expect(prepared.context_map.tokens.ptr == selected.model.context_map.tokens.ptr);
        try std.testing.expectEqual(cold.header_bits, prepared.header_bits);
        try std.testing.expectEqual(cold.payload_bits, prepared.payload_bits);
        try std.testing.expectEqual(oracle.len, prepared.wire_len);
        const wire = try P.emit(allocator, input, commands, options, prepared);
        defer allocator.free(wire);
        try std.testing.expectEqualSlices(u8, oracle, wire);
        const decoded = try Codec.decodeStreamAllocExactSize(allocator, wire, input.len);
        defer allocator.free(decoded);
        try std.testing.expectEqualSlices(u8, input, decoded);
        if (shared) {
            cold.common.ready = false;
            try std.testing.expectError(error.InvalidBlockPlan, P.emit(allocator, input, commands, options, prepared));
            cold.common.ready = true;
        }
    }
    var changed = options;
    changed.window_bits = if (window_bits == 16) 17 else 16;
    try std.testing.expectError(error.InvalidBlockPlan, P.prepareFromModel(allocator, input, commands, changed, selected.model, &cold.common));
    const duplicate = try allocator.dupe(u8, input);
    defer allocator.free(duplicate);
    try std.testing.expectError(error.InvalidBlockPlan, P.prepareFromModel(allocator, duplicate, commands, options, selected.model, null));
}

fn dictionaryCase(comptime Codec: type, allocator: std.mem.Allocator, window_bits: u5, recent: bool, direct: u4) !void {
    const Command = Codec.BrTestSupport.command_plan.Command;
    var input: [4102]u8 = undefined;
    @memcpy(input[0..4], dictionary.baseWord(4, 0).?);
    for (input[4..2052], 0..) |*byte, i| byte.* = @intCast(i & 15);
    input[2052] = input[2048];
    input[2053] = input[2049];
    for (input[2054..], 0..) |*byte, i| byte.* = @intCast(224 + (i & 15));
    const commands = [_]Command{
        .{ .insert_start = 0, .insert_len = 0, .copy_len = 4, .has_copy = true, .source = .static, .dictionary_address = 0, .dictionary_output_len = 4 },
        .{ .insert_start = 4, .insert_len = 2048, .copy_len = 2, .distance = 4, .has_copy = true },
        .{ .insert_start = 2054, .insert_len = 2048 },
    };
    var lengths = [_]u32{ 1024, 1536, 1536 };
    var types = [_]u8{ 0, 1, 0 };
    try compare(Codec, allocator, &input, &commands, .{ .lengths = &lengths, .types = &types, .type_count = 2, .estimated_bits = 0 }, window_bits, recent, direct);
}

fn cacheBoundaries(comptime Codec: type) !void {
    const Command = Codec.BrTestSupport.command_plan.Command;
    var input: [129 * 32]u8 = undefined;
    var commands: [129]Command = undefined;
    for (&commands, 0..) |*command, i| {
        const start = i * 32;
        const inserted = 16 + i % 15;
        const offset = 1 + (i * 7) % 15;
        for (input[start..][0..inserted], 0..) |*byte, j| byte.* = @intCast((if (i < 64) @as(usize, 0) else 224) + (j & 15));
        for (inserted..32) |j| input[start + j] = input[start + j - offset];
        command.* = .{ .insert_start = start, .insert_len = inserted, .copy_len = 32 - inserted, .distance = offset, .has_copy = true };
    }
    for ([_]usize{ 128, 129 }) |count| {
        var literals: usize = 0;
        for (commands[0..count]) |command| literals += command.insert_len;
        var lengths = [_]u32{ @intCast(literals / 2), @intCast(literals - literals / 2) };
        var types = [_]u8{ 0, 1 };
        try compare(Codec, std.testing.allocator, input[0 .. count * 32], commands[0..count], .{ .lengths = &lengths, .types = &types, .type_count = 2, .estimated_bits = 0 }, 16, true, 15);
    }
}

/// Drive the production controller twice with the established off-grid
/// literal command group, retaining its actual adaptive/joint chooser result.
fn cachedController(comptime Codec: type) !void {
    const P = Codec.BrTestSupport.PreparedJoint;
    const F = P.Family;
    const allocator = std.testing.allocator;
    var input: [8192]u8 = undefined;
    const boundaries = [_]usize{ 901, 2305, 5179, 7001 };
    const regions = [_]usize{ 0, 1, 0, 2, 0 };
    const bases = [_]u8{ 0, 96, 192 };
    var region: usize = 0;
    for (&input, 0..) |*byte, i| {
        if (region < boundaries.len and i == boundaries[region]) region += 1;
        byte.* = bases[regions[region]] + @as(u8, @intCast(i & 31));
    }
    const commands = [_]F.Command{.{ .insert_start = 0, .insert_len = input.len }};
    const options: F.WireOptions = .{
        .try_adaptive_literal_split = true,
        .try_joint_literal_contexts = true,
        .try_literal_contexts = true,
        .try_clustered_literal_contexts = true,
        .try_recent_distances = true,
        .force_recent_distances = true,
        .reuse_literal_models = true,
        .window_bits = 16,
    };
    var stats: F.Stats = .{};
    P.reuseModels(false);
    defer P.reuseModels(true);
    const expected = try F.encodeLower(allocator, &input, &commands, options, null, &stats);
    defer allocator.free(expected);
    P.reuseModels(true);
    var owner = F.Owner.init(&input, &commands, 64 * 1024);
    defer owner.deinit(allocator);
    for (0..2) |_| {
        stats = .{};
        const wire = try F.encodeLower(allocator, &input, &commands, options, &owner, &stats);
        defer allocator.free(wire);
        try std.testing.expectEqualSlices(u8, expected, wire);
    }
    try std.testing.expectEqual(1, owner.counters.joint_model_captures);
    try std.testing.expect(owner.counters.joint_model_hits > 0);
    try std.testing.expect(owner.counters.retained_requested_bytes <= 64 * 1024);
    try std.testing.expect(owner.counters.retained_model_requested_bytes > 0);
    try std.testing.expect(owner.counters.retained_model_requested_bytes <= 128 * 1024);
}

pub fn run(comptime Codec: type) !void {
    for ([_]u5{ 16, 24 }) |window_bits| for ([_]bool{ false, true }) |recent| for ([_]u4{ 0, 15 }) |direct| {
        try dictionaryCase(Codec, std.testing.allocator, window_bits, recent, direct);
    };
    try cacheBoundaries(Codec);
    try cachedController(Codec);
    const Failure = struct {
        fn check(allocator: std.mem.Allocator) !void {
            try dictionaryCase(Codec, allocator, 16, true, 15);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Failure.check, .{});

    const P = Codec.BrTestSupport.PreparedJoint;
    var input: [16384]u8 = undefined;
    for (&input, 0..) |*byte, i| byte.* = @truncate((i * 37) ^ (i >> 4) ^ ((i / 512) * 13));
    defer P.reuseModels(true);
    P.resetCounters();
    for ([_]u4{ 8, 10, 11 }) |quality| {
        P.reuseModels(false);
        const baseline = try Codec.encodePlannedStreamWithOptionsAlloc(std.testing.allocator, &input, .{ .quality = quality });
        defer std.testing.allocator.free(baseline);
        P.reuseModels(true);
        const reused = try Codec.encodePlannedStreamWithOptionsAlloc(std.testing.allocator, &input, .{ .quality = quality });
        defer std.testing.allocator.free(reused);
        try std.testing.expectEqualSlices(u8, baseline, reused);
    }
    if (P.counters().models_reused == 0) return error.RetainedModelNotReached;
    if (P.counters().common_reused == 0) return error.SharedCommonNotReached;
    try @import("resource_tests.zig").run(Codec, &input);
}
