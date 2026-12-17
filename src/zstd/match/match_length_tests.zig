const std = @import("std");
const lengths = @import("match_length.zig");
const source_mod = @import("controlled_source.zig");
const Source = source_mod.Source;

fn scalar(source: Source, position: usize, candidate: usize) source_mod.Match {
    const absolute = source.prefixLen() + position;
    if (candidate >= absolute or absolute - candidate > source.window_len or source.block.len - position < 3) return .{};
    var length: usize = 0;
    while (length < source.block.len - position and source.byteAt(candidate + length) == source.block[position + length]) : (length += 1) {}
    return if (length >= 3) .{ .length = length, .distance = absolute - candidate } else .{};
}

fn check(source: Source, position: usize, candidate: usize) !void {
    const expected = scalar(source, position, candidate);
    const actual = lengths.matchAtLinear(source, position, candidate);
    try std.testing.expectEqual(expected.length, actual.length);
    try std.testing.expectEqual(expected.distance, actual.distance);
    const outlined = lengths.matchAt(source, position, candidate);
    try std.testing.expectEqual(expected.length, outlined.length);
    try std.testing.expectEqual(expected.distance, outlined.distance);
    const oracle = source.match(position, candidate, 3);
    try std.testing.expectEqual(expected.length, oracle.length);
    try std.testing.expectEqual(expected.distance, oracle.distance);
    if (source.prefixLen() == 0 and source.block.len - position >= 8 and candidate < position and position - candidate <= source.window_len) {
        const query_word = std.mem.readInt(u64, source.block[position..][0..8], .little);
        const prepared = lengths.matchAtPrepared(source.block, position, candidate, position - candidate, query_word);
        try std.testing.expectEqual(expected.length, prepared.length);
        try std.testing.expectEqual(expected.distance, prepared.distance);
    }
}

test "match length first word lanes and second word SIMD tail mismatch edges" {
    var block: [192]u8 = undefined;
    for ([_]usize{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 15, 16, 31, 32, 47, 48, 63, 64, 95, 96 }) |lane| {
        @memset(&block, 'a');
        if (lane < 96) block[96 + lane] = 'b';
        const source = Source.init("", "", &block, 192);
        try check(source, 96, 0);
        const expected_length = if (lane < 3) 0 else lane;
        try std.testing.expectEqual(expected_length, lengths.matchAtLinear(source, 96, 0).length);
    }
}

test "match length remaining zero through nine and SIMD edges" {
    var block: [161]u8 = undefined;
    for ([_]usize{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 15, 16, 17, 31, 32, 33, 47, 48, 49, 63, 64, 65 }) |remaining| {
        for (0..remaining + 1) |mismatch| {
            @memset(&block, 'a');
            if (mismatch < remaining) block[96 + mismatch] = 'b';
            try check(Source.init("", "", block[0 .. 96 + remaining], 192), 96, 0);
        }
    }
}

test "match length overlapping distances one through eight" {
    var block: [81]u8 = undefined;
    for (1..9) |distance| {
        for (0..66) |mismatch| {
            @memset(&block, 'a');
            if (mismatch < 65) block[16 + mismatch] = 'b';
            try check(Source.init("", "", &block, 128), 16, 16 - distance);
        }
    }
}

test "match length dictionary history combinations cross exact span boundaries" {
    var dictionary: [32]u8 = undefined;
    var history: [32]u8 = undefined;
    var block: [74]u8 = undefined;
    @memset(&dictionary, 'a');
    @memset(&history, 'a');
    for ([_]usize{ 0, 1, 7, 8, 15, 16, 31, 32 }) |dict_len| {
        for ([_]usize{ 0, 1, 7, 8, 15, 16, 31, 32 }) |hist_len| {
            for ([_]usize{ 0, 1, 2, 3, 7, 8, 9, 15, 16, 31, 32, 47, 48, 63, 64, 65 }) |mismatch| {
                @memset(&block, 'a');
                if (mismatch < 65) block[9 + mismatch] = 'b';
                const source = Source.init(dictionary[0..dict_len], history[0..hist_len], &block, 192);
                for (0..source.prefixLen() + 9) |candidate| try check(source, 9, candidate);
            }
        }
    }
}

test "match length window exact pass fail and candidate guards" {
    const block = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    for ([_][]const u8{ "", "aaaaaaa" }) |dictionary| {
        for ([_][]const u8{ "", "aaaaaaaa" }) |history| {
            var source: Source = .{ .dictionary = dictionary, .history = history, .block = block, .window_len = 128 };
            const position = 16;
            const absolute = source.prefixLen() + position;
            for (1..absolute + 1) |distance| {
                source.window_len = distance;
                try check(source, position, absolute - distance);
                try std.testing.expectEqual(@as(usize, 48), lengths.matchAtLinear(source, position, absolute - distance).length);
                source.window_len = distance - 1;
                try check(source, position, absolute - distance);
                try std.testing.expectEqual(@as(usize, 0), lengths.matchAtLinear(source, position, absolute - distance).length);
            }
            try check(source, position, absolute);
            try check(source, position, absolute + 1);
        }
    }
}

test "outlined optimal matcher keeps full maximum and exact shared probe allowance" {
    const search = @import("controlled_search.zig");
    const controls = @import("../encode/controls.zig");
    const gpa = std.testing.allocator;
    var block: [130]u8 = undefined;
    @memset(&block, 'a');
    const source = Source.init("", "", &block, 256);
    const maximum = lengths.matchAt(source, 1, 0);
    try std.testing.expectEqual(@as(usize, 129), maximum.length);
    try std.testing.expectEqual(@as(usize, 1), maximum.distance);
    try check(source, 1, 0);
    var records: std.ArrayList(search.Record) = .empty;
    defer records.deinit(gpa);
    var scratch: search.IndexScratch = .{};
    defer scratch.deinit(gpa);
    for ([_]usize{ 0, 1, 2, 3, 7, 16, controls.legacy_search_budget }) |budget| {
        var profile: controls.Profile = .{};
        try search.planReuseWithIndex(&records, gpa, source, .{ .strategy = .optimal, .search_budget = budget, .profile = &profile }, &scratch);
        try std.testing.expectEqual(profile.candidate_checks, profile.rep_probes + profile.short_hash_probes);
        try std.testing.expect(profile.candidate_checks + profile.optimal_transitions <= profile.positions_tested * budget);
        for (records.items) |record| {
            const actual = lengths.matchAt(source, record.match_end - record.match_len, record.match_end - record.match_len - record.distance);
            const oracle = source.match(record.match_end - record.match_len, record.match_end - record.match_len - record.distance, 3);
            try std.testing.expectEqual(oracle.length, actual.length);
            try std.testing.expectEqual(oracle.distance, actual.distance);
        }
    }
}

test "prepared linear query word keeps zero bytes and every mismatch lane exact" {
    var block: [128]u8 = undefined;
    for (0..9) |lane| {
        @memset(&block, 0);
        if (lane < 8) block[lane] = @as(u8, 1) << @intCast(lane);
        try check(Source.init("", "", &block, 128), 64, 0);
    }
}

test "prepared linear positions without valid probes preserve work accounting" {
    const search = @import("controlled_search.zig");
    const controls = @import("../encode/controls.zig");
    const gpa = std.testing.allocator;
    var block: [24]u8 = undefined;
    for (&block, 0..) |*byte, i| byte.* = @intCast(i);
    var records: std.ArrayList(search.Record) = .empty;
    defer records.deinit(gpa);
    for ([_]controls.Strategy{ .greedy, .lazy }) |strategy| {
        for ([_]usize{ 0, 1, controls.legacy_search_budget }) |budget| {
            var profile: controls.Profile = .{};
            try search.planReuse(&records, gpa, Source.init("", "", &block, 64), .{
                .strategy = strategy,
                .search_budget = budget,
                .initial_repeated_offsets = .{ 0, 0, 0 },
                .profile = &profile,
            });
            try std.testing.expectEqual(@as(usize, 0), records.items.len);
            try std.testing.expectEqual(@as(u64, 0), profile.candidate_checks);
            try std.testing.expectEqual(@as(u64, 0), profile.rep_probes);
            try std.testing.expectEqual(@as(u64, 0), profile.short_hash_probes);
            try std.testing.expectEqual(@as(u64, if (budget == 0) 0 else block.len - 2), profile.positions_tested);
        }
    }
}

test "prepared aliased Profile preserves query reads after each probe" {
    const search = @import("controlled_search.zig");
    const controls = @import("../encode/controls.zig");
    const gpa = std.testing.allocator;
    var profile: controls.Profile = .{};
    const counter = @offsetOf(controls.Profile, "candidate_checks");
    const block = std.mem.asBytes(&profile)[counter - 8 .. counter + 32];
    var records: std.ArrayList(search.Record) = .empty;
    defer records.deinit(gpa);
    try search.planReuse(&records, gpa, Source.init("", "", block, 64), .{ .strategy = .greedy, .search_budget = 1, .profile = &profile });
    // At position1 the first probe increments candidate_checks at block byte8.
    // Reading the query after that probe sees the first mismatch at lane7.
    try std.testing.expect(records.items.len > 0);
    try std.testing.expectEqual(@as(usize, 1), records.items[0].literal_len);
    try std.testing.expectEqual(@as(usize, 1), records.items[0].distance);
    try std.testing.expectEqual(@as(usize, 7), records.items[0].match_len);
}
