//! Tests for the Zstd 0.7 frame decoder (`decoder.zig`).
//!
//! The frames are the output of the zstd 0.7.5 command line tool. Each
//! decodes to the hash of its source, every prefix of it is rejected, and
//! single-byte corruptions never panic. A dictionary in the 0.7 format
//! supplies the entropy tables, repeat offsets and history of a frame.

const std = @import("std");
const dec = @import("decoder.zig");
const support = @import("test_support.zig");

const allocator = support.allocator;
const Fixture = support.Fixture;

pub const fixtures = [_]Fixture{
    .{ .name = "legacy-v07-single-stream-checksum", .output_len = 100, .output_hash = 0xde13bd17aca1efa4 },
    .{ .name = "legacy-v07-four-stream-tables", .output_len = 999, .output_hash = 0x248e8a4662c09d01 },
    .{ .name = "legacy-v07-long-match", .output_len = 70000, .output_hash = 0x11ac2d3b5eeb65f8 },
    .{ .name = "legacy-v07-repeated-weights", .output_len = 8436, .output_hash = 0x4979fc47896fbfc7 },
    .{ .name = "legacy-v07-many-blocks", .output_len = 30000, .output_hash = 0x1e3793d85b10e884 },
};

fn expectFixture(decoder: *dec.Decoder, fixture: Fixture, wire: []const u8, output: []u8) !void {
    const result = try decoder.decode(wire, output);
    try std.testing.expectEqual(fixture.output_len, result.output_written);
    try std.testing.expectEqual(wire.len, result.input_read);
    try std.testing.expectEqual(fixture.output_hash, std.hash.XxHash64.hash(0, output[0..result.output_written]));
}

test "Zstd 0.7 frames from the reference encoder decode to their source" {
    const decoder = try allocator.create(dec.Decoder);
    defer allocator.destroy(decoder);
    const output = try allocator.alloc(u8, 70000);
    defer allocator.free(output);

    inline for (fixtures) |fixture| {
        const wire = try support.decodeHex(fixture.name ++ ".frame.hex");
        defer allocator.free(wire);
        decoder.* = .{};
        try expectFixture(decoder, fixture, wire, output);

        // The output buffer may end exactly with the content.
        try expectFixture(decoder, fixture, wire, output[0..fixture.output_len]);
        // One byte less is refused. A frame that declares its size is
        // refused before anything is written.
        @memset(output[0..fixture.output_len], 0xa5);
        try std.testing.expectError(error.OutputTooSmall, decoder.decode(wire, output[0 .. fixture.output_len - 1]));
        if ((try dec.frameHeader(wire)).content_size != null) {
            try std.testing.expectEqual(@as(u8, 0xa5), output[0]);
        }

        // A frame without its end mark is not a frame.
        var cut: usize = 0;
        while (cut < wire.len) : (cut += 1) {
            try std.testing.expectError(error.TruncatedFrame, decoder.decode(wire[0..cut], output));
        }
    }
}

test "Zstd 0.7 frames survive single-byte corruptions without panicking" {
    const decoder = try allocator.create(dec.Decoder);
    defer allocator.destroy(decoder);
    const output = try allocator.alloc(u8, 70000);
    defer allocator.free(output);
    var prng = std.Random.DefaultPrng.init(0x7a07_c0de);
    const random = prng.random();

    inline for (fixtures) |fixture| {
        const wire = try support.decodeHex(fixture.name ++ ".frame.hex");
        defer allocator.free(wire);
        const corrupt = try allocator.dupe(u8, wire);
        defer allocator.free(corrupt);
        for (0..200) |_| {
            @memcpy(corrupt, wire);
            corrupt[random.intRangeLessThan(usize, 0, corrupt.len)] ^= @as(u8, 1) << random.intRangeLessThan(u3, 0, 7);
            decoder.* = .{};
            if (decoder.decode(corrupt, output)) |result| {
                // Without a checksum a corruption of raw data can pass unnoticed.
                try std.testing.expect(result.output_written <= output.len);
            } else |_| {}
        }
    }
}

test "Zstd 0.7 decoded size counts without writing and agrees with decoding" {
    const decoder = try allocator.create(dec.Decoder);
    defer allocator.destroy(decoder);
    const output = try allocator.alloc(u8, 70000);
    defer allocator.free(output);

    inline for (fixtures) |fixture| {
        const wire = try support.decodeHex(fixture.name ++ ".frame.hex");
        defer allocator.free(wire);
        @memset(output, 0xa5);
        decoder.* = .{};
        const size = try decoder.decodedSize(wire, fixture.output_len);
        try std.testing.expectEqual(fixture.output_len, size.output_written);
        try std.testing.expectEqual(wire.len, size.input_read);
        try std.testing.expectEqual(@as(u8, 0xa5), output[0]);
        try std.testing.expectEqual(@as(u8, 0xa5), output[fixture.output_len - 1]);

        // The limit counts the output of the frame.
        decoder.* = .{};
        try std.testing.expectError(error.OutputTooSmall, decoder.decodedSize(wire, fixture.output_len - 1));
        decoder.* = .{};
        _ = try decoder.decodedSize(wire, fixture.output_len);
    }

    // A frame the size pass accepts decodes, unless its checksum is wrong.
    const wire = try support.decodeHex("legacy-v07-many-blocks.frame.hex");
    defer allocator.free(wire);
    const corrupt = try allocator.dupe(u8, wire);
    defer allocator.free(corrupt);
    var prng = std.Random.DefaultPrng.init(0x7a07_c0de);
    const random = prng.random();
    for (0..400) |_| {
        @memcpy(corrupt, wire);
        corrupt[random.intRangeLessThan(usize, 0, corrupt.len)] ^= @as(u8, 1) << random.intRangeLessThan(u3, 0, 7);
        decoder.* = .{};
        const counted = if (decoder.decodedSize(corrupt, output.len)) |size| size.output_written else |_| null;
        decoder.* = .{};
        if (decoder.decode(corrupt, output)) |result| {
            try std.testing.expectEqual(counted, result.output_written);
        } else |err| {
            // Only the checksum is checked solely by the decoding pass.
            try std.testing.expect(counted == null or err == error.ChecksumMismatch);
        }
    }
}

test "Zstd 0.7 frames concatenate and leave the rest of the input" {
    const decoder = try allocator.create(dec.Decoder);
    defer allocator.destroy(decoder);
    const output = try allocator.alloc(u8, 70100);
    defer allocator.free(output);
    const first = try support.decodeHex("legacy-v07-long-match.frame.hex");
    defer allocator.free(first);
    const second = try support.decodeHex("legacy-v07-single-stream-checksum.frame.hex");
    defer allocator.free(second);
    const stream = try std.mem.concat(allocator, u8, &.{ first, second, "trailing" });
    defer allocator.free(stream);

    decoder.* = .{};
    const first_result = try decoder.decode(stream, output);
    try std.testing.expectEqual(first.len, first_result.input_read);
    const second_result = try decoder.decode(stream[first_result.input_read..], output[first_result.output_written..]);
    try std.testing.expectEqual(second.len, second_result.input_read);
    try std.testing.expectEqual(@as(usize, 100), second_result.output_written);
    try std.testing.expectEqual(fixtures[0].output_hash, std.hash.XxHash64.hash(0, output[70000..70100]));
    try std.testing.expectEqualStrings("trailing", stream[first_result.input_read + second_result.input_read ..]);
}

test "Zstd 0.7 dictionary supplies tables, repeat offsets and history" {
    const decoder = try allocator.create(dec.Decoder);
    defer allocator.destroy(decoder);
    const output = try allocator.alloc(u8, 4096);
    defer allocator.free(output);
    const dictionary = try support.decodeHex("legacy-v07-dictionary.zdict.hex");
    defer allocator.free(dictionary);
    const wire = try support.decodeHex("legacy-v07-dictionary-frame.frame.hex");
    defer allocator.free(wire);

    // Without its dictionary the frame names, the frame is refused.
    decoder.* = .{};
    try std.testing.expectError(error.NeedDictionary, decoder.decode(wire, output));

    // A dictionary of another ID does not match.
    decoder.* = .{};
    try decoder.loadDictionary("any content serves as plain history");
    try std.testing.expectError(error.DictionaryMismatch, decoder.decode(wire, output));

    // The right dictionary decodes the frame, whose first block reuses the
    // dictionary's tables.
    decoder.* = .{};
    try decoder.loadDictionary(dictionary);
    try expectFixture(decoder, .{ .name = "dictionary", .output_len = 999, .output_hash = 0x248e8a4662c09d01 }, wire, output);

    // The tables and repeat offsets of the dictionary start every frame.
    const again = try decoder.decode(wire, output);
    try std.testing.expectEqual(@as(usize, 999), again.output_written);

    // A dictionary whose repeat offsets are zero is corrupt.
    const corrupt = try allocator.dupe(u8, dictionary);
    defer allocator.free(corrupt);
    decoder.* = .{};
    try decoder.loadDictionary(corrupt);
    const repeat_offsets = corrupt.len - decoder.dictionary.len - 12;
    @memset(corrupt[repeat_offsets..][0..4], 0);
    decoder.* = .{};
    try std.testing.expectError(error.CorruptFrame, decoder.loadDictionary(corrupt));
}

test "Zstd 0.7 Huffman tables may list their weights directly" {
    // A compressed block whose two literals use a table with the weights
    // 1 and 1 written as four-bit values, then no sequences. The weights
    // belong to the literal bytes 0 and 1.
    const frame = [_]u8{
        0x27, 0xB5, 0x2F, 0xFD, 0x20, 0x02, // magic, single segment, 2 bytes
        0x00, 0x00, 0x07, // compressed block of 7 bytes
        0x10, 0x08, 0x03, // Huffman literals, one stream, 2 literals in 3 bytes
        0x80, 0x10, // one direct weight of 1; the second one is implied
        0x05, // the literals 0 and 1
        0x00, // no sequences
        0xC0, 0x00, 0x00, // end mark
    };
    const decoder = try allocator.create(dec.Decoder);
    defer allocator.destroy(decoder);
    decoder.* = .{};
    var output: [2]u8 = undefined;
    const result = try decoder.decode(&frame, &output);
    try std.testing.expectEqual(@as(usize, 2), result.output_written);
    try std.testing.expectEqualSlices(u8, &.{ 0, 1 }, &output);
}
