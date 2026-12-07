//! Tests for the Zstd 0.1, 0.2 and 0.3 frame decoders (`decoder.zig`).
//!
//! The frames are the output of the command line tools of zstd 0.1.1 and
//! of the commits before the format changed to 0.3 and to 0.4. A frame of
//! 0.1 has no frame header beyond a magic number that is written with its
//! most significant byte first, a literals section with a block header of
//! its own, and Huffman streams that take turns at every fourth symbol.
//! The frames of 0.2 and 0.3 share the layout of a block of 0.4 and differ
//! from it and from each other in the offsets they repeat.

const std = @import("std");
const dec = @import("decoder.zig");
const legacy = @import("legacy.zig");
const support = @import("test_support.zig");

const allocator = support.allocator;

/// The magic numbers as the first four bytes of a frame hold them.
const magic_v01 = [_]u8{ 0xFD, 0x2F, 0xB5, 0x1E };
const magic_v02 = [_]u8{ 0x22, 0xB5, 0x2F, 0xFD };
const magic_v03 = [_]u8{ 0x23, 0xB5, 0x2F, 0xFD };
const magic_v04 = [_]u8{ 0x24, 0xB5, 0x2F, 0xFD };
const end_mark = [_]u8{ 0xC0, 0x00, 0x00 };

pub const fixtures_v01 = [_]support.Fixture{
    .{ .name = "legacy-v01-raw-block", .output_len = 2, .output_hash = 0x2c1bc603fe31338c },
    .{ .name = "legacy-v01-four-streams", .output_len = 999, .output_hash = 0xb215c7da2eeca17c },
    .{ .name = "legacy-v01-long-match", .output_len = 70000, .output_hash = 0x11ac2d3b5eeb65f8 },
    .{ .name = "legacy-v01-tables", .output_len = 999, .output_hash = 0x248e8a4662c09d01 },
};

pub const fixtures_v02 = [_]support.Fixture{
    .{ .name = "legacy-v02-raw-block", .output_len = 2, .output_hash = 0x2c1bc603fe31338c },
    .{ .name = "legacy-v02-four-streams", .output_len = 999, .output_hash = 0xb215c7da2eeca17c },
    .{ .name = "legacy-v02-long-match", .output_len = 70000, .output_hash = 0x11ac2d3b5eeb65f8 },
    .{ .name = "legacy-v02-tables", .output_len = 4096, .output_hash = 0xa4c7201809b91b2e },
};

pub const fixtures_v03 = [_]support.Fixture{
    .{ .name = "legacy-v03-raw-block", .output_len = 2, .output_hash = 0x2c1bc603fe31338c },
    .{ .name = "legacy-v03-four-streams", .output_len = 999, .output_hash = 0xb215c7da2eeca17c },
    .{ .name = "legacy-v03-long-match", .output_len = 70000, .output_hash = 0x11ac2d3b5eeb65f8 },
    .{ .name = "legacy-v03-tables", .output_len = 4096, .output_hash = 0xa4c7201809b91b2e },
};

fn expectFixture(comptime Decoder: type, decoder: *Decoder, fixture: support.Fixture, wire: []const u8, output: []u8) !void {
    const result = try decoder.decode(wire, output);
    try std.testing.expectEqual(fixture.output_len, result.output_written);
    try std.testing.expectEqual(wire.len, result.input_read);
    try support.expectHash(fixture.output_hash, output[0..result.output_written]);
}

fn expectFixtures(comptime Decoder: type, comptime fixtures: []const support.Fixture, output: []u8) !void {
    const decoder = try allocator.create(Decoder);
    defer allocator.destroy(decoder);

    inline for (fixtures) |fixture| {
        const wire = try support.decodeHex(fixture.name ++ ".frame.hex");
        defer allocator.free(wire);
        decoder.* = .{};
        try expectFixture(Decoder, decoder, fixture, wire, output);
        decoder.* = .{};
        try expectFixture(Decoder, decoder, fixture, wire, output[0..fixture.output_len]);
        decoder.* = .{};
        try std.testing.expectError(error.OutputTooSmall, decoder.decode(wire, output[0 .. fixture.output_len - 1]));

        @memset(output[0..fixture.output_len], 0xa5);
        decoder.* = .{};
        const size = try decoder.decodedSize(wire, fixture.output_len);
        try std.testing.expectEqual(fixture.output_len, size.output_written);
        try std.testing.expectEqual(wire.len, size.input_read);
        try std.testing.expectEqual(@as(u8, 0xa5), output[0]);

        try support.expectPrefixesRejected(struct {
            fn decode(frame: []const u8, out: []u8) anyerror!usize {
                var prefix_decoder: Decoder = .{};
                return (try prefix_decoder.decode(frame, out)).output_written;
            }
        }.decode, wire, output);
    }
}

test "Zstd 0.1 to 0.3 frame header is the magic number alone" {
    inline for (.{ dec.Version.v01, dec.Version.v02, dec.Version.v03 }) |version| {
        const header = try dec.frameHeaderOf(version, &magic_v01);
        try std.testing.expectEqual(@as(usize, 4), header.size);
        try std.testing.expectEqual(@as(?u64, null), header.content_size);
        try std.testing.expectEqual(@as(u32, 0), header.dictionary_id);
        try std.testing.expect(!header.checksum);
        try std.testing.expectError(error.TruncatedFrame, dec.frameHeaderOf(version, magic_v01[0..3]));
    }
}

test "Zstd 0.1 to 0.3 frames from the reference encoders decode to their source" {
    const output = try allocator.alloc(u8, 70000);
    defer allocator.free(output);
    try expectFixtures(dec.Decoder01, &fixtures_v01, output);
    try expectFixtures(dec.Decoder02, &fixtures_v02, output);
    try expectFixtures(dec.Decoder03, &fixtures_v03, output);
}

test "Zstd 0.1 to 0.3 frames survive single-byte corruptions without panicking" {
    const output = try allocator.alloc(u8, 70000);
    defer allocator.free(output);
    var prng = std.Random.DefaultPrng.init(0x03c0_1102);
    const random = prng.random();

    inline for (.{ dec.Decoder01, dec.Decoder02, dec.Decoder03 }, .{ &fixtures_v01, &fixtures_v02, &fixtures_v03 }) |Decoder, fixtures| {
        const decoder = try allocator.create(Decoder);
        defer allocator.destroy(decoder);
        inline for (fixtures.*) |fixture| {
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
}

test "Zstd 0.1 raw and repeated literals have a block header of their own" {
    var decoder: dec.Decoder01 = .{};
    var output: [16]u8 = undefined;

    // A compressed block of eight bytes: a raw literals block of three
    // bytes and no sequences.
    const raw = magic_v01 ++ [_]u8{ 0x00, 0x00, 0x08 } ++ [_]u8{ 0x40, 0x00, 0x03 } ++ "xyz" ++ [_]u8{ 0x00, 0x00 } ++ end_mark;
    try std.testing.expectEqual(dec.Result{ .input_read = raw.len, .output_written = 3 }, try decoder.decode(raw[0..], &output));
    try std.testing.expectEqualStrings("xyz", output[0..3]);

    // A literals block of one repeated byte: the block header holds the
    // number of literals and the body the byte.
    const repeated = magic_v01 ++ [_]u8{ 0x00, 0x00, 0x06 } ++ [_]u8{ 0x80, 0x00, 0x05 } ++ [_]u8{'A'} ++ [_]u8{ 0x00, 0x00 } ++ end_mark;
    try std.testing.expectEqual(@as(usize, 5), (try decoder.decode(repeated[0..], &output)).output_written);
    try std.testing.expectEqualStrings("AAAAA", output[0..5]);

    // A raw literals block may not exceed the block size.
    const oversized = magic_v01 ++ [_]u8{ 0x00, 0x00, 0x08 } ++ [_]u8{ 0x47, 0xFF, 0xFF } ++ "xyz" ++ [_]u8{ 0x00, 0x00 } ++ end_mark;
    try std.testing.expectError(error.CorruptFrame, decoder.decode(oversized[0..], &output));

    // The magic number of 0.1 is written with its most significant byte
    // first. The other order is the magic number of no earlier format.
    try std.testing.expect(legacy.isMagic(std.mem.readInt(u32, &magic_v01, .little)));
    try std.testing.expect(!legacy.isMagic(std.mem.readInt(u32, magic_v01[0..4], .big)));
    try std.testing.expect(legacy.isMagic(std.mem.readInt(u32, &magic_v02, .little)));
    try std.testing.expect(legacy.isMagic(std.mem.readInt(u32, &magic_v03, .little)));
}

/// One field of a backward bit stream, in the order a decoder reads it.
const Field = struct { value: u32, bits: u6 };

/// A backward bit stream of the fields in the order they are read, with
/// the end mark above them.
fn bitStream(fields: []const Field) ![]u8 {
    var total: usize = 0;
    var value: u128 = 0;
    for (fields) |field| {
        value = value << field.bits | field.value;
        total += field.bits;
    }
    value |= @as(u128, 1) << @intCast(total);
    const bytes = try allocator.alloc(u8, (total + 8) / 8);
    for (bytes, 0..) |*byte, index| byte.* = @truncate(value >> @intCast(8 * index));
    return bytes;
}

/// A Huffman section of a 0.1 frame: a table of two symbols of one bit
/// each, the jump table and the four streams.
fn huffman01(streams: []const []const u8) ![]u8 {
    var jump: [6]u8 = undefined;
    for (streams[0..3], 0..) |stream, index| {
        std.mem.writeInt(u16, jump[2 * index ..][0..2], @intCast(stream.len), .little);
    }
    return std.mem.concat(allocator, u8, &.{ &[_]u8{ 0x80, 0x10 }, &jump, streams[0], streams[1], streams[2], streams[3] });
}

/// A compressed block of a 0.1 frame with `count` Huffman literals in
/// `stream` and no sequences.
fn block01(stream: []const u8, count: u16) ![]u8 {
    const size = [_]u8{ @intCast(count >> 8), @truncate(count) };
    const literals = try std.mem.concat(allocator, u8, &.{ &size, stream });
    defer allocator.free(literals);
    const block = try std.mem.concat(allocator, u8, &.{ &[_]u8{ 0x00, 0x00, @intCast(literals.len) }, literals, &[_]u8{ 0x00, 0x00 } });
    defer allocator.free(block);
    return std.mem.concat(allocator, u8, &.{ &[_]u8{ 0x00, 0x00, @intCast(block.len) }, block });
}

test "Zstd 0.1 Huffman streams take turns at every fourth symbol" {
    var decoder: dec.Decoder01 = .{};
    var output: [64]u8 = undefined;

    // The first stream holds the symbols of the first round and the four
    // that do not fill a second round.
    const streams = [_][]const u8{
        try bitStream(&.{.{ .value = 0b10110010, .bits = 8 }}),
        try bitStream(&.{.{ .value = 0b0110, .bits = 4 }}),
        try bitStream(&.{.{ .value = 0b1100, .bits = 4 }}),
        try bitStream(&.{.{ .value = 0b0011, .bits = 4 }}),
    };
    defer for (streams) |stream| allocator.free(stream);
    const huffman = try huffman01(&streams);
    defer allocator.free(huffman);
    const block = try block01(huffman, 20);
    defer allocator.free(block);
    const frame = try std.mem.concat(allocator, u8, &.{ &magic_v01, block, &end_mark });
    defer allocator.free(frame);

    const result = try decoder.decode(frame, &output);
    try std.testing.expectEqual(@as(usize, 20), result.output_written);
    try std.testing.expectEqualSlices(u8, &.{ 1, 0, 1, 0, 0, 1, 1, 0, 1, 1, 0, 1, 1, 0, 0, 1, 0, 0, 1, 0 }, output[0..20]);

    // A stream that is not consumed exactly is corrupt: the end mark of
    // the fourth stream moves up by two bits.
    var corrupt = frame;
    corrupt[corrupt.len - 6] = 0x13 ^ 0x30;
    try std.testing.expectError(error.CorruptFrame, decoder.decode(corrupt, &output));

    // Fewer than sixteen literals leave three streams without symbols.
    // Each may hold its end mark alone, but not be empty.
    const mark = try bitStream(&.{});
    defer allocator.free(mark);
    const short_streams = [_][]const u8{ try bitStream(&.{.{ .value = 0b101, .bits = 3 }}), mark, mark, mark };
    defer allocator.free(short_streams[0]);
    const short_stream = try huffman01(&short_streams);
    defer allocator.free(short_stream);
    const short_block = try block01(short_stream, 3);
    defer allocator.free(short_block);
    const short = try std.mem.concat(allocator, u8, &.{ &magic_v01, short_block, &end_mark });
    defer allocator.free(short);
    try std.testing.expectEqual(@as(usize, 3), (try decoder.decode(short, &output)).output_written);
    try std.testing.expectEqualSlices(u8, &.{ 1, 0, 1 }, output[0..3]);

    const empty_streams = [_][]const u8{ short_streams[0], "", "", "" };
    const empty_stream = try huffman01(&empty_streams);
    defer allocator.free(empty_stream);
    const empty_block = try block01(empty_stream, 3);
    defer allocator.free(empty_block);
    const empty = try std.mem.concat(allocator, u8, &.{ &magic_v01, empty_block, &end_mark });
    defer allocator.free(empty);
    try std.testing.expectError(error.CorruptFrame, decoder.decode(empty, &output));
}

test "Zstd 0.2 and 0.3 literals in their four forms" {
    inline for (.{ dec.Version.v02, dec.Version.v03 }, .{ magic_v02, magic_v03 }) |version, magic| {
        var decoder: dec.DecoderOf(version) = .{};
        var output: [16]u8 = undefined;

        // Raw literals: a three-byte header with a 22-bit size.
        const raw = magic ++ [_]u8{ 0x00, 0x00, 0x08 } ++ [_]u8{ 0x0D, 0x00, 0x00 } ++ "xyz" ++ [_]u8{ 0x00, 0x00 } ++ end_mark;
        try std.testing.expectEqual(@as(usize, 3), (try decoder.decode(raw[0..], &output)).output_written);
        try std.testing.expectEqualStrings("xyz", output[0..3]);

        // One repeated literal.
        const repeated = magic ++ [_]u8{ 0x00, 0x00, 0x06 } ++ [_]u8{ 0x16, 0x00, 0x00 } ++ [_]u8{'A'} ++ [_]u8{ 0x00, 0x00 } ++ end_mark;
        try std.testing.expectEqual(@as(usize, 5), (try decoder.decode(repeated[0..], &output)).output_written);
        try std.testing.expectEqualStrings("AAAAA", output[0..5]);

        // A Huffman section whose stream is as long as its literals holds
        // them unchanged.
        const unchanged = magic ++ [_]u8{ 0x00, 0x00, 0x0A } ++ [_]u8{ 0x0C, 0x00, 0x60, 0x00, 0x00 } ++ "xyz" ++ [_]u8{ 0x00, 0x00 } ++ end_mark;
        try std.testing.expectEqual(@as(usize, 3), (try decoder.decode(unchanged[0..], &output)).output_written);
        try std.testing.expectEqualStrings("xyz", output[0..3]);

        // A stream of one byte repeats that byte.
        const rle = magic ++ [_]u8{ 0x00, 0x00, 0x08 } ++ [_]u8{ 0x14, 0x00, 0x20, 0x00, 0x00 } ++ [_]u8{'A'} ++ [_]u8{ 0x00, 0x00 } ++ end_mark;
        try std.testing.expectEqual(@as(usize, 5), (try decoder.decode(rle[0..], &output)).output_written);
        try std.testing.expectEqualStrings("AAAAA", output[0..5]);

        // A Huffman section without literals is corrupt.
        const empty = magic ++ [_]u8{ 0x00, 0x00, 0x07 } ++ [_]u8{ 0x00, 0x00, 0x00, 0x00, 0x00 } ++ [_]u8{ 0x00, 0x00 } ++ end_mark;
        try std.testing.expectError(error.CorruptFrame, decoder.decode(empty[0..], &output));
    }
}

/// One sequence of a hand-built block: its literal length, its offset
/// code and the bits that follow the code.
const Sequence = struct { literals: u8, code: u8, bits: u32 = 0 };

/// A block whose literals are `literals` and whose sequences take their
/// literal lengths and offset codes from flat tables of six and five bits
/// and their match lengths from one repeated symbol.
fn sequenceBlock(literals: []const u8, sequences: []const Sequence) ![]u8 {
    var fields: std.ArrayList(Field) = .empty;
    defer fields.deinit(allocator);
    try fields.appendSlice(allocator, &.{ .{ .value = sequences[0].literals, .bits = 6 }, .{ .value = sequences[0].code, .bits = 5 } });
    for (sequences, 0..) |sequence, index| {
        const next = if (index + 1 < sequences.len) sequences[index + 1] else Sequence{ .literals = 0, .code = 0 };
        try fields.appendSlice(allocator, &.{ .{ .value = next.literals, .bits = 6 }, .{ .value = next.code, .bits = 5 } });
        if (sequence.code > 1) try fields.append(allocator, .{ .value = sequence.bits, .bits = @intCast(sequence.code - 1) });
    }
    const stream = try bitStream(fields.items);
    defer allocator.free(stream);
    var header: [5]u8 = undefined;
    std.mem.writeInt(u16, header[0..2], @intCast(sequences.len), .little);
    header[2] = 0x58;
    header[3] = 0;
    header[4] = 0;
    var literals_header: [3]u8 = undefined;
    std.mem.writeInt(u24, &literals_header, @as(u24, @intCast(literals.len)) << 2 | 1, .little);
    return std.mem.concat(allocator, u8, &.{ &literals_header, literals, &header, stream });
}

/// A frame of `magic` with a raw block of `history` and one compressed
/// block of the layout of 0.2.
fn blockFrame(magic: []const u8, history: []const u8, block: []const u8) ![]u8 {
    const size: u24 = @intCast(block.len);
    const header = [_]u8{ @truncate(size >> 16), @truncate(size >> 8), @truncate(size) };
    const raw_size: u24 = @intCast(history.len);
    const raw_header = [_]u8{ 0x40 | @as(u8, @truncate(raw_size >> 16)), @truncate(raw_size >> 8), @truncate(raw_size) };
    // A raw block of size zero would end the frame.
    if (history.len == 0) return std.mem.concat(allocator, u8, &.{ magic, &header, block, &end_mark });
    return std.mem.concat(allocator, u8, &.{ magic, &raw_header, history, &header, block, &end_mark });
}

test "Zstd 0.2 repeats an offset of one at the start of a block" {
    // One sequence without literals repeats the offset a block starts
    // with, which is one in a frame of 0.2 and four in a frame of 0.3. A
    // raw block provides the bytes the match copies.
    const block = try sequenceBlock("", &.{.{ .literals = 0, .code = 0 }});
    defer allocator.free(block);
    var output: [64]u8 = undefined;

    const frame2 = try blockFrame(&magic_v02, "abcd", block);
    defer allocator.free(frame2);
    var decoder2: dec.Decoder02 = .{};
    try std.testing.expectEqualStrings("abcddddd", output[0..(try decoder2.decode(frame2, &output)).output_written]);

    const frame3 = try blockFrame(&magic_v03, "abcd", block);
    defer allocator.free(frame3);
    var decoder3: dec.Decoder03 = .{};
    try std.testing.expectEqualStrings("abcdabcd", output[0..(try decoder3.decode(frame3, &output)).output_written]);
}

test "Zstd 0.3 and 0.4 differ in the offset a sequence with literals repeats" {
    // Four sequences: the first repeats the offset a block starts with,
    // the second takes a new offset of three, the third repeats it, and
    // the fourth has no literals and repeats the offset of the sequence
    // before the third. A frame of 0.3 has made that offset three, because
    // every sequence replaces it, while 0.4 kept four, because the third
    // sequence took no new offset.
    const block = try sequenceBlock("abcdabcdabcdabcd", &.{ .{ .literals = 4, .code = 0 }, .{ .literals = 4, .code = 2, .bits = 1 }, .{ .literals = 4, .code = 0 }, .{ .literals = 0, .code = 0 } });
    defer allocator.free(block);
    var output: [64]u8 = undefined;

    const frame3 = try blockFrame(&magic_v03, "", block);
    defer allocator.free(frame3);
    var decoder3: dec.Decoder03 = .{};
    // The last four literals follow the sequences.
    try std.testing.expectEqualStrings("abcdabcdabcdbcdbabcdbcdbcdbcabcd", output[0..(try decoder3.decode(frame3, &output)).output_written]);

    // A frame of 0.4 has a descriptor byte after its magic number.
    const frame4 = try blockFrame(&(magic_v04 ++ [_]u8{0x0B}), "", block);
    defer allocator.free(frame4);
    var decoder4: dec.Decoder04 = .{};
    try std.testing.expectEqualStrings("abcdabcdabcdbcdbabcdbcdbbcdbabcd", output[0..(try decoder4.decode(frame4, &output)).output_written]);
}

test "Zstd 0.1 and 0.2 reject a match that repeats the unset offset" {
    // A first sequence with literals and offset code zero repeats the
    // offset of the sequence before it, which no sequence has set. The
    // reference copies such a match from its own position.
    const block = try sequenceBlock("abcd", &.{.{ .literals = 4, .code = 0 }});
    defer allocator.free(block);
    var output: [64]u8 = undefined;

    const frame2 = try blockFrame(&magic_v02, "", block);
    defer allocator.free(frame2);
    var decoder2: dec.Decoder02 = .{};
    try std.testing.expectError(error.CorruptFrame, decoder2.decode(frame2, &output));

    // A frame of 0.3 repeats the offset four instead.
    const frame3 = try blockFrame(&magic_v03, "", block);
    defer allocator.free(frame3);
    var decoder3: dec.Decoder03 = .{};
    try std.testing.expectEqualStrings("abcdabcd", output[0..(try decoder3.decode(frame3, &output)).output_written]);
}

test "Zstd 0.1 to 0.3 frames end at a block of size zero and leave later bytes" {
    var decoder: dec.Decoder02 = .{};
    var output: [16]u8 = undefined;
    // A raw block of two bytes, a raw block of size zero and the end mark.
    const frame = magic_v02 ++ [_]u8{ 0x40, 0x00, 0x02 } ++ "hi" ++ [_]u8{ 0x40, 0x00, 0x00 } ++ end_mark;
    const result = try decoder.decode(frame[0..], &output);
    try std.testing.expectEqual(dec.Result{ .input_read = 12, .output_written = 2 }, result);
    try std.testing.expectEqualStrings("hi", output[0..2]);

    // A block of one repeated byte is not defined before 0.7.
    const repeated = magic_v02 ++ [_]u8{ 0x80, 0x00, 0x02 } ++ [_]u8{'x'} ++ end_mark;
    try std.testing.expectError(error.CorruptFrame, decoder.decode(repeated[0..], &output));
}
