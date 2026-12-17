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
                    for ([_]bool{ false, true }) |profiled| {
                        var expected_profile: before_controls.Profile = .{};
                        var actual_profile: controls.Profile = .{};
                        const reps: [3]usize = switch (iteration % 4) {
                            0 => .{ 1, 4, 8 },
                            1 => .{ 0, 1, 2 },
                            2 => .{ 7, 3, 1 },
                            else => .{ 128, 64, 32 },
                        };
                        try before.planReuseWithIndex(&expected, gpa, expected_source, .{ .strategy = @enumFromInt(@intFromEnum(strategy)), .acceleration = acceleration, .search_budget = budget, .initial_repeated_offsets = reps, .profile = if (profiled) &expected_profile else null }, &before_scratch);
                        try after.planReuseWithIndex(&actual, gpa, actual_source, .{ .strategy = strategy, .acceleration = acceleration, .search_budget = budget, .initial_repeated_offsets = reps, .profile = if (profiled) &actual_profile else null }, &after_scratch);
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

test "prepared nonprefix probes preserve exact records profiles windows and lazy tails" {
    const gpa = std.testing.allocator;
    var expected: std.ArrayList(before.Record) = .empty;
    defer expected.deinit(gpa);
    var actual: std.ArrayList(after.Record) = .empty;
    defer actual.deinit(gpa);
    var before_scratch: before.IndexScratch = .{};
    defer before_scratch.deinit(gpa);
    var after_scratch: after.IndexScratch = .{};
    defer after_scratch.deinit(gpa);
    var block: [65]u8 = undefined;
    for ([_]controls.Strategy{ .greedy, .lazy, .optimal }) |strategy| {
        for (1..9) |window| {
            for ([_]usize{ 0, 1, 2, 3, 7, 8, 9, 15, 16, 17, 31, 32, 33, 63, 64, 65 }) |size| {
                for ([_]usize{ 0, 1, 2, 3, 7, 16, controls.legacy_search_budget }) |budget| {
                    for ([_][3]usize{ .{ 0, 0, 0 }, .{ 1, 4, 8 }, .{ 8, 4, 1 } }) |reps| {
                        for (&block, 0..) |*byte, i| byte.* = @intCast(i % window);
                        if (size > 8) block[size - 1] = 255;
                        for ([_]bool{ false, true }) |profiled| {
                            var expected_profile: before_controls.Profile = .{};
                            var actual_profile: controls.Profile = .{};
                            try before.planReuseWithIndex(&expected, gpa, before.Source.init("", "", block[0..size], window), .{ .strategy = @enumFromInt(@intFromEnum(strategy)), .search_budget = budget, .initial_repeated_offsets = reps, .profile = if (profiled) &expected_profile else null }, &before_scratch);
                            try after.planReuseWithIndex(&actual, gpa, after.Source.init("", "", block[0..size], window), .{ .strategy = strategy, .search_budget = budget, .initial_repeated_offsets = reps, .profile = if (profiled) &actual_profile else null }, &after_scratch);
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
    }
}

test "prepared matcher profile alias exactly follows current baseline records and every field" {
    const gpa = std.testing.allocator;
    var expected: std.ArrayList(before.Record) = .empty;
    defer expected.deinit(gpa);
    var actual: std.ArrayList(after.Record) = .empty;
    defer actual.deinit(gpa);
    var before_scratch: before.IndexScratch = .{};
    defer before_scratch.deinit(gpa);
    var after_scratch: after.IndexScratch = .{};
    defer after_scratch.deinit(gpa);
    for ([_]controls.Strategy{ .greedy, .lazy, .optimal }) |strategy| {
        for ([_]usize{ 1, 2, 3, 7, 16, controls.legacy_search_budget }) |budget| {
            var expected_profile: before_controls.Profile = .{};
            var actual_profile: controls.Profile = .{};
            const expected_counter = @offsetOf(before_controls.Profile, "candidate_checks");
            const actual_counter = @offsetOf(controls.Profile, "candidate_checks");
            const expected_block = std.mem.asBytes(&expected_profile)[expected_counter - 8 .. expected_counter + 32];
            const actual_block = std.mem.asBytes(&actual_profile)[actual_counter - 8 .. actual_counter + 32];
            try before.planReuseWithIndex(&expected, gpa, before.Source.init("", "", expected_block, 64), .{ .strategy = @enumFromInt(@intFromEnum(strategy)), .search_budget = budget, .profile = &expected_profile }, &before_scratch);
            try after.planReuseWithIndex(&actual, gpa, after.Source.init("", "", actual_block, 64), .{ .strategy = strategy, .search_budget = budget, .profile = &actual_profile }, &after_scratch);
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
