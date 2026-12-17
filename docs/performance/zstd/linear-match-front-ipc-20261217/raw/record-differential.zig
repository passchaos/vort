const std = @import("std");
const before = @import("baseline-src/zstd/match/controlled_search.zig");
const after = @import("src/zstd/match/controlled_search.zig");
const controls = @import("src/zstd/encode/controls.zig");
const before_controls = @import("baseline-src/zstd/encode/controls.zig");
test "baseline and candidate records all profile fields budgets reps retained scratch" {
    const gpa = std.testing.allocator;
    var before_scratch: before.IndexScratch = .{};
    defer before_scratch.deinit(gpa);
    var after_scratch: after.IndexScratch = .{};
    defer after_scratch.deinit(gpa);
    var expected: std.ArrayList(before.Record) = .empty;
    defer expected.deinit(gpa);
    var actual: std.ArrayList(after.Record) = .empty;
    defer actual.deinit(gpa);
    var random = std.Random.DefaultPrng.init(0x20261217);
    var dictionary: [17]u8 = undefined;
    var history: [13]u8 = undefined;
    var block: [71]u8 = undefined;
    for ([_]controls.Strategy{ .greedy, .lazy, .optimal }) |strategy| {
        for ([_]u32{ 1, 2, 7, controls.max_acceleration, 1 }) |acceleration| {
            for (0..128) |iteration| {
                for ([_]usize{ controls.legacy_search_budget, 0, 1, 2, 3, 7, 16 }) |budget| {
                    for (&dictionary) |*byte| byte.* = 'a' + random.random().uintLessThan(u8, 4);
                    for (&history) |*byte| byte.* = 'a' + random.random().uintLessThan(u8, 4);
                    for (&block) |*byte| byte.* = 'a' + random.random().uintLessThan(u8, 4);
                    if (iteration % 3 == 0) @memset(block[3..], block[2]);
                    const dict = dictionary[0..if (iteration % 4 == 0) 0 else iteration % 18];
                    const hist = history[0..if (iteration % 4 == 0) 0 else (iteration * 3) % 14];
                    const bytes = block[0 .. iteration % 72];
                    const window = 1 + iteration % 128;
                    const expected_source = before.Source.init(dict, hist, bytes, window);
                    const actual_source = after.Source.init(dict, hist, bytes, window);
                    var expected_profile: before_controls.Profile = .{};
                    var actual_profile: controls.Profile = .{};
                    const reps: [3]usize = switch (iteration % 4) {
                        0 => .{ 1, 4, 8 },
                        1 => .{ 0, 1, 2 },
                        2 => .{ 7, 3, 1 },
                        else => .{ 128, 64, 32 },
                    };
                    try before.planReuseWithIndex(&expected, gpa, expected_source, .{ .strategy = @enumFromInt(@intFromEnum(strategy)), .acceleration = acceleration, .search_budget = budget, .initial_repeated_offsets = reps, .profile = &expected_profile }, &before_scratch);
                    try after.planReuseWithIndex(&actual, gpa, actual_source, .{ .strategy = strategy, .acceleration = acceleration, .search_budget = budget, .initial_repeated_offsets = reps, .profile = &actual_profile }, &after_scratch);
                    inline for (std.meta.fields(controls.Profile)) |field|
                        try equalValue(@field(expected_profile, field.name), @field(actual_profile, field.name));
                    try std.testing.expectEqual(expected.items.len, actual.items.len);
                    for (expected.items, actual.items) |left, right| {
                        inline for (std.meta.fields(before.Record)) |field|
                            try std.testing.expectEqual(@field(left, field.name), @field(right, field.name));
                    }
                }
            }
        }
    }
}

fn equalValue(left: anytype, right: anytype) !void {
    switch (@typeInfo(@TypeOf(left))) {
        .@"enum" => try std.testing.expectEqual(@intFromEnum(left), @intFromEnum(right)),
        .optional => if (left) |value| {
            try std.testing.expect(right != null);
            try equalValue(value, right.?);
        } else try std.testing.expect(right == null),
        else => try std.testing.expectEqual(left, right),
    }
}
