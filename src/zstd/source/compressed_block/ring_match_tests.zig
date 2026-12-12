//! Dictionaryless match copying through Source block staging.
const std = @import("std");
const core = @import("../../../core.zig");
const history_workspace = @import("../../decode/history_workspace.zig");

const window = 16;
const guard_len = 2;

const State = struct {
    written: usize,
    match_len: usize,
    match_offset: usize,
    staging: []u8,
    dictionary_history: []const u8 = &.{},
    history: *history_workspace.Binding,
    initial_frame_decoded: core.StreamCount,
    phase: enum { sequence_match, sequence } = .sequence_match,
};

const Case = struct {
    distance: usize,
    length: usize,
    expected: core.Error![]const u8,
    capacity: ?usize = null,
};

pub fn contracts(comptime copyPendingMatch: anytype) !void {
    // The full ring wraps between 'p' and 'q'. Its oldest visible byte at
    // the match position is 'k' because staging already contains "XYZ".
    try checkCases(copyPendingMatch, "abcdefghijklmnopqrstuvw", 10, "XYZ", &.{
        .{ .distance = 8, .length = 3, .expected = "stu" },
        .{ .distance = 13, .length = 3, .expected = "nop" },
        .{ .distance = 12, .length = 4, .expected = "opqr" },
        .{ .distance = 12, .length = 9, .expected = "opqrstuvw" },
        .{ .distance = 12, .length = 11, .expected = "opqrstuvwXY" },
        .{ .distance = 6, .length = 11, .expected = "uvwXYZuvwXY", .capacity = window },
        .{ .distance = 4, .length = 9, .expected = "wXYZwXYZw" },
        .{ .distance = 3, .length = 9, .expected = "XYZXYZXYZ" },
        .{ .distance = window, .length = 4, .expected = "klmn" },
        .{ .distance = window + 1, .length = 4, .expected = error.InvalidMatch },
        .{ .distance = 0, .length = 3, .expected = error.InvalidMatch },
        .{ .distance = window + 1, .length = 4, .expected = error.OutputTooSmall, .capacity = 6 },
        .{ .distance = 12, .length = 3, .expected = error.OutputTooSmall, .capacity = 2 },
    });

    try checkCases(copyPendingMatch, "abcde", 2, "XY", &.{
        .{ .distance = 7, .length = 6, .expected = "abcdeX" },
        .{ .distance = 3, .length = 8, .expected = "eXYeXYeX" },
        .{ .distance = 8, .length = 3, .expected = error.InvalidMatch },
    });
}

fn checkCases(
    comptime copyPendingMatch: anytype,
    committed: []const u8,
    first_append_len: usize,
    current: []const u8,
    cases: []const Case,
) !void {
    var history_bytes = [_]u8{0x6b} ** (window + 2 * guard_len);
    var history = try history_workspace.Binding.init(history_bytes[guard_len..][0..window]);
    try history.beginFrame(window, 0);
    history.append(committed[0..first_append_len]);
    history.append(committed[first_append_len..]);
    const original_history = history;
    const original_history_bytes = history_bytes;

    for (cases) |case| {
        const capacity = case.capacity orelse current.len + case.length;
        errdefer std.debug.print("committed={} current={} distance={} length={} capacity={}\n", .{
            committed.len, current.len, case.distance, case.length, capacity,
        });
        var output = [_]u8{0xa5} ** (window + 2 * guard_len);
        @memcpy(output[guard_len..][0..current.len], current);
        var expected_output = output;
        var state = State{
            .written = current.len,
            .match_len = case.length,
            .match_offset = case.distance,
            .staging = output[guard_len..][0..capacity],
            .history = &history,
            .initial_frame_decoded = core.stream_count.fromLocal(committed.len),
        };
        var expected_state = state;
        const result = copyPendingMatch(&state, .staging, {});
        if (case.expected) |match| {
            try result;
            @memcpy(expected_output[guard_len + current.len ..][0..case.length], match);
            expected_state.written += match.len;
            expected_state.phase = .sequence;
        } else |err| {
            try std.testing.expectError(err, result);
        }
        try std.testing.expectEqual(expected_state, state);
        try std.testing.expectEqualSlices(u8, &expected_output, &output);
        try std.testing.expectEqual(original_history, history);
        try std.testing.expectEqualSlices(u8, &original_history_bytes, &history_bytes);
    }
}
