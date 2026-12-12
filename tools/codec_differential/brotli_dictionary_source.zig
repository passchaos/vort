//! ByteSource replay of the lgwin=16 raw-dictionary wires in the real-file lane.
const std = @import("std");
const fixture = @import("../br/source_decode_fixture.zig");
const source_replay = @import("../br/source_replay.zig");

pub const Receipt = struct {
    history_bytes: usize,
    coverage: source_replay.Coverage,
};

pub fn verify(a: std.mem.Allocator, wire: []const u8, plain: []const u8, dictionary: []const u8, cuts: []const usize) !Receipt {
    const history = try a.alloc(u8, @min((1 << 16) - 16, plain.len));
    defer a.free(history);
    const stage = try a.alloc(u8, plain.len);
    defer a.free(stage);

    var coverage: source_replay.Coverage = .{};
    for (std.enums.values(fixture.Schedule)) |schedule| {
        var replay: source_replay.Case = .{ .wire = wire, .plain = plain, .raw_dictionary = dictionary };
        try source_replay.check(a, history, stage, replay, schedule, &coverage);
        var previous: ?usize = null;
        for (cuts) |cut| {
            if (cut == previous) continue;
            replay.end = .{ .truncated = cut };
            try source_replay.check(a, history, stage, replay, schedule, &coverage);
            previous = cut;
        }
    }
    return .{ .history_bytes = history.len, .coverage = coverage };
}
