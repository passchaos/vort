//! Public contracts for suffix-loaded, single-buffer Zstandard decoding.
const std = @import("std");
const t = std.testing;

const sentinel: u8 = 0xa5;
const magic = "\x28\xb5\x2f\xfd";
const raw_plain = "0123456789abcdefghijklmnopqrstuv";
const raw = magic ++ "\x20\x20\x01\x01\x00" ++ raw_plain;
const rle_plain = "r" ** 64;
const rle_then_raw = magic ++ "\x20\x43\x02\x02\x00r\x19\x00\x00end";
const rle_checksum = magic ++ "\x24\x40\x03\x02\x00r\xc9\x52\x34\x19";
const skip = "\x5f\x2a\x4d\x18\x04\x00\x00\x00skip";
const empty = magic ++ "\x20\x00\x01\x00\x00";

// libzstd 1.6.0, level 3, checksum enabled and content size omitted.
const compressed = magic ++ "\x04\x08\x9d\x00\x00\x60\x61\x62\x72\x61\x63\x61\x64\x61\x62\x72\x61\x21\x01\x00\xf1\xff\x2f\x49\x60\x33\x89\xd1";
const compressed_plain = ("abracadabra!" ** 171)[0..2048];
const compressed_payload = compressed[9 .. compressed.len - 4];
const compressed_then_raw = magic ++ "\x00\x08\x9c\x00\x00" ++ compressed_payload ++ "\x19\x00\x00end";
const compressed_then_raw_plain = compressed_plain ++ "end";

pub fn contracts(comptime Z: type) !void {
    try geometry(Z);
    try checksum(Z);
    try preflight(Z);
    try dictionaries(Z);
}

fn seed(buffer: []u8, wire: []const u8) void {
    @memset(buffer, sentinel);
    @memcpy(buffer[buffer.len - wire.len ..], wire);
}

fn expectSeeded(buffer: []const u8, wire: []const u8) !void {
    const wire_start = buffer.len - wire.len;
    try t.expect(std.mem.allEqual(u8, buffer[0..wire_start], sentinel));
    try t.expectEqualSlices(u8, wire, buffer[wire_start..]);
}

fn expectFits(
    comptime Z: type,
    wire: []const u8,
    plain: []const u8,
    required: usize,
    options: Z.FrameDecodeOptions,
) !void {
    const layout = try Z.inspectFrameInPlace(wire, options);
    try t.expectEqual(plain.len, layout.decoded_len);
    try t.expectEqual(required, layout.required_buffer_len);
    try t.expectEqual(required - plain.len, layout.margin());

    const guarded = try t.allocator.alloc(u8, required + 2);
    defer t.allocator.free(guarded);
    @memset(guarded, sentinel);
    const exact = guarded[1 .. guarded.len - 1];
    if (required > wire.len) {
        const short = exact[0 .. exact.len - 1];
        seed(short, wire);
        try t.expectError(error.OutputTooSmall, Z.decodeFrameInPlace(short, wire.len, options));
        try expectSeeded(short, wire);
        try t.expectEqual(sentinel, exact[exact.len - 1]);
    } else if (required != 0) {
        seed(exact, wire);
        try t.expectError(error.TruncatedFrame, Z.decodeFrameInPlace(exact[0 .. exact.len - 1], wire.len, options));
        try expectSeeded(exact, wire);
    }

    seed(exact, wire);
    try t.expectEqual(plain.len, try Z.decodeFrameInPlace(exact, wire.len, options));
    try t.expectEqualSlices(u8, plain, exact[0..plain.len]);
    try t.expectEqual(sentinel, guarded[0]);
    try t.expectEqual(sentinel, guarded[guarded.len - 1]);
}

fn geometry(comptime Z: type) !void {
    // The exact buffer puts the raw payload at [9, 41) and output at [0, 32).
    try expectFits(Z, raw, raw_plain, raw.len, .{});
    // End the RLE output on its already-read repeated byte, immediately before
    // the next block header. A shorter buffer would overwrite that header.
    try expectFits(Z, rle_then_raw, rle_plain ++ "end", rle_plain.len + 3 + "end".len, .{});
    try expectFits(Z, rle_checksum, rle_plain, rle_plain.len + 4, .{});
    // The compressed output ends at the start of its still-borrowed payload.
    // The next raw block can write into those now-consumed payload bytes.
    try expectFits(
        Z,
        compressed_then_raw,
        compressed_then_raw_plain,
        compressed_plain.len + compressed_payload.len + 3 + "end".len,
        .{},
    );
    try expectFits(Z, compressed[4..], compressed_plain, compressed_plain.len + compressed_payload.len + 4, .{ .format = .magicless });
    const joined = raw ++ skip ++ compressed;
    const joined_plain = raw_plain ++ compressed_plain;
    try expectFits(Z, joined, joined_plain, joined_plain.len + compressed_payload.len + 4, .{
        .max_frames = 3,
        .max_skippable_bytes = 4,
        .max_window_size = 2048,
        .max_block_size = 2048,
        .max_output_len = joined_plain.len,
        .expected_output_len = joined_plain.len,
    });
    try expectFits(Z, "", "", 0, .{ .max_frames = 0 });
    try expectFits(Z, empty, "", empty.len, .{ .max_output_len = 0 });
    try expectFits(Z, skip, "", skip.len, .{ .max_output_len = 0 });
}

fn checksum(comptime Z: type) !void {
    const bad = compressed[0 .. compressed.len - 1] ++ "\x00";
    const required = compressed_plain.len + compressed_payload.len + 4;
    const layout = try Z.inspectFrameInPlace(bad, .{});
    try t.expectEqual(compressed_plain.len, layout.decoded_len);
    try t.expectEqual(required, layout.required_buffer_len);
    var backing: [required]u8 = undefined;
    const short = backing[0 .. required - 1];
    seed(short, bad);
    try t.expectError(error.OutputTooSmall, Z.decodeFrameInPlace(short, bad.len, .{}));
    try expectSeeded(short, bad);

    seed(&backing, bad);
    try t.expectError(error.ChecksumMismatch, Z.decodeFrameInPlace(&backing, bad.len, .{}));
    try expectFits(Z, bad, compressed_plain, required, .{ .ignore_content_checksum = true });
    try expectRejected(Z, error.TruncatedFrame, bad[0 .. bad.len - 1], .{ .ignore_content_checksum = true });

    var profile: Z.DecodeMemoryProfile = .{};
    try expectFits(Z, compressed, compressed_plain, required, .{
        .max_total_working_memory = 0,
        .memory_profile = &profile,
    });
    try t.expect(profile.available);
    try t.expectEqual(@as(?usize, 0), profile.limit);
    try t.expectEqual(@as(usize, 0), profile.live_requested_bytes);
    try t.expectEqual(@as(usize, 0), profile.peak_requested_bytes);
}

fn expectRejected(
    comptime Z: type,
    expected: Z.Error,
    wire: []const u8,
    options: Z.FrameDecodeOptions,
) !void {
    try t.expectError(expected, Z.inspectFrameInPlace(wire, options));
    var backing: [4096]u8 = undefined;
    seed(&backing, wire);
    try t.expectError(expected, Z.decodeFrameInPlace(&backing, wire.len, options));
    try expectSeeded(&backing, wire);
}

fn preflight(comptime Z: type) !void {
    const joined = raw ++ skip ++ compressed;
    try expectRejected(Z, error.OutputLimitExceeded, joined, .{ .max_frames = 2 });
    try expectRejected(Z, error.OutputLimitExceeded, raw ++ skip ++ skip, .{ .max_skippable_bytes = 7 });
    try expectRejected(Z, error.OutputLimitExceeded, joined, .{ .max_window_size = 2047 });
    try expectRejected(Z, error.OutputLimitExceeded, joined, .{ .max_block_size = 2047 });
    try expectRejected(Z, error.OutputLimitExceeded, joined, .{ .max_output_len = raw_plain.len + compressed_plain.len - 1 });
    try expectRejected(Z, error.SizeMismatch, joined, .{ .expected_output_len = raw_plain.len + compressed_plain.len + 1 });
    const bad_pledge = magic ++ "\x20\x21" ++ raw[6..];
    try expectRejected(Z, error.SizeMismatch, bad_pledge, .{});

    const pre = magic ++ "\x20\x03\x19\x00\x00pre";
    const missing_payload = pre ++ compressed[0..9];
    try expectRejected(Z, error.OutputLimitExceeded, missing_payload, .{ .max_block_size = compressed_payload.len - 1 });
    try expectRejected(Z, error.TruncatedFrame, missing_payload, .{ .max_block_size = compressed_payload.len });
    try expectRejected(Z, error.CorruptFrame, raw ++ magic ++ "\x00\x00\x07\x00\x00", .{});
    try expectRejected(Z, error.InvalidMagic, raw ++ "nope", .{});
    try expectRejected(Z, error.UnsupportedZstdFeature, raw ++ "\x27\xb5\x2f\xfd", .{});
    try expectRejected(Z, error.InvalidBlockPlan, raw, .{ .max_block_size = 0 });
}

fn dictionaries(comptime Z: type) !void {
    // This ID-less block copies four history bytes from the external dictionary.
    const raw_dict_wire = magic ++ "\x00\x00\x3d\x00\x00\x00\x01\x54\x00\x02\x01\x07";
    const raw_dict = "wxyz";
    const raw_options: Z.FrameDecodeOptions = .{ .dictionary = Z.NativeDictionary.initRawContent(raw_dict) };
    try expectFits(Z, raw_dict_wire, raw_dict, raw_dict_wire.len, raw_options);

    var backing: [32]u8 = undefined;
    seed(&backing, raw_dict_wire);
    @memcpy(backing[0..raw_dict.len], raw_dict);
    const before = backing;
    const aliased: Z.FrameDecodeOptions = .{ .dictionary = Z.NativeDictionary.initRawContent(backing[0..raw_dict.len]) };
    try t.expectError(error.InvalidBlockPlan, Z.decodeFrameInPlace(&backing, raw_dict_wire.len, aliased));
    try t.expectEqualSlices(u8, &before, &backing);

    // The frozen frame uses Repeat mode for all three dictionary FSE tables.
    const dict_hex = comptime std.mem.trim(u8, @embedFile("../testdata/libzstd-trained-repeat.dict.hex"), " \r\n\t");
    const wire_hex = comptime std.mem.trim(u8, @embedFile("../testdata/libzstd-trained-repeat.frame.hex"), " \r\n\t");
    var dict_bytes: [dict_hex.len / 2]u8 = undefined;
    var wire: [wire_hex.len / 2]u8 = undefined;
    _ = try std.fmt.hexToBytes(&dict_bytes, dict_hex);
    _ = try std.fmt.hexToBytes(&wire, wire_hex);
    const standard = (try Z.NativeDictionary.initFromStandardDictionary(&dict_bytes)).dictionary;
    const prepared = try Z.PreparedDecodeDictionary.init(standard);
    const handles = [_]Z.NativeDictionary{ Z.NativeDictionary.init(7, "other"), prepared.handle() };
    const catalog = try Z.NativeDictionarySet.initChecked(&handles);
    const options: Z.FrameDecodeOptions = .{ .dictionary_set = catalog };
    const plain = try Z.decodeFrameAllocWithDictionary(t.allocator, &wire, standard);
    defer t.allocator.free(plain);
    try t.expectEqual(@as(usize, 2304), plain.len);
    try expectFits(Z, &wire, plain, plain.len + wire.len - 14, options);
    try expectFits(Z, wire[4..], plain, plain.len + wire.len - 14, .{
        .format = .magicless,
        .dictionary = prepared.handle(),
    });
    try expectRejected(Z, error.NeedDictionary, &wire, .{});
    try expectRejected(Z, error.NeedDictionary, &wire, .{ .dictionary = handles[0] });
}
