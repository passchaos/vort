const std = @import("std");
const static_dictionary = @import("../static_dictionary.zig");

fn fixture(comptime Codec: type, allocator: std.mem.Allocator) ![]u8 {
    const S = Codec.BrTestSupport;
    const commands = [_]S.command_plan.Command{
        .{ .insert_start = 0, .insert_len = 16, .copy_len = 2, .distance = 16, .has_copy = true },
        .{ .insert_start = 18, .insert_len = 0, .copy_len = 3, .distance = 16, .has_copy = true },
        .{ .insert_start = 21, .insert_len = 3 },
    };
    var stats: S.encoder_stats.PlannedEncodeStats = .{};
    return S.encodeCommandPlanWithOptionsAlloc(allocator, "abcdefghijklmnopabcdeXYZ", &commands, null, &stats, .{
        .window_bits = 16,
        .use_recent_distances = true,
        .optimize_same_last_distance = false,
    });
}

pub fn contracts(comptime Codec: type) !void {
    const allocator = std.testing.allocator;
    const Rewrite = Codec.BrTestSupport.CommandRewrite;
    const input = "abcdefghijklmnopabcdeXYZ";
    const wire = try fixture(Codec, allocator);
    defer allocator.free(wire);
    const plan = try Rewrite.collect(allocator, input, wire);
    defer plan.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 3), plan.commands.len);
    try std.testing.expectEqual(@as(usize, 1), plan.stats.copy_len_2);
    try std.testing.expectEqual(@as(usize, 1), plan.stats.copy_len_3);
    try std.testing.expectEqual(@as(usize, 19), plan.stats.literals);
    try std.testing.expectEqual(@as(u64, wire.len * 8), plan.stats.bits());
    const rewritten = try Rewrite.encode(allocator, input, plan.commands, 11, plan.window_bits);
    defer allocator.free(rewritten);
    const observed = try Rewrite.collect(allocator, input, rewritten);
    defer observed.deinit(allocator);
    try std.testing.expect(Rewrite.sameCommands(plan.commands, observed.commands));
    try std.testing.expectEqual(@as(u64, rewritten.len * 8), observed.stats.bits());

    var wrong = input.*;
    wrong[0] ^= 1;
    try std.testing.expectError(error.ProbeInputMismatch, Rewrite.collect(allocator, &wrong, wire));
    try std.testing.expectError(error.ProbeInputSize, Rewrite.collect(allocator, "", wire));
    for (0..wire.len) |cut| {
        if (Rewrite.collect(allocator, input, wire[0..cut])) |unexpected| {
            unexpected.deinit(allocator);
            return error.TestUnexpectedResult;
        } else |_| {}
    }
}

pub fn dictionary(comptime Codec: type) !void {
    const allocator = std.testing.allocator;
    const S = Codec.BrTestSupport;
    const input = static_dictionary.baseWord(4, 0).?;
    const commands = [_]S.command_plan.Command{.{
        .insert_start = 0,
        .insert_len = 0,
        .copy_len = 4,
        .has_copy = true,
        .source = .static,
        .dictionary_address = 0,
        .dictionary_output_len = 4,
    }};
    var stats: S.encoder_stats.PlannedEncodeStats = .{};
    const wire = try S.encodeCommandPlanWithOptionsAlloc(allocator, input, &commands, null, &stats, .{ .window_bits = 16 });
    defer allocator.free(wire);
    const plan = try S.CommandRewrite.collect(allocator, input, wire);
    defer plan.deinit(allocator);
    try std.testing.expect(S.CommandRewrite.sameCommands(&commands, plan.commands));
    try std.testing.expectEqual(@as(usize, 1), plan.stats.dictionary_copies);
    try std.testing.expectEqual(@as(usize, 4), plan.stats.dictionary_bytes);
    try std.testing.expectEqual(@as(usize, 0), plan.stats.literals);
    try std.testing.expect(plan.joint == null);
}

pub fn allocationFailures(comptime Codec: type) !void {
    const wire = try fixture(Codec, std.testing.allocator);
    defer std.testing.allocator.free(wire);
    const Check = struct {
        fn run(allocator: std.mem.Allocator, encoded: []const u8) !void {
            const plan = try Codec.BrTestSupport.CommandRewrite.collect(allocator, "abcdefghijklmnopabcdeXYZ", encoded);
            defer plan.deinit(allocator);
            try std.testing.expectEqual(@as(usize, 3), plan.commands.len);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Check.run, .{wire});
}
