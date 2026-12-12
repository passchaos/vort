const std = @import("std");
const support = @import("../legacy/test_support.zig");
const early = @import("../legacy/v01_v03_tests.zig");
const v04 = @import("../legacy/v04_tests.zig");
const v05 = @import("../legacy/v05_tests.zig");
const v06 = @import("../legacy/v06_tests.zig");
const v07 = @import("../legacy/v07_tests.zig");
const tracking = @import("stream_cursor_tests/common.zig");

const allocator = support.allocator;
const prefix = "prefix";
const suffix = "tail";
const prefix_frame = "\x28\xb5\x2f\xfd\x20\x06\x31\x00\x00" ++ prefix;
const suffix_frame = "\x28\xb5\x2f\xfd\x20\x04\x21\x00\x00" ++ suffix;
const block_limit = 128 * 1024;
const sentinel = 0xa5;

fn archive(
    comptime Z: type,
    storage: []u8,
    middle: []const u8,
    middle_len: usize,
    middle_hash: u64,
) ![]u8 {
    var end: usize = 0;
    for ([_][]const u8{ prefix_frame, middle, suffix_frame }) |frame| {
        @memcpy(storage[end..][0..frame.len], frame);
        end += frame.len;
    }
    const table_len = try Z.encodeNativeSeekTableInto(&.{
        .{ .compressed_size = prefix_frame.len, .decompressed_size = prefix.len, .checksum = @truncate(std.hash.XxHash64.hash(0, prefix)) },
        .{ .compressed_size = @intCast(middle.len), .decompressed_size = @intCast(middle_len), .checksum = @truncate(middle_hash) },
        .{ .compressed_size = suffix_frame.len, .decompressed_size = suffix.len, .checksum = @truncate(std.hash.XxHash64.hash(0, suffix)) },
    }, true, storage[end..]);
    return storage[0 .. end + table_len];
}

fn workspaceFor(comptime Z: type, a: std.mem.Allocator, needed: Z.SourceSeekableRangeRequirements) !Z.SourceFrameWorkspace {
    return .{
        .history = try a.alloc(u8, needed.history),
        .staging = try a.alloc(u8, needed.staging),
        .literal_page = try a.alloc(u8, needed.literal_page),
        .sequence_page = try a.alloc(u8, needed.sequence_page),
        .legacy = try a.alignedAlloc(u8, Z.SourceFrameLegacyWorkspaceAlignment, needed.legacy),
    };
}

fn mixedRanges(comptime Z: type, comptime fixture: support.Fixture, window: usize, header_len: usize) !void {
    const wire = try support.decodeHex(fixture.name ++ ".frame.hex");
    defer allocator.free(wire);
    const legacy_plain = try Z.decodeFrameAlloc(allocator, wire);
    defer allocator.free(legacy_plain);
    try std.testing.expectEqual(fixture.output_len, legacy_plain.len);
    try support.expectHash(fixture.output_hash, legacy_plain);
    const plain = try std.mem.concat(allocator, u8, &.{ prefix, legacy_plain, suffix });
    defer allocator.free(plain);
    var storage: [256]u8 = undefined;
    var source: tracking.TrackingSource = .{ .bytes = try archive(Z, &storage, wire, fixture.output_len, fixture.output_hash) };
    var entries: [3]Z.NativeSeekTableEntry = undefined;
    const index = try (try Z.openSourceSeekTable(source.source())).buildIndex(&entries);
    const legacy_end = prefix.len + fixture.output_len;
    const options: Z.SourceSeekableDecodeOptions = .{
        .frame_decoded_max = fixture.output_len,
        .max_window_size = window,
        .max_block_size = fixture.output_len,
    };

    // Preflight reads only the selected legacy frame header and sizes scratch
    // for the requested byte.
    source.forbidden = &.{
        .{ .offset = 0, .len = prefix_frame.len },
        .{ .offset = prefix_frame.len + header_len, .len = source.bytes.len - prefix_frame.len - header_len },
    };
    const single = try Z.sourceSeekableRangeRequirementsWide(index, prefix.len + 20, 1, options);
    try std.testing.expect(!source.forbidden_read);
    try std.testing.expectEqual(window, single.history);
    try std.testing.expectEqual(fixture.output_len + 3, single.staging);
    try std.testing.expectEqual(@as(usize, 0), single.literal_page);
    try std.testing.expectEqual(@as(usize, 0), single.sequence_page);
    try std.testing.expectEqual(Z.SourceFrameLegacyWorkspaceLen(), single.legacy);
    try std.testing.expectEqual(@as(usize, 1), single.range_scratch);
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const legacy_only = try workspaceFor(Z, a, single);
    source.forbidden = &.{
        .{ .offset = 0, .len = prefix_frame.len },
        .{ .offset = prefix_frame.len + wire.len, .len = source.bytes.len - prefix_frame.len - wire.len },
    };
    var byte: [1]u8 = undefined;
    var one: [1]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 1), try Z.decodeSourceSeekableRangeInto(index, prefix.len + 20, &byte, legacy_only, &one, options));
    try std.testing.expectEqual(legacy_plain[20], byte[0]);
    try std.testing.expect(!source.forbidden_read);

    // A range entirely in a current frame needs no legacy workspace and
    // can read independently of the preceding legacy entry.
    source.forbidden = &.{
        .{ .offset = 0, .len = prefix_frame.len + wire.len },
        .{ .offset = prefix_frame.len + wire.len + suffix_frame.len, .len = source.bytes.len - prefix_frame.len - wire.len - suffix_frame.len },
    };
    const current = try Z.sourceSeekableRangeRequirements(index, legacy_end, 1, options);
    try std.testing.expectEqual(@as(usize, 0), current.legacy);
    try std.testing.expectEqual(@as(usize, 1), try Z.decodeSourceSeekableRangeInto(index, legacy_end, &byte, try workspaceFor(Z, a, current), &one, options));
    try std.testing.expectEqual(suffix[0], byte[0]);
    try std.testing.expect(!source.forbidden_read);

    source.forbidden = &.{};
    const needed = try Z.sourceSeekableRangeRequirements(index, 0, plain.len, options);
    try std.testing.expectEqualDeep(needed, try Z.sourceSeekableRangeRequirementsWide(index, 0, plain.len, options));
    try std.testing.expectEqual(fixture.output_len, needed.range_scratch);
    const workspace = try workspaceFor(Z, a, needed);
    const scratch = try a.alloc(u8, needed.range_scratch);
    var output: [prefix.len + fixture.output_len + suffix.len]u8 = undefined;
    for ([_]struct { offset: usize, len: usize, frames: usize }{
        .{ .offset = prefix.len - 2, .len = 5, .frames = 2 },
        .{ .offset = legacy_end - 4, .len = 6, .frames = 2 },
        .{ .offset = 0, .len = plain.len, .frames = 3 },
    }) |range| {
        const expected = plain[range.offset..][0..range.len];
        const outcome = Z.decodeSourceSeekableRangeIntoWithProgress(index, range.offset, output[0..range.len], workspace, scratch, options);
        try std.testing.expectEqualDeep(Z.SourceSeekableRangeOutcome{ .complete = .{
            .output_written = range.len,
            .next_decoded_offset = range.offset + range.len,
            .frames_committed = range.frames,
        } }, outcome);
        try std.testing.expectEqualSlices(u8, expected, output[0..range.len]);
        var writer = std.Io.Writer.fixed(&output);
        try std.testing.expectEqual(@as(u64, range.len), try Z.decodeSourceSeekableRangeToWriter(index, range.offset, range.len, &writer, workspace, scratch, options));
        try std.testing.expectEqualSlices(u8, expected, writer.buffered());
    }
}

fn unknownWindow(comptime Z: type, comptime fixture: support.Fixture) !void {
    const wire = try support.decodeHex(fixture.name ++ ".frame.hex");
    defer allocator.free(wire);
    var storage: [256]u8 = undefined;
    var source: tracking.TrackingSource = .{ .bytes = try archive(Z, &storage, wire, fixture.output_len, fixture.output_hash) };
    var entries: [3]Z.NativeSeekTableEntry = undefined;
    const index = try (try Z.openSourceSeekTable(source.source())).buildIndex(&entries);

    const selection = prefix.len + fixture.output_len - 1;
    const options: Z.SourceSeekableDecodeOptions = .{ .max_window_size = fixture.output_len };
    const needed = try Z.sourceSeekableRangeRequirements(index, selection, 1, options);
    try std.testing.expectEqual(fixture.output_len, needed.history);
    try std.testing.expectEqual(@as(usize, block_limit + 3), needed.staging);
    try std.testing.expectEqual(@as(usize, 1), needed.range_scratch);
    try std.testing.expectError(error.OutputLimitExceeded, Z.sourceSeekableRangeRequirements(index, selection, 1, .{
        .max_window_size = fixture.output_len - 1,
    }));
    const plain = try Z.decodeFrameAlloc(allocator, wire);
    defer allocator.free(plain);
    try std.testing.expectEqual(fixture.output_len, plain.len);
    try support.expectHash(fixture.output_hash, plain);
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    var byte: [1]u8 = undefined;
    var scratch: [1]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 1), try Z.decodeSourceSeekableRangeInto(index, selection, &byte, try workspaceFor(Z, arena.allocator(), needed), &scratch, options));
    try std.testing.expectEqual(plain[selection - prefix.len], byte[0]);
}

const failure_offset = prefix.len - 2;
const failure_len = 8;
const published = prefix[failure_offset..];

fn expectFrameFailure(
    comptime Z: type,
    index: Z.SourceSeekIndex,
    workspace: Z.SourceFrameWorkspace,
    scratch: []u8,
    options: Z.SourceSeekableDecodeOptions,
    expected_error: Z.Error,
) !void {
    var output: [failure_len]u8 = @splat(sentinel);
    const failed = Z.decodeSourceSeekableRangeIntoWithProgress(index, failure_offset, &output, workspace, scratch, options);
    try std.testing.expectEqualDeep(Z.SourceSeekableRangeOutcome{ .failed = .{
        .err = expected_error,
        .progress = .{ .output_written = published.len, .next_decoded_offset = prefix.len, .frames_committed = 1 },
        .frame = .{ .frame_index = 1, .compressed_offset = prefix_frame.len, .dictionary_id = 0 },
    } }, failed);
    try std.testing.expectEqualStrings(published, output[0..published.len]);
    try std.testing.expect(std.mem.allEqual(u8, output[published.len..], sentinel));

    @memset(&output, sentinel);
    var writer = std.Io.Writer.fixed(&output);
    try std.testing.expectError(expected_error, Z.decodeSourceSeekableRangeToWriter(index, failure_offset, failure_len, &writer, workspace, scratch, options));
    try std.testing.expectEqualStrings(published, writer.buffered());
    try std.testing.expect(std.mem.allEqual(u8, output[published.len..], sentinel));
}

fn currentTableChecksum(comptime Z: type) !void {
    const raw = "source";
    const rle = "zzzz";
    const plain = raw ++ rle;
    const checksum = std.hash.XxHash64.hash(0, plain);
    var frame: tracking.Fixture = .{};
    tracking.appendDataHeader(&frame, 0x20, null, plain.len);
    tracking.appendRawBlock(&frame, raw, false);
    tracking.appendRleBlock(&frame, rle[0], rle.len, true);

    var storage: [256]u8 = undefined;
    var source: tracking.TrackingSource = .{ .bytes = try archive(Z, &storage, frame.bytes(), plain.len, checksum) };
    var entries: [3]Z.NativeSeekTableEntry = undefined;
    const index = try (try Z.openSourceSeekTable(source.source())).buildIndex(&entries);
    const needed = try Z.sourceSeekableRangeRequirements(index, failure_offset, failure_len, .{});
    try std.testing.expectEqual(@as(usize, raw.len), needed.range_scratch);
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const workspace = try workspaceFor(Z, arena.allocator(), needed);
    var scratch: [raw.len]u8 = undefined;
    var output: [failure_len + 1]u8 = @splat(sentinel);

    // The seek-table checksum covers both blocks, although the requested
    // intersection contains only the first block and the frame has no footer.
    const outcome = Z.decodeSourceSeekableRangeIntoWithProgress(index, failure_offset, output[0..failure_len], workspace, &scratch, .{});
    try std.testing.expectEqualDeep(Z.SourceSeekableRangeOutcome{ .complete = .{
        .output_written = failure_len,
        .next_decoded_offset = failure_offset + failure_len,
        .frames_committed = 2,
    } }, outcome);
    try std.testing.expectEqualStrings(published ++ raw, output[0..failure_len]);
    try std.testing.expectEqual(@as(u8, sentinel), output[failure_len]);

    source.bytes = try archive(Z, &storage, frame.bytes(), plain.len, checksum ^ 1);
    const bad_index = try (try Z.openSourceSeekTable(source.source())).buildIndex(&entries);
    try expectFrameFailure(Z, bad_index, workspace, &scratch, .{}, error.ChecksumMismatch);
}

fn failures(comptime Z: type) !void {
    const fixture = v07.fixtures[0];
    const wire = try support.decodeHex(fixture.name ++ ".frame.hex");
    defer allocator.free(wire);
    const wire_v06 = try support.decodeHex(v06.fixtures[0].name ++ ".frame.hex");
    defer allocator.free(wire_v06);
    var storage: [256]u8 = undefined;
    var source: tracking.TrackingSource = .{ .bytes = try archive(Z, &storage, wire, fixture.output_len, fixture.output_hash) };
    var entries: [3]Z.NativeSeekTableEntry = undefined;
    const index = try (try Z.openSourceSeekTable(source.source())).buildIndex(&entries);
    const needed = try Z.sourceSeekableRangeRequirements(index, failure_offset, failure_len, .{});
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const workspace = try workspaceFor(Z, a, needed);
    const scratch = try a.alloc(u8, needed.range_scratch);

    var short = workspace;
    short.legacy = workspace.legacy[0 .. needed.legacy - 1];
    try expectFrameFailure(Z, index, short, scratch, .{}, error.OutputTooSmall);
    const misaligned = try a.alignedAlloc(u8, Z.SourceFrameLegacyWorkspaceAlignment, needed.legacy + 1);
    short.legacy = misaligned[1..];
    try expectFrameFailure(Z, index, short, scratch, .{}, error.OutputTooSmall);

    const tight: Z.SourceSeekableDecodeOptions = .{ .max_window_size = fixture.output_len - 1 };
    try std.testing.expectError(error.OutputLimitExceeded, Z.sourceSeekableRangeRequirements(index, failure_offset, failure_len, tight));
    try expectFrameFailure(Z, index, workspace, scratch, tight, error.OutputLimitExceeded);

    // The decoder can regenerate the selected bytes before noticing a bad
    // seek-table checksum or the 0.7 frame's own end-mark checksum.
    source.bytes = try archive(Z, &storage, wire, fixture.output_len, fixture.output_hash ^ 1);
    const bad_table_checksum = try (try Z.openSourceSeekTable(source.source())).buildIndex(&entries);
    try expectFrameFailure(Z, bad_table_checksum, workspace, scratch, .{}, error.ChecksumMismatch);

    source.bytes = try archive(Z, &storage, wire, fixture.output_len, fixture.output_hash);
    storage[prefix_frame.len + wire.len - 1] ^= 1;
    const bad_frame_checksum = try (try Z.openSourceSeekTable(source.source())).buildIndex(&entries);
    try expectFrameFailure(Z, bad_frame_checksum, workspace, scratch, .{}, error.ChecksumMismatch);

    source.bytes = try archive(Z, &storage, wire, fixture.output_len + 1, fixture.output_hash);
    const bad_declared_size = try (try Z.openSourceSeekTable(source.source())).buildIndex(&entries);
    try std.testing.expectError(error.SizeMismatch, Z.sourceSeekableRangeRequirements(bad_declared_size, failure_offset, failure_len, .{}));
    try expectFrameFailure(Z, bad_declared_size, workspace, scratch, .{}, error.SizeMismatch);

    // An indexed compressed size that includes a byte past the frame's end
    // also has to fail after the frame checksums have succeeded.
    const padded = try std.mem.concat(a, u8, &.{ wire, &.{0} });
    source.bytes = try archive(Z, &storage, padded, fixture.output_len, fixture.output_hash);
    const bad_compressed_size = try (try Z.openSourceSeekTable(source.source())).buildIndex(&entries);
    try expectFrameFailure(Z, bad_compressed_size, workspace, scratch, .{}, error.SizeMismatch);

    // In 0.6 the recorded content size is advisory. Catch a size mismatch
    // against actual output with a size only one byte smaller or larger.
    for ([_]usize{ fixture.output_len - 1, fixture.output_len + 1 }) |wrong_len| {
        source.bytes = try archive(Z, &storage, wire_v06, wrong_len, fixture.output_hash);
        const bad_actual_size = try (try Z.openSourceSeekTable(source.source())).buildIndex(&entries);
        const v06_needed = try Z.sourceSeekableRangeRequirements(bad_actual_size, failure_offset, failure_len, .{});
        try expectFrameFailure(Z, bad_actual_size, try workspaceFor(Z, a, v06_needed), scratch, .{}, error.SizeMismatch);
    }
}

pub fn contracts(comptime Z: type) !void {
    try mixedRanges(Z, v04.fixtures[0], 2048, 5);
    try mixedRanges(Z, v05.fixtures[0], 2048, 5);
    try mixedRanges(Z, v06.fixtures[0], 16384, 6);
    try mixedRanges(Z, v07.fixtures[0], 100, 6);
    try unknownWindow(Z, early.fixtures_v01[0]);
    try unknownWindow(Z, early.fixtures_v02[2]);
    try unknownWindow(Z, early.fixtures_v03[0]);
    try currentTableChecksum(Z);
    try failures(Z);
}
