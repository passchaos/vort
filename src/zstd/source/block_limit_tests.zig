const std = @import("std");
const common = @import("stream_cursor_tests/common.zig");
const legacy_fixtures = @import("../legacy/test_support.zig");
const t = std.testing;
const a = t.allocator;

// libzstd 1.6.0, level 3, checksumFlag=1 and contentSizeFlag=0.
// A single 19-byte compressed block regenerates 2 KiB.
const upstream = "\x28\xb5\x2f\xfd\x04\x08\x9d\x00\x00\x60\x61\x62\x72\x61\x63\x61\x64\x61\x62\x72\x61\x21\x01\x00\xf1\xff\x2f\x49\x60\x33\x89\xd1";
const plain = ("abracadabra!" ** 171)[0..2048];
const sentinel = 0xa5;

const Storage = struct {
    history: [2048]u8 = undefined,
    staging: [2048]u8 = undefined,
    literal: [9]u8 = undefined,
    sequence: [9]u8 = undefined,

    fn workspace(self: *Storage, comptime S: type, block_max: usize) S.Workspace {
        return .{
            .history = &self.history,
            .staging = self.staging[0..block_max],
            .literal_page = &self.literal,
            .sequence_page = &self.sequence,
        };
    }
};

fn declaredBlocks(comptime S: type) !void {
    var storage: Storage = .{};
    const workspace = storage.workspace(S, 4);
    for ([_]common.source_frame.FrameFormat{ .standard, .magicless }) |format| {
        for ([_]u2{ 0, 1, 2 }) |kind| {
            var fixture: common.Fixture = .{};
            // A 16-byte single-segment window makes the larger declaration legal.
            switch (format) {
                .standard => common.appendDataHeader(&fixture, 0x20, null, 16),
                .magicless => common.appendMagiclessHeader(&fixture, 0x20, null, 16),
            }
            const header_end = fixture.len + 3;
            common.appendBlockHeader(&fixture, kind, 16, true);
            fixture.appendRepeat('x', if (kind == 1) 1 else 16);
            const forbidden = [_]common.Span{.{ .offset = header_end, .len = fixture.len - header_end }};
            var source: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &forbidden };
            const options: S.Options = .{ .format = format, .max_block_size = 4 };
            var output: [16]u8 = @splat(sentinel);
            try t.expectError(error.OutputLimitExceeded, S.inspect(source.source(), options));
            try t.expectError(error.OutputLimitExceeded, S.decodedSize(source.source(), options));
            try t.expectError(error.OutputLimitExceeded, S.decodeInto(source.source(), &output, workspace, options));
            try t.expect(!source.forbidden_read);
            try t.expect(std.mem.allEqual(u8, &output, sentinel));

            // An invalid wire declaration retains precedence over the policy.
            fixture.storage[header_end - 3] += 8;
            try t.expectError(error.CorruptFrame, S.inspect(source.source(), options));
            try t.expectError(error.CorruptFrame, S.decodeInto(source.source(), &output, workspace, options));
            try t.expect(!source.forbidden_read);
        }
    }
}

fn regeneratedBlock(comptime S: type) !void {
    var source: common.TrackingSource = .{ .bytes = upstream };
    var storage: Storage = .{};
    const tight: S.Options = .{ .max_block_size = 1024 };
    const exact: S.Options = .{ .max_block_size = plain.len };
    var output: [plain.len]u8 = @splat(sentinel);
    const footer = [_]common.Span{.{ .offset = upstream.len - 4, .len = 4 }};
    source.forbidden = &footer;
    // Inspection does not read the compressed block or validate a content hash.
    const info = try S.inspect(source.source(), tight);
    try t.expectEqual(@as(?u64, null), info.decoded_size);
    try t.expectEqual(@as(u64, upstream.len), info.frame_end_offset);
    const workspace = storage.workspace(S, 1024);
    try t.expectError(error.OutputLimitExceeded, S.decodeInto(source.source(), &output, workspace, tight));
    try t.expectError(error.OutputLimitExceeded, S.decodeAlloc(a, source.source(), workspace, tight));
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(a);
    try list.appendSlice(a, "old");
    try t.expectError(error.OutputLimitExceeded, S.decodeAppend(a, source.source(), workspace, &list, tight));
    try t.expectEqualStrings("old", list.items);
    try t.expect(!source.forbidden_read);
    try t.expect(std.mem.allEqual(u8, &output, sentinel));
    source.forbidden = &.{};
    try t.expectError(error.OutputTooSmall, S.decodeInto(source.source(), &output, workspace, exact));
    const result = try S.decodeInto(source.source(), &output, storage.workspace(S, plain.len), exact);
    try t.expectEqual(@as(u64, upstream.len), result.frame_end_offset);
    try t.expectEqualStrings(plain, &output);

    // Literal regeneration alone can exceed the limit before any sequence.
    var literals: common.Fixture = .{};
    common.appendDataHeader(&literals, 0x20, null, 16);
    common.appendBlockHeader(&literals, 2, 3, true);
    literals.appendSlice(&.{ 0x81, 'z', 0 });
    source.bytes = literals.bytes();
    try t.expectError(error.OutputLimitExceeded, S.decodeInto(source.source(), &output, storage.workspace(S, 8), .{ .max_block_size = 8 }));
    _ = try S.decodeInto(source.source(), &output, storage.workspace(S, 16), .{ .max_block_size = 16 });
    try t.expectEqualStrings("z" ** 16, output[0..16]);
}

fn streams(comptime Z: type, comptime S: type) !void {
    const first = "pre";
    const middle = "next";
    var fixture: common.Fixture = .{};
    common.appendDataHeader(&fixture, 0x20, null, first.len);
    common.appendRawBlock(&fixture, first, true);
    const skip_offset = common.appendSkippable(&fixture, 3, "skip");
    const second_offset = fixture.len;
    // Join a small Raw block to the reference compressed block in one frame.
    fixture.appendSlice(upstream[0..6]);
    fixture.storage[second_offset + 4] = 0; // fixture checksum covers only the reference block
    common.appendRawBlock(&fixture, middle, false);
    fixture.appendSlice(upstream[6 .. upstream.len - 4]);
    const forbidden = [_]common.Span{.{ .offset = skip_offset + 8, .len = "skip".len }};
    var source: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &forbidden };
    var storage: Storage = .{};
    const tight: S.StreamOptions = .{ .max_block_size = 1024 };
    const exact: S.StreamOptions = .{ .max_block_size = plain.len };
    const workspace = storage.workspace(S, 1024);
    const full_workspace = storage.workspace(S, plain.len);
    var output: [first.len + middle.len + plain.len]u8 = @splat(sentinel);
    var verified_scratch: [middle.len + plain.len]u8 = undefined;
    const outcome = Z.decodeSourceStreamIntoWithProgress(source.source(), &output, workspace, tight, null);
    try t.expect(outcome == .failed);
    try t.expectEqual(error.OutputLimitExceeded, outcome.failed.err);
    const progress = outcome.failed.progress;
    try t.expectEqual(first.len + middle.len, progress.output_written);
    try t.expectEqual(first.len, progress.complete_output_written);
    try t.expectEqual(@as(u64, second_offset), progress.checkpoint.compressed_offset);
    try t.expectEqual(@as(u64, 1), progress.checkpoint.skippable_frames);
    try t.expectEqualStrings(first ++ middle, output[0..progress.output_written]);
    try t.expect(std.mem.allEqual(u8, output[progress.output_written..], sentinel));

    @memset(&output, sentinel);
    const verified = Z.decodeVerifiedSourceStreamIntoWithProgress(source.source(), &output, workspace, &verified_scratch, tight, null);
    try t.expect(verified == .failed);
    try t.expectEqual(error.OutputLimitExceeded, verified.failed.err);
    try t.expectEqual(first.len, verified.failed.progress.output_written);
    try t.expectEqualDeep(progress.checkpoint, verified.failed.progress.checkpoint);
    try t.expect(std.mem.allEqual(u8, output[first.len..], sentinel));
    const retried = Z.decodeVerifiedSourceStreamIntoWithProgress(source.source(), output[first.len..], full_workspace, &verified_scratch, exact, progress.checkpoint);
    try t.expect(retried == .complete);
    try t.expectEqualStrings(first ++ middle ++ plain, &output);
    try t.expect(!source.forbidden_read);

    var cursor = try S.StreamCursor.init(source.source(), .standard);
    _ = try cursor.next();
    _ = try cursor.skipData(tight);
    _ = try cursor.next(); // skippable
    _ = try cursor.next();
    try t.expectError(error.OutputLimitExceeded, cursor.decodeInto(&output, workspace, tight));
    try t.expect(cursor.pending());
    try t.expectEqual(@as(u64, second_offset), cursor.offset());
    try t.expectEqual(@as(u64, 0), cursor.totalDecoded());
    const decoded = try cursor.decodeInto(output[first.len..], full_workspace, exact);
    try t.expectEqual(@as(u64, middle.len + plain.len), decoded.decoded_len);

    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(a);
    try list.appendSlice(a, "old");
    try t.expectError(error.OutputLimitExceeded, S.decodeStreamAppend(a, source.source(), workspace, &list, tight));
    try t.expectEqualStrings("old" ++ first ++ middle, list.items);
    const allocated = try S.decodeStreamAlloc(a, source.source(), full_workspace, exact);
    defer a.free(allocated);
    try t.expectEqualStrings(first ++ middle ++ plain, allocated);

    source.calls = 0;
    for ([_]usize{ 0, 128 * 1024 + 1 }) |invalid| {
        try t.expectError(error.InvalidBlockPlan, S.inspect(source.source(), .{ .max_block_size = invalid }));
        try t.expectError(error.InvalidBlockPlan, S.inspectStream(source.source(), .{ .max_block_size = invalid }));
        try t.expectError(error.InvalidBlockPlan, S.decodeStreamAlloc(a, source.source(), workspace, .{ .max_block_size = invalid }));
    }
    try t.expectEqual(@as(usize, 0), source.calls);
}

fn legacy(comptime S: type) !void {
    const wire = try legacy_fixtures.decodeHex("legacy-v07-single-stream-checksum.frame.hex");
    defer a.free(wire);
    var source: common.TrackingSource = .{ .bytes = wire };
    const layout = try common.source_frame.parseSingleFrameHeader(try common.source_input.Range.init(source.source(), 0, wire.len), .standard);
    const frame = layout.legacy;
    const block = try common.source_frame.parseLegacyBlock(frame, frame.first_block_offset);
    try t.expectEqual(.compressed, block.header.kind);
    try t.expect(block.header.size < 100);
    const end = try common.source_frame.parseLegacyBlock(frame, block.next_header_offset);
    try t.expectEqual(.end, end.header.kind);
    try t.expect(end.header.size > 100);

    const working = try a.alignedAlloc(u8, S.legacyWorkspaceAlignment, S.legacyWorkspaceLen());
    defer a.free(working);
    const history = try a.alloc(u8, @intCast(frame.header.window_size.?));
    defer a.free(history);
    var staging: [103]u8 = undefined;
    var workspace: S.Workspace = .{ .history = history, .staging = &staging, .literal_page = &.{}, .sequence_page = &.{}, .legacy = working };
    var output: [100]u8 = @splat(sentinel);
    const below_wire = block.header.size - 1;
    const forbidden = [_]common.Span{.{ .offset = block.payload.offset, .len = block.payload.len }};
    source.forbidden = &forbidden;
    try t.expectError(error.OutputLimitExceeded, S.inspect(source.source(), .{ .max_block_size = below_wire }));
    try t.expectError(error.OutputLimitExceeded, S.decodeInto(source.source(), &output, workspace, .{ .max_block_size = below_wire }));
    try t.expect(!source.forbidden_read);
    source.forbidden = &.{};
    try t.expectError(error.OutputLimitExceeded, S.decodeInto(source.source(), &output, workspace, .{ .max_block_size = 99 }));
    try t.expect(std.mem.allEqual(u8, &output, sentinel));
    workspace.staging = staging[0..102];
    try t.expectError(error.OutputTooSmall, S.decodeInto(source.source(), &output, workspace, .{ .max_block_size = 100 }));
    workspace.staging = &staging;
    _ = try S.decodeInto(source.source(), &output, workspace, .{ .max_block_size = 100 });
    try t.expectEqual(@as(u64, 0xde13bd17aca1efa4), std.hash.XxHash64.hash(0, &output));
}

fn seekable(comptime Z: type, comptime S: type) !void {
    const prefix = "\x28\xb5\x2f\xfd\x20\x03\x19\x00\x00pre";
    var wire: [128]u8 = undefined;
    const table_offset = prefix.len + upstream.len;
    @memcpy(wire[0..table_offset], prefix ++ upstream);
    const table_len = try Z.encodeNativeSeekTableInto(&.{
        .{ .compressed_size = prefix.len, .decompressed_size = 3 },
        .{ .compressed_size = upstream.len, .decompressed_size = plain.len },
    }, false, wire[table_offset..]);
    var source: common.TrackingSource = .{ .bytes = wire[0 .. table_offset + table_len] };
    const table = try Z.openSourceSeekTable(source.source());
    var entries: [2]Z.NativeSeekTableEntry = undefined;
    const index = try table.buildIndex(&entries);
    var storage: Storage = .{};
    const tight: Z.SourceSeekableDecodeOptions = .{ .max_block_size = 1024 };
    const exact: Z.SourceSeekableDecodeOptions = .{ .max_block_size = plain.len };
    const needed = try Z.sourceSeekableRangeRequirements(index, 2, 3, tight);
    try t.expectEqual(@as(usize, 1024), needed.staging);
    try t.expectEqual(@as(usize, 2048), needed.history);
    try t.expectEqual(@as(usize, 2), needed.range_scratch);
    var output: [3]u8 = @splat(sentinel);
    var scratch: [2]u8 = undefined;
    const failure = Z.decodeSourceSeekableRangeIntoWithProgress(index, 2, &output, storage.workspace(S, needed.staging), &scratch, tight);
    try t.expect(failure == .failed);
    try t.expectEqual(error.OutputLimitExceeded, failure.failed.err);
    try t.expectEqual(@as(u64, 3), failure.failed.progress.next_decoded_offset);
    try t.expectEqual(@as(usize, 1), failure.failed.progress.output_written);
    try t.expectEqual(@as(u32, 1), failure.failed.frame.?.frame_index);
    try t.expectEqualSlices(u8, &.{ 'e', sentinel, sentinel }, &output);
    _ = try Z.decodeSourceSeekableRangeInto(index, 3, output[1..], storage.workspace(S, plain.len), &scratch, exact);
    try t.expectEqualStrings("eab", &output);

    var writer = std.Io.Writer.fixed(&output);
    try t.expectError(error.OutputLimitExceeded, Z.decodeSourceSeekableRangeToWriter(index, 2, 3, &writer, storage.workspace(S, needed.staging), &scratch, tight));
    try t.expectEqualStrings("e", writer.buffered());

    // Keep the cap large enough and lower the table size instead. This
    // remains a table/frame mismatch even though no content size is present.
    var short_index = index;
    entries[1].decompressed_size -= 1;
    short_index.decompressed_size -= 1;
    const mismatch = Z.decodeSourceSeekableRangeIntoWithProgress(short_index, 3, output[1..], storage.workspace(S, plain.len), &scratch, exact);
    try t.expect(mismatch == .failed);
    try t.expectEqual(error.SizeMismatch, mismatch.failed.err);
    try t.expectEqual(@as(usize, 0), mismatch.failed.progress.output_written);
}

pub fn contracts(comptime Z: type, comptime S: type) !void {
    try declaredBlocks(S);
    try regeneratedBlock(S);
    try streams(Z, S);
    try legacy(S);
    try seekable(Z, S);
}
