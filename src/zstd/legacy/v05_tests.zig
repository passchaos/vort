//! Tests for the Zstd 0.5 frame decoder (`decoder.zig`).
//!
//! The frames are the output of the zstd 0.5.1 command line tool. The
//! sequence section of 0.5 codes long lengths through a separate table,
//! repeats one offset and has matches of at least four bytes.

const std = @import("std");
const dec = @import("decoder.zig");
const support = @import("test_support.zig");

const allocator = support.allocator;

pub const fixtures = [_]support.Fixture{
    .{ .name = "legacy-v05-single-stream", .output_len = 100, .output_hash = 0xde13bd17aca1efa4 },
    .{ .name = "legacy-v05-tables", .output_len = 999, .output_hash = 0x248e8a4662c09d01 },
    .{ .name = "legacy-v05-long-match", .output_len = 70000, .output_hash = 0x11ac2d3b5eeb65f8 },
    .{ .name = "legacy-v05-dumps", .output_len = 4096, .output_hash = 0xeeecabfe10d4fa44 },
};

fn expectFixture(decoder: *dec.Decoder05, fixture: support.Fixture, wire: []const u8, output: []u8) !void {
    const result = try decoder.decode(wire, output);
    try std.testing.expectEqual(fixture.output_len, result.output_written);
    try std.testing.expectEqual(wire.len, result.input_read);
    try support.expectHash(fixture.output_hash, output[0..result.output_written]);
}

test "Zstd 0.5 frame header" {
    // One byte: four bits of window logarithm and four reserved bits.
    const header = try dec.frameHeaderOf(.v05, &.{ 0x25, 0xB5, 0x2F, 0xFD, 0x0A });
    try std.testing.expectEqual(@as(usize, 5), header.size);
    try std.testing.expectEqual(@as(?u64, null), header.content_size);
    try std.testing.expectEqual(@as(u32, 0), header.dictionary_id);
    try std.testing.expect(!header.checksum);
    try std.testing.expectError(error.TruncatedFrame, dec.frameHeaderOf(.v05, &.{ 0x25, 0xB5, 0x2F, 0xFD }));
    try std.testing.expectError(error.CorruptFrame, dec.frameHeaderOf(.v05, &.{ 0x25, 0xB5, 0x2F, 0xFD, 0x10 }));
}

test "Zstd 0.5 frames from the reference encoder decode to their source" {
    const decoder = try allocator.create(dec.Decoder05);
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
                var prefix_decoder: dec.Decoder05 = .{};
                return (try prefix_decoder.decode(frame, out)).output_written;
            }
        }.decode, wire, output);
    }
}

test "Zstd 0.5 frames survive single-byte corruptions without panicking" {
    const decoder = try allocator.create(dec.Decoder05);
    defer allocator.destroy(decoder);
    const output = try allocator.alloc(u8, 70000);
    defer allocator.free(output);
    var prng = std.Random.DefaultPrng.init(0x5a05_c0de);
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

test "Zstd 0.5 dictionary lends its tables to the first block and its content as history" {
    const decoder = try allocator.create(dec.Decoder05);
    defer allocator.destroy(decoder);
    const output = try allocator.alloc(u8, 4096);
    defer allocator.free(output);
    const dictionary = try support.decodeHex("legacy-v05-dictionary.zdict.hex");
    defer allocator.free(dictionary);
    const wire = try support.decodeHex("legacy-v05-dictionary-frame.frame.hex");
    defer allocator.free(wire);

    decoder.* = .{};
    try std.testing.expectError(error.CorruptFrame, decoder.decode(wire, output));

    decoder.* = .{};
    try decoder.loadDictionary(dictionary);
    try expectFixture(decoder, .{ .name = "dictionary", .output_len = 999, .output_hash = 0x248e8a4662c09d01 }, wire, output);
    try expectFixture(decoder, .{ .name = "dictionary", .output_len = 999, .output_hash = 0x248e8a4662c09d01 }, wire, output);

    decoder.* = .{};
    try decoder.loadDictionary("plain history");
    try std.testing.expectError(error.CorruptFrame, decoder.decode(wire, output));
}
