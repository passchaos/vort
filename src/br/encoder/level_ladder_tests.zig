//! Brotli quality 1 returns a stream within one percent of quality 0, and
//! qualities 8 to 11 never a larger one than quality 7. Quality 1 once stopped at its two-pass writer, which
//! lost up to 17% to the general writer on binary blocks, and the adaptive
//! literal split once took the place of the plain literal candidate in one
//! encoding without a comparison, which made binary inputs 5% to 8% larger
//! from q8 on. Quality 11 is not ordered against quality 10: it plans on
//! 32 KiB stream blocks and exceeds q10 by up to 1.4%.
const std = @import("std");

fn textLike(random: std.Random, out: []u8) void {
    const words = [_][]const u8{ "the", "and", "for", "was", "with", "his", "her", "that", "this", "from", "have", "not", "function", "return", "struct" };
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
    var offset: usize = 1024;
    while (offset + 256 < out.len) {
        const source = random.uintLessThan(usize, offset - 256);
        const len = 32 + random.uintLessThan(usize, 224);
        @memcpy(out[offset..][0..len], out[source..][0..len]);
        offset += len + random.uintLessThan(usize, 512);
    }
}

fn expectNotLarger(input_index: usize, input_len: usize, quality: u8, size: usize, reference_quality: u8, reference: usize) !void {
    if (size <= reference) return;
    std.debug.print("input {d} ({d} bytes): quality {d} returns {d} bytes, quality {d} returns {d}\n", .{ input_index, input_len, quality, size, reference_quality, reference });
    return error.TestUnexpectedResult;
}

/// Quality 1 plans with a six-byte anchor on text, which trades a few
/// five-byte matches for fewer hash probes; it may exceed quality 0 by up to
/// one percent on such input, against 14% before its general writer candidate.
fn expectWithinOnePercent(input_index: usize, input_len: usize, quality: u8, size: usize, reference_quality: u8, reference: usize) !void {
    if (size * 100 <= reference * 101) return;
    std.debug.print("input {d} ({d} bytes): quality {d} returns {d} bytes, quality {d} returns {d}\n", .{ input_index, input_len, quality, size, reference_quality, reference });
    return error.TestUnexpectedResult;
}

pub fn contracts(comptime B: type) !void {
    const a = std.testing.allocator;
    var rng = std.Random.DefaultPrng.init(0xb701_1adde);
    const random = rng.random();
    var text: [16 * 1024]u8 = undefined;
    var binary: [16 * 1024]u8 = undefined;
    var mixed: [16 * 1024]u8 = undefined;
    textLike(random, &text);
    binaryLike(random, &binary);
    textLike(random, &mixed);
    for (0..mixed.len / 4) |i| mixed[i * 4] = random.int(u8);
    const inputs = [_][]const u8{ &text, &binary, &mixed, text[0..7000], binary[0..9000] };
    for (inputs, 0..) |input, input_index| {
        var sizes: [12]usize = undefined;
        for (0..12) |quality| {
            const wire = try B.encodePlannedStreamChunksWithOptionsAlloc(a, &.{input}, .{ .quality = @intCast(quality) });
            defer a.free(wire);
            const decoded = try B.decodeStreamAlloc(a, wire);
            defer a.free(decoded);
            try std.testing.expectEqualSlices(u8, input, decoded);
            sizes[quality] = wire.len;
        }
        try expectWithinOnePercent(input_index, input.len, 1, sizes[1], 0, sizes[0]);
        for (8..12) |quality| try expectNotLarger(input_index, input.len, @intCast(quality), sizes[quality], 7, sizes[7]);
    }
}
