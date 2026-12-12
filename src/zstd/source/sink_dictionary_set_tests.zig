//! Persistent catalogs and frame-local dictionary supply for source sinks.
const std = @import("std");
const byte_sink = @import("../../io/sink.zig");
const common = @import("stream_cursor_tests/common.zig");
const t = std.testing;

const id_a = 7;
const id_b = 8;
const history_a = "abcd";
const history_b = "wxyz";
const plain_a = history_a ++ "tail";
const plain_b = history_b ++ "tail";
const header_a = "\x28\xb5\x2f\xfd\x25\x07\x08";
const header_b = "\x28\xb5\x2f\xfd\x25\x08\x08";
const header_unpledged_b = "\x28\xb5\x2f\xfd\x05\x00\x08";
// No literals and one RLE-coded sequence. The entire match comes from
// dictionary history at distance four.
const match_payload = "\x00\x01\x54\x00\x02\x01\x07";
const blocks = "\x3c\x00\x00" ++ match_payload ++ "\x21\x00\x00tail";
const frame_a = header_a ++ blocks ++ checksum(plain_a);
const frame_b = header_b ++ blocks ++ checksum(plain_b);
const frame_idless = "\x28\xb5\x2f\xfd\x24\x08" ++ blocks ++ checksum(plain_a);
const frame_unpledged_b = header_unpledged_b ++ "\x3d\x00\x00" ++ match_payload ++ checksum(history_b);

fn checksum(comptime plain: []const u8) [4]u8 {
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, @truncate(std.hash.XxHash64.hash(0, plain)), .little);
    return bytes;
}

const Workspace = struct {
    history: [1024 + history_b.len]u8 = undefined,
    staging: [32]u8 = undefined,
    literal_page: [17]u8 = undefined,
    sequence_page: [17]u8 = undefined,

    fn slices(self: *Workspace, comptime Z: type) Z.SourceFrameWorkspace {
        return .{
            .history = &self.history,
            .staging = &self.staging,
            .literal_page = &self.literal_page,
            .sequence_page = &self.sequence_page,
        };
    }
};

const Output = struct {
    bytes: [5 * plain_a.len]u8 = @splat(0xa5),
    written: usize = 0,
    calls: usize = 0,
    stop_after: ?usize = null,

    fn sink(self: *Output) byte_sink.Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 3 };
    }

    fn writeAt(raw: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (offset != self.written or bytes.len == 0 or self.written >= (self.stop_after orelse self.bytes.len))
            return error.SinkWriteFailed;
        self.bytes[self.written] = bytes[0];
        self.written += 1;
        return 1;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }

    fn plain(self: *const Output) []const u8 {
        return self.bytes[0..self.written];
    }
};

fn span(offset: usize, len: usize) common.Span {
    return .{ .offset = offset, .len = len };
}

fn expectFrame(decoder: anytype, output: *Output, offset: u64, frames: u64, plain: []const u8) !void {
    const result = (try decoder.pumpNext(output.sink())) orelse return error.TestUnexpectedResult;
    try t.expectEqual(offset, result.next_input_offset);
    try t.expectEqual(@as(u64, plain.len), result.next_output_offset);
    try t.expectEqual(frames, result.data_frames);
    try t.expectEqualStrings(plain, output.plain());
}

fn persistentCatalog(comptime Z: type, decoder: *Z.SourceSinkDecoder, workspace: Z.SourceFrameWorkspace) !void {
    const a = Z.NativeDictionary.init(id_a, history_a);
    const b = Z.NativeDictionary.init(id_b, history_b);
    const catalog_a = Z.NativeDictionarySet.init(&.{a});
    const catalog_b = Z.NativeDictionarySet.init(&.{b});
    const empty = Z.NativeDictionarySet.init(&.{});
    const stream = frame_a ++ frame_b ++ frame_b ++ frame_a ++ frame_a;
    const body_b = frame_a.len + header_b.len;
    const two_b_end = frame_a.len + 2 * frame_b.len;
    const last_frame = two_b_end + frame_a.len;
    var input: common.TrackingSource = .{ .bytes = stream };
    var output: Output = .{};

    try decoder.init(input.source(), workspace, .{});
    try decoder.setPrefixWithDictionary(Z.NativeDictionary.init(id_a, "bad!"));
    const prefix_before = decoder.prefixSnapshot();
    try t.expect(prefix_before.pending);
    try t.expectError(error.DuplicateDictionaryId, decoder.setDictionarySet(Z.NativeDictionarySet.init(&.{ a, a })));
    try t.expectEqualDeep(prefix_before, decoder.prefixSnapshot());
    try decoder.setDictionarySet(catalog_a);
    try t.expect(!decoder.prefixSnapshot().pending);
    try decoder.setDictionary(Z.NativeDictionary.init(id_a, "bad!"));
    try expectFrame(decoder, &output, frame_a.len, 1, plain_a);

    input.forbidden = &.{span(body_b, stream.len - body_b)};
    try t.expectError(error.DictionaryMismatch, decoder.pumpNext(output.sink()));
    try t.expectEqual(@as(?u32, id_b), decoder.requiredDictionaryId());
    const reads = input.calls;
    const before = decoder.snapshot();
    const prior = decoder.checkpoint();
    const writes = output.calls;
    var invalid_a = a;
    invalid_a.standard_bytes = "invalid dictionary";
    const cases = [_]struct { err: anyerror, set: Z.NativeDictionarySet }{
        .{ .err = error.NeedDictionary, .set = empty },
        .{ .err = error.NeedDictionary, .set = catalog_a },
        .{ .err = error.DuplicateDictionaryId, .set = Z.NativeDictionarySet.init(&.{ b, b }) },
        .{ .err = error.NeedDictionary, .set = Z.NativeDictionarySet.init(&.{ b, Z.NativeDictionary.initRawContent(history_a) }) },
        .{ .err = error.InvalidBlockPlan, .set = Z.NativeDictionarySet.init(&.{ b, Z.NativeDictionary.init(id_a, workspace.staging[0..1]) }) },
        .{ .err = error.InvalidMagic, .set = Z.NativeDictionarySet.init(&.{ b, invalid_a }) },
    };
    input.forbidden = &.{span(0, body_b)};
    for (cases) |case| {
        try t.expectError(case.err, decoder.setDictionarySet(case.set));
        try t.expectEqual(@as(?u32, id_b), decoder.requiredDictionaryId());
        try t.expectEqualDeep(before, decoder.snapshot());
        try t.expectEqualDeep(prior, decoder.checkpoint());
    }
    try t.expectError(error.DictionaryMismatch, decoder.pumpNext(output.sink()));
    try t.expectEqual(writes, output.calls);
    try decoder.setDictionarySet(catalog_b);
    try t.expectEqual(@as(?u32, null), decoder.requiredDictionaryId());
    try t.expectEqual(reads, input.calls);
    try expectFrame(decoder, &output, frame_a.len + frame_b.len, 2, plain_a ++ plain_b);
    try expectFrame(decoder, &output, two_b_end, 3, plain_a ++ plain_b ** 2);

    try t.expectError(error.NeedDictionary, decoder.pumpNext(output.sink()));
    try t.expectEqual(@as(?u32, id_a), decoder.requiredDictionaryId());
    input.forbidden = &.{span(0, two_b_end + header_a.len)};
    try decoder.setDictionarySet(catalog_a);
    try expectFrame(decoder, &output, last_frame, 4, plain_a ++ plain_b ** 2 ++ plain_a);
    try decoder.setDictionarySet(empty);
    try t.expectError(error.NeedDictionary, decoder.pumpNext(output.sink()));
    try t.expectEqual(@as(?u32, id_a), decoder.requiredDictionaryId());
    input.forbidden = &.{span(0, last_frame + header_a.len)};
    try decoder.provideDictionary(a);
    try expectFrame(decoder, &output, stream.len, 5, plain_a ++ plain_b ** 2 ++ plain_a ** 2);
    try t.expectEqual(@as(?Z.SourceSinkDecoder.Result, null), try decoder.pumpNext(output.sink()));
    try t.expect(!input.forbidden_read);
}

fn temporaryCatalog(comptime Z: type, decoder: *Z.SourceSinkDecoder, workspace: Z.SourceFrameWorkspace) !void {
    const a = Z.NativeDictionary.init(id_a, history_a);
    const b = Z.NativeDictionary.init(id_b, history_b);
    const catalog_a = Z.NativeDictionarySet.init(&.{a});
    const catalog_b = Z.NativeDictionarySet.init(&.{b});
    const stream = frame_b ++ frame_a ++ frame_idless ++ frame_b ++ frame_b;
    const second_b = frame_b.len + frame_a.len + frame_idless.len;
    const third_b = second_b + frame_b.len;
    var input: common.TrackingSource = .{ .bytes = stream, .forbidden = &.{span(header_b.len, stream.len - header_b.len)} };
    var output: Output = .{};
    try decoder.init(input.source(), workspace, .{ .decode = .{
        .dictionary_set = catalog_a,
        .dictionary = Z.NativeDictionary.initRawContent(history_a),
    } });
    try t.expectError(error.InvalidStreamState, decoder.provideDictionarySet(catalog_b));
    try t.expectError(error.InvalidStreamState, decoder.provideDictionary(b));
    try t.expectError(error.DictionaryMismatch, decoder.pumpNext(output.sink()));
    try t.expectEqual(@as(?u32, id_b), decoder.requiredDictionaryId());

    input.forbidden = &.{span(0, header_b.len)};
    const reads = input.calls;
    const before = decoder.snapshot();
    try t.expectError(error.NeedDictionary, decoder.provideDictionarySet(catalog_a));
    try t.expectError(error.DuplicateDictionaryId, decoder.provideDictionarySet(Z.NativeDictionarySet.init(&.{ b, b })));
    try t.expectError(error.NeedDictionary, decoder.provideDictionarySet(Z.NativeDictionarySet.init(&.{ b, Z.NativeDictionary.initRawContent(history_a) })));
    try t.expectError(error.DictionaryMismatch, decoder.provideDictionary(a));
    const alias = Z.NativeDictionary.init(id_b, workspace.history[0..1]);
    try t.expectError(error.InvalidBlockPlan, decoder.provideDictionarySet(Z.NativeDictionarySet.init(&.{alias})));
    try t.expectError(error.InvalidBlockPlan, decoder.provideDictionary(alias));
    var invalid_b = b;
    invalid_b.standard_bytes = "invalid dictionary";
    try t.expectError(error.InvalidMagic, decoder.provideDictionarySet(Z.NativeDictionarySet.init(&.{invalid_b})));
    try t.expectEqual(@as(?u32, id_b), decoder.requiredDictionaryId());
    try t.expectEqualDeep(before, decoder.snapshot());
    try t.expectError(error.DictionaryMismatch, decoder.pumpNext(output.sink()));
    try t.expectEqual(@as(usize, 0), output.calls);

    // Only the selected entry and its bytes are borrowed during this frame.
    var unused = Z.NativeDictionary.init(id_a, workspace.staging[0..1]);
    unused.standard_bytes = "invalid dictionary";
    var entries = [_]Z.NativeDictionary{ b, unused };
    try decoder.provideDictionarySet(Z.NativeDictionarySet.init(&entries));
    entries[0] = Z.NativeDictionary.init(id_b, "bad!");
    try t.expectEqual(@as(?u32, null), decoder.requiredDictionaryId());
    try t.expectEqual(reads, input.calls);

    output.stop_after = 2;
    try t.expectError(error.SinkWriteFailed, decoder.pumpNext(output.sink()));
    const partial = decoder.snapshot();
    try t.expectEqual(@as(u64, 2), partial.output_written);
    try t.expectEqual(@as(usize, history_b.len - 2), partial.pending_output);
    try t.expectEqualDeep(Z.SourceStreamCheckpoint{}, decoder.checkpoint());
    try t.expectError(error.InvalidStreamState, decoder.setDictionarySet(catalog_a));
    try t.expectError(error.InvalidStreamState, decoder.provideDictionary(b));
    try t.expectEqualDeep(partial, decoder.snapshot());
    const match_end = header_b.len + 3 + match_payload.len;
    input.forbidden = &.{span(0, match_end)};
    output.stop_after = null;
    try expectFrame(decoder, &output, frame_b.len, 1, plain_b);
    try expectFrame(decoder, &output, frame_b.len + frame_a.len, 2, plain_b ++ plain_a);
    try expectFrame(decoder, &output, second_b, 3, plain_b ++ plain_a ** 2);
    try t.expectError(error.DictionaryMismatch, decoder.pumpNext(output.sink()));
    try t.expectEqual(@as(?u32, id_b), decoder.requiredDictionaryId());
    input.forbidden = &.{span(0, second_b + header_b.len)};
    try decoder.provideDictionary(b);
    try expectFrame(decoder, &output, third_b, 4, plain_b ++ plain_a ** 2 ++ plain_b);
    try t.expectError(error.DictionaryMismatch, decoder.pumpNext(output.sink()));
    try t.expectEqual(@as(?u32, id_b), decoder.requiredDictionaryId());
    input.forbidden = &.{span(0, third_b + header_b.len)};
    try decoder.provideDictionarySet(catalog_b);
    try expectFrame(decoder, &output, stream.len, 5, plain_b ++ plain_a ** 2 ++ plain_b ** 2);
    try t.expect(!input.forbidden_read);
}

fn verifiedOverride(comptime Z: type, decoder: *Z.SourceSinkDecoder, workspace: Z.SourceFrameWorkspace) !void {
    const stream = frame_unpledged_b ++ frame_a;
    var input: common.TrackingSource = .{ .bytes = stream, .forbidden = &.{span(header_unpledged_b.len, stream.len - header_unpledged_b.len)} };
    var output: Output = .{ .stop_after = 2 };
    var scratch: [plain_a.len]u8 = @splat(0xa5);
    var dictionary_backing: [1024 + history_b.len]u8 = @splat(0xa5);
    @memcpy(dictionary_backing[0..history_b.len], history_b);
    const a = Z.NativeDictionary.init(id_a, history_a);
    const b = Z.NativeDictionary.init(id_b, dictionary_backing[0..history_b.len]);
    const catalog_a = Z.NativeDictionarySet.init(&.{a});
    var short_workspace = workspace;
    short_workspace.history = workspace.history[0..1024];
    try decoder.initVerified(input.source(), short_workspace, scratch[0..1], .{
        .decode = .{ .dictionary_set = catalog_a, .max_block_size = workspace.staging.len },
        .retry_frame_admission_limits = true,
    });

    try t.expectError(error.NeedDictionary, decoder.pumpNext(output.sink()));
    try t.expectEqual(@as(?u32, id_b), decoder.requiredDictionaryId());
    const reads = input.calls;
    input.forbidden = &.{span(0, header_unpledged_b.len)};
    const scratch_alias = Z.NativeDictionary.init(id_b, scratch[0..1]);
    try t.expectError(error.InvalidBlockPlan, decoder.setDictionarySet(Z.NativeDictionarySet.init(&.{scratch_alias})));
    try t.expectError(error.InvalidBlockPlan, decoder.provideDictionary(scratch_alias));
    var entries = [_]Z.NativeDictionary{b};
    const catalog_b = Z.NativeDictionarySet.init(&entries);
    try decoder.replaceFrameScratch(std.mem.asBytes(&entries)[0..1]);
    try t.expectError(error.InvalidBlockPlan, decoder.setDictionarySet(catalog_b));
    try t.expectEqual(@as(?u32, id_b), decoder.requiredDictionaryId());
    try decoder.provideDictionarySet(catalog_b);
    try decoder.replaceFrameScratch(scratch[0..1]);
    try t.expectError(error.OutputTooSmall, decoder.pumpNext(output.sink()));
    const paused = decoder.frameAdmissionFailure();
    try t.expectEqual(@as(u32, id_b), paused.?.dictionary_id);
    var alias_workspace = workspace;
    alias_workspace.history = &dictionary_backing;
    try t.expectError(error.InvalidBlockPlan, decoder.retryFrameAdmissionWithWorkspace(.{}, alias_workspace));
    try t.expectEqualDeep(paused, decoder.frameAdmissionFailure());
    try t.expectEqual(reads, input.calls);
    try decoder.retryFrameAdmissionWithWorkspace(.{}, workspace);

    try t.expectError(error.OutputTooSmall, decoder.pumpNext(output.sink()));
    try t.expectEqual(@as(?u64, history_b.len), decoder.requiredFrameScratchLen());
    try t.expectEqual(@as(usize, 0), output.calls);
    try t.expectError(error.InvalidBlockPlan, decoder.replaceFrameScratch(&dictionary_backing));
    try t.expectEqual(@as(?u64, history_b.len), decoder.requiredFrameScratchLen());
    try t.expectEqualStrings(history_b, dictionary_backing[0..history_b.len]);
    try decoder.replaceFrameScratch(&scratch);

    try t.expectError(error.SinkWriteFailed, decoder.pumpNext(output.sink()));
    const partial = decoder.snapshot();
    try t.expectEqual(@as(u64, 0), partial.next_input_offset);
    try t.expectEqual(@as(u64, 2), partial.output_written);
    try t.expectEqual(@as(u64, 0), partial.complete_output_written);
    try t.expectEqual(@as(usize, history_b.len - 2), partial.pending_output);
    try t.expectEqualDeep(Z.SourceStreamCheckpoint{}, decoder.checkpoint());
    try t.expectEqualStrings(history_b[0..2], output.plain());
    try t.expectError(error.InvalidStreamState, decoder.setDictionarySet(catalog_a));
    try t.expectError(error.InvalidStreamState, decoder.provideDictionary(b));
    try t.expectError(error.InvalidStreamState, decoder.provideDictionarySet(catalog_a));
    try t.expectEqualDeep(partial, decoder.snapshot());

    const verified_reads = input.calls;
    input.forbidden = &.{span(0, frame_unpledged_b.len)};
    output.stop_after = null;
    try expectFrame(decoder, &output, frame_unpledged_b.len, 1, history_b);
    try t.expectEqual(verified_reads, input.calls);
    try decoder.replaceFrameScratch(&dictionary_backing);
    try expectFrame(decoder, &output, stream.len, 2, history_b ++ plain_a);
    try t.expect(!input.forbidden_read);
}

pub fn contracts(comptime Z: type) !void {
    const decoder = try t.allocator.create(Z.SourceSinkDecoder);
    defer t.allocator.destroy(decoder);
    var workspace: Workspace = .{};
    try persistentCatalog(Z, decoder, workspace.slices(Z));
    try temporaryCatalog(Z, decoder, workspace.slices(Z));
    try verifiedOverride(Z, decoder, workspace.slices(Z));
}
