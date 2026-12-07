//! Tests for the Zstd 0.6 frame decoder (`decoder.zig`).
//!
//! The frames are the output of the zstd 0.6.2 command line tool. That
//! tool writes a wrong content size into the header of frames above 64 KiB,
//! so the decoder takes the size of a 0.6 frame from its blocks.

const std = @import("std");
const dec = @import("decoder.zig");
const support = @import("test_support.zig");

const allocator = support.allocator;

pub const fixtures = [_]support.Fixture{
    .{ .name = "legacy-v06-single-stream", .output_len = 100, .output_hash = 0xde13bd17aca1efa4 },
    .{ .name = "legacy-v06-tables", .output_len = 999, .output_hash = 0x248e8a4662c09d01 },
    .{ .name = "legacy-v06-long-match", .output_len = 70000, .output_hash = 0x11ac2d3b5eeb65f8 },
    .{ .name = "legacy-v06-many-blocks", .output_len = 4096, .output_hash = 0xeeecabfe10d4fa44 },
};

fn expectFixture(decoder: *dec.Decoder06, fixture: support.Fixture, wire: []const u8, output: []u8) !void {
    const result = try decoder.decode(wire, output);
    try std.testing.expectEqual(fixture.output_len, result.output_written);
    try std.testing.expectEqual(wire.len, result.input_read);
    try support.expectHash(fixture.output_hash, output[0..result.output_written]);
}

test "Zstd 0.6 frame header" {
    // Four bits of window logarithm, one reserved bit and the content size
    // field of one, two or eight bytes.
    const one_byte = [_]u8{ 0x26, 0xB5, 0x2F, 0xFD, 0x41, 0x7B };
    const header = try dec.frameHeaderOf(.v06, &one_byte);
    try std.testing.expectEqual(@as(usize, 6), header.size);
    try std.testing.expectEqual(@as(?u64, 123), header.content_size);
    try std.testing.expectEqual(@as(u32, 0), header.dictionary_id);
    try std.testing.expect(!header.checksum);

    const two_bytes = [_]u8{ 0x26, 0xB5, 0x2F, 0xFD, 0x8F, 0xFF, 0xFF };
    try std.testing.expectEqual(@as(?u64, 65791), (try dec.frameHeaderOf(.v06, &two_bytes)).content_size);
    const eight_bytes = [_]u8{ 0x26, 0xB5, 0x2F, 0xFD, 0xC0 } ++ [_]u8{1} ** 8;
    try std.testing.expectEqual(@as(?u64, 0x0101_0101_0101_0101), (try dec.frameHeaderOf(.v06, &eight_bytes)).content_size);
    const none = [_]u8{ 0x26, 0xB5, 0x2F, 0xFD, 0x0F };
    try std.testing.expectEqual(@as(?u64, null), (try dec.frameHeaderOf(.v06, &none)).content_size);

    try std.testing.expectError(error.TruncatedFrame, dec.frameHeaderOf(.v06, none[0..4]));
    try std.testing.expectError(error.TruncatedFrame, dec.frameHeaderOf(.v06, two_bytes[0..6]));
    // The reserved bit must be zero.
    try std.testing.expectError(error.CorruptFrame, dec.frameHeaderOf(.v06, &.{ 0x26, 0xB5, 0x2F, 0xFD, 0x20 }));
}

test "Zstd 0.6 frames from the reference encoder decode to their source" {
    const decoder = try allocator.create(dec.Decoder06);
    defer allocator.destroy(decoder);
    const output = try allocator.alloc(u8, 70000);
    defer allocator.free(output);

    inline for (fixtures) |fixture| {
        const wire = try support.decodeHex(fixture.name ++ ".frame.hex");
        defer allocator.free(wire);
        decoder.* = .{};
        try expectFixture(decoder, fixture, wire, output);
        try expectFixture(decoder, fixture, wire, output[0..fixture.output_len]);
        try std.testing.expectError(error.OutputTooSmall, decoder.decode(wire, output[0 .. fixture.output_len - 1]));

        // The counting pass measures the output without writing it.
        @memset(output[0..fixture.output_len], 0xa5);
        decoder.* = .{};
        const size = try decoder.decodedSize(wire, fixture.output_len);
        try std.testing.expectEqual(fixture.output_len, size.output_written);
        try std.testing.expectEqual(wire.len, size.input_read);
        try std.testing.expectEqual(@as(u8, 0xa5), output[0]);
        decoder.* = .{};
        try std.testing.expectError(error.OutputTooSmall, decoder.decodedSize(wire, fixture.output_len - 1));

        try support.expectPrefixesRejected(struct {
            fn decode(frame: []const u8, out: []u8) anyerror!usize {
                var prefix_decoder: dec.Decoder06 = .{};
                return (try prefix_decoder.decode(frame, out)).output_written;
            }
        }.decode, wire, output);
    }
}

test "Zstd 0.6 frames need not match the content size of their header" {
    // The command line tool of 0.6 writes the low sixteen bits of the size
    // of a larger input into the two-byte field, and other wrong sizes for
    // frames above 128 KiB. The blocks of the frame decide its size.
    const decoder = try allocator.create(dec.Decoder06);
    defer allocator.destroy(decoder);
    const output = try allocator.alloc(u8, 4096);
    defer allocator.free(output);
    const wire = try support.decodeHex("legacy-v06-tables.frame.hex");
    defer allocator.free(wire);
    const declared = (try dec.frameHeaderOf(.v06, wire)).content_size;
    try std.testing.expectEqual(@as(?u64, 999), declared);

    var corrupt = try allocator.dupe(u8, wire);
    defer allocator.free(corrupt);
    inline for (.{ 6, 7 }) |offset| {
        @memcpy(corrupt, wire);
        corrupt[offset] ^= 0x55;
        if ((try dec.frameHeaderOf(.v06, corrupt)).content_size.? != declared) {
            decoder.* = .{};
            try expectFixture(decoder, fixtures[1], corrupt, output);
        }
    }
}

test "Zstd 0.6 frames survive single-byte corruptions without panicking" {
    const decoder = try allocator.create(dec.Decoder06);
    defer allocator.destroy(decoder);
    const output = try allocator.alloc(u8, 70000);
    defer allocator.free(output);
    var prng = std.Random.DefaultPrng.init(0x6a06_c0de);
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
                try std.testing.expect(result.output_written <= output.len);
            } else |_| {}
            decoder.* = .{};
            _ = decoder.decodedSize(corrupt, output.len) catch {};
        }
    }
}

test "Zstd 0.6 dictionary lends its tables to the first block and its content as history" {
    const decoder = try allocator.create(dec.Decoder06);
    defer allocator.destroy(decoder);
    const output = try allocator.alloc(u8, 4096);
    defer allocator.free(output);
    const dictionary = try support.decodeHex("legacy-v06-dictionary.zdict.hex");
    defer allocator.free(dictionary);
    const wire = try support.decodeHex("legacy-v06-dictionary-frame.frame.hex");
    defer allocator.free(wire);

    // Without the dictionary the matches of the frame reach before its start.
    decoder.* = .{};
    try std.testing.expectError(error.CorruptFrame, decoder.decode(wire, output));

    decoder.* = .{};
    try decoder.loadDictionary(dictionary);
    try expectFixture(decoder, .{ .name = "dictionary", .output_len = 999, .output_hash = 0x248e8a4662c09d01 }, wire, output);
    // The tables of the dictionary start every frame.
    try expectFixture(decoder, .{ .name = "dictionary", .output_len = 999, .output_hash = 0x248e8a4662c09d01 }, wire, output);

    // Plain content serves as history only.
    decoder.* = .{};
    try decoder.loadDictionary("plain history");
    try std.testing.expectError(error.CorruptFrame, decoder.decode(wire, output));
}
