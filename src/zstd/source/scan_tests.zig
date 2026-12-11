const std = @import("std");
const common = @import("stream_cursor_tests/common.zig");
const legacy = @import("../legacy/test_support.zig");

const t = std.testing;
const Count = common.core.StreamCount;
const Format = common.source_frame.FrameFormat;
const compressed = &[_]u8{ 0x29, 'z', 0x00 }; // Five RLE literals, zero sequences.

fn expectFrame(frame: anytype, kind: @TypeOf(.data), encoded: u64, decoded: ?Count, bound: Count) !void {
    try t.expectEqual(@as(@TypeOf(frame.kind), kind), frame.kind);
    try t.expectEqual(encoded, frame.encoded_len);
    try t.expectEqual(decoded, frame.decoded_len);
    try t.expectEqual(bound, frame.decoded_bound);
}

fn expectStream(stream: anytype, encoded: u64, decoded: ?Count, bound: Count, data_frames: Count, skippable_frames: Count, skippable_bytes: Count) !void {
    try t.expectEqual(encoded, stream.encoded_len);
    try t.expectEqual(decoded, stream.decoded_len);
    try t.expectEqual(bound, stream.decoded_bound);
    try t.expectEqual(data_frames, stream.data_frames);
    try t.expectEqual(skippable_frames, stream.skippable_frames);
    try t.expectEqual(skippable_bytes, stream.skippable_bytes);
}

fn exactModern(comptime Z: type) !void {
    var fixture: common.Fixture = .{};
    // Window of 1152 bytes, checksum, and dictionary ID 7 without content size.
    common.appendDataHeader(&fixture, 0x05, 0x01, null);
    fixture.appendByte(7);
    const raw = fixture.len + 3;
    common.appendRawBlock(&fixture, "abc", false);
    const repeated = fixture.len + 3;
    common.appendRleBlock(&fixture, 'z', 9, true);
    const checksum = fixture.len;
    common.appendChecksum(&fixture, "abc" ++ "z" ** 9);
    const frame_end = fixture.len;
    fixture.appendSlice("junk");

    const forbidden = [_]common.Span{
        .{ .offset = raw, .len = 3 },
        .{ .offset = repeated, .len = 1 },
        .{ .offset = checksum, .len = 4 },
        .{ .offset = frame_end, .len = 4 },
    };
    var source: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &forbidden };
    for ([_]Format{ .standard, .magicless }) |format| {
        const start: usize = if (format == .standard) 0 else 4;
        const exact: Z.FrameScanOptions = .{
            .format = format,
            .max_frames = 1,
            .max_window_size = 1152,
            .max_block_size = 9,
            .max_decoded_bound = 12,
        };
        const frame = try Z.scanFrame(fixture.bytes()[start..], exact);
        try expectFrame(frame, .data, frame_end - start, 12, 12);
        try t.expectEqual(@as(u32, 7), frame.dictionary_id);
        try t.expectEqualDeep(frame, try Z.scanSourceFrame(source.source(), start, fixture.len - start, exact));
        try expectStream(try Z.scanSourceStream(source.source(), start, frame_end - start, exact), frame_end - start, 12, 12, 1, 0, 0);

        for (0..frame_end - start) |len| {
            try t.expectError(error.TruncatedFrame, Z.scanFrame(fixture.bytes()[start..][0..len], exact));
        }
        try t.expectError(error.TruncatedFrame, Z.scanSourceFrame(source.source(), start, frame_end - start - 1, exact));

        var capped = exact;
        capped.max_window_size -= 1;
        try t.expectError(error.OutputLimitExceeded, Z.scanSourceFrame(source.source(), start, frame_end - start, capped));
        capped = exact;
        capped.max_block_size -= 1;
        try t.expectError(error.OutputLimitExceeded, Z.scanSourceFrame(source.source(), start, frame_end - start, capped));
        capped = exact;
        capped.max_decoded_bound -= 1;
        try t.expectError(error.OutputLimitExceeded, Z.scanSourceFrame(source.source(), start, frame_end - start, capped));
    }
    try t.expect(!source.forbidden_read);
    try t.expectError(error.InvalidMagic, Z.scanStream(fixture.bytes(), .{}));
    try t.expectError(error.TruncatedFrame, Z.scanStream(fixture.bytes()[0 .. frame_end + 1], .{}));
}

fn compressedBounds(comptime Z: type) !void {
    var fixture: common.Fixture = .{};
    // A 1 KiB window sets the wire block maximum for both compressed blocks.
    common.appendDataHeader(&fixture, 0, 0, null);
    common.appendRawBlock(&fixture, "abc", false);
    const first_payload = fixture.len + 3;
    common.appendBlockHeader(&fixture, 2, compressed.len, false);
    fixture.appendSlice(compressed);
    common.appendRleBlock(&fixture, 'y', 7, false);
    const second_payload = fixture.len + 3;
    common.appendBlockHeader(&fixture, 2, compressed.len, true);
    fixture.appendSlice(compressed);
    const unknown_end = fixture.len;

    common.appendDataHeader(&fixture, 0x20, null, 5);
    const declared_payload = fixture.len + 3;
    common.appendBlockHeader(&fixture, 2, compressed.len, true);
    fixture.appendSlice(compressed);
    const forbidden = [_]common.Span{
        .{ .offset = first_payload, .len = compressed.len },
        .{ .offset = second_payload, .len = compressed.len },
        .{ .offset = declared_payload, .len = compressed.len },
    };
    var source: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &forbidden };
    const bound = 3 + 2 * 1024 + 7;
    // A lower caller block limit admits these wire headers without shrinking
    // the format maximum used to bound the output of compressed blocks.
    const options: Z.FrameScanOptions = .{ .max_block_size = 7, .max_decoded_bound = bound + 5 };
    const unknown = try Z.scanSourceFrame(source.source(), 0, fixture.len, options);
    try expectFrame(unknown, .data, unknown_end, null, bound);
    const declared = try Z.scanSourceFrame(source.source(), unknown_end, fixture.len - unknown_end, options);
    try expectFrame(declared, .data, fixture.len - unknown_end, 5, 5);
    const stream = try Z.scanStream(fixture.bytes(), options);
    try expectStream(stream, fixture.len, null, bound + 5, 2, 0, 0);
    try t.expectEqualDeep(stream, try Z.scanSourceStream(source.source(), 0, fixture.len, options));
    try t.expectError(error.OutputLimitExceeded, Z.scanStream(fixture.bytes(), .{ .max_decoded_bound = bound + 4 }));
    try t.expectError(error.OutputLimitExceeded, Z.scanFrame(fixture.bytes(), .{ .max_decoded_bound = bound - 1 }));
    try t.expect(!source.forbidden_read);

    // A 512 KiB window still limits each block to 128 KiB.
    fixture.storage[5] = 0x48;
    try expectFrame(try Z.scanFrame(fixture.bytes(), .{}), .data, unknown_end, null, 3 + 2 * 128 * 1024 + 7);
}

fn legacyBounds(comptime Z: type) !void {
    const v06 = try legacy.decodeHex("legacy-v06-single-stream.frame.hex");
    defer t.allocator.free(v06);
    const v07 = try legacy.decodeHex("legacy-v07-single-stream-checksum.frame.hex");
    defer t.allocator.free(v07);
    // A v0.7 frame without a size field, containing raw and RLE blocks.
    const raw_rle = "\x27\xb5\x2f\xfd\x00\x00" ++ "\x40\x00\x03abc" ++ "\x80\x00\x07z" ++ "\xc0\x00\x00";
    const v07_window = 1024;
    try expectFrame(try Z.scanFrame(raw_rle, .{ .max_window_size = v07_window }), .legacy, raw_rle.len, 10, 10);
    try t.expectError(error.OutputLimitExceeded, Z.scanFrame(raw_rle, .{ .max_window_size = v07_window - 1 }));
    try t.expectError(error.OutputLimitExceeded, Z.scanFrame(raw_rle, .{ .max_block_size = 6 }));

    var fixture: common.Fixture = .{};
    const skip = common.appendSkippable(&fixture, 15, "abc");
    const older = common.appendFrame(&fixture, v06);
    const newer = common.appendFrame(&fixture, v07);
    common.appendDataHeader(&fixture, 0x20, null, 4);
    common.appendRleBlock(&fixture, 'x', 4, true);

    // Both fixtures carry one compressed block and a size of 100. Only v0.7
    // guarantees its declared size. Its checksum shares the end mark.
    const forbidden = [_]common.Span{
        .{ .offset = skip + 8, .len = 3 },
        .{ .offset = older + 9, .len = v06.len - 12 },
        .{ .offset = newer + 9, .len = v07.len - 12 },
        .{ .offset = fixture.len - 1, .len = 1 },
    };
    var source: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &forbidden };
    const legacy_block_max = 128 * 1024;
    const skipped = try Z.scanSourceFrame(source.source(), skip, fixture.len - skip, .{});
    try expectFrame(skipped, .skippable, older - skip, 0, 0);
    try t.expectEqual(@as(u32, 0), skipped.dictionary_id);
    try expectFrame(try Z.scanSourceFrame(source.source(), older, fixture.len - older, .{}), .legacy, v06.len, null, legacy_block_max);
    try expectFrame(try Z.scanSourceFrame(source.source(), newer, fixture.len - newer, .{}), .legacy, v07.len, 100, 100);
    const stream = try Z.scanSourceStream(source.source(), 0, fixture.len, .{ .max_frames = 4, .max_skippable_bytes = 3 });
    try expectStream(stream, fixture.len, null, legacy_block_max + 104, 3, 1, 3);
    try t.expectEqualDeep(stream, try Z.scanStream(fixture.bytes(), .{}));
    try t.expectError(error.OutputLimitExceeded, Z.scanFrame(fixture.bytes(), .{ .max_frames = 0 }));
    try t.expectError(error.OutputLimitExceeded, Z.scanStream(fixture.bytes(), .{ .max_frames = 3 }));
    try t.expectError(error.OutputLimitExceeded, Z.scanFrame(fixture.bytes(), .{ .max_skippable_bytes = 2 }));
    try t.expectError(error.TruncatedFrame, Z.scanFrame(v07[0 .. v07.len - 1], .{}));
    try t.expect(!source.forbidden_read);
}

const SparseSource = struct {
    const base: u64 = (1 << 32) + 23;
    const wide_payload = std.math.maxInt(u32);
    const first = "\x50\x2a\x4d\x18\xff\xff\xff\xff";
    const second = "\x51\x2a\x4d\x18\x03\x00\x00\x00";
    const data_header = "\x28\xb5\x2f\xfd\x20\x01\x09\x00\x00";
    const second_offset = base + first.len + wide_payload;
    const data_offset = second_offset + second.len + 3;
    const end = data_offset + data_header.len + 1;

    calls: usize = 0,

    fn readAt(raw: *anyopaque, absolute: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *SparseSource = @ptrCast(@alignCast(raw));
        self.calls += 1;
        const spans = [_]struct { offset: u64, bytes: []const u8 }{
            .{ .offset = base, .bytes = first },
            .{ .offset = second_offset, .bytes = second },
            .{ .offset = data_offset, .bytes = data_header },
        };
        for (spans) |span| {
            if (absolute < span.offset or absolute - span.offset >= span.bytes.len) continue;
            const relative: usize = @intCast(absolute - span.offset);
            if (output.len > span.bytes.len - relative) return error.SourceReadFailed;
            output[0] = span.bytes[relative];
            return 1;
        }
        return error.SourceReadFailed;
    }
};

fn wideSource(comptime Z: type) !void {
    const S = SparseSource;
    var sparse: S = .{};
    const source: Z.ByteSource = .{ .context = &sparse, .len = S.end, .read_at = S.readAt };
    const encoded = S.end - S.base;
    const skippable_bytes = @as(Count, S.wide_payload) + 3;
    const first = try Z.scanSourceFrame(source, S.base, encoded, .{});
    try expectFrame(first, .skippable, S.second_offset - S.base, 0, 0);
    try t.expectEqual(@as(usize, S.first.len), sparse.calls);

    sparse.calls = 0;
    const scan = try Z.scanSourceStream(source, S.base, encoded, .{ .max_skippable_bytes = skippable_bytes });
    try expectStream(scan, encoded, 1, 1, 1, 2, skippable_bytes);
    try t.expectEqual(@as(usize, S.first.len + S.second.len + S.data_header.len), sparse.calls);
    try t.expectError(error.OutputLimitExceeded, Z.scanSourceStream(source, S.base, encoded, .{ .max_skippable_bytes = skippable_bytes - 1 }));
    try t.expectError(error.TruncatedFrame, Z.scanSourceStream(source, S.base, encoded - 1, .{}));
    try t.expectError(error.TruncatedFrame, Z.scanSourceStream(source, S.base, encoded + 1, .{}));
    try t.expectError(error.IntegerOverflow, Z.scanSourceFrame(source, std.math.maxInt(u64), 1, .{}));
}

fn malformed(comptime Z: type) !void {
    try expectStream(try Z.scanStream("", .{}), 0, 0, 0, 0, 0, 0);
    try t.expectError(error.TruncatedFrame, Z.scanFrame("", .{}));
    const reserved_block = "\x28\xb5\x2f\xfd\x20\x00\x07\x00\x00";
    try t.expectError(error.CorruptFrame, Z.scanFrame(reserved_block, .{}));
    // An RLE block declares 1025 bytes in a frame with a 1024-byte window.
    const oversized_block = "\x28\xb5\x2f\xfd\x00\x00\x0b\x20\x00z";
    try t.expectError(error.CorruptFrame, Z.scanStream(oversized_block, .{}));
    const size_mismatch = "\x28\xb5\x2f\xfd\x20\x02\x09\x00\x00z";
    try t.expectError(error.SizeMismatch, Z.scanFrame(size_mismatch, .{}));

    var failed: common.TrackingSource = .{ .bytes = reserved_block, .mode = .fail };
    try t.expectError(error.SourceReadFailed, Z.scanSourceFrame(failed.source(), 0, failed.bytes.len, .{}));
    failed.mode = .zero;
    try t.expectError(error.TruncatedFrame, Z.scanSourceFrame(failed.source(), 0, failed.bytes.len, .{}));
    failed.mode = .excessive;
    try t.expectError(error.SourceReadFailed, Z.scanSourceStream(failed.source(), 0, failed.bytes.len, .{}));
}

fn magiclessStream(comptime Z: type) !void {
    var fixture: common.Fixture = .{};
    common.appendMagiclessHeader(&fixture, 0x20, null, 2);
    common.appendRawBlock(&fixture, "ab", true);
    common.appendMagiclessHeader(&fixture, 0x20, null, 5);
    common.appendRleBlock(&fixture, 'z', 5, true);

    const scan = try Z.scanStream(fixture.bytes(), .{ .format = .magicless, .max_frames = 2 });
    try expectStream(scan, fixture.len, 7, 7, 2, 0, 0);
    try t.expectError(error.OutputLimitExceeded, Z.scanStream(fixture.bytes(), .{ .format = .magicless, .max_frames = 1 }));
    try t.expectError(error.InvalidMagic, Z.scanStream(fixture.bytes(), .{}));
}

pub fn contracts(comptime Z: type) !void {
    try exactModern(Z);
    try compressedBounds(Z);
    try legacyBounds(Z);
    try wideSource(Z);
    try malformed(Z);
    try magiclessStream(Z);
}
