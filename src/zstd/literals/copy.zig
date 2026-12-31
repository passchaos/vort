const std = @import("std");
const builtin = @import("builtin");
const cpu_features = @import("../../cpu_features.zig");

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

/// Fast portable byte fill avoiding scalar `compiler_rt.memset` on large runs
/// (RLE blocks and offset-1 matches).
pub inline fn fillByte(dest: []u8, byte: u8) void {
    const len = dest.len;
    if (comptime builtin.cpu.arch == .x86_64) {
        if (len >= 64) {
            var dst_ptr = dest.ptr;
            var count = len;
            asm volatile ("rep stosb"
                : [dst] "={di}" (dst_ptr),
                  [cnt] "={cx}" (count),
                : [dst_in] "0" (dst_ptr),
                  [cnt_in] "1" (count),
                  [val] "{al}" (byte),
                : .{ .memory = true });
            return;
        }
    }
    if (len >= 64) {
        const v: @Vector(32, u8) = @splat(byte);
        var i: usize = 0;
        while (i + 64 <= len) : (i += 64) {
            dest[i..][0..32].* = v;
            dest[i + 32 ..][0..32].* = v;
            asm volatile ("" ::: .{ .memory = true });
        }
        if (i + 32 <= len) {
            dest[i..][0..32].* = v;
        }
        dest[len - 32 ..][0..32].* = v;
        return;
    }
    if (len >= 32) {
        const v: @Vector(32, u8) = @splat(byte);
        dest[0..32].* = v;
        dest[len - 32 ..][0..32].* = v;
        return;
    }
    if (len >= 16) {
        const v: @Vector(16, u8) = @splat(byte);
        dest[0..16].* = v;
        dest[len - 16 ..][0..16].* = v;
        return;
    }
    if (len >= 8) {
        const w: u64 = @as(u64, byte) *% 0x0101_0101_0101_0101;
        std.mem.writeInt(u64, dest[0..8], w, .little);
        std.mem.writeInt(u64, dest[len - 8 ..][0..8], w, .little);
        return;
    }
    if (len >= 4) {
        const w: u32 = @as(u32, byte) *% 0x0101_0101;
        std.mem.writeInt(u32, dest[0..4], w, .little);
        std.mem.writeInt(u32, dest[len - 4 ..][0..4], w, .little);
        return;
    }
    for (dest) |*b| b.* = byte;
}

/// Fast portable non-overlapping byte copy using ERMSB `rep movsb` for large
/// spans on x86-64, 4x32-byte vectors for medium spans, and overlapping inline
/// moves for <128-byte spans to avoid `compiler_rt.memcpy` call overhead.
pub inline fn copyBytesFast(dest: []u8, src: []const u8) void {
    std.debug.assert(dest.len == src.len);
    const len = dest.len;
    if (len >= 128) {
        if (comptime builtin.cpu.arch == .x86_64) {
            if (len >= 16384 and cpu_features.ermsb()) {
                var dst_ptr = dest.ptr;
                var src_ptr = src.ptr;
                var count = len;
                asm volatile ("rep movsb"
                    : [dst] "={di}" (dst_ptr),
                      [src] "={si}" (src_ptr),
                      [cnt] "={cx}" (count),
                    : [dst_in] "0" (dst_ptr),
                      [src_in] "1" (src_ptr),
                      [cnt_in] "2" (count),
                    : .{ .memory = true });
                return;
            }
        }
        var i: usize = 0;
        while (i + 128 <= len) : (i += 128) {
            const v0: @Vector(32, u8) = src[i..][0..32].*;
            const v1: @Vector(32, u8) = src[i + 32 ..][0..32].*;
            const v2: @Vector(32, u8) = src[i + 64 ..][0..32].*;
            const v3: @Vector(32, u8) = src[i + 96 ..][0..32].*;
            dest[i..][0..32].* = v0;
            dest[i + 32 ..][0..32].* = v1;
            dest[i + 64 ..][0..32].* = v2;
            dest[i + 96 ..][0..32].* = v3;
        }
        while (i + 32 <= len) : (i += 32) {
            const v: @Vector(32, u8) = src[i..][0..32].*;
            dest[i..][0..32].* = v;
        }
        const tail: @Vector(32, u8) = src[len - 32 ..][0..32].*;
        dest[len - 32 ..][0..32].* = tail;
        return;
    }
    if (len >= 32) {
        if (len >= 64) {
            const v0: @Vector(32, u8) = src[0..32].*;
            const v1: @Vector(32, u8) = src[32..64].*;
            const v2: @Vector(32, u8) = src[len - 64 ..][0..32].*;
            const v3: @Vector(32, u8) = src[len - 32 ..][0..32].*;
            dest[0..32].* = v0;
            dest[32..64].* = v1;
            dest[len - 64 ..][0..32].* = v2;
            dest[len - 32 ..][0..32].* = v3;
        } else {
            const v0: @Vector(32, u8) = src[0..32].*;
            const v1: @Vector(32, u8) = src[len - 32 ..][0..32].*;
            dest[0..32].* = v0;
            dest[len - 32 ..][0..32].* = v1;
        }
        return;
    }
    if (len >= 16) {
        const v0: @Vector(16, u8) = src[0..16].*;
        const v1: @Vector(16, u8) = src[len - 16 ..][0..16].*;
        dest[0..16].* = v0;
        dest[len - 16 ..][0..16].* = v1;
        return;
    }
    if (len >= 8) {
        const v0 = src[0..8].*;
        const v1 = src[len - 8 ..][0..8].*;
        dest[0..8].* = v0;
        dest[len - 8 ..][0..8].* = v1;
        return;
    }
    if (len >= 4) {
        const v0 = src[0..4].*;
        const v1 = src[len - 4 ..][0..4].*;
        dest[0..4].* = v0;
        dest[len - 4 ..][0..4].* = v1;
        return;
    }
    if (len >= 2) {
        const v0 = src[0..2].*;
        const v1 = src[len - 2 ..][0..2].*;
        dest[0..2].* = v0;
        dest[len - 2 ..][0..2].* = v1;
        return;
    }
    if (len == 1) dest[0] = src[0];
}

test "Zstd fast fillByte and copyBytesFast preserve guards across sizes" {
    var src_buf: [512]u8 = undefined;
    for (&src_buf, 0..) |*b, i| b.* = @truncate(i *% 73 +% 19);
    const sizes = [_]usize{ 0, 1, 2, 3, 4, 5, 7, 8, 9, 15, 16, 17, 31, 32, 33, 63, 64, 65, 95, 96, 127, 128, 129, 255, 256, 300 };
    for (sizes) |len| {
        var buf: [512]u8 = @splat(0xa5);
        fillByte(buf[7..][0..len], 0x3c);
        for (buf[0..7]) |b| try std.testing.expectEqual(@as(u8, 0xa5), b);
        for (buf[7..][0..len]) |b| try std.testing.expectEqual(@as(u8, 0x3c), b);
        for (buf[7 + len ..]) |b| try std.testing.expectEqual(@as(u8, 0xa5), b);

        @memset(&buf, 0x5a);
        copyBytesFast(buf[5..][0..len], src_buf[3..][0..len]);
        for (buf[0..5]) |b| try std.testing.expectEqual(@as(u8, 0x5a), b);
        try std.testing.expectEqualSlices(u8, src_buf[3..][0..len], buf[5..][0..len]);
        for (buf[5 + len ..]) |b| try std.testing.expectEqual(@as(u8, 0x5a), b);
    }
}

test "Zstd fast fillByte and copyBytesFast preserve guards across large vector and ERMSB sizes" {
    const allocator = std.testing.allocator;
    const max_len: usize = 32768 + 64;
    const src = try allocator.alloc(u8, max_len);
    defer allocator.free(src);
    const dst = try allocator.alloc(u8, max_len);
    defer allocator.free(dst);
    for (src, 0..) |*b, i| b.* = @truncate(i *% 131 +% 7);

    const large_sizes = [_]usize{ 511, 512, 513, 1024, 4095, 4096, 16383, 16384, 16385, 32768 };
    for (large_sizes) |len| {
        @memset(dst, 0xa5);
        fillByte(dst[13..][0..len], 0x4d);
        for (dst[0..13]) |b| try std.testing.expectEqual(@as(u8, 0xa5), b);
        for (dst[13..][0..len]) |b| try std.testing.expectEqual(@as(u8, 0x4d), b);
        for (dst[13 + len .. 13 + len + 19]) |b| try std.testing.expectEqual(@as(u8, 0xa5), b);

        @memset(dst, 0x5a);
        copyBytesFast(dst[11..][0..len], src[7..][0..len]);
        for (dst[0..11]) |b| try std.testing.expectEqual(@as(u8, 0x5a), b);
        try std.testing.expectEqualSlices(u8, src[7..][0..len], dst[11..][0..len]);
        for (dst[11 + len .. 11 + len + 19]) |b| try std.testing.expectEqual(@as(u8, 0x5a), b);
    }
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
