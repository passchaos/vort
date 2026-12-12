//! Source-backed Zstd encoding, sink acknowledgement, and wire identity.
const std = @import("std");
const byte_source = @import("../../io/source.zig");
const byte_sink = @import("../../io/sink.zig");
const t = std.testing;
const a = t.allocator;

const TrackingSource = struct {
    bytes: []const u8,
    base: u64 = 0,
    read: usize = 0,
    calls: usize = 0,
    max_request: usize = 0,
    fail_at: ?usize = null,

    fn source(self: *TrackingSource) byte_source.Source {
        return .{ .context = self, .len = self.base + self.bytes.len, .read_at = readAt, .max_read_size = 5 };
    }

    fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *TrackingSource = @ptrCast(@alignCast(raw));
        self.calls += 1;
        self.max_request = @max(self.max_request, output.len);
        if (offset != self.base + self.read or output.len == 0 or output.len > 5)
            return error.SourceReadFailed;
        if (self.fail_at == self.read) return error.SourceReadFailed;
        const end = @min(self.bytes.len, self.fail_at orelse self.bytes.len);
        const amount = @min(output.len, end - self.read, 3);
        @memcpy(output[0..amount], self.bytes[self.read..][0..amount]);
        self.read += amount;
        return amount;
    }
};

const TrackingSink = struct {
    const Refusal = enum { callback_error, zero, excessive };

    bytes: [1024]u8 = @splat(0xa5),
    base: u64 = 0,
    written: usize = 0,
    calls: usize = 0,
    committed: ?u64 = null,
    stop_after: ?usize = null,
    refusal: Refusal = .callback_error,

    fn sink(self: *TrackingSink) byte_sink.Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 4 };
    }

    fn wire(self: *const TrackingSink) []const u8 {
        return self.bytes[0..self.written];
    }

    fn writeAt(raw: *anyopaque, offset: u64, input: []const u8) error{SinkWriteFailed}!usize {
        const self: *TrackingSink = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (offset != self.base + self.written or input.len == 0 or input.len > 4 or self.committed != null)
            return error.SinkWriteFailed;
        const end = self.stop_after orelse self.bytes.len;
        if (self.written >= end) return switch (self.refusal) {
            .callback_error => error.SinkWriteFailed,
            .zero => 0,
            .excessive => input.len + 1,
        };
        const amount = @min(input.len, end - self.written, 2);
        @memcpy(self.bytes[self.written..][0..amount], input[0..amount]);
        self.written += amount;
        return amount;
    }

    fn setLen(raw: *anyopaque, length: u64) error{SinkWriteFailed}!void {
        const self: *TrackingSink = @ptrCast(@alignCast(raw));
        if (self.committed != null or length != self.base + self.written) return error.SinkWriteFailed;
        self.committed = length;
    }
};

fn copiedWire(
    comptime Z: type,
    options: Z.NativeFrameOptions,
    dictionary: ?Z.NativeDictionary,
    input: []const u8,
    flush_at: ?usize,
) ![]u8 {
    const Encoder = Z.NativeIncrementalFrameEncoder;
    var encoder = if (options.include_content_size)
        if (dictionary) |dict|
            try Encoder.initExactSizeWithPresetDictionary(a, options, input.len, dict)
        else
            try Encoder.initExactSize(a, options, input.len)
    else if (dictionary) |dict|
        try Encoder.initWithPresetDictionary(a, options, dict)
    else
        try Encoder.init(a, options);
    defer encoder.deinit();

    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(a);
    var copied: [4]u8 = undefined;
    var read: usize = 0;
    var next_flush = flush_at;
    while (read < input.len or next_flush != null) {
        if (next_flush == read) {
            encoder.flush();
            while (true) {
                const step = try encoder.step("", &copied);
                try output.appendSlice(a, copied[0..step.progress.output_written]);
                if (step.status == .need_input) break;
                try t.expect(step.progress.output_written != 0);
            }
            next_flush = null;
            continue;
        }
        const end = @min(read + 11, input.len, next_flush orelse input.len);
        const step = try encoder.step(input[read..end], &copied);
        try output.appendSlice(a, copied[0..step.progress.output_written]);
        read += step.progress.input_read;
        try t.expect(step.progress.input_read != 0 or step.progress.output_written != 0);
    }
    encoder.finish();
    while (true) {
        const step = try encoder.step("", &copied);
        try output.appendSlice(a, copied[0..step.progress.output_written]);
        if (step.status == .done) break;
        try t.expect(step.progress.output_written != 0);
    }
    return output.toOwnedSlice(a);
}

fn borrowedOutput(comptime Z: type) !void {
    const plain = "0123456789abcdef";
    const options: Z.NativeFrameOptions = .{ .selection = .raw_or_rle };
    const expected = try copiedWire(Z, options, null, plain, null);
    defer a.free(expected);
    var encoder = try Z.NativeIncrementalFrameEncoder.initExactSize(a, options, plain.len);
    defer encoder.deinit();
    try t.expectEqual(@as(usize, 0), encoder.pendingOutputLen());
    try t.expectEqual(@as(usize, 0), (try encoder.takeOutput(0)).len);

    const initial = try encoder.step(plain, &.{});
    try t.expectEqual(.need_output, initial.status);
    try t.expectEqual(@as(usize, 0), initial.progress.input_read);
    try t.expectEqual(@as(usize, 0), initial.progress.output_written);
    const header_len = encoder.pendingOutputLen();
    try t.expect(header_len > 3);
    try t.expectEqualSlices(u8, expected[0..2], try encoder.takeOutput(2));
    try t.expectEqual(header_len - 2, encoder.pendingOutputLen());
    try t.expectEqual(@as(u64, 2), encoder.snapshot().output_written);
    try t.expectEqual(@as(u64, 2), encoder.snapshot().frame_output);

    var copied: [1]u8 = undefined;
    const middle = try encoder.step(plain, &copied);
    try t.expectEqual(.need_output, middle.status);
    try t.expectEqual(@as(usize, 0), middle.progress.input_read);
    try t.expectEqual(@as(usize, 1), middle.progress.output_written);
    try t.expectEqualSlices(u8, expected[2..3], &copied);
    try t.expectEqualSlices(u8, expected[3..header_len], try encoder.takeOutput(0));
    try t.expectEqual(@as(usize, 0), encoder.pendingOutputLen());

    const accepted = try encoder.step(plain, &.{});
    try t.expectEqual(.need_input, accepted.status);
    try t.expectEqual(@as(usize, plain.len), accepted.progress.input_read);
    try t.expectEqual(@as(u64, header_len), encoder.snapshot().output_written);
    try t.expectEqual(@as(u64, plain.len), encoder.snapshot().frame_input);
    encoder.finish();
    const finishing = try encoder.step("", &.{});
    try t.expectEqual(.need_output, finishing.status);
    try t.expectEqual(expected.len - header_len, encoder.pendingOutputLen());
    try t.expectEqualSlices(u8, expected[header_len..][0..1], try encoder.takeOutput(1));
    try t.expectEqualSlices(u8, expected[header_len + 1 ..], try encoder.takeOutput(0));
    try t.expectEqual(@as(usize, 0), encoder.pendingOutputLen());
    const drained = encoder.snapshot();
    try t.expectEqual(@as(u64, expected.len), drained.output_written);
    try t.expectEqual(@as(u64, expected.len), drained.frame_output);
    try t.expectEqual(@as(u64, 0), drained.frame_count);
    try t.expect(!drained.done);

    const completed = try encoder.step("", &.{});
    try t.expectEqual(.done, completed.status);
    try t.expectEqual(@as(usize, 0), completed.progress.output_written);
    try t.expectEqual(@as(u64, 1), encoder.snapshot().frame_count);
    try t.expectEqual(@as(usize, 0), (try encoder.takeOutput(0)).len);
}

fn flushAndRetry(comptime Z: type) !void {
    const input_base: u64 = 0x1_0000_0020;
    const output_base: u64 = 0x2_0000_0040;
    const guard = "skip";
    const first = "prefix to publish";
    const last = "abcdefghijabcdefghijabcdefghijabcdef";
    const plain = first ++ last;
    const options: Z.NativeFrameOptions = .{ .selection = .raw_or_rle, .block_size_max = 31 };
    const expected = try copiedWire(Z, options, null, plain, first.len);
    defer a.free(expected);

    var scratch: [7]u8 = undefined;
    var encoder = try Z.SourceEncoder.init(a, .{ .encode = options, .expected_input_len = plain.len, .output_offset = output_base }, &scratch);
    defer encoder.deinit();
    var input: TrackingSource = .{ .bytes = guard ++ plain, .base = input_base, .read = guard.len };
    var output: TrackingSink = .{ .base = output_base, .stop_after = 2 };
    try t.expectError(error.SinkWriteFailed, encoder.writeSource(input.source(), .{ .offset = input_base + guard.len, .len = first.len }, output.sink()));
    const interrupted = encoder.snapshot();
    try t.expectEqual(@as(u64, 2), interrupted.output_written);
    try t.expectEqual(@as(u64, 0), interrupted.input_read);
    try t.expectEqual(input.read - guard.len, interrupted.buffered_input);
    try t.expect(interrupted.pending_output != 0);
    try t.expectEqual(interrupted.output_written + interrupted.pending_output, interrupted.encoded_output);
    try t.expectEqualSlices(u8, expected[0..2], output.wire());

    const reads = input.calls;
    const writes = output.calls;
    try t.expectError(error.InvalidStreamState, encoder.writeSource(input.source(), .{ .offset = input_base + guard.len, .len = first.len - 1 }, output.sink()));
    var other_input: TrackingSource = .{ .bytes = input.bytes, .base = input.base, .read = guard.len };
    try t.expectError(error.InvalidStreamState, encoder.writeSource(other_input.source(), .{ .offset = input_base + guard.len, .len = first.len }, output.sink()));
    try t.expectEqual(@as(usize, 0), other_input.calls);
    try t.expectEqual(reads, input.calls);
    try t.expectEqual(writes, output.calls);
    try t.expectEqualDeep(interrupted, encoder.snapshot());

    for ([_]TrackingSink.Refusal{ .zero, .excessive }) |refusal| {
        output.refusal = refusal;
        try t.expectError(error.SinkWriteFailed, encoder.writeSource(input.source(), .{ .offset = input_base + guard.len, .len = first.len }, output.sink()));
        try t.expectEqual(reads, input.calls);
        try t.expectEqualDeep(interrupted, encoder.snapshot());
    }
    output.stop_after = null;
    try encoder.writeSource(input.source(), .{ .offset = input_base + guard.len, .len = first.len }, output.sink());
    try t.expectEqual(@as(u64, first.len), encoder.snapshot().frame_input);
    try t.expectEqual(@as(usize, 0), encoder.snapshot().buffered_input);
    try t.expectEqual(@as(usize, 5), input.max_request);

    output.stop_after = output.written + 1;
    try t.expectError(error.SinkWriteFailed, encoder.flush(output.sink()));
    try t.expectEqual(@as(u64, output.written), encoder.snapshot().output_written);
    try t.expect(encoder.snapshot().pending_output != 0);
    output.stop_after = null;
    try encoder.flush(output.sink());
    try t.expectEqual(@as(usize, 0), encoder.snapshot().pending_output);
    try t.expectEqual(@as(usize, 0), encoder.snapshot().buffered_input);
    try t.expectEqualSlices(u8, expected[0..output.written], output.wire());
    const flushed = output.written;
    try encoder.flush(output.sink());
    try t.expectEqual(flushed, output.written);

    var decoder = Z.NativeIncrementalFrameDecoder.init(a);
    defer decoder.deinit();
    var prefix: [first.len + 1]u8 = undefined;
    const decoded = try decoder.step(output.wire(), &prefix);
    try t.expectEqual(.need_input, decoded.status);
    try t.expectEqual(flushed, decoded.progress.input_read);
    try t.expectEqualStrings(first, prefix[0..decoded.progress.output_written]);

    input.fail_at = guard.len + first.len + scratch.len;
    try t.expectError(error.SourceReadFailed, encoder.writeSource(input.source(), .{ .offset = input_base + guard.len + first.len }, output.sink()));
    try t.expectEqual(@as(u64, first.len + scratch.len), encoder.snapshot().frame_input);
    input.fail_at = null;
    try encoder.writeSource(input.source(), .{ .offset = input_base + guard.len + first.len }, output.sink());

    output.stop_after = output.written + 2;
    try t.expectError(error.SinkWriteFailed, encoder.finish(output.sink()));
    try t.expectEqual(@as(u64, 0), encoder.snapshot().frame_count);
    try t.expect(!encoder.snapshot().done);
    output.stop_after = null;
    const result = try encoder.finish(output.sink());
    try t.expectEqual(@as(u64, plain.len), result.input_read);
    try t.expectEqual(@as(u64, expected.len), result.output_written);
    try t.expectEqual(output_base + expected.len, result.next_output_offset);
    try t.expectEqual(@as(u64, 1), result.frame_count);
    try t.expectEqual(@as(u64, expected.len), encoder.snapshot().encoded_output);
    try t.expect(encoder.snapshot().done);
    try t.expectEqualSlices(u8, expected, output.wire());
    try t.expect(output.committed == null);
    try output.sink().finish(result.next_output_offset);
    try t.expectEqual(@as(?u64, result.next_output_offset), output.committed);

    const decoded_all = try Z.decodeFrameAlloc(a, output.wire());
    defer a.free(decoded_all);
    try t.expectEqualStrings(plain, decoded_all);
}

fn pledgeAndRanges(comptime Z: type) !void {
    const plain = "pledged input";
    const options: Z.NativeFrameOptions = .{ .selection = .raw_or_rle };
    var input: TrackingSource = .{ .bytes = plain ++ "!" };
    var output: TrackingSink = .{};
    var scratch: [8]u8 = undefined;
    var encoder = try Z.SourceEncoder.init(a, .{ .encode = options, .expected_input_len = plain.len }, &scratch);
    defer encoder.deinit();
    const initial = encoder.snapshot();
    try t.expectError(error.IntegerOverflow, encoder.writeSource(input.source(), .{ .offset = std.math.maxInt(u64), .len = 2 }, output.sink()));
    try t.expectError(error.TruncatedFrame, encoder.writeSource(input.source(), .{ .offset = input.source().len, .len = 1 }, output.sink()));
    try t.expectError(error.SizeMismatch, encoder.writeSource(input.source(), .{}, output.sink()));
    try t.expectError(error.SizeMismatch, encoder.finish(output.sink()));
    try t.expectEqual(@as(usize, 0), input.calls);
    try t.expectEqual(@as(usize, 0), output.calls);
    try t.expectEqualDeep(initial, encoder.snapshot());

    const partial = 5;
    try encoder.writeSource(input.source(), .{ .len = partial }, output.sink());
    const short = encoder.snapshot();
    const reads = input.calls;
    const writes = output.calls;
    try t.expectError(error.SizeMismatch, encoder.finish(output.sink()));
    try t.expectError(error.SizeMismatch, encoder.writeSource(input.source(), .{ .offset = partial }, output.sink()));
    try t.expectEqual(reads, input.calls);
    try t.expectEqual(writes, output.calls);
    try t.expectEqualDeep(short, encoder.snapshot());
    try encoder.writeSource(input.source(), .{ .offset = partial, .len = plain.len - partial }, output.sink());
    const done = try encoder.finish(output.sink());
    try t.expectEqual(@as(u64, plain.len), done.input_read);
    try t.expectEqualDeep(done, try encoder.finish(output.sink()));

    const expected = try copiedWire(Z, options, null, plain, null);
    defer a.free(expected);
    try t.expectEqualSlices(u8, expected, output.wire());
}

fn nextFrameAndCaps(comptime Z: type) !void {
    const first_plain = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ" ** 2;
    const next_plain = "the second frame uses a different dictionary" ** 2;
    const prefix = Z.NativeDictionary.initRawContent(first_plain);
    const dictionary = Z.NativeDictionary.init(0x1357, next_plain);
    const first_options: Z.NativeFrameOptions = .{ .selection = .fast_compressed, .include_content_size = false, .dictionary_usage = .prefix };
    const next_options: Z.NativeFrameOptions = .{ .selection = .fast_compressed, .dictionary_id = dictionary.id };
    const first_wire = try copiedWire(Z, first_options, prefix, first_plain, null);
    defer a.free(first_wire);
    const next_wire = try copiedWire(Z, next_options, dictionary, next_plain, null);
    defer a.free(next_wire);
    for ([_]bool{ false, true }) |tight| {
        const cap = first_wire.len + next_wire.len - @intFromBool(tight);
        var scratch: [13]u8 = undefined;
        var output: TrackingSink = .{};
        var first_input: TrackingSource = .{ .bytes = first_plain };
        var next_input: TrackingSource = .{ .bytes = next_plain };
        var encoder = try Z.SourceEncoder.init(a, .{ .encode = first_options, .dictionary = prefix, .max_output_len = cap }, &scratch);
        defer encoder.deinit();
        try encoder.writeSource(first_input.source(), .{}, output.sink());
        const first_done = try encoder.finish(output.sink());
        try t.expectEqual(@as(u64, first_plain.len), first_done.input_read);
        try t.expectEqual(@as(u64, first_wire.len), first_done.output_written);
        try t.expectEqual(@as(u64, 1), first_done.frame_count);
        try t.expectEqualSlices(u8, first_wire, output.wire());
        const decoded_first = try Z.decodeFrameAllocWithPrefix(a, output.wire(), .{}, prefix.content);
        defer a.free(decoded_first);
        try t.expectEqualStrings(first_plain, decoded_first);

        const before_alias = encoder.snapshot();
        try t.expectError(error.InvalidBlockPlan, encoder.nextFrame(next_options, next_plain.len, Z.NativeDictionary.init(dictionary.id, scratch[1..])));
        try t.expectEqualDeep(before_alias, encoder.snapshot());
        try encoder.nextFrame(next_options, next_plain.len, dictionary);
        const fresh = encoder.snapshot();
        try t.expect(!fresh.done);
        try t.expectEqual(@as(u64, 0), fresh.frame_input);
        try t.expectEqual(@as(u64, 1), fresh.frame_count);
        try encoder.writeSource(next_input.source(), .{}, output.sink());
        if (tight) {
            try t.expectError(error.OutputLimitExceeded, encoder.finish(output.sink()));
            try t.expect(output.written <= cap);
            try t.expectEqual(@as(u64, output.written), encoder.snapshot().output_written);
            try t.expectEqual(@as(u64, 1), encoder.snapshot().frame_count);
            try t.expect(!encoder.snapshot().done);
            const writes = output.calls;
            try t.expectError(error.OutputLimitExceeded, encoder.finish(output.sink()));
            try t.expectEqual(writes, output.calls);
            try t.expect(std.mem.allEqual(u8, output.bytes[output.written..], 0xa5));
            continue;
        }
        const done = try encoder.finish(output.sink());
        try t.expectEqual(@as(u64, first_plain.len + next_plain.len), done.input_read);
        try t.expectEqual(@as(u64, cap), done.output_written);
        try t.expectEqual(@as(u64, cap), done.next_output_offset);
        try t.expectEqual(@as(u64, 2), done.frame_count);
        try t.expectEqualSlices(u8, first_wire, output.wire()[0..first_wire.len]);
        try t.expectEqualSlices(u8, next_wire, output.wire()[first_wire.len..]);
        const decoded_next = try Z.decodeFrameAllocWithDictionary(a, output.wire()[first_wire.len..], dictionary);
        defer a.free(decoded_next);
        try t.expectEqualStrings(next_plain, decoded_next);
    }
}

fn aliasAdmission(comptime Z: type) !void {
    var scratch: [16]u8 = @splat(0xa5);
    const original = scratch;
    try t.expectError(error.InvalidBlockPlan, Z.SourceEncoder.init(a, .{
        .dictionary = Z.NativeDictionary.initRawContent(scratch[15..]),
    }, scratch[0..16]));
    try t.expectEqualSlices(u8, &original, &scratch);

    var profile: Z.EncoderControlProfile = .{};
    const before = profile;
    try t.expectError(error.InvalidBlockPlan, Z.SourceEncoder.init(a, .{
        .encode = .{ .control_profile = &profile },
        .expected_input_len = 0,
    }, std.mem.asBytes(&profile)[0..1]));
    try t.expectEqualDeep(before, profile);
}

fn memoryCap(comptime Z: type) !void {
    const plain = "source chunks remain subject to the encoder memory profile";
    var profile: Z.EncodeMemoryProfile = .{};
    var scratch: [7]u8 = undefined;
    {
        var input: TrackingSource = .{ .bytes = plain };
        var output: TrackingSink = .{};
        var encoder = try Z.SourceEncoder.init(a, .{
            .encode = .{ .selection = .raw_or_rle, .memory_profile = &profile },
            .expected_input_len = plain.len,
        }, &scratch);
        defer encoder.deinit();
        try encoder.writeSource(input.source(), .{}, output.sink());
        _ = try encoder.finish(output.sink());
    }
    try t.expect(profile.available);
    try t.expectEqual(@as(usize, 0), profile.live_requested_bytes);
    try t.expect(profile.peak_requested_bytes != 0);
    const limit = profile.peak_requested_bytes - 1;
    profile.reset();

    var input: TrackingSource = .{ .bytes = plain };
    var output: TrackingSink = .{};
    var encoder = try Z.SourceEncoder.init(a, .{
        .encode = .{ .selection = .raw_or_rle, .max_total_working_memory = limit, .memory_profile = &profile },
        .expected_input_len = plain.len,
    }, &scratch);
    defer encoder.deinit();
    const limited: Z.SourceEncoder.Error!Z.SourceEncoder.Result = if (encoder.writeSource(input.source(), .{}, output.sink())) |_| encoder.finish(output.sink()) else |err| err;
    try t.expectError(error.WorkingMemoryLimitExceeded, limited);
    try t.expectEqual(@as(?usize, limit), profile.limit);
    try t.expect(profile.peak_requested_bytes <= limit);
    try t.expectEqual(@as(u64, output.written), encoder.snapshot().output_written);
    try t.expect(!encoder.snapshot().done);
}

fn outputOffsetOverflow(comptime Z: type) !void {
    const output_base: u64 = std.math.maxInt(u64) - 2;
    var scratch: [1]u8 = undefined;
    var output: TrackingSink = .{ .base = output_base };
    var encoder = try Z.SourceEncoder.init(a, .{ .output_offset = output_base }, &scratch);
    defer encoder.deinit();
    try t.expectError(error.IntegerOverflow, encoder.finish(output.sink()));
    const interrupted = encoder.snapshot();
    try t.expectEqual(@as(u64, 2), interrupted.output_written);
    try t.expect(interrupted.pending_output != 0);
    try t.expectEqual(@as(u64, 0), interrupted.frame_count);
    try t.expect(!interrupted.done);
    try t.expectEqualSlices(u8, &.{ 0x28, 0xb5 }, output.wire());
    const writes = output.calls;
    try t.expectError(error.IntegerOverflow, encoder.finish(output.sink()));
    try t.expectEqual(writes, output.calls);
    try t.expectEqualDeep(interrupted, encoder.snapshot());
}

pub fn contracts(comptime Z: type) !void {
    try borrowedOutput(Z);
    try flushAndRetry(Z);
    try pledgeAndRanges(Z);
    try nextFrameAndCaps(Z);
    try aliasAdmission(Z);
    try memoryCap(Z);
    try outputOffsetOverflow(Z);
}
