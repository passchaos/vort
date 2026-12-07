//! The public Deflate levels 2 and 3 never return a larger frame than level
//! 1, and level 4 never returns a larger frame than level 3 for an input of
//! at least one KiB. Levels 2 and 3 once selected only stored and
//! fixed-Huffman blocks, which made them 3.6% to 25.9% larger than level 1 on
//! the Silesia corpus. Levels 2 and 3 themselves can differ by a byte on a
//! small input, so they are not ordered against each other.
const std = @import("std");

fn textLike(random: std.Random, out: []u8) void {
    const words = [_][]const u8{ "the", "and", "for", "was", "with", "his", "her", "that", "this", "from", "have", "not", "unction", "return", "struct" };
    var offset: usize = 0;
    while (offset < out.len) {
        const word = words[random.uintLessThan(usize, words.len)];
        const len = @min(word.len + 1, out.len - offset);
        @memcpy(out[offset..][0..@min(word.len, len)], word[0..@min(word.len, len)]);
        if (len > word.len) out[offset + word.len] = ' ';
        offset += len;
    }
}

/// Random bytes with long copies of earlier ranges.
fn binaryLike(random: std.Random, out: []u8) void {
    random.bytes(out);
    var offset: usize = 4096;
    while (offset + 1024 < out.len) {
        const source = random.uintLessThan(usize, offset - 1024);
        const len = 64 + random.uintLessThan(usize, 960);
        @memcpy(out[offset..][0..len], out[source..][0..len]);
        offset += len + random.uintLessThan(usize, 2048);
    }
}

fn expectNotLarger(input_index: usize, input_len: usize, level: u8, size: usize, reference_level: u8, reference: usize) !void {
    if (size <= reference) return;
    std.debug.print("input {d} ({d} bytes): level {d} returns {d} bytes, level {d} returns {d}\n", .{ input_index, input_len, level, size, reference_level, reference });
    return error.TestUnexpectedResult;
}

pub fn contracts(comptime D: type) !void {
    const a = std.testing.allocator;
    var rng = std.Random.DefaultPrng.init(0x1e5e1_0adde);
    const random = rng.random();
    var text: [200 * 1024]u8 = undefined;
    var binary: [200 * 1024]u8 = undefined;
    var incompressible: [64 * 1024]u8 = undefined;
    textLike(random, &text);
    binaryLike(random, &binary);
    random.bytes(&incompressible);
    const inputs = [_][]const u8{
        "",
        "a",
        "short text that fits into one small block",
        "ab" ** 4096,
        &incompressible,
        text[0..7000],
        &text,
        binary[0 .. 40 * 1024],
        &binary,
    };
    for (inputs, 0..) |input, input_index| {
        var sizes: [5]usize = undefined;
        for (1..5) |level| {
            const wire = try D.encodeRawLevelAlloc(a, input, @intCast(level));
            defer a.free(wire);
            const decoded = try D.decodeRawAutoAlloc(a, wire);
            defer a.free(decoded);
            try std.testing.expectEqualSlices(u8, input, decoded);
            sizes[level] = wire.len;
        }
        try expectNotLarger(input_index, input.len, 2, sizes[2], 1, sizes[1]);
        try expectNotLarger(input_index, input.len, 3, sizes[3], 1, sizes[1]);
        // A frame of a few dozen bytes can differ by one byte between the
        // hash and the lazy parser; this relation starts at one KiB.
        if (input.len >= 1024) try expectNotLarger(input_index, input.len, 4, sizes[4], 3, sizes[3]);
    }
}
