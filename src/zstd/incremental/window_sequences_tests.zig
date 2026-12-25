const std = @import("std");
const testing = std.testing;
const kernel = @import("window_sequences.zig");

const Kind = enum { raw, rle, compressed, treeless };
const Section = struct { kind: Kind, literal_payload_offset: usize, regenerated_size: usize };
const Sequence = struct { literal_len: usize, match_len: usize, match_offset: usize };
const Cursor = struct { remaining: usize };

fn next(sequences: []const Sequence, cursor: *Cursor) !Sequence {
    if (cursor.remaining == 0 or cursor.remaining > sequences.len) return error.InvalidTestCursor;
    const index = sequences.len - cursor.remaining;
    cursor.remaining -= 1;
    return sequences[index];
}

// Stand in for the checked entropy decoder. Every output byte requires an encoded byte.
fn decodeLiterals(block: []const u8, section: Section, output: []u8) !void {
    if (section.literal_payload_offset > block.len or
        block.len - section.literal_payload_offset < output.len) return error.TruncatedTestLiterals;
    for (output, block[section.literal_payload_offset..][0..output.len]) |*dst, src| dst.* = src ^ 0xa5;
}

// Literals are separate immutable storage. The reference expands every LZ match
// one byte at a time, including references to bytes produced by the same match.
fn reference(output: []u8, prefix: []const u8, literals: []const u8, sequences: []const Sequence) void {
    @memcpy(output[0..prefix.len], prefix);
    var written = prefix.len;
    var used: usize = 0;
    for (sequences) |sequence| {
        for (literals[used..][0..sequence.literal_len]) |byte| {
            output[written] = byte;
            written += 1;
        }
        used += sequence.literal_len;
        for (0..sequence.match_len) |_| {
            output[written] = output[written - sequence.match_offset];
            written += 1;
        }
    }
    @memcpy(output[written..], literals[used..]);
}

const Case = struct { prefix: []const u8, literals: []const u8, sequences: []const Sequence };

fn compare(case: Case, kind: Kind, start: usize) !void {
    var bytes: [64]u8 = undefined;
    const literals = bytes[0..case.literals.len];
    var encoded: [66]u8 = @splat(0xeb);
    for (literals, case.literals, 0..) |*dst, byte, i| {
        dst.* = if (kind == .rle) 0x37 else byte;
        encoded[2 + i] = if (kind == .compressed or kind == .treeless) dst.* ^ 0xa5 else dst.*;
    }
    const input_len = if (kind == .rle) @min(1, literals.len) else literals.len;
    var len = case.prefix.len + literals.len;
    for (case.sequences) |s| len += s.match_len;
    var expected: [192]u8 = @splat(0xd5);
    var actual = expected;
    const dest = actual[start..][0..len];
    @memcpy(dest[0..case.prefix.len], case.prefix);
    reference(expected[start..][0..len], case.prefix, literals, case.sequences);
    var cursor = Cursor{ .remaining = case.sequences.len };
    const section = Section{ .kind = kind, .literal_payload_offset = 2, .regenerated_size = literals.len };
    try testing.expect(try kernel.execute(encoded[0 .. 2 + input_len], section, dest, case.prefix.len, &.{}, case.sequences, &cursor, decodeLiterals, next));
    try testing.expectEqual(@as(usize, 0), cursor.remaining);
    try testing.expectEqualSlices(u8, &expected, &actual);
}

test "Zstd window sequences agree with an independent literal and match executor" {
    const cases = [_]Case{
        .{ .prefix = "", .literals = "", .sequences = &.{} },
        .{ .prefix = "one", .literals = "all literals", .sequences = &.{} },
        .{ .prefix = "aB", .literals = "", .sequences = &.{.{ .literal_len = 0, .match_len = 97, .match_offset = 1 }} },
        .{ .prefix = "abcd", .literals = "klmnopQRtail", .sequences = &.{
            .{ .literal_len = 0, .match_len = 11, .match_offset = 4 }, .{ .literal_len = 4, .match_len = 31, .match_offset = 7 },
        } },
        // Both literal runs overlap the unread tail. After the last match the
        // trailing four literals are already in their final positions.
        .{ .prefix = "", .literals = "123456789abcdefghijkTAIL", .sequences = &.{
            .{ .literal_len = 9, .match_len = 3, .match_offset = 8 }, .{ .literal_len = 11, .match_len = 3, .match_offset = 15 },
        } },
        .{ .prefix = "prefix", .literals = "raw", .sequences = &.{.{ .literal_len = 3, .match_len = 19, .match_offset = 9 }} },
    };
    for (cases) |case| {
        for ([_]Kind{ .raw, .rle, .compressed, .treeless }) |kind| {
            for ([_]usize{ 1, 5, 17 }) |start| try compare(case, kind, start);
        }
    }
}

test "Zstd window sequences reject invalid budgets or history without writing outside the window" {
    const Invalid = struct { len: usize, prefix: usize, literals: usize, sequences: []const Sequence = &.{} };
    const cases = [_]Invalid{
        .{ .len = 8, .prefix = 9, .literals = 0 },
        .{ .len = 8, .prefix = 3, .literals = 6 },
        .{ .len = 8, .prefix = 1, .literals = 2, .sequences = &.{.{ .literal_len = 3, .match_len = 5, .match_offset = 1 }} },
        .{ .len = 8, .prefix = 1, .literals = 2, .sequences = &.{.{ .literal_len = 0, .match_len = 6, .match_offset = 1 }} },
        .{ .len = 8, .prefix = 1, .literals = 2, .sequences = &.{.{ .literal_len = 2, .match_len = 5, .match_offset = 0 }} },
        .{ .len = 4, .prefix = 0, .literals = 0, .sequences = &.{.{ .literal_len = 0, .match_len = 4, .match_offset = 1 }} },
        .{ .len = 8, .prefix = 1, .literals = 2, .sequences = &.{.{ .literal_len = 1, .match_len = 5, .match_offset = 3 }} },
        .{ .len = 8, .prefix = 1, .literals = 2, .sequences = &.{.{ .literal_len = 2, .match_len = 4, .match_offset = 1 }} },
    };
    for (cases) |case| {
        for ([_]Kind{ .raw, .rle, .compressed, .treeless }) |kind| {
            var storage: [24]u8 = @splat(0x9e);
            const out = storage[4..][0..case.len];
            var cursor = Cursor{ .remaining = case.sequences.len };
            const section = Section{ .kind = kind, .regenerated_size = case.literals, .literal_payload_offset = 0 };
            try testing.expect(!try kernel.execute("abcdefgh", section, out, case.prefix, &.{}, case.sequences, &cursor, decodeLiterals, next));
            try testing.expect(std.mem.allEqual(u8, storage[0 .. 4 + @min(case.prefix, case.len)], 0x9e));
            try testing.expect(std.mem.allEqual(u8, storage[4 + case.len ..], 0x9e));
        }
    }
}

test "Zstd window sequences propagate checked literal and sequence read errors" {
    var storage: [14]u8 = @splat(0x6e);
    var cursor = Cursor{ .remaining = 1 };
    const section = Section{ .kind = .compressed, .regenerated_size = 3, .literal_payload_offset = 1 };
    const sequences: []const Sequence = &.{};
    try testing.expectError(error.TruncatedTestLiterals, kernel.execute("hi", section, storage[3..11], 2, &.{}, sequences, &cursor, decodeLiterals, next));
    try testing.expectEqual(@as(usize, 1), cursor.remaining);
    try testing.expectError(error.InvalidTestCursor, kernel.execute("1234", section, storage[3..11], 2, &.{}, sequences, &cursor, decodeLiterals, next));
    try testing.expect(std.mem.allEqual(u8, storage[0..5], 0x6e));
    try testing.expect(std.mem.allEqual(u8, storage[11..], 0x6e));
}

test "Zstd window sequences span external history and overlap their own match" {
    const history = "abcdef";
    const literals = "xyz";
    const section = Section{ .kind = .raw, .literal_payload_offset = 0, .regenerated_size = literals.len };
    for (0..history.len + 1) |split| {
        for ([_]usize{ 1, 2, 3, 5, 6, 7 }) |distance| {
            for ([_]usize{ 3, 6, 17 }) |length| {
                const first = Sequence{ .literal_len = 1, .match_len = length, .match_offset = distance };
                const second = Sequence{ .literal_len = 0, .match_len = 4, .match_offset = 1 };
                const sequences: []const Sequence = &.{ first, second };
                const produced = literals.len + length + second.match_len;
                var expected: [32]u8 = undefined;
                reference(expected[0 .. history.len + produced], history, literals, sequences);
                var storage: [48]u8 = @splat(0xa5);
                const dst = storage[4..][0 .. history.len - split + produced];
                @memcpy(dst[0 .. history.len - split], history[split..]);
                var cursor = Cursor{ .remaining = sequences.len };
                try testing.expect(try kernel.execute(literals, section, dst, history.len - split, history[0..split], sequences, &cursor, decodeLiterals, next));
                try testing.expectEqualSlices(u8, expected[split .. history.len + produced], dst);
                try testing.expect(std.mem.allEqual(u8, storage[0..4], 0xa5));
                try testing.expect(std.mem.allEqual(u8, storage[4 + dst.len ..], 0xa5));
            }
        }
    }
}

// The free-space executor must produce exactly what the length-directed one
// produces, because a speculative generation is only useful if its bytes are
// identical to the checked path's.
test "Zstd free-space sequences match the length-directed executor" {
    const FreeCase = struct { prefix: []const u8, literals: []const u8, sequences: []const Sequence };
    const cases = [_]FreeCase{
        .{ .prefix = "", .literals = "all literals", .sequences = &.{} },
        .{ .prefix = "aB", .literals = "", .sequences = &.{.{ .literal_len = 0, .match_len = 97, .match_offset = 1 }} },
        .{ .prefix = "abcd", .literals = "klmnopQRtail", .sequences = &.{
            .{ .literal_len = 0, .match_len = 11, .match_offset = 4 }, .{ .literal_len = 4, .match_len = 31, .match_offset = 7 },
        } },
        .{ .prefix = "", .literals = "123456789abcdefghijkTAIL", .sequences = &.{
            .{ .literal_len = 9, .match_len = 3, .match_offset = 8 }, .{ .literal_len = 11, .match_len = 3, .match_offset = 15 },
        } },
        .{ .prefix = "prefix", .literals = "raw", .sequences = &.{.{ .literal_len = 3, .match_len = 19, .match_offset = 9 }} },
    };
    for (cases) |case| {
        for ([_]Kind{ .raw, .rle, .compressed, .treeless }) |kind| {
            var encoded: [66]u8 = @splat(0xeb);
            var literal_storage: [32]u8 = undefined;
            const literals = literal_storage[0..case.literals.len];
            for (literals, case.literals, 0..) |*dst, byte, i| {
                dst.* = if (kind == .rle) 0x37 else byte;
                encoded[2 + i] = if (kind == .compressed or kind == .treeless) dst.* ^ 0xa5 else dst.*;
            }
            const input_len = if (kind == .rle) @min(1, literals.len) else literals.len;
            var produced: usize = literals.len;
            for (case.sequences) |s| produced += s.match_len;
            const section = Section{ .kind = kind, .literal_payload_offset = 2, .regenerated_size = literals.len };
            const input = encoded[0 .. 2 + input_len];

            // Length-directed path: output already holds the history prefix.
            var expected: [192]u8 = @splat(0xd5);
            var actual = expected;
            const dest = actual[0..][0 .. case.prefix.len + produced];
            @memcpy(dest[0..case.prefix.len], case.prefix);
            reference(expected[0..dest.len], case.prefix, literals, case.sequences);
            var cursor = Cursor{ .remaining = case.sequences.len };
            try testing.expect(try kernel.execute(input, section, dest, case.prefix.len, &.{}, case.sequences, &cursor, decodeLiterals, next));

            // Free-space path: history lives before the generated region.
            var scratch_literals: [32]u8 = @splat(0x77);
            var free: [192]u8 = @splat(0xd5);
            var free_cursor = Cursor{ .remaining = case.sequences.len };
            const written = try kernel.executeIntoFreeSpace(
                input,
                section,
                free[0..][0 .. produced + 8],
                scratch_literals[0..],
                @constCast(case.prefix),
                0,
                case.sequences,
                &free_cursor,
                decodeLiterals,
                next,
            );
            try testing.expectEqual(@as(?usize, produced), written);
            try testing.expectEqual(@as(usize, 0), free_cursor.remaining);
            try testing.expectEqualSlices(u8, expected[case.prefix.len..][0..produced], free[0..produced]);
            try testing.expect(std.mem.allEqual(u8, free[produced..], 0xd5));
        }
    }
}

test "Zstd free-space sequences decline instead of writing past the free region" {
    const section = Section{ .kind = .raw, .literal_payload_offset = 0, .regenerated_size = 2 };
    const sequences: []const Sequence = &.{.{ .literal_len = 1, .match_len = 40, .match_offset = 1 }};
    var literals: [8]u8 = @splat(0x11);
    var storage: [32]u8 = @splat(0x22);
    var cursor = Cursor{ .remaining = sequences.len };
    try testing.expectEqual(
        @as(?usize, null),
        try kernel.executeIntoFreeSpace("xy", section, storage[0..12], literals[0..], "", 0, sequences, &cursor, decodeLiterals, next),
    );
    try testing.expect(std.mem.allEqual(u8, storage[12..], 0x22));
    // A literal buffer smaller than the section's regenerated size is also a decline.
    var short_literals: [1]u8 = undefined;
    var c2 = Cursor{ .remaining = 0 };
    const unused = [_]Sequence{.{ .literal_len = 0, .match_len = 0, .match_offset = 1 }};
    try testing.expectEqual(
        @as(?usize, null),
        try kernel.executeIntoFreeSpace("xy", section, storage[0..12], short_literals[0..], "", 0, &unused, &c2, decodeLiterals, next),
    );
    // Zero-length blocks are valid and report zero bytes.
    const empty = Section{ .kind = .raw, .literal_payload_offset = 0, .regenerated_size = 0 };
    var c3 = Cursor{ .remaining = 0 };
    try testing.expectEqual(
        @as(?usize, 0),
        try kernel.executeIntoFreeSpace("", empty, storage[0..12], literals[0..], "", 0, &unused, &c3, decodeLiterals, next),
    );
}
