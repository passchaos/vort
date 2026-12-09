const std = @import("std");
const testing = std.testing;
const pairs = @import("literal_pairs.zig");
const dispatch = @import("../decoder/prepared_dispatch.zig");

/// Independent batch oracle: advance a cursor by two only for a successful
/// pair, otherwise consume one literal. No pending-slot implementation reuse.
fn oracle(bits: []const u5, width: u5) pairs.PairStats {
    var result: pairs.PairStats = .{};
    for (bits) |value| {
        if (value > width) result.long_code_literals += 1;
    }
    var index: usize = 0;
    while (index < bits.len) {
        const first = bits[index];
        if (first == 0) {
            result.singleton_misses += 1;
        } else if (index + 1 < bits.len and bits[index + 1] != 0) {
            const second = bits[index + 1];
            if (@as(u8, first) + second <= width) {
                result.pairs += 1;
                index += 2;
                continue;
            }
            if (first > width or second > width) {
                result.long_code_misses += 1;
            } else result.wide_pair_misses += 1;
        }
        result.singles += 1;
        index += 1;
    }
    return result;
}

fn checkOracle(bits: []const u5) !pairs.Stats {
    var tracker = pairs.Tracker.init(7, .single_external_literal, 1, true, 8);
    tracker.beginRun();
    for (bits) |value| tracker.observe(value);
    const stats = tracker.finish();
    var ten = oracle(bits, 10);
    var eleven = oracle(bits, 11);
    ten.required_table_bytes = pairs.w10_bytes_per_tree;
    eleven.required_table_bytes = pairs.w11_bytes_per_tree;
    try testing.expectEqualDeep(ten, stats.w10);
    try testing.expectEqualDeep(eleven, stats.w11);
    try testing.expectEqual(@as(u64, @intCast(bits.len)), stats.literal_symbols);
    try testing.expectEqual(stats.literal_symbols, stats.eligible_literals);
    try testing.expectEqual(stats.eligible_literals, 2 * stats.w10.pairs + stats.w10.singles);
    try testing.expectEqual(stats.eligible_literals, 2 * stats.w11.pairs + stats.w11.singles);
    try testing.expectEqualDeep(stats, tracker.finish());
    return stats;
}

test "Brotli literal pairs match independent greedy oracle for every code-length triple" {
    for (0..16) |a| {
        for (0..16) |b| {
            for (0..16) |c| {
                const bits = [_]u5{ @intCast(a), @intCast(b), @intCast(c) };
                _ = try checkOracle(&bits);
            }
        }
    }
    _ = try checkOracle(&.{});
    _ = try checkOracle(&.{15});
}

test "Brotli literal pairs use separate greedy widths without overlapping successes" {
    const odd = try checkOracle(&.{ 4, 4, 4 });
    try testing.expectEqual(@as(u64, 1), odd.w10.pairs);
    try testing.expectEqual(@as(u64, 1), odd.w10.singles);
    const shifted = try checkOracle(&.{ 6, 5, 5, 6 });
    try testing.expectEqual(@as(u64, 1), shifted.w10.pairs);
    try testing.expectEqual(@as(u64, 2), shifted.w10.singles);
    try testing.expectEqual(@as(u64, 1), shifted.w10.wide_pair_misses);
    try testing.expectEqual(@as(u64, 2), shifted.w11.pairs);
    try testing.expectEqual(@as(u64, 0), shifted.w11.singles);
    try testing.expectEqual(@as(u64, 0), shifted.w11.wide_pair_misses);
}

test "Brotli literal pairs flush explicit and implicit run ends and block boundaries" {
    var tracker = pairs.Tracker.init(0, .external_generic, 2, true, 2);
    tracker.beginRun();
    tracker.observe(4);
    tracker.splitBlock();
    tracker.splitBlock(); // An empty segment does not inflate counts.
    tracker.observe(4);
    tracker.endRun();
    tracker.beginRun();
    tracker.observe(4);
    tracker.beginRun(); // Flush the preceding run even without endRun.
    tracker.observe(4);
    const stats = tracker.finish();
    try testing.expectEqual(@as(u64, 0), stats.w10.pairs);
    try testing.expectEqual(@as(u64, 4), stats.w10.singles);
    try testing.expectEqual(@as(u64, 0), stats.w11.pairs);
    try testing.expectEqual(@as(u64, 4), stats.w11.singles);
    try testing.expectEqual(@as(u64, 3), stats.runs);
    try testing.expectEqual(@as(u64, 4), stats.segments);
    try testing.expectEqual(@as(u64, 2), stats.max_run_literals);
    try testing.expectEqual(@as(u64, 1), stats.max_segment_literals);
    tracker.beginRun();
    tracker.splitBlock();
    tracker.endRun();
    try testing.expectEqualDeep(stats, tracker.finish());
}

test "Brotli literal pairs keep run maxima across splits and begin observations implicitly" {
    var tracker = pairs.Tracker.init(1, .external_auxiliary_postfix, 1, true, 1);
    tracker.observe(5);
    tracker.observe(5);
    tracker.splitBlock();
    tracker.observe(5);
    tracker.observe(5);
    tracker.observe(5);
    const stats = tracker.finish();
    try testing.expectEqual(@as(u64, 1), stats.runs);
    try testing.expectEqual(@as(u64, 2), stats.segments);
    try testing.expectEqual(@as(u64, 5), stats.max_run_literals);
    try testing.expectEqual(@as(u64, 3), stats.max_segment_literals);
    try testing.expectEqual(@as(u64, 2), stats.w10.pairs);
    try testing.expectEqual(@as(u64, 1), stats.w10.singles);
    tracker.observe(5); // finish sealed the preceding pending singleton.
    const resumed = tracker.finish();
    try testing.expectEqual(@as(u64, 2), resumed.runs);
    try testing.expectEqual(@as(u64, 2), resumed.w10.pairs);
    try testing.expectEqual(@as(u64, 2), resumed.w10.singles);
}

test "Brotli literal pairs exclude zero-bit singletons and classify long and wide misses" {
    const zero = try checkOracle(&.{ 4, 0, 4 });
    try testing.expectEqual(@as(u64, 0), zero.w10.pairs);
    try testing.expectEqual(@as(u64, 3), zero.w10.singles);
    try testing.expectEqual(@as(u64, 1), zero.w10.singleton_misses);
    const stats = try checkOracle(&.{ 15, 1, 10, 1, 11, 0, 1 });
    try testing.expectEqual(@as(u5, 15), stats.max_code_bits);
    try testing.expectEqual(@as(u64, 1), stats.code_length_histogram[0]);
    try testing.expectEqual(@as(u64, 3), stats.code_length_histogram[1]);
    try testing.expectEqual(@as(u64, 1), stats.code_length_histogram[10]);
    try testing.expectEqual(@as(u64, 1), stats.code_length_histogram[11]);
    try testing.expectEqual(@as(u64, 1), stats.code_length_histogram[15]);
    try testing.expectEqual(@as(u64, 2), stats.w10.long_code_literals);
    try testing.expectEqual(@as(u64, 2), stats.w10.long_code_misses);
    try testing.expectEqual(@as(u64, 2), stats.w10.wide_pair_misses);
    try testing.expectEqual(@as(u64, 1), stats.w11.long_code_literals);
    try testing.expectEqual(@as(u64, 1), stats.w11.long_code_misses);
    try testing.expectEqual(@as(u64, 1), stats.w11.wide_pair_misses);
}

test "Brotli literal pairs gate all routes independence and exact tree limits" {
    for (std.meta.tags(dispatch.Route)) |route| {
        const external = switch (route) {
            .single_external_literal, .external_auxiliary_zero_postfix, .external_auxiliary_postfix, .external_generic => true,
            else => false,
        };
        for ([_]bool{ false, true }) |independent| {
            for ([_]u16{ 0, 1, 3, 4, 256 }) |trees| {
                var tracker = pairs.Tracker.init(23, route, trees, independent, 3);
                tracker.beginRun();
                tracker.observe(5);
                tracker.observe(5);
                const stats = tracker.finish();
                const eligible = external and independent and trees != 0 and trees <= 3;
                try testing.expectEqual(@as(usize, 23), stats.meta_block_index);
                try testing.expectEqual(route, stats.route);
                try testing.expectEqual(pairs.Scope.inline_external, stats.scope);
                try testing.expectEqual(trees, stats.tree_count);
                try testing.expectEqual(independent, stats.context_independent);
                try testing.expectEqual(@as(u16, 3), stats.tree_limit);
                try testing.expectEqual(eligible, stats.eligible);
                try testing.expectEqual(@as(u64, 2), stats.literal_symbols);
                try testing.expectEqual(@as(u64, 2), stats.code_length_histogram[5]);
                try testing.expectEqual(@as(u64, 1), stats.runs);
                try testing.expectEqual(@as(u64, 1), stats.segments);
                try testing.expectEqual(@as(u64, 2), stats.max_run_literals);
                try testing.expectEqual(@as(u64, if (eligible) 2 else 0), stats.eligible_literals);
                try testing.expectEqual(@as(u64, if (eligible) 1 else 0), stats.w10.pairs);
                try testing.expectEqual(@as(u64, if (eligible) 1 else 0), stats.w11.pairs);
                try testing.expectEqual(if (eligible) @as(u64, trees) * 4096 else 0, stats.w10.required_table_bytes);
                try testing.expectEqual(if (eligible) @as(u64, trees) * 8192 else 0, stats.w11.required_table_bytes);
                if (!eligible) {
                    try testing.expectEqualDeep(pairs.PairStats{}, stats.w10);
                    try testing.expectEqualDeep(pairs.PairStats{}, stats.w11);
                }
            }
        }
    }
    var disabled = pairs.Tracker.init(0, .external_auxiliary_zero_postfix, 1, true, 0);
    disabled.observe(0);
    const stats = disabled.finish();
    try testing.expect(!stats.eligible);
    try testing.expectEqual(@as(u64, 1), stats.code_length_histogram[0]);
    try testing.expectEqual(@as(u64, 0), stats.w10.singleton_misses);
}

test "Brotli literal pairs explicit scopes preserve inline policy and admit bounded prepared routes" {
    for (std.meta.tags(dispatch.Route)) |route| {
        const external = switch (route) {
            .single_external_literal, .external_auxiliary_zero_postfix, .external_auxiliary_postfix, .external_generic => true,
            else => false,
        };
        for (std.meta.tags(pairs.Scope)) |scope| {
            for ([_]bool{ false, true }) |independent| {
                for ([_]u16{ 0, 1, 8, 64, 80, 256, 257 }) |trees| {
                    for ([_]u16{ 0, 8, 64, 80, 256 }) |limit| {
                        var tracker = pairs.Tracker.initWithScope(31, route, trees, independent, limit, scope);
                        tracker.beginRun();
                        tracker.observe(5);
                        tracker.observe(5);
                        const stats = tracker.finish();
                        const included = if (scope == .inline_external) external else route != .small_generic;
                        const eligible = included and independent and trees != 0 and trees <= limit;
                        try testing.expectEqual(scope, stats.scope);
                        try testing.expectEqual(route, stats.route);
                        try testing.expectEqual(eligible, stats.eligible);
                        try testing.expectEqual(@as(u64, 2), stats.literal_symbols);
                        try testing.expectEqual(@as(u64, if (eligible) 2 else 0), stats.eligible_literals);
                        try testing.expectEqual(@as(u64, if (eligible) 1 else 0), stats.w10.pairs);
                        try testing.expectEqual(@as(u64, if (eligible) 1 else 0), stats.w11.pairs);
                        try testing.expectEqual(if (eligible) @as(u64, trees) * 4096 else 0, stats.w10.required_table_bytes);
                        try testing.expectEqual(if (eligible) @as(u64, trees) * 8192 else 0, stats.w11.required_table_bytes);
                        if (scope == .inline_external) {
                            var legacy = pairs.Tracker.init(31, route, trees, independent, limit);
                            legacy.beginRun();
                            legacy.observe(5);
                            legacy.observe(5);
                            try testing.expectEqualDeep(legacy.finish(), stats);
                        }
                    }
                }
            }
        }
    }
    var invalid_limit = pairs.Tracker.initWithScope(0, .wide9_literal, 80, true, 257, .all_prepared);
    invalid_limit.observe(5);
    invalid_limit.observe(5);
    try testing.expect(!invalid_limit.finish().eligible);
}

test "Brotli literal pairs wide9 scope reports abstract W11 potential and preserves boundaries" {
    var tracker = pairs.Tracker.initWithScope(0, .wide9_literal, 80, true, 256, .all_prepared);
    tracker.beginRun();
    tracker.observe(9);
    tracker.observe(1); // W10 positive pairs cannot contain a code above nine.
    tracker.endRun();
    tracker.beginRun();
    tracker.observe(10);
    tracker.observe(1); // Abstract W11 pair; unavailable from a nine-bit root alone.
    tracker.endRun();
    tracker.beginRun();
    tracker.observe(5);
    tracker.splitBlock();
    tracker.observe(5);
    const stats = tracker.finish();
    try testing.expect(stats.eligible);
    try testing.expectEqual(pairs.Scope.all_prepared, stats.scope);
    try testing.expectEqual(dispatch.Route.wide9_literal, stats.route);
    try testing.expectEqual(pairs.PairCountInterpretation.abstract_greedy_two_code_potential, stats.pair_count_interpretation);
    try testing.expectEqual(@as(u5, 9), stats.w10_minimum_root_bits);
    try testing.expectEqual(@as(u5, 10), stats.w11_minimum_root_bits);
    try testing.expect(!stats.root_width_verified);
    try testing.expectEqual(@as(u64, 1), stats.w10.pairs);
    try testing.expectEqual(@as(u64, 4), stats.w10.singles);
    try testing.expectEqual(@as(u64, 2), stats.w11.pairs);
    try testing.expectEqual(@as(u64, 2), stats.w11.singles);
    try testing.expectEqual(@as(u64, 3), stats.runs);
    try testing.expectEqual(@as(u64, 4), stats.segments);
    var dependent = pairs.Tracker.initWithScope(1, .external_auxiliary_postfix, 6, false, 256, .all_prepared);
    dependent.observe(5);
    dependent.observe(5);
    const ineligible = dependent.finish();
    try testing.expect(!ineligible.eligible);
    try testing.expectEqual(@as(u64, 2), ineligible.literal_symbols);
    try testing.expectEqualDeep(pairs.PairStats{}, ineligible.w10);
    try testing.expectEqualDeep(pairs.PairStats{}, ineligible.w11);
}

test "Brotli literal pairs Stats serialize and parse as pointer-free JSON values" {
    for (std.meta.tags(pairs.Scope)) |scope| {
        var tracker = pairs.Tracker.initWithScope(9, .wide9_literal, 80, true, 256, scope);
        tracker.beginRun();
        tracker.observe(6);
        tracker.observe(5);
        tracker.observe(0);
        const stats = tracker.finish();
        const encoded = try std.json.Stringify.valueAlloc(testing.allocator, stats, .{});
        defer testing.allocator.free(encoded);
        const decoded = try std.json.parseFromSlice(pairs.Stats, testing.allocator, encoded, .{});
        defer decoded.deinit();
        try testing.expectEqualDeep(stats, decoded.value);
    }
}
