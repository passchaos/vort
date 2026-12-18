const std = @import("std");

/// Copy a 2--15-byte literal run without entering the dynamic memmove path.
/// The overlapping first/last stores touch exactly the logical destination.
pub inline fn append2To15(
    output: []u8,
    written: *usize,
    literals: []const u8,
    literal_offset: *usize,
    literal_len: usize,
) void {
    const destination_start = written.*;
    const source_start = literal_offset.*;
    std.debug.assert(literal_len >= 2 and literal_len <= 15);

    if (literal_len < 4) {
        const first = literals[source_start..][0..2].*;
        const last = literals[source_start + literal_len - 2 ..][0..2].*;
        output[destination_start..][0..2].* = first;
        output[destination_start + literal_len - 2 ..][0..2].* = last;
    } else if (literal_len < 8) {
        const first = literals[source_start..][0..4].*;
        const last = literals[source_start + literal_len - 4 ..][0..4].*;
        output[destination_start..][0..4].* = first;
        output[destination_start + literal_len - 4 ..][0..4].* = last;
    } else {
        const first = literals[source_start..][0..8].*;
        const last = literals[source_start + literal_len - 8 ..][0..8].*;
        output[destination_start..][0..8].* = first;
        output[destination_start + literal_len - 8 ..][0..8].* = last;
    }
    written.* += literal_len;
    literal_offset.* += literal_len;
}

/// Copy a 0--16-byte literal run with one 16-byte move. The caller provides
/// initialized source padding and writable output through byte sixteen. Bytes
/// beyond the logical literal run are intentionally temporary: the following
/// match or later sequence overwrites them before the frame is returned.
pub inline fn appendUpTo16Wildcopy16(
    output: []u8,
    written: *usize,
    literals: []const u8,
    literal_offset: *usize,
    literal_len: usize,
) void {
    const destination_start = written.*;
    const source_start = literal_offset.*;
    std.debug.assert(literal_len <= 16);
    std.debug.assert(output.len - destination_start >= 16);
    std.debug.assert(literals.len - source_start >= 16);

    const chunk: @Vector(16, u8) = literals[source_start..][0..16].*;
    output[destination_start..][0..16].* = chunk;
    written.* += literal_len;
    literal_offset.* += literal_len;
}

/// Copy a literal run of any bounded length. Whole 16-byte chunks move
/// directly; the final 16-byte window handles 1--15 trailing bytes. The caller
/// guarantees 16 bytes of source padding after the run and that the following
/// match copy overwrites any destination bytes written past the logical run.
pub inline fn appendBulkWildcopy16(
    output: []u8,
    written: *usize,
    literals: []const u8,
    literal_offset: *usize,
    literal_len: usize,
) void {
    const destination_start = written.*;
    const source_start = literal_offset.*;
    std.debug.assert(literal_len != 0);
    std.debug.assert(literals.len - source_start >= literal_len + 16);

    const whole_chunks = literal_len / 16;
    var index: usize = 0;
    // The source is an independent literal buffer, so two 16-byte moves per
    // iteration halve the loop overhead without changing the exact tail.
    while (index + 2 <= whole_chunks) : (index += 2) {
        const pair_first: @Vector(16, u8) =
            literals[source_start + index * 16 ..][0..16].*;
        output[destination_start + index * 16 ..][0..16].* = pair_first;
        const pair_second: @Vector(16, u8) =
            literals[source_start + (index + 1) * 16 ..][0..16].*;
        output[destination_start + (index + 1) * 16 ..][0..16].* = pair_second;
    }
    if (index < whole_chunks) {
        const chunk: @Vector(16, u8) =
            literals[source_start + index * 16 ..][0..16].*;
        output[destination_start + index * 16 ..][0..16].* = chunk;
    }
    const tail = literal_len - whole_chunks * 16;
    if (tail != 0) {
        const chunk: @Vector(16, u8) =
            literals[source_start + literal_len - 16 ..][0..16].*;
        output[destination_start + literal_len - 16 ..][0..16].* = chunk;
    }
    written.* += literal_len;
    literal_offset.* += literal_len;
}

/// Copy a 16-or-more-byte literal run with no source overread. The source is
/// the compressed block itself, so unlike `appendBulkWildcopy16` it cannot
/// assume padding past the literal section; the final 16-byte window overlaps
/// bytes already copied within the logical run instead.
pub inline fn appendBulkExact16(
    output: []u8,
    written: *usize,
    literals: []const u8,
    literal_offset: *usize,
    literal_len: usize,
) void {
    const destination_start = written.*;
    const source_start = literal_offset.*;
    std.debug.assert(literal_len >= 16);
    std.debug.assert(literals.len - source_start >= literal_len);
    std.debug.assert(output.len - destination_start >= literal_len);

    var copied: usize = 0;
    while (copied + 32 <= literal_len) : (copied += 32) {
        const chunk: @Vector(32, u8) = literals[source_start + copied ..][0..32].*;
        output[destination_start + copied ..][0..32].* = chunk;
    }
    if (copied + 16 <= literal_len) {
        const chunk: @Vector(16, u8) = literals[source_start + copied ..][0..16].*;
        output[destination_start + copied ..][0..16].* = chunk;
        copied += 16;
    }
    if (copied < literal_len) {
        const tail: @Vector(16, u8) = literals[source_start + literal_len - 16 ..][0..16].*;
        output[destination_start + literal_len - 16 ..][0..16].* = tail;
    }
    written.* += literal_len;
    literal_offset.* += literal_len;
}

test "Zstd exact short literal copy preserves output suffix" {
    const literals = "abcdefghijklmnopqrstuvwxyz";
    for (2..16) |literal_len| {
        var expected: [64]u8 = @splat(0xa5);
        var actual = expected;
        @memcpy(expected[7..][0..literal_len], literals[3..][0..literal_len]);
        var written: usize = 7;
        var literal_offset: usize = 3;
        append2To15(&actual, &written, literals, &literal_offset, literal_len);
        try std.testing.expectEqual(@as(usize, 7) + literal_len, written);
        try std.testing.expectEqual(@as(usize, 3) + literal_len, literal_offset);
        try std.testing.expectEqualSlices(u8, &expected, &actual);
    }
}

test "Zstd bounded literal wildcopy preserves logical bytes and caller suffix" {
    var literals: [48]u8 = undefined;
    for (&literals, 0..) |*byte, index| byte.* = @truncate(index * 31 + 5);
    for (0..17) |literal_len| {
        var expected: [64]u8 = @splat(0xa5);
        var actual = expected;
        @memcpy(expected[7..][0..literal_len], literals[3..][0..literal_len]);
        var written: usize = 7;
        var literal_offset: usize = 3;
        appendUpTo16Wildcopy16(actual[0..23], &written, &literals, &literal_offset, literal_len);
        try std.testing.expectEqual(@as(usize, 7) + literal_len, written);
        try std.testing.expectEqual(@as(usize, 3) + literal_len, literal_offset);
        try std.testing.expectEqualSlices(u8, expected[0..written], actual[0..written]);
        try std.testing.expectEqualSlices(u8, expected[23..], actual[23..]);
    }
}

test "Zstd bulk wildcopy matches exact copy across lengths and alignments" {
    var source: [256]u8 = undefined;
    for (&source, 0..) |*byte, index| byte.* = @truncate(index * 17 + 9);
    for (16..128) |literal_len| {
        var expected: [256]u8 = @splat(0xa5);
        var actual = expected;
        @memcpy(expected[5..][0..literal_len], source[3..][0..literal_len]);
        var written: usize = 5;
        var source_offset: usize = 3;
        appendBulkWildcopy16(&actual, &written, &source, &source_offset, literal_len);
        try std.testing.expectEqual(@as(usize, 5) + literal_len, written);
        try std.testing.expectEqual(@as(usize, 3) + literal_len, source_offset);
        try std.testing.expectEqualSlices(u8, expected[0 .. 5 + literal_len], actual[0 .. 5 + literal_len]);
    }
}

test "Zstd exact bulk literal copy matches memcpy for bounded lengths" {
    var source: [160]u8 = undefined;
    for (&source, 0..) |*byte, index| byte.* = @truncate(index * 43 + 11);
    for (16..source.len - 8) |literal_len| {
        var expected: [192]u8 = @splat(0xa5);
        var actual = expected;
        @memcpy(expected[7..][0..literal_len], source[3..][0..literal_len]);
        var written: usize = 7;
        var literal_offset: usize = 3;
        appendBulkExact16(actual[0 .. 7 + literal_len], &written, &source, &literal_offset, literal_len);
        try std.testing.expectEqual(@as(usize, 7) + literal_len, written);
        try std.testing.expectEqual(@as(usize, 3) + literal_len, literal_offset);
        try std.testing.expectEqualSlices(u8, expected[0 .. 7 + literal_len], actual[0 .. 7 + literal_len]);
    }
}
