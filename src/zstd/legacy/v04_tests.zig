//! Tests for the Zstd 0.4 frame decoder (`decoder.zig`).
//!
//! The frames are the output of the zstd 0.4.7 command line tool. A frame
//! of 0.4 keeps the sequence coding of 0.5 with other table codes, and its
//! literals section and sequence stream have their own layout.

const std = @import("std");
const dec = @import("decoder.zig");
const support = @import("test_support.zig");

const allocator = support.allocator;

pub const fixtures = [_]support.Fixture{
    .{ .name = "legacy-v04-single-stream", .output_len = 100, .output_hash = 0xde13bd17aca1efa4 },
    .{ .name = "legacy-v04-tables", .output_len = 999, .output_hash = 0x248e8a4662c09d01 },
    .{ .name = "legacy-v04-long-match", .output_len = 70000, .output_hash = 0x11ac2d3b5eeb65f8 },
    .{ .name = "legacy-v04-dumps", .output_len = 4096, .output_hash = 0xeeecabfe10d4fa44 },
};

fn expectFixture(decoder: *dec.Decoder04, fixture: support.Fixture, wire: []const u8, output: []u8) !void {
    const result = try decoder.decode(wire, output);
    try std.testing.expectEqual(fixture.output_len, result.output_written);
    try std.testing.expectEqual(wire.len, result.input_read);
    try support.expectHash(fixture.output_hash, output[0..result.output_written]);
}

test "Zstd 0.4 frame header" {
    const header = try dec.frameHeaderOf(.v04, &.{ 0x24, 0xB5, 0x2F, 0xFD, 0x0B });
    try std.testing.expectEqual(@as(usize, 5), header.size);
    try std.testing.expectEqual(@as(?u64, null), header.content_size);
    try std.testing.expectError(error.TruncatedFrame, dec.frameHeaderOf(.v04, &.{ 0x24, 0xB5, 0x2F, 0xFD }));
    // The four high bits are reserved.
    try std.testing.expectError(error.CorruptFrame, dec.frameHeaderOf(.v04, &.{ 0x24, 0xB5, 0x2F, 0xFD, 0x10 }));
}

test "Zstd 0.4 frames from the reference encoder decode to their source" {
    const decoder = try allocator.create(dec.Decoder04);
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

        try support.expectPrefixesRejected(struct {
            fn decode(frame: []const u8, out: []u8) anyerror!usize {
                var prefix_decoder: dec.Decoder04 = .{};
                return (try prefix_decoder.decode(frame, out)).output_written;
            }
        }.decode, wire, output);
    }
}

test "Zstd 0.4 frames survive single-byte corruptions without panicking" {
    const decoder = try allocator.create(dec.Decoder04);
    defer allocator.destroy(decoder);
    const output = try allocator.alloc(u8, 70000);
    defer allocator.free(output);
    var prng = std.Random.DefaultPrng.init(0x4a04_c0de);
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

test "Zstd 0.4 sequence stream must be consumed exactly" {
    const decoder = try allocator.create(dec.Decoder04);
    defer allocator.destroy(decoder);
    const output = try allocator.alloc(u8, 70000);
    defer allocator.free(output);
    const wire = try support.decodeHex("legacy-v04-long-match.frame.hex");
    defer allocator.free(wire);

    // A byte with only its end mark inserted after the sequence stream
    // leaves eight bits unconsumed once the sequences are decoded.
    const padded = try allocator.alloc(u8, wire.len + 1);
    defer allocator.free(padded);
    @memcpy(padded[0..28], wire[0..28]);
    padded[28] = 0x01;
    @memcpy(padded[29..], wire[28..]);
    padded[7] += 1;
    decoder.* = .{};
    try std.testing.expectError(error.CorruptFrame, decoder.decode(padded, output));

    // The frame itself decodes.
    decoder.* = .{};
    try expectFixture(decoder, fixtures[2], wire, output);
}
