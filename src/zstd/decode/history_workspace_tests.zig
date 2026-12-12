//! Differential contracts for copying matches through circular history.
const std = @import("std");
const core = @import("../../core.zig");

const max_history = 256;
const max_current = 64;
const max_match = 511;
const step_prefix_len = 5;
const guard_len = 3;
const spare_len = 16;

const Scenario = struct {
    window: usize,
    committed: core.StreamCount,
    dictionary: []const u8 = &.{},
    appends: [2][]const u8 = .{ &.{}, &.{} },
    current: []const u8 = &.{},
    step_start: usize = step_prefix_len,
};

pub fn contracts(comptime Binding: type) !void {
    const lengths = [_]usize{ 0, 1, 2, 3, 7, 8, 9, 17, 65 };
    const step = "nopqrstuvwxyz";
    for ([_][]const u8{ "", "XYZ", "QRSTUVWX", "0123456789AB" }) |dictionary| {
        for (0..step.len + 1) |current_len| {
            try checkScenario(Binding, .{
                .window = 8,
                .committed = 7,
                .dictionary = dictionary,
                .appends = .{ "abcd", "efg" },
                .current = step[0..current_len],
            }, &lengths);
        }
    }

    for ([_]Scenario{
        .{ .window = 0, .committed = 1, .dictionary = "XY", .current = "z" },
        .{ .window = 8, .committed = 0, .dictionary = "XY", .step_start = 0 },
        .{ .window = 8, .committed = 7, .dictionary = "XY", .appends = .{ "ab", "" }, .current = "z" },
        .{ .window = 4, .committed = 10, .appends = .{ "abcdefghij", "" }, .step_start = 0 },
    }) |scenario| try checkScenario(Binding, scenario, &lengths);

    const pattern = blk: {
        var bytes: [230]u8 = undefined;
        for (&bytes, 1..) |*byte, index| byte.* = @intCast(index);
        break :blk bytes;
    };
    const long_lengths = [_]usize{ 0, 1, 15, 16, 17, 31, 32, 33, 63, 64, 65, 127, max_match };
    // Both appends are shorter than the ring but together cross its physical end.
    try checkScenario(Binding, .{
        .window = 127,
        .committed = 199,
        .appends = .{ pattern[0..111], pattern[111..199] },
        .current = pattern[199..230],
        .step_start = 1,
    }, &long_lengths);
    try checkScenario(Binding, .{
        .window = 127,
        .committed = 60,
        .dictionary = pattern[0..75],
        .appends = .{ pattern[75..135], "" },
        .current = pattern[135..171],
    }, &long_lengths);

    // The first position has low bits inside the window. The second addition
    // reaches the largest representable stream position exactly.
    for ([_]core.StreamCount{ (@as(core.StreamCount, 1) << 32) + 1, std.math.maxInt(core.StreamCount) - 2 }) |committed| {
        try checkScenario(Binding, .{
            .window = 8,
            .committed = committed,
            .dictionary = "XYZ",
            .appends = .{ "abcdefghijk", "" },
            .current = "lm",
        }, &lengths);
    }
    try checkAliasedDictionary(Binding);
    try checkErrors(Binding);
}

fn checkAliasedDictionary(comptime Binding: type) !void {
    var storage: [22]u8 = undefined;
    var history = try Binding.init(&storage);
    try history.beginFrame(16, 6);

    var forward = "abcdef------".*;
    var written: usize = 1;
    try history.copyMatch(forward[0..6], &forward, &written, 1, 0, 6, 8);
    try std.testing.expectEqual(@as(usize, 9), written);
    try std.testing.expectEqualStrings("aaaaaaaaa---", &forward);

    var backward = "abcdef------".*;
    written = 0;
    try history.copyMatch(backward[2..8], &backward, &written, 0, 0, 6, 8);
    try std.testing.expectEqual(@as(usize, 8), written);
    try std.testing.expectEqualStrings("cdef--cd----", &backward);
}

fn checkScenario(comptime Binding: type, scenario: Scenario, lengths: []const usize) !void {
    const capacity = scenario.window + scenario.dictionary.len;
    var storage = [_]u8{0xf2} ** max_history;
    var history = try Binding.init(storage[0..capacity]);
    try history.beginFrame(scenario.window, scenario.dictionary.len);

    // Retain the chronological input independently of the ring layout.
    var committed: [2 * max_history]u8 = undefined;
    var committed_len: usize = 0;
    for (scenario.appends) |bytes| {
        history.append(bytes);
        @memcpy(committed[committed_len..][0..bytes.len], bytes);
        committed_len += bytes.len;
    }
    const original_storage = storage;
    const retained = committed[committed_len - @min(committed_len, capacity) .. committed_len];

    var history_buffer: [max_history]u8 = undefined;
    const visible = visibleHistory(scenario, retained, &history_buffer);
    for (0..visible.len + 2) |distance| {
        for (lengths) |length| {
            errdefer std.debug.print(
                "window={} dictionary={} committed={} retained={} current={} distance={} length={}\n",
                .{ scenario.window, scenario.dictionary.len, scenario.committed, retained.len, scenario.current.len, distance, length },
            );
            try checkCopy(history, scenario, visible, distance, length, 0, 0xa5);
            try checkCopy(history, scenario, visible, distance, length, spare_len, 0x5a);
        }
    }
    try std.testing.expectEqualSlices(u8, &original_storage, &storage);
}

fn visibleHistory(scenario: Scenario, retained: []const u8, visible: []u8) []const u8 {
    const position = @as(u128, scenario.committed) + scenario.current.len;
    const dictionary_age_limit = scenario.window + @min(scenario.window, scenario.dictionary.len);
    var dictionary_len: usize = 0;
    for (scenario.dictionary, 0..) |byte, index| {
        // Once the frame reaches the window, discard dictionary bytes as
        // their distance from the logical frame position exceeds the limit.
        const age = position + scenario.dictionary.len - index;
        if (position < scenario.window or age <= dictionary_age_limit) {
            visible[dictionary_len] = byte;
            dictionary_len += 1;
        }
    }

    var frame: [max_history + max_current]u8 = undefined;
    @memcpy(frame[0..retained.len], retained);
    @memcpy(frame[retained.len..][0..scenario.current.len], scenario.current);
    const frame_len = retained.len + scenario.current.len;
    const frame_budget: usize = if (position < scenario.window)
        @intCast(position)
    else
        scenario.window - dictionary_len;
    const keep = @min(frame_len, frame_budget);
    @memcpy(visible[dictionary_len..][0..keep], frame[frame_len - keep .. frame_len]);
    return visible[0 .. dictionary_len + keep];
}

fn checkCopy(
    history: anytype,
    scenario: Scenario,
    visible: []const u8,
    distance: usize,
    length: usize,
    spare: usize,
    poison: u8,
) !void {
    var actual = [_]u8{poison} ** (2 * guard_len + step_prefix_len + max_current + max_match + spare_len);
    const initial_written = scenario.step_start + scenario.current.len;
    var written = initial_written;
    const output = actual[guard_len..][0 .. written + length + spare];
    @memset(output[0..scenario.step_start], 0xf1);
    @memcpy(output[scenario.step_start..][0..scenario.current.len], scenario.current);
    var expected = actual;

    const result = history.copyMatch(scenario.dictionary, output, &written, scenario.step_start, scenario.committed, distance, length);
    if (distance == 0 or distance > visible.len) {
        try std.testing.expectError(error.InvalidMatch, result);
        try std.testing.expectEqual(initial_written, written);
    } else {
        try result;
        try std.testing.expectEqual(initial_written + length, written);
        var model: [max_history + max_match]u8 = undefined;
        @memcpy(model[0..visible.len], visible);
        for (expected[guard_len + initial_written ..][0..length], visible.len..) |*byte, index| {
            model[index] = model[index - distance];
            byte.* = model[index];
        }
    }
    try std.testing.expectEqualSlices(u8, &expected, &actual);
}

fn checkErrors(comptime Binding: type) !void {
    const dictionary = "XYZ";
    var storage = [_]u8{0xf2} ** (8 + dictionary.len);
    var history = try Binding.init(&storage);
    try history.beginFrame(8, dictionary.len);
    history.append("abcd");
    const original_storage = storage;

    const Case = struct {
        err: core.Error,
        written: usize = 2,
        start: usize = 1,
        committed: core.StreamCount = 4,
        length: usize = 2,
        distance: usize = 1,
    };
    for ([_]Case{
        .{ .err = error.OutputTooSmall, .written = 9, .length = 0 },
        .{ .err = error.OutputTooSmall, .start = 3 },
        .{ .err = error.OutputTooSmall, .length = 7 },
        .{ .err = error.OutputTooSmall, .length = std.math.maxInt(usize) },
        .{ .err = error.InvalidMatch, .distance = std.math.maxInt(usize) },
        .{ .err = error.IntegerOverflow, .committed = std.math.maxInt(core.StreamCount) },
        .{ .err = error.IntegerOverflow, .committed = std.math.maxInt(core.StreamCount), .length = 0 },
    }) |case| {
        const initial = "pq012345rs";
        var output = initial.*;
        var written = case.written;
        try std.testing.expectError(case.err, history.copyMatch(
            dictionary,
            output[1..9],
            &written,
            case.start,
            case.committed,
            case.distance,
            case.length,
        ));
        try std.testing.expectEqual(case.written, written);
        try std.testing.expectEqualSlices(u8, initial, &output);
        try std.testing.expectEqualSlices(u8, &original_storage, &storage);
    }
}
