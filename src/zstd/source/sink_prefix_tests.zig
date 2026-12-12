//! Once-usage dictionary history for source-backed sink decoding.
const std = @import("std");
const byte_source = @import("../../io/source.zig");
const byte_sink = @import("../../io/sink.zig");
const prefix_binding = @import("../prefix/binding.zig");
const common = @import("stream_cursor_tests/common.zig");
const t = std.testing;

const prefix_bytes = "wxyz";
const unpledged_header = "\x28\xb5\x2f\xfd\x04\x00";
const pledged_header = "\x28\xb5\x2f\xfd\x20\x08";
// Empty literals, one sequence using RLE tables, length four at distance four.
const match_payload = "\x00\x01\x54\x00\x02\x01\x07";
const last_match = "\x3d\x00\x00" ++ match_payload;
const pledged_blocks = "\x3c\x00\x00" ++ match_payload ++ "\x21\x00\x00tail";
const pledged_plain = prefix_bytes ++ "tail";
const checksum = blk: {
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, @truncate(std.hash.XxHash64.hash(0, prefix_bytes)), .little);
    break :blk bytes;
};
const unpledged_body_end = unpledged_header.len + last_match.len;
const unpledged_frame = unpledged_header ++ last_match ++ checksum;

const Input = struct {
    bytes: []const u8,
    forbid_before: usize = 0,
    allow_until: usize = std.math.maxInt(usize),
    calls: usize = 0,
    short_reads: usize = 0,
    replayed: bool = false,

    fn source(self: *Input) byte_source.Source {
        return .{ .context = self, .len = self.bytes.len, .read_at = readAt, .max_read_size = 3 };
    }

    fn readAt(raw: *anyopaque, offset: u64, out: []u8) error{SourceReadFailed}!usize {
        const self: *Input = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (offset < self.forbid_before) {
            self.replayed = true;
            return error.SourceReadFailed;
        }
        const end = @min(self.bytes.len, self.allow_until);
        if (offset >= end) return error.SourceReadFailed;
        const start: usize = @intCast(offset);
        const size = @min(out.len, end - start, 2);
        if (size < out.len) self.short_reads += 1;
        @memcpy(out[0..size], self.bytes[start..][0..size]);
        return size;
    }
};

const Output = struct {
    bytes: [3 * pledged_plain.len]u8 = @splat(0xa5),
    stop_after: ?usize = null,
    written: usize = 0,
    calls: usize = 0,

    fn sink(self: *Output) byte_sink.Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 3 };
    }

    fn writeAt(raw: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (offset != self.written or self.written >= (self.stop_after orelse self.bytes.len))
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

const Storage = struct {
    history: [1024 + prefix_bytes.len]u8 = undefined,
    staging: [32]u8 = undefined,
    literal_page: [17]u8 = undefined,
    sequence_page: [17]u8 = undefined,

    fn workspace(self: *Storage, comptime Z: type) Z.SourceFrameWorkspace {
        return .{
            .history = &self.history,
            .staging = &self.staging,
            .literal_page = &self.literal_page,
            .sequence_page = &self.sequence_page,
        };
    }
};

fn init(comptime Z: type, decoder: *Z.SourceSinkDecoder, input: *Input, workspace: Z.SourceFrameWorkspace, scratch: ?[]u8, options: Z.SourceSinkDecoder.Options) !void {
    if (scratch) |bytes|
        try decoder.initVerified(input.source(), workspace, bytes, options)
    else
        try decoder.init(input.source(), workspace, options);
}

fn expectPrefix(decoder: anytype, phase: prefix_binding.Phase, purpose: prefix_binding.Purpose, id: ?u32, eligible: bool) !void {
    try t.expectEqualDeep(prefix_binding.Snapshot{
        .phase = phase,
        .pending = phase == .pending,
        .active = phase == .active,
        .dictionary_id = id,
        .content_type = if (id == null) null else .raw,
        .used_for = purpose,
        .setter_eligible = eligible,
        .usage = if (id == null) .persistent else .prefix,
    }, decoder.prefixSnapshot());
}

fn aliasSetters(comptime Z: type, decoder: *Z.SourceSinkDecoder, workspace: Z.SourceFrameWorkspace, scratch: []u8) !void {
    const prefix = decoder.prefixSnapshot();
    const stream = decoder.snapshot();
    for ([_][]const u8{ std.mem.asBytes(decoder)[1..2], workspace.history[1..2], workspace.staging[1..2], workspace.literal_page[1..2], workspace.sequence_page[1..2], scratch[0..1] }) |alias| {
        try t.expectError(error.InvalidBlockPlan, decoder.setPrefix(alias));
    }
    var malformed = Z.NativeDictionary.initRawContent(prefix_bytes);
    malformed.standard_bytes = "invalid full dictionary";
    try t.expectError(error.InvalidMagic, decoder.setPrefixWithDictionary(malformed));
    try t.expectEqualDeep(prefix, decoder.prefixSnapshot());
    try t.expectEqualDeep(stream, decoder.snapshot());
}

fn pendingAdmission(comptime Z: type, decoder: *Z.SourceSinkDecoder, verified: bool) !void {
    const frame = pledged_header ++ pledged_blocks;
    var input: Input = .{ .bytes = frame, .allow_until = pledged_header.len };
    var output: Output = .{};
    var storage: Storage = .{};
    var workspace = storage.workspace(Z);
    workspace.history = workspace.history[0..pledged_plain.len];
    var scratch: [pledged_plain.len]u8 = @splat(0xa5);
    var backing_prefix: [16]u8 = @splat(0xa5);
    @memcpy(backing_prefix[0..prefix_bytes.len], prefix_bytes);
    try init(Z, decoder, &input, workspace, if (verified) scratch[0..1] else null, .{
        .dictionary_usage = .prefix,
        .retry_frame_admission_limits = true,
        .decode = .{
            .dictionary = Z.NativeDictionary.initRawContent(backing_prefix[0..prefix_bytes.len]),
            .frame_decoded_max = pledged_plain.len - 1,
        },
    });
    try expectPrefix(decoder, .pending, .none, 0, true);
    if (verified) try aliasSetters(Z, decoder, workspace, scratch[0..1]);
    try t.expectEqual(@as(usize, 0), input.calls);
    try t.expectError(error.OutputLimitExceeded, decoder.pumpNext(output.sink()));
    try t.expectEqual(@as(?u64, pledged_plain.len), decoder.frameAdmissionFailure().?.content_size);
    try expectPrefix(decoder, .pending, .none, 0, true);

    const reads = input.calls;
    input.forbid_before = pledged_header.len;
    try decoder.retryFrameAdmission(.{ .frame_decoded_max = pledged_plain.len });
    if (verified) {
        try t.expectError(error.OutputTooSmall, decoder.pumpNext(output.sink()));
        try t.expectEqual(@as(?u64, pledged_plain.len), decoder.requiredFrameScratchLen());
        try expectPrefix(decoder, .pending, .none, 0, true);
        try t.expectError(error.InvalidBlockPlan, decoder.replaceFrameScratch(&backing_prefix));
        try decoder.replaceFrameScratch(&scratch);
    }
    try t.expectError(error.OutputTooSmall, decoder.pumpNext(output.sink()));
    try t.expectEqual(error.OutputTooSmall, decoder.frameAdmissionFailure().?.reason);
    try expectPrefix(decoder, .pending, .none, 0, true);
    var aliased = workspace;
    aliased.history = &backing_prefix;
    try t.expectError(error.InvalidBlockPlan, decoder.retryFrameAdmissionWithWorkspace(.{}, aliased));
    try t.expectError(error.OutputTooSmall, decoder.pumpNext(output.sink()));
    try t.expectEqual(reads, input.calls);
    try t.expectEqual(@as(usize, 0), output.calls);

    input.allow_until = frame.len;
    try decoder.retryFrameAdmissionWithWorkspace(.{}, storage.workspace(Z));
    const result = (try decoder.pumpNext(output.sink())) orelse return error.TestUnexpectedResult;
    try t.expectEqual(@as(u64, frame.len), result.next_input_offset);
    try t.expectEqualStrings(pledged_plain, output.plain());
    try t.expect(!input.replayed);
    try expectPrefix(decoder, .none, .frame, null, true);
}

fn activePublication(comptime Z: type, decoder: *Z.SourceSinkDecoder, verified: bool) !void {
    const stream = unpledged_frame ++ unpledged_frame;
    var input: Input = .{ .bytes = stream, .allow_until = unpledged_header.len };
    var output: Output = .{ .stop_after = 2 };
    var scratch: [prefix_bytes.len]u8 = undefined;
    var storage: Storage = .{};
    try init(Z, decoder, &input, storage.workspace(Z), if (verified) &scratch else null, .{
        .retry_frame_output_limits = true,
        .decode = .{ .max_block_size = storage.staging.len, .frame_decoded_max = prefix_bytes.len - 1 },
    });
    try decoder.setPrefix(prefix_bytes);
    try t.expectError(error.SourceReadFailed, decoder.pumpNext(output.sink()));
    try t.expect(input.short_reads > 0);
    try expectPrefix(decoder, .active, .frame, 0, false);
    const active = decoder.prefixSnapshot();
    try t.expectError(error.InvalidStreamState, decoder.setPrefix("replacement"));
    try t.expectError(error.InvalidStreamState, decoder.clearDictionary());
    try t.expectEqualDeep(active, decoder.prefixSnapshot());

    input.forbid_before = unpledged_header.len;
    input.allow_until = unpledged_body_end;
    try t.expectError(error.OutputLimitExceeded, decoder.pumpNext(output.sink()));
    try t.expectEqual(@as(u64, prefix_bytes.len), decoder.frameOutputFailure().?.frame_decoded_len);
    try t.expectEqualDeep(active, decoder.prefixSnapshot());
    try t.expectEqual(@as(usize, 0), output.calls);

    input.forbid_before = unpledged_body_end;
    const reads_at_cap = input.calls;
    try decoder.retryFrameOutput(.{ .frame_decoded_max = prefix_bytes.len });
    if (verified) input.allow_until = unpledged_frame.len;
    try t.expectError(error.SinkWriteFailed, decoder.pumpNext(output.sink()));
    if (!verified) try t.expectEqual(reads_at_cap, input.calls);
    try t.expectEqualStrings(prefix_bytes[0..2], output.plain());
    try t.expectEqualDeep(active, decoder.prefixSnapshot());
    try t.expectEqual(@as(u64, 0), decoder.checkpoint().decoded_len);

    if (verified) input.forbid_before = unpledged_frame.len;
    input.allow_until = unpledged_frame.len;
    output.stop_after = null;
    const reads_at_write = input.calls;
    const first = (try decoder.pumpNext(output.sink())) orelse return error.TestUnexpectedResult;
    if (verified) try t.expectEqual(reads_at_write, input.calls);
    try t.expectEqual(@as(u64, unpledged_frame.len), first.next_input_offset);
    try t.expectEqualStrings(prefix_bytes, output.plain());
    try expectPrefix(decoder, .none, .frame, null, true);

    input.forbid_before = unpledged_frame.len;
    input.allow_until = stream.len;
    try t.expectError(error.InvalidMatch, decoder.pumpNext(output.sink()));
    try t.expectEqualStrings(prefix_bytes, output.plain());
    try t.expect(!input.replayed);
}

fn rejectedVerification(comptime Z: type, decoder: *Z.SourceSinkDecoder) !void {
    var frame = unpledged_frame[0..unpledged_frame.len].*;
    frame[frame.len - 1] ^= 1;
    var input: Input = .{ .bytes = &frame };
    var output: Output = .{};
    var scratch: [prefix_bytes.len]u8 = undefined;
    var storage: Storage = .{};
    try decoder.initVerified(input.source(), storage.workspace(Z), &scratch, .{ .decode = .{ .max_block_size = storage.staging.len } });
    try decoder.setPrefix(prefix_bytes);
    try t.expectError(error.ChecksumMismatch, decoder.pumpNext(output.sink()));
    try expectPrefix(decoder, .none, .frame, null, false);
    const reads = input.calls;
    try t.expectError(error.ChecksumMismatch, decoder.pumpNext(output.sink()));
    try t.expectEqual(reads, input.calls);
    try t.expectEqual(@as(usize, 0), output.calls);
    try t.expectEqualDeep(Z.SourceStreamCheckpoint{}, decoder.checkpoint());
}

fn skippable(comptime Z: type, decoder: *Z.SourceSinkDecoder, observed: bool) !void {
    const skip_header = "\x55\x2a\x4d\x18\x04\x00\x00\x00";
    const skip_frame = skip_header ++ "meta";
    const Observer = struct {
        fn event(_: ?*anyopaque, _: Z.SourceSinkDecoder.SkippableObservation) void {}
    };
    var input: Input = .{ .bytes = skip_frame ++ unpledged_frame, .allow_until = skip_header.len };
    var output: Output = .{};
    var storage: Storage = .{};
    try decoder.init(input.source(), storage.workspace(Z), .{
        .retry_frame_admission_limits = true,
        .skippable_observer = if (observed) .{ .context = null, .on_event = Observer.event } else null,
        .decode = .{ .max_block_size = storage.staging.len, .max_skippable_bytes = 3 },
    });
    try decoder.setPrefix(prefix_bytes);
    try t.expectError(error.OutputLimitExceeded, decoder.pumpNext(output.sink()));
    try t.expectEqual(.skippable_bytes, decoder.frameAdmissionFailure().?.quota.?);
    try expectPrefix(decoder, .pending, .none, 0, true);
    input.forbid_before = skip_header.len;
    const reads_at_quota = input.calls;
    try decoder.retryFrameAdmission(.{ .max_skippable_bytes = 4 });
    if (observed) {
        input.allow_until = skip_header.len + 2;
        try t.expectError(error.SourceReadFailed, decoder.pumpNext(output.sink()));
        try expectPrefix(decoder, .active, .skippable, 0, false);
        try t.expectEqual(@as(?u32, 2), decoder.snapshot().skippable_payload_read);
        input.forbid_before = skip_header.len + 2;
        input.allow_until = skip_frame.len;
    }
    const skipped = (try decoder.pumpNext(output.sink())) orelse return error.TestUnexpectedResult;
    try t.expectEqual(@as(u64, skip_frame.len), skipped.next_input_offset);
    try t.expectEqual(@as(u64, 1), skipped.skippable_frames);
    if (!observed) try t.expectEqual(reads_at_quota, input.calls);
    try expectPrefix(decoder, .none, .skippable, null, true);
    input.forbid_before = skip_frame.len;
    input.allow_until = input.bytes.len;
    try t.expectError(error.InvalidMatch, decoder.pumpNext(output.sink()));
    try t.expect(!input.replayed);
    try t.expectEqual(@as(usize, 0), output.calls);
}

fn dictionaryCatalog(comptime Z: type, decoder: *Z.SourceSinkDecoder) !void {
    const header_7 = "\x28\xb5\x2f\xfd\x21\x07\x08";
    const header_8 = "\x28\xb5\x2f\xfd\x21\x08\x08";
    const frame_7 = header_7 ++ pledged_blocks;
    const frame_8 = header_8 ++ pledged_blocks;
    const entries = [_]Z.NativeDictionary{Z.NativeDictionary.init(7, prefix_bytes)};
    const set = Z.NativeDictionarySet.init(&entries);
    const dict_8 = Z.NativeDictionary.init(8, prefix_bytes);
    var storage: Storage = .{};
    const workspace = storage.workspace(Z);
    var input: Input = .{ .bytes = frame_7 ++ frame_8 ++ frame_7 };
    var output: Output = .{};
    try t.expectError(error.InvalidBlockPlan, decoder.init(input.source(), workspace, .{
        .dictionary_usage = .prefix,
        .decode = .{ .dictionary = entries[0], .dictionary_set = set },
    }));
    try decoder.init(input.source(), workspace, .{ .decode = .{ .dictionary_set = set } });
    try decoder.setDictionary(Z.NativeDictionary.init(9, "bad!"));
    try t.expect((try decoder.pumpNext(output.sink())) != null);
    try t.expectEqualStrings(pledged_plain, output.plain());

    input.allow_until = frame_7.len + header_8.len;
    try t.expectError(error.DictionaryMismatch, decoder.pumpNext(output.sink()));
    try t.expectEqual(@as(?u32, 8), decoder.requiredDictionaryId());
    const reads = input.calls;
    const waiting = decoder.prefixSnapshot();
    try t.expectError(error.DictionaryMismatch, decoder.setPrefixWithDictionary(entries[0]));
    try t.expectError(error.InvalidBlockPlan, decoder.setDictionary(Z.NativeDictionary.init(8, workspace.history[0..1])));
    try t.expectEqualDeep(waiting, decoder.prefixSnapshot());
    try t.expectEqual(@as(?u32, 8), decoder.requiredDictionaryId());
    try decoder.setDictionary(dict_8);
    try t.expectEqual(reads, input.calls);
    input.forbid_before = frame_7.len + header_8.len;
    input.allow_until = input.bytes.len;
    try t.expectEqual(@as(u64, 3), (try decoder.pump(output.sink())).data_frames);
    try t.expectEqualStrings(pledged_plain ** 3, output.plain());
    try t.expect(!input.replayed);

    input = .{ .bytes = frame_7 ++ frame_7 };
    output = .{};
    try decoder.init(input.source(), workspace, .{ .decode = .{ .dictionary = dict_8, .dictionary_set = set } });
    try decoder.setPrefix(prefix_bytes);
    try t.expectError(error.DictionaryMismatch, decoder.pumpNext(output.sink()));
    try t.expectEqual(@as(?u32, 7), decoder.requiredDictionaryId());
    input.forbid_before = header_7.len;
    try decoder.setPrefixWithDictionary(entries[0]);
    try expectPrefix(decoder, .pending, .none, 7, true);
    try t.expect((try decoder.pumpNext(output.sink())) != null);
    try t.expectEqualStrings(pledged_plain, output.plain());
    try t.expectError(error.NeedDictionary, decoder.pumpNext(output.sink()));
    try t.expect(!input.replayed);

    input = .{ .bytes = frame_7 };
    output = .{};
    try decoder.init(input.source(), workspace, .{ .decode = .{ .dictionary = entries[0], .dictionary_set = set } });
    try decoder.clearDictionary();
    try expectPrefix(decoder, .none, .none, null, true);
    try t.expectError(error.NeedDictionary, decoder.pumpNext(output.sink()));
    try t.expectEqual(@as(usize, 0), output.calls);
}

fn standardDictionary(comptime Z: type, decoder: *Z.SourceSinkDecoder) !void {
    const header_len = 4 + 1 + @sizeOf(u32) + @sizeOf(u16);
    const dictionary_bytes = try common.decodeHex(@embedFile("../testdata/libzstd-trained-repeat.dict.hex"));
    defer t.allocator.free(dictionary_bytes);
    const frame = try common.decodeHex(@embedFile("../testdata/libzstd-trained-repeat.frame.hex"));
    defer t.allocator.free(frame);
    const dictionary = (try Z.NativeDictionary.initFromStandardDictionary(dictionary_bytes)).dictionary;
    const expected = try Z.decodeFrameAllocWithDictionary(t.allocator, frame, dictionary);
    defer t.allocator.free(expected);
    var input: Input = .{ .bytes = frame, .allow_until = header_len };
    var output = byte_sink.BufferSink.init(t.allocator);
    defer output.deinit();
    var history: [4096]u8 = undefined;
    var staging: [4096]u8 = undefined;
    var literal_page: [17]u8 = undefined;
    var sequence_page: [17]u8 = undefined;
    try decoder.init(input.source(), .{
        .history = &history,
        .staging = &staging,
        .literal_page = &literal_page,
        .sequence_page = &sequence_page,
    }, .{});
    try t.expectError(error.NeedDictionary, decoder.pumpNext(output.sink()));
    try t.expectEqual(@as(?u32, dictionary.id), decoder.requiredDictionaryId());
    const reads = input.calls;
    try decoder.setPrefixWithDictionary(dictionary);
    try t.expectEqual(reads, input.calls);
    try t.expect(decoder.requiredDictionaryId() == null);
    try t.expectEqualDeep(prefix_binding.Snapshot{
        .phase = .pending,
        .pending = true,
        .dictionary_id = dictionary.id,
        .content_type = .full,
        .usage = .prefix,
    }, decoder.prefixSnapshot());
    input.forbid_before = header_len;
    input.allow_until = frame.len;
    try t.expect((try decoder.pumpNext(output.sink())) != null);
    try t.expectEqualSlices(u8, expected, output.bytes.items);
    try t.expect(!input.replayed);
    try expectPrefix(decoder, .none, .frame, null, true);
}

pub fn contracts(comptime Z: type) !void {
    const decoder = try t.allocator.create(Z.SourceSinkDecoder);
    defer t.allocator.destroy(decoder);
    for ([_]bool{ false, true }) |variant| {
        try pendingAdmission(Z, decoder, variant);
        try activePublication(Z, decoder, variant);
        try skippable(Z, decoder, variant);
    }
    try rejectedVerification(Z, decoder);
    try dictionaryCatalog(Z, decoder);
    try standardDictionary(Z, decoder);
}
