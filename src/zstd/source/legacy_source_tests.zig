//! Frames of the earlier Zstd formats through the source-backed decoder.
//!
//! The cursor reports such a frame as a `legacy` element, the stream
//! functions decode it, and its driver and the buffers of one block live in
//! the legacy part of the workspace.

const std = @import("std");
const byte_source = @import("../../io/source.zig");
const core = @import("../../core.zig");
const history_workspace = @import("../decode/history_workspace.zig");
const support = @import("../legacy/test_support.zig");
const v01_v03_tests = @import("../legacy/v01_v03_tests.zig");
const v04_tests = @import("../legacy/v04_tests.zig");
const v05_tests = @import("../legacy/v05_tests.zig");
const v06_tests = @import("../legacy/v06_tests.zig");
const v07_tests = @import("../legacy/v07_tests.zig");
const tracking = @import("stream_cursor_tests/common.zig");

const allocator = support.allocator;

const fixtures = v01_v03_tests.fixtures_v01 ++ v01_v03_tests.fixtures_v02 ++ v01_v03_tests.fixtures_v03 ++
    v04_tests.fixtures ++ v05_tests.fixtures ++ v06_tests.fixtures ++ v07_tests.fixtures;

/// The format of a fixture, as the value of its `Version`, from its name.
fn versionOf(comptime name: []const u8) u8 {
    return name["legacy-v0".len] - '1';
}

/// A frame of the current format with one raw last block.
const modern_input = "a frame in the current format";
const modern = [_]u8{ 0x28, 0xB5, 0x2F, 0xFD, 0x20, modern_input.len, @intCast((modern_input.len << 3) | 1), 0, 0 } ++
    modern_input.*;
const skippable = [_]u8{ 0x50, 0x2A, 0x4D, 0x18, 2, 0, 0, 0, 0xEE, 0xFF };

/// A workspace with room for a window of 1 MiB and, optionally, for a
/// legacy frame.
fn OwnerOf(comptime Z: type) type {
    return struct {
        history: []u8,
        staging: []u8,
        pages: [2][16]u8 = undefined,
        legacy: []u8 = &.{},

        const Self = @This();

        fn init(with_legacy: bool) !Self {
            const history = try allocator.alloc(u8, try history_workspace.requiredLen(1 << 20, 0));
            errdefer allocator.free(history);
            const staging = try allocator.alloc(u8, 128 * 1024 + 3);
            errdefer allocator.free(staging);
            const legacy: []u8 = if (with_legacy)
                try allocator.alignedAlloc(u8, Z.legacyWorkspaceAlignment, Z.legacyWorkspaceLen())
            else
                &.{};
            return .{ .history = history, .staging = staging, .legacy = legacy };
        }

        fn deinit(self: *Self) void {
            allocator.free(self.history);
            allocator.free(self.staging);
            if (self.legacy.len != 0) allocator.free(self.legacy);
        }

        fn view(self: *Self) Z.Workspace {
            return .{
                .history = self.history,
                .staging = self.staging,
                .literal_page = &self.pages[0],
                .sequence_page = &self.pages[1],
                .legacy = self.legacy,
            };
        }
    };
}

pub fn contracts(comptime Z: type) !void {
    const Owner = OwnerOf(Z);
    const output = try allocator.alloc(u8, 70000);
    defer allocator.free(output);

    inline for (fixtures) |fixture| {
        const wire = try support.decodeHex(fixture.name ++ ".frame.hex");
        defer allocator.free(wire);
        var source = byte_source.SliceSource{ .bytes = wire };
        const view = source.source();

        // The cursor reports the format of the frame and decodes it.
        var owner = try Owner.init(true);
        defer owner.deinit();
        var cursor = try Z.StreamCursor.init(view, .standard);
        const element = (try cursor.next()) orelse return error.TestUnexpectedResult;
        const info = switch (element) {
            .legacy => |legacy| legacy,
            else => return error.TestUnexpectedResult,
        };
        try std.testing.expectEqual(@as(u64, 0), info.offset);
        try std.testing.expectEqual(versionOf(fixture.name), @intFromEnum(info.version));
        try std.testing.expect(cursor.pending());
        const result = try cursor.decodeInto(output, owner.view(), .{});
        try std.testing.expectEqual(fixture.output_len, result.decoded_len);
        try std.testing.expectEqual(@as(u64, wire.len), result.frame_end_offset);
        try support.expectHash(fixture.output_hash, output[0..fixture.output_len]);
        try std.testing.expect(!cursor.pending());
        try std.testing.expectEqual(@as(u64, wire.len), cursor.offset());
        try std.testing.expect((try cursor.next()) == null);

        // Inspection walks the same frame without decoding it.
        var inspecting = try Z.StreamCursor.init(view, .standard);
        _ = try inspecting.next();
        const inspected = try inspecting.inspectPending(.{});
        try std.testing.expectEqual(@as(u64, wire.len), inspected.frame_end_offset);
        try std.testing.expectEqual(info.version, inspected.legacy_version.?);
        try std.testing.expectEqual(@as(u32, 0), inspected.dictionary_id);
        try std.testing.expectEqual(@as(usize, 128 * 1024), inspected.block_size_max);
        if (comptime std.mem.eql(u8, fixture.name, "legacy-v07-single-stream-checksum")) {
            // A single-segment frame of 0.7 declares its size.
            try std.testing.expectEqual(@as(?core.StreamCount, 100), inspected.decoded_size);
            try std.testing.expect(inspected.single_segment);
        }

        try singleFrame(Z, wire, fixture, output, owner.view(), inspected);

        // The stream functions decode the frame.
        const stream = try Z.inspectStream(view, .{});
        try std.testing.expectEqual(@as(usize, 1), stream.data_frames);
        try std.testing.expectEqual(@as(u64, wire.len), stream.stream_end_offset);
        const into = try Z.decodeStreamInto(view, output, owner.view(), .{});
        try std.testing.expectEqual(fixture.output_len, into.decoded_len);
        try std.testing.expectEqual(@as(u64, wire.len), into.stream_end_offset);
        try support.expectHash(fixture.output_hash, output[0..fixture.output_len]);
        var appended: std.ArrayList(u8) = .empty;
        defer appended.deinit(allocator);
        _ = try Z.decodeStreamAppend(allocator, view, owner.view(), &appended, .{});
        try std.testing.expectEqual(fixture.output_len, appended.items.len);
        try support.expectHash(fixture.output_hash, appended.items);
    }

    // Frames of the earlier formats, a skippable frame and a frame of the
    // current format follow one another.
    const legacy7 = try support.decodeHex("legacy-v07-single-stream-checksum.frame.hex");
    defer allocator.free(legacy7);
    const legacy2 = try support.decodeHex("legacy-v02-tables.frame.hex");
    defer allocator.free(legacy2);
    const stream = try std.mem.concat(allocator, u8, &.{ legacy7, &skippable, &modern, legacy2 });
    defer allocator.free(stream);
    var owner = try Owner.init(true);
    defer owner.deinit();
    var source = byte_source.SliceSource{ .bytes = stream };
    const view = source.source();
    try singleFrameBoundaries(Z, legacy7, output, owner.view());
    const info = try Z.inspectStream(view, .{});
    try std.testing.expectEqual(@as(usize, 3), info.data_frames);
    try std.testing.expectEqual(@as(usize, 1), info.skippable_frames);
    // A frame of 0.2 with compressed blocks declares no size.
    try std.testing.expectEqual(@as(?core.StreamCount, null), info.total_decoded);
    const total = 100 + modern_input.len + v01_v03_tests.fixtures_v02[3].output_len;
    const result = try Z.decodeStreamInto(view, output[0..total], owner.view(), .{});
    try std.testing.expectEqual(total, result.decoded_len);
    try std.testing.expectEqual(@as(u64, stream.len), result.stream_end_offset);
    try support.expectHash(v07_tests.fixtures[0].output_hash, output[0..100]);
    try std.testing.expectEqualStrings(modern_input, output[100 .. 100 + modern_input.len]);
    try support.expectHash(v01_v03_tests.fixtures_v02[3].output_hash, output[100 + modern_input.len .. total]);

    // A cursor passes over the skippable frame and decodes each frame.
    var cursor = try Z.StreamCursor.init(view, .standard);
    var written: usize = 0;
    var legacy_frames: usize = 0;
    while (try cursor.next()) |element| {
        switch (element) {
            .skippable => {},
            .data, .legacy => {
                const decoded = try cursor.decodeInto(output[written..], owner.view(), .{});
                written += @intCast(decoded.decoded_len);
                if (element == .legacy) legacy_frames += 1;
            },
        }
    }
    try std.testing.expectEqual(@as(usize, 2), legacy_frames);
    try std.testing.expectEqual(total, written);

    // Without its part of the workspace a legacy frame does not decode.
    {
        var small = try Owner.init(false);
        defer small.deinit();
        var plain = byte_source.SliceSource{ .bytes = legacy7 };
        try std.testing.expectError(error.OutputTooSmall, Z.decodeStreamInto(plain.source(), output, small.view(), .{}));
    }

    // A dictionary in the format of the frame lends its tables and its
    // content as history.
    inline for (.{ "legacy-v05-dictionary", "legacy-v06-dictionary", "legacy-v07-dictionary" }) |name| {
        const dictionary_bytes = try support.decodeHex(name ++ ".zdict.hex");
        defer allocator.free(dictionary_bytes);
        const dictionary = try Z.DecodeDictionary.initFromLegacyDictionary(dictionary_bytes);
        const wire = try support.decodeHex(name ++ "-frame.frame.hex");
        defer allocator.free(wire);
        var dictionary_source = byte_source.SliceSource{ .bytes = wire };
        const single = try Z.decodeInto(dictionary_source.source(), output, owner.view(), .{ .dictionary = dictionary });
        try std.testing.expectEqual(@as(u64, wire.len), single.frame_end_offset);
        try std.testing.expectEqual(@as(u64, 999), single.decoded_len);
        try support.expectHash(0x248e8a4662c09d01, output[0..999]);
        const decoded = try Z.decodeStreamInto(dictionary_source.source(), output, owner.view(), .{ .dictionary = dictionary });
        try std.testing.expectEqual(@as(usize, 999), decoded.decoded_len);
        try support.expectHash(0x248e8a4662c09d01, output[0..999]);
        if (comptime std.mem.eql(u8, name, "legacy-v07-dictionary")) {
            const catalog_entries = [_]Z.DecodeDictionary{dictionary};
            const catalog = Z.DecodeDictionarySet.init(&catalog_entries);
            const one = try Z.decodeAlloc(allocator, dictionary_source.source(), owner.view(), .{ .dictionary_set = catalog });
            defer allocator.free(one);
            try support.expectHash(0x248e8a4662c09d01, one);
            try std.testing.expectError(error.NeedDictionary, Z.inspect(dictionary_source.source(), .{}));
            try std.testing.expectError(error.NeedDictionary, Z.decodeInto(dictionary_source.source(), output, owner.view(), .{}));
            // Skipping walks the same headers without requiring that dictionary.
            var skipping = try Z.StreamCursor.init(dictionary_source.source(), .standard);
            _ = try skipping.next();
            try std.testing.expectEqual(@as(u64, wire.len), (try skipping.skipData(.{})).frame_end_offset);
            const from_catalog = try Z.decodeStreamInto(dictionary_source.source(), output, owner.view(), .{ .dictionary_set = catalog });
            try std.testing.expectEqual(@as(u64, 999), from_catalog.decoded_len);
            try support.expectHash(0x248e8a4662c09d01, output[0..999]);
            const allocated = try Z.decodeStreamAlloc(allocator, dictionary_source.source(), owner.view(), .{ .dictionary_set = catalog });
            defer allocator.free(allocated);
            try support.expectHash(0x248e8a4662c09d01, allocated);
        }
        var dictionary_cursor = try Z.StreamCursor.init(dictionary_source.source(), .standard);
        _ = try dictionary_cursor.next();
        const cursor_result = try dictionary_cursor.decodeInto(output, owner.view(), .{ .dictionary = dictionary });
        try std.testing.expectEqual(@as(usize, 999), cursor_result.decoded_len);
        try support.expectHash(0x248e8a4662c09d01, output[0..999]);
    }

    // A frame of 0.7 that names its dictionary needs it.
    const dictionary_frame = try support.decodeHex("legacy-v07-dictionary-frame.frame.hex");
    defer allocator.free(dictionary_frame);
    {
        var dictionary_source = byte_source.SliceSource{ .bytes = dictionary_frame };
        try std.testing.expectError(error.NeedDictionary, Z.decodeStreamInto(dictionary_source.source(), output, owner.view(), .{}));
    }

    // zstd v0.7.5 -D raw-history.dict: raw history supplies no entropy tables
    // and has no ID. Both source destinations must lend it to the driver.
    const raw_history = "abcdefgh" ** 64;
    const raw_plain = "abcdefgh" ** 32 ++ "!!";
    var raw_wire: [22]u8 = undefined;
    _ = try std.fmt.hexToBytes(&raw_wire, "27b52ffd6402000000098221210100fd510508d775e9");
    var raw_source = byte_source.SliceSource{ .bytes = &raw_wire };
    const raw_dictionary = Z.DecodeDictionary.initRawContent(raw_history);
    const raw_result = try Z.decodeStreamInto(raw_source.source(), output, owner.view(), .{ .dictionary = raw_dictionary });
    try std.testing.expectEqual(@as(u64, raw_plain.len), raw_result.decoded_len);
    try std.testing.expectEqualStrings(raw_plain, output[0..raw_plain.len]);
    const raw_owned = try Z.decodeStreamAlloc(allocator, raw_source.source(), owner.view(), .{ .dictionary = raw_dictionary });
    defer allocator.free(raw_owned);
    try std.testing.expectEqualStrings(raw_plain, raw_owned);

    // A frame without its end is truncated.
    {
        var truncated = byte_source.SliceSource{ .bytes = legacy7[0 .. legacy7.len - 1] };
        try std.testing.expectError(error.TruncatedFrame, Z.decodeStreamInto(truncated.source(), output, owner.view(), .{}));
    }

    // The window limit admits a legacy frame as it does a current one.
    const many_blocks = try support.decodeHex("legacy-v07-many-blocks.frame.hex");
    defer allocator.free(many_blocks);
    {
        var many_source = byte_source.SliceSource{ .bytes = many_blocks };
        try std.testing.expectError(error.OutputLimitExceeded, Z.decodeStreamInto(many_source.source(), output, owner.view(), .{ .max_window_size = 1023 }));
        try std.testing.expectError(error.OutputLimitExceeded, Z.decodeStreamAlloc(allocator, many_source.source(), owner.view(), .{ .max_window_size = 1023 }));
    }
}

/// Every reference fixture is the first frame of a source with an unreadable
/// suffix. Validate the reported boundary and plaintext through each facade.
fn singleFrame(comptime Z: type, wire: []const u8, fixture: support.Fixture, output: []u8, workspace: Z.Workspace, inspected: anytype) !void {
    const joined = try std.mem.concat(allocator, u8, &.{ wire, &modern });
    defer allocator.free(joined);
    const suffix = [_]tracking.Span{.{ .offset = wire.len, .len = modern.len }};
    var guarded = tracking.TrackingSource{ .bytes = joined, .forbidden = &suffix };
    const view = guarded.source();
    const options: Z.Options = .{
        .frame_decoded_max = fixture.output_len,
        // The earliest formats have no dictionaries; an ID-less fallback has
        // no effect on their history requirements.
        .dictionary = switch (inspected.legacy_version.?) {
            .v01, .v02, .v03 => Z.DecodeDictionary.initRawContent("fallback"),
            else => null,
        },
    };
    try std.testing.expectEqualDeep(inspected, try Z.inspect(view, options));
    try std.testing.expectEqual(inspected.decoded_size, try Z.decodedSize(view, options));
    const result = try Z.decodeInto(view, output[0..fixture.output_len], workspace, options);
    try std.testing.expectEqual(fixture.output_len, result.decoded_len);
    try std.testing.expectEqual(@as(u64, wire.len), result.frame_end_offset);
    try support.expectHash(fixture.output_hash, output[0..fixture.output_len]);
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(allocator);
    try list.appendSlice(allocator, "prefix");
    try std.testing.expectEqual(result, try Z.decodeAppend(allocator, view, workspace, &list, options));
    try std.testing.expectEqualStrings("prefix", list.items[0..6]);
    try std.testing.expectEqualSlices(u8, output[0..fixture.output_len], list.items[6..]);
    const owned = try Z.decodeAlloc(allocator, view, workspace, options);
    defer allocator.free(owned);
    try std.testing.expectEqualSlices(u8, list.items[6..], owned);
    try std.testing.expect(!guarded.forbidden_read);
}

fn singleFrameBoundaries(comptime Z: type, checksum_frame: []const u8, output: []u8, workspace: Z.Workspace) !void {
    var source = byte_source.SliceSource{ .bytes = checksum_frame };
    var incomplete = workspace;
    incomplete.legacy = &.{};
    try std.testing.expectError(error.OutputTooSmall, Z.decodeInto(source.source(), output, incomplete, .{}));
    var overlapping = workspace;
    overlapping.staging = overlapping.legacy[0..workspace.staging.len];
    try std.testing.expectError(error.InvalidBlockPlan, Z.decodeInto(source.source(), output, overlapping, .{}));
    try std.testing.expectError(error.OutputLimitExceeded, Z.decodeInto(source.source(), output, workspace, .{ .frame_decoded_max = 99 }));
    try std.testing.expectError(error.OutputLimitExceeded, Z.inspect(source.source(), .{ .max_window_size = 99 }));
    try std.testing.expectError(error.OutputTooSmall, Z.decodeInto(source.source(), output[0..99], workspace, .{}));
    source.bytes = checksum_frame[0 .. checksum_frame.len - 1];
    try std.testing.expectError(error.TruncatedFrame, Z.decodedSize(source.source(), .{}));
    const corrupt = try allocator.dupe(u8, checksum_frame);
    defer allocator.free(corrupt);
    corrupt[corrupt.len - 1] ^= 1;
    source.bytes = corrupt;
    try std.testing.expectError(error.ChecksumMismatch, Z.decodeAlloc(allocator, source.source(), workspace, .{}));
    const ignored = try Z.decodeInto(source.source(), output, workspace, .{ .ignore_checksum = true });
    try support.expectHash(v07_tests.fixtures[0].output_hash, output[0..@intCast(ignored.decoded_len)]);

    // The known Raw block length disagrees with v0.7's declared size.
    source.bytes = "\x27\xb5\x2f\xfd\x20\x02\x40\x00\x01a\xc0\x00\x00";
    try std.testing.expectError(error.SizeMismatch, Z.inspect(source.source(), .{}));
    // A skippable magic is sufficient to reject a single data-frame request.
    source.bytes = skippable[0..4];
    try std.testing.expectError(error.InvalidMagic, Z.inspect(source.source(), .{}));
    try std.testing.expectError(error.InvalidMagic, Z.decodeInto(source.source(), output, workspace, .{}));
    source.bytes = &modern;
    try std.testing.expect((try Z.inspect(source.source(), .{})).legacy_version == null);
}
