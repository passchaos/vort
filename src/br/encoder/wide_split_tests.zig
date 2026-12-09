const std = @import("std");
const distance = @import("distance.zig");
const block_split = @import("block_split_plan.zig");
const literal_entropy = @import("literal_entropy_plan.zig");

const Shape = enum { literal_fixed, command_fixed, distance_fixed, all_fixed, all_adaptive, joint };

fn Fixture(comptime Codec: type) type {
    return struct {
        const Self = @This();
        storage: []u8,
        input: []u8,
        commands: []Codec.BrTestSupport.command_plan.Command,
        literals: usize,

        fn init(allocator: std.mem.Allocator, small: bool) !Self {
            const prefix: usize = if (small) 128 else (1 << 18) + 128;
            const copies: usize = if (small) 6 else 16;
            const storage = try allocator.alloc(u8, prefix + copies * 21 + 3);
            errdefer allocator.free(storage);
            const commands = try allocator.alloc(Codec.BrTestSupport.command_plan.Command, copies + 1);
            errdefer allocator.free(commands);
            for (storage[0..prefix], 0..) |*byte, i| byte.* = @truncate(i *% 31 ^ (i >> 5) ^ (i >> 13));
            var cursor = prefix;
            var literals = prefix;
            for (commands[0..copies], 0..) |*command, i| {
                const insert_start = if (i == 0) 0 else cursor;
                const inserted = 1 + i % 3;
                for (storage[cursor..][0..inserted], 0..) |*byte, j| byte.* = @truncate(i * 19 + j * 23);
                cursor += inserted;
                literals += inserted;
                const length = 3 + (i % 4) * 5;
                const offset = if (small) 32 + (i % 5) * 7 else (1 << 18) - (i % 5) * 257;
                command.* = .{
                    .insert_start = insert_start,
                    .insert_len = inserted + if (i == 0) prefix else @as(usize, 0),
                    .copy_len = length,
                    .distance = offset,
                    .has_copy = true,
                };
                for (0..length) |j| storage[cursor + j] = storage[cursor + j - offset];
                cursor += length;
            }
            @memcpy(storage[cursor..][0..3], "end");
            commands[copies] = .{ .insert_start = cursor, .insert_len = 3 };
            cursor += 3;
            literals += 3;
            return .{ .storage = storage, .input = storage[0..cursor], .commands = commands, .literals = literals };
        }

        fn deinit(self: Self, allocator: std.mem.Allocator) void {
            allocator.free(self.storage);
            allocator.free(self.commands);
        }
    };
}

fn encode(comptime Codec: type, allocator: std.mem.Allocator, fixture: Fixture(Codec), parameters: distance.Parameters, shape: Shape) ![]u8 {
    const S = Codec.BrTestSupport;
    const function = @typeInfo(@TypeOf(S.encodeCommandPlanWithOptionsAlloc)).@"fn";
    const Options = function.params[function.params.len - 1].type.?;
    var options: Options = .{
        .window_bits = 20,
        .distance_parameters = parameters,
        .use_recent_distances = false,
        .optimize_same_last_distance = false,
    };
    const lq = fixture.literals / 4;
    var literal_lengths = [_]u32{ @intCast(lq), @intCast(lq), @intCast(lq), @intCast(fixture.literals - 3 * lq) };
    var literal_types = [_]u8{ 0, 1, 0, 2 };
    const literal_plan: block_split.Plan = .{ .lengths = &literal_lengths, .types = &literal_types, .type_count = 3, .estimated_bits = 0 };
    const cq = fixture.commands.len / 3;
    var command_lengths = [_]u32{ @intCast(cq), @intCast(cq), @intCast(fixture.commands.len - 2 * cq) };
    var command_types = [_]u8{ 0, 1, 0 };
    const command_plan: block_split.Plan = .{ .lengths = &command_lengths, .types = &command_types, .type_count = 2, .estimated_bits = 0 };
    // Recent-distance coding is disabled, so each applied copy consumes one
    // distance symbol and the terminal insert-only command consumes none.
    const copies = fixture.commands.len - 1;
    const dq = copies / 3;
    var distance_lengths = [_]u32{ @intCast(dq), @intCast(dq), @intCast(copies - 2 * dq) };
    var distance_types = [_]u8{ 0, 1, 0 };
    const distance_plan: block_split.Plan = .{ .lengths = &distance_lengths, .types = &distance_types, .type_count = 2, .estimated_bits = 0 };
    var modes = [_]u2{ 0, 2, 3 };
    var map: [3 * 64]u8 = undefined;
    for (&map, 0..) |*tree, i| tree.* = @intCast((i / 64 + i) % 4);
    const joint: literal_entropy.Plan = .{ .block_plan = literal_plan, .context_modes = &modes, .context_map = &map, .tree_count = 4 };

    switch (shape) {
        .literal_fixed => options.literal_split = .{ .split = fixture.literals / 2, .savings_bits = 0 },
        .command_fixed => options.command_split = .{ .split = fixture.commands.len / 2, .savings_bits = 0 },
        .distance_fixed => options.distance_split = .{ .split = copies / 2, .savings_bits = 0 },
        .all_fixed => {
            options.literal_split = .{ .split = fixture.literals / 2, .savings_bits = 0 };
            options.command_split = .{ .split = fixture.commands.len / 2, .savings_bits = 0 };
            options.distance_split = .{ .split = copies / 2, .savings_bits = 0 };
        },
        .all_adaptive, .joint => {
            options.adaptive_literal_split = &literal_plan;
            options.adaptive_command_split = &command_plan;
            options.adaptive_distance_split = &distance_plan;
            if (shape == .joint) options.literal_entropy_plan = &joint;
        },
    }
    var stats: S.encoder_stats.PlannedEncodeStats = .{};
    return S.encodeCommandPlanWithOptionsAlloc(allocator, fixture.input, fixture.commands, null, &stats, options);
}

pub fn check(comptime Codec: type) !void {
    const allocator = std.testing.allocator;
    const fixture = try Fixture(Codec).init(allocator, false);
    defer fixture.deinit(allocator);
    for (1..4) |postfix| for ([_]u4{ 0, 3, 15 }) |direct| {
        const parameters = distance.Parameters.init(@intCast(postfix), direct);
        inline for (std.meta.tags(Shape)) |shape| {
            const wire = try encode(Codec, allocator, fixture, parameters, shape);
            defer allocator.free(wire);
            const again = try encode(Codec, allocator, fixture, parameters, shape);
            defer allocator.free(again);
            try std.testing.expectEqualSlices(u8, wire, again);
            const decoded = try Codec.decodeStreamAllocExactSize(allocator, wire, fixture.input.len);
            defer allocator.free(decoded);
            try std.testing.expectEqualSlices(u8, fixture.input, decoded);
            const summary = try Codec.summarizeStreamAlloc(allocator, wire);
            try std.testing.expect(!summary.large_window);
            try std.testing.expectEqual(@as(u2, @intCast(postfix)), summary.max_distance_postfix_bits);
            try std.testing.expectEqual(@as(u16, direct) << @intCast(postfix), summary.max_direct_distance_codes);
            try std.testing.expectEqual(@as(usize, 1 << 18), summary.max_lz77_distance);
            const literal_count: usize = switch (shape) {
                .literal_fixed, .all_fixed => 2,
                .all_adaptive, .joint => 3,
                else => 1,
            };
            const command_count: usize = switch (shape) {
                .command_fixed, .all_fixed, .all_adaptive, .joint => 2,
                else => 1,
            };
            const distance_count: usize = switch (shape) {
                .distance_fixed, .all_fixed, .all_adaptive, .joint => 2,
                else => 1,
            };
            try std.testing.expectEqual(literal_count, summary.max_literal_block_types);
            try std.testing.expectEqual(command_count, summary.max_command_block_types);
            try std.testing.expectEqual(distance_count, summary.max_distance_block_types);
            if (shape == .joint) try std.testing.expectEqual(@as(usize, 4), summary.max_literal_context_trees);
        }
    };
}

pub fn allocationFailures(comptime Codec: type) !void {
    const fixture = try Fixture(Codec).init(std.testing.allocator, true);
    defer fixture.deinit(std.testing.allocator);
    const Check = struct {
        fn run(allocator: std.mem.Allocator, sample: Fixture(Codec)) !void {
            const wire = try encode(Codec, allocator, sample, distance.Parameters.init(3, 15), .joint);
            defer allocator.free(wire);
            const decoded = try Codec.decodeStreamAllocExactSize(allocator, wire, sample.input.len);
            defer allocator.free(decoded);
            try std.testing.expectEqualSlices(u8, sample.input, decoded);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Check.run, .{fixture});
}
