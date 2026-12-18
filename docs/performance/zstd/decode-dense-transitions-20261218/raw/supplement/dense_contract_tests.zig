const std = @import("std");
const kernel = @import("dense_executor.zig");

const history_len = 131072;
const literal_len = 4096;
const match_len = 32771;
const tail_len = 64;
const output_len = history_len + literal_len + match_len + 3 + tail_len;

fn specFor(comptime H: type) H.Spec {
    var spec = std.mem.zeroes(H.Spec);
    spec.ll_mode = .compressed;
    spec.of_mode = .compressed;
    spec.ml_mode = .compressed;
    spec.literal_fse.len = 512;
    spec.match_fse.len = 512;
    spec.offset_fse.len = 256;
    spec.literal_fse.accuracy_log = 9;
    spec.match_fse.accuracy_log = 9;
    spec.offset_fse.accuracy_log = 8;
    const Symbol = @TypeOf(spec.literal_fse.entries[0]);
    const short = Symbol{ .base = 0, .additional_bits = 0, .next_state = 0, .state_bits = 0 };
    spec.literal_fse.entries = @splat(short);
    spec.offset_fse.entries = @splat(short);
    var short_match = short;
    short_match.base = 3;
    spec.match_fse.entries = @splat(short_match);
    // Valid code ranges and transition bounds. The table grid is a kernel
    // capability fixture, not a serialized normalized-probability description.
    spec.literal_fse.entries[0] = .{ .base = literal_len, .additional_bits = 12, .next_state = 0, .state_bits = 9 };
    spec.match_fse.entries[0] = .{ .base = match_len, .additional_bits = 15, .next_state = 0, .state_bits = 9 };
    spec.offset_fse.entries[0] = .{ .base = 131069, .additional_bits = 17, .next_state = 0, .state_bits = 8 };
    return spec;
}

fn source() [13]u8 {
    var bytes: [13]u8 = @splat(0);
    // 26 zero initial-state bits, then 44 zero extras and deltas 1/1/1.
    bytes[0] = 1;
    bytes[1] = 1;
    bytes[2] = 2;
    bytes[12] = 1; // reverse-stream end marker at bit 96
    return bytes;
}

fn expectUnpublished(initial: anytype, actual: anytype) !void {
    try std.testing.expect(initial.spec == actual.spec);
    try std.testing.expect(initial.reader.bytes.ptr == actual.reader.bytes.ptr);
    try std.testing.expectEqual(initial.reader.remaining_bits, actual.reader.remaining_bits);
    inline for (.{ "remaining", "ll_state", "ml_state", "of_state", "repeated_offsets" }) |field|
        try std.testing.expectEqual(@field(initial, field), @field(actual, field));
}

pub fn check(comptime H: type, failure: ?anyerror) !void {
    var spec = specFor(H);
    const before_spec = spec;
    const bytes = source();
    const initial = try H.initState(&spec, 2, try H.Reader.init(&bytes), .{ 16, 4, 8 });
    try std.testing.expectEqual(@as(usize, 70), initial.reader.remaining_bits);
    var literals: [literal_len + tail_len + 16]u8 = undefined;
    for (&literals, 0..) |*byte, i| byte.* = @truncate(i * 43 + 17);
    @memset(literals[literal_len + tail_len ..], 0);
    const actual = try std.testing.allocator.alloc(u8, output_len + 32);
    defer std.testing.allocator.free(actual);
    const expected = try std.testing.allocator.alloc(u8, actual.len);
    defer std.testing.allocator.free(expected);
    @memset(actual, 0xa5);
    for (actual[0..history_len], 0..) |*byte, i| byte.* = @truncate(i * 19 + 23);
    @memcpy(expected, actual);
    var state = initial;
    var frame: H.Frame = .{};
    var written: usize = history_len;
    if (failure) |err| {
        const cap = if (err == error.OutputTooSmall) history_len + literal_len + match_len - 1 else actual.len;
        const regenerated: usize = if (err == error.CorruptFrame) literal_len - 1 else literal_len + tail_len;
        if (err == error.TruncatedFrame) state.reader.remaining_bits -= 1;
        const unpublished = state;
        try std.testing.expectError(err, kernel.execute(H.Codec, &literals, regenerated, actual[0..cap], &written, 0, &frame, .terminal, &state, true));
        try expectUnpublished(unpublished, state);
        if (err == error.OutputTooSmall) {
            @memcpy(expected[history_len..][0..literal_len], literals[0..literal_len]);
            try std.testing.expectEqual(history_len + literal_len, written);
        } else try std.testing.expectEqual(history_len, written);
        try std.testing.expectEqualSlices(u8, expected, actual);
    } else {
        var reference = initial;
        var cursor: usize = history_len;
        var literal_cursor: usize = 0;
        while (reference.remaining != 0) {
            const sequence = try H.readReference(&reference);
            @memcpy(expected[cursor..][0..sequence.literal_len], literals[literal_cursor..][0..sequence.literal_len]);
            cursor += sequence.literal_len;
            literal_cursor += sequence.literal_len;
            for (0..sequence.match_len) |i| expected[cursor + i] = expected[cursor + i - sequence.match_offset];
            cursor += sequence.match_len;
        }
        @memcpy(expected[cursor..][0..tail_len], literals[literal_cursor..][0..tail_len]);
        cursor += tail_len;
        try kernel.execute(H.Codec, &literals, literal_len + tail_len, actual, &written, 0, &frame, .terminal, &state, true);
        try std.testing.expectEqual(cursor, written);
        try std.testing.expectEqualSlices(u8, expected, actual);
        try std.testing.expectEqual(reference.repeated_offsets, state.repeated_offsets);
        try std.testing.expectEqual(@as(usize, 0), state.remaining);
        try std.testing.expectEqual(@as(usize, 0), state.reader.remaining_bits);
        // An ungrouped final sequence publishes each entry's next-state base.
        try std.testing.expectEqual(@as(usize, 0), state.ll_state);
        try std.testing.expectEqual(@as(usize, 0), state.ml_state);
        try std.testing.expectEqual(@as(usize, 0), state.of_state);
    }
    try std.testing.expectEqualDeep(before_spec, spec);
    try std.testing.expectEqual(source(), bytes);
    try std.testing.expectEqualDeep(H.Frame{}, frame);
}
