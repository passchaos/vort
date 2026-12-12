//! Skippable frame wire order, callback retries, and quota admission.
const std = @import("std");
const byte_source = @import("../../io/source.zig");
const byte_sink = @import("../../io/sink.zig");
const t = std.testing;
const a = t.allocator;

const ReadProbe = struct {
    const max_request = 5;

    bytes: []const u8,
    base: u64 = 0,
    consumed: usize = 0,
    calls: usize = 0,
    largest_request: usize = 0,
    fail_after: ?usize = null,
    output: ?*const WriteProbe = null,
    body_start: usize = 0,

    fn source(self: *ReadProbe) byte_source.Source {
        return .{ .context = self, .len = self.base + self.bytes.len, .read_at = readAt, .max_read_size = max_request };
    }

    fn readAt(raw: *anyopaque, offset: u64, dest: []u8) error{SourceReadFailed}!usize {
        const self: *ReadProbe = @ptrCast(@alignCast(raw));
        self.calls += 1;
        self.largest_request = @max(self.largest_request, dest.len);
        if (offset != self.base + self.consumed or dest.len == 0 or dest.len > max_request)
            return error.SourceReadFailed;
        if (self.output) |output| {
            if (output.written != self.body_start + self.consumed) return error.SourceReadFailed;
        }
        if (self.fail_after == self.consumed) return error.SourceReadFailed;
        const amount = @min(dest.len, self.bytes.len - self.consumed, 3);
        @memcpy(dest[0..amount], self.bytes[self.consumed..][0..amount]);
        self.consumed += amount;
        return amount;
    }
};

const WriteProbe = struct {
    const max_request = 4;
    const Refusal = enum { callback_error, zero, excessive };

    bytes: [512]u8 = @splat(0xa5),
    base: u64 = 0,
    written: usize = 0,
    calls: usize = 0,
    committed: ?u64 = null,
    stop_after: ?usize = null,
    refusal: Refusal = .callback_error,

    fn sink(self: *WriteProbe) byte_sink.Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = max_request };
    }

    fn wire(self: *const WriteProbe) []const u8 {
        return self.bytes[0..self.written];
    }

    fn writeAt(raw: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *WriteProbe = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (offset != self.base + self.written or bytes.len == 0 or bytes.len > max_request or self.committed != null)
            return error.SinkWriteFailed;
        const end = @min(self.bytes.len, self.stop_after orelse self.bytes.len);
        if (self.written >= end) return switch (self.refusal) {
            .callback_error => error.SinkWriteFailed,
            .zero => 0,
            .excessive => bytes.len + 1,
        };
        const amount = @min(bytes.len, end - self.written, 2);
        @memcpy(self.bytes[self.written..][0..amount], bytes[0..amount]);
        self.written += amount;
        return amount;
    }

    fn setLen(raw: *anyopaque, len: u64) error{SinkWriteFailed}!void {
        const self: *WriteProbe = @ptrCast(@alignCast(raw));
        if (self.committed != null or len != self.base + self.written) return error.SinkWriteFailed;
        self.committed = len;
    }
};

fn expectSkips(value: anytype, frames: u64, bytes: u64) !void {
    try t.expectEqual(frames, value.skippable_frames);
    try t.expectEqual(bytes, value.skippable_bytes);
}

fn retryCallbacks(comptime Z: type) !void {
    const payload = "borrowed payload";
    const expected = "\x59\x2a\x4d\x18\x10\x00\x00\x00" ++ payload;
    const input_base: u64 = 0x1_0000_0020;
    const output_base: u64 = 0x2_0000_0040;
    const range: Z.SourceEncoder.InputRange = .{ .offset = input_base, .len = payload.len };
    var output: WriteProbe = .{ .base = output_base, .stop_after = 3 };
    var input: ReadProbe = .{
        .bytes = payload ++ "outside the requested range",
        .base = input_base,
        .output = &output,
        .body_start = 8,
    };
    var scratch: [4]u8 = undefined;
    var original = try Z.SourceEncoder.init(a, .{ .output_offset = output_base }, &scratch);
    var moved = false;
    errdefer if (!moved) original.deinit();

    try t.expectError(error.SinkWriteFailed, original.writeSkippableSource(9, input.source(), range, output.sink()));
    // The undelivered inline header survives moving the encoder after a short write.
    var encoder = original;
    moved = true;
    original = undefined;
    defer encoder.deinit();
    const header = encoder.snapshot();
    try t.expectEqual(@as(u64, 3), header.output_written);
    try t.expectEqual(@as(u64, 8), header.encoded_output);
    try t.expectEqual(@as(usize, 5), header.pending_output);
    try t.expectEqual(@as(usize, 0), input.calls);
    try expectSkips(header, 0, 0);
    try t.expectEqualSlices(u8, expected[0..3], output.wire());

    const writes = output.calls;
    var other_input = input;
    try t.expectError(error.InvalidStreamState, encoder.writeSkippableSource(8, input.source(), range, output.sink()));
    try t.expectError(error.InvalidStreamState, encoder.writeSkippableSource(9, other_input.source(), range, output.sink()));
    try t.expectError(error.InvalidStreamState, encoder.writeSkippableSource(9, input.source(), .{ .offset = input_base + 1, .len = payload.len - 1 }, output.sink()));
    try t.expectError(error.InvalidStreamState, encoder.writeSource(input.source(), range, output.sink()));
    try t.expectError(error.InvalidStreamState, encoder.flush(output.sink()));
    try t.expectError(error.InvalidStreamState, encoder.finish(output.sink()));
    try t.expectError(error.InvalidStreamState, encoder.nextFrame(.{}, null, null));
    try t.expectEqual(@as(usize, 0), input.calls);
    try t.expectEqual(@as(usize, 0), other_input.calls);
    try t.expectEqual(writes, output.calls);
    try t.expectEqualDeep(header, encoder.snapshot());

    output.stop_after = 9;
    try t.expectError(error.SinkWriteFailed, encoder.writeSkippableSource(9, input.source(), range, output.sink()));
    const body = encoder.snapshot();
    try t.expectEqual(@as(u64, 9), body.output_written);
    try t.expectEqual(@as(u64, 11), body.encoded_output);
    try t.expectEqual(@as(usize, 2), body.pending_output);
    try t.expectEqual(@as(usize, 3), input.consumed);
    try t.expectEqual(@as(usize, 1), input.calls);
    try expectSkips(body, 0, 0);
    try t.expectEqualSlices(u8, expected[0..9], output.wire());
    for ([_]WriteProbe.Refusal{ .zero, .excessive }) |refusal| {
        output.refusal = refusal;
        try t.expectError(error.SinkWriteFailed, encoder.writeSkippableSource(9, input.source(), range, output.sink()));
        try t.expectEqual(@as(usize, 1), input.calls);
        try t.expectEqualDeep(body, encoder.snapshot());
    }

    output.stop_after = null;
    input.fail_after = 3;
    try t.expectError(error.SourceReadFailed, encoder.writeSkippableSource(9, input.source(), range, output.sink()));
    const read_failure = encoder.snapshot();
    try t.expectEqual(@as(u64, 11), read_failure.output_written);
    try t.expectEqual(read_failure.output_written, read_failure.encoded_output);
    try t.expectEqual(@as(usize, 0), read_failure.pending_output);
    try t.expectEqual(@as(usize, 3), input.consumed);
    try t.expectEqual(@as(usize, 2), input.calls);
    try expectSkips(read_failure, 0, 0);
    try t.expectEqualSlices(u8, expected[0..11], output.wire());

    input.fail_after = null;
    output.stop_after = expected.len - 1;
    try t.expectError(error.SinkWriteFailed, encoder.writeSkippableSource(9, input.source(), range, output.sink()));
    const unconfirmed = encoder.snapshot();
    try t.expectEqual(payload.len, input.consumed);
    try t.expectEqual(@as(u64, expected.len), unconfirmed.encoded_output);
    try t.expectEqual(@as(u64, expected.len - 1), unconfirmed.output_written);
    try t.expectEqual(@as(usize, 1), unconfirmed.pending_output);
    try expectSkips(unconfirmed, 0, 0);

    const reads = input.calls;
    output.stop_after = null;
    try encoder.writeSkippableSource(9, input.source(), range, output.sink());
    const complete = encoder.snapshot();
    try t.expectEqual(reads, input.calls);
    try t.expectEqual(scratch.len, input.largest_request);
    try t.expectEqual(@as(u64, expected.len), complete.output_written);
    try t.expectEqual(complete.output_written, complete.encoded_output);
    try t.expectEqual(@as(usize, 0), complete.pending_output);
    try t.expectEqual(@as(u64, 0), complete.input_read);
    try t.expectEqual(@as(u64, 0), complete.frame_input);
    try t.expectEqual(@as(u64, 0), complete.frame_count);
    try expectSkips(complete, 1, payload.len);
    try t.expectEqualSlices(u8, expected, output.wire());
}

fn dataWire(
    comptime Z: type,
    options: Z.NativeFrameOptions,
    dictionary: Z.NativeDictionary,
    plain: []const u8,
) ![]u8 {
    var scratch: [9]u8 = undefined;
    var input: byte_source.SliceSource = .{ .bytes = plain };
    var output = byte_sink.BufferSink.init(a);
    defer output.deinit();
    var encoder = try Z.SourceEncoder.init(a, .{
        .encode = options,
        .dictionary = dictionary,
        .expected_input_len = plain.len,
    }, &scratch);
    defer encoder.deinit();
    try encoder.writeSource(input.source(), .{}, output.sink());
    _ = try encoder.finish(output.sink());
    return output.take();
}

fn streamOrder(comptime Z: type) !void {
    const first_plain = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ" ** 2;
    const second_plain = "the next frame uses a preset dictionary" ** 2;
    const prefix = Z.NativeDictionary.initRawContent(first_plain);
    const dictionary = Z.NativeDictionary.init(0x1357, second_plain);
    const first_options: Z.NativeFrameOptions = .{ .selection = .fast_compressed, .dictionary_usage = .prefix };
    const second_options: Z.NativeFrameOptions = .{ .selection = .fast_compressed, .dictionary_id = dictionary.id };
    const first_wire = try dataWire(Z, first_options, prefix, first_plain);
    defer a.free(first_wire);
    const second_wire = try dataWire(Z, second_options, dictionary, second_plain);
    defer a.free(second_wire);

    const leading = "\x50\x2a\x4d\x18\x04\x00\x00\x00lead";
    const empty_wire = "\x5f\x2a\x4d\x18\x00\x00\x00\x00";
    const middle = "\x55\x2a\x4d\x18\x03\x00\x00\x00mid";
    const trailing = "\x53\x2a\x4d\x18\x05\x00\x00\x00trail";
    const output_base: u64 = 0x1_0000_1000;
    const output_limit: u64 = leading.len + 2 * empty_wire.len + first_wire.len + middle.len + second_wire.len + trailing.len;
    var output: WriteProbe = .{ .base = output_base };
    try t.expect(output_limit <= output.bytes.len);
    var lead: ReadProbe = .{ .bytes = "lead" };
    var empty: ReadProbe = .{ .bytes = "", .base = std.math.maxInt(u64) };
    var mid: ReadProbe = .{ .bytes = "mid" };
    var trail: ReadProbe = .{ .bytes = "trail" };
    var first_input: ReadProbe = .{ .bytes = first_plain ++ "!" };
    var second_input: ReadProbe = .{ .bytes = second_plain };
    var scratch: [9]u8 = undefined;
    var profile: Z.EncoderControlProfile = .{};
    var options = first_options;
    options.control_profile = &profile;
    var encoder = try Z.SourceEncoder.init(a, .{
        .encode = options,
        .dictionary = prefix,
        .expected_input_len = first_plain.len,
        .output_offset = output_base,
        .max_output_len = output_limit,
    }, &scratch);
    defer encoder.deinit();

    const saved_profile = profile;
    try encoder.writeSkippableSource(0, lead.source(), .{}, output.sink());
    try encoder.writeSkippableSource(15, empty.source(), .{ .offset = empty.base }, output.sink());
    try t.expectEqualDeep(saved_profile, profile);
    try t.expectEqualSlices(u8, leading ++ empty_wire, output.wire());
    try expectSkips(encoder.snapshot(), 2, 4);

    const first_start = output.written;
    try t.expectError(error.SizeMismatch, encoder.writeSource(first_input.source(), .{}, output.sink()));
    try t.expectEqual(@as(usize, 0), first_input.calls);
    try encoder.writeSource(first_input.source(), .{ .len = first_plain.len }, output.sink());
    const open = encoder.snapshot();
    const open_writes = output.calls;
    try t.expectError(error.InvalidStreamState, encoder.writeSkippableSource(5, mid.source(), .{}, output.sink()));
    try t.expectEqual(@as(usize, 0), mid.calls);
    try t.expectEqual(open_writes, output.calls);
    try t.expectEqualDeep(open, encoder.snapshot());

    const first_done = try encoder.finish(output.sink());
    try t.expectEqual(@as(u64, 1), first_done.frame_count);
    try t.expectEqual(@as(u64, first_plain.len), first_done.input_read);
    try expectSkips(first_done, 2, 4);
    const first_end = output.written;
    try t.expectEqualSlices(u8, first_wire, output.wire()[first_start..first_end]);
    const first_decoded = try Z.decodeFrameAllocWithPrefix(a, output.wire()[first_start..first_end], .{}, prefix.content);
    defer a.free(first_decoded);
    try t.expectEqualStrings(first_plain, first_decoded);

    try encoder.writeSkippableSource(5, mid.source(), .{}, output.sink());
    const after_middle = encoder.snapshot();
    try t.expect(after_middle.done);
    try t.expectEqual(first_done.frame_count, after_middle.frame_count);
    try t.expectEqual(first_done.input_read, after_middle.input_read);
    try t.expectEqual(@as(u64, first_plain.len), after_middle.frame_input);
    try expectSkips(after_middle, 3, 7);
    try t.expectEqualSlices(u8, middle, output.wire()[first_end..]);

    try t.expectError(error.InvalidBlockPlan, encoder.nextFrame(second_options, second_plain.len, Z.NativeDictionary.init(dictionary.id, scratch[1..])));
    try t.expectEqualDeep(after_middle, encoder.snapshot());
    try encoder.nextFrame(second_options, second_plain.len, dictionary);
    const before_next = output.written;
    try encoder.writeSkippableSource(15, empty.source(), .{ .offset = empty.base }, output.sink());
    try t.expectEqualSlices(u8, empty_wire, output.wire()[before_next..]);
    try t.expectEqual(@as(u64, 0), encoder.snapshot().frame_input);
    const second_start = output.written;
    try encoder.writeSource(second_input.source(), .{}, output.sink());
    const second_done = try encoder.finish(output.sink());
    const second_end = output.written;
    try t.expectEqualSlices(u8, second_wire, output.wire()[second_start..second_end]);
    const second_decoded = try Z.decodeFrameAllocWithDictionary(a, output.wire()[second_start..second_end], dictionary);
    defer a.free(second_decoded);
    try t.expectEqualStrings(second_plain, second_decoded);

    output.stop_after = output.written + 1;
    try t.expectError(error.SinkWriteFailed, encoder.writeSkippableSource(3, trail.source(), .{}, output.sink()));
    try t.expectEqual(@as(usize, 0), trail.calls);
    try expectSkips(encoder.snapshot(), 4, 7);
    try t.expectError(error.InvalidStreamState, encoder.nextFrame(second_options, second_plain.len, dictionary));
    output.stop_after = null;
    try encoder.writeSkippableSource(3, trail.source(), .{}, output.sink());
    try t.expectEqualSlices(u8, trailing, output.wire()[second_end..]);

    const writes = output.calls;
    const complete = encoder.snapshot();
    try t.expectError(error.OutputLimitExceeded, encoder.writeSkippableSource(15, empty.source(), .{ .offset = empty.base }, output.sink()));
    try t.expectEqualDeep(complete, encoder.snapshot());
    const result = try encoder.finish(output.sink());
    try t.expectEqual(writes, output.calls);
    try t.expectEqual(@as(usize, 0), empty.calls);
    try t.expectEqual(@as(u64, 2), result.frame_count);
    try t.expectEqual(@as(u64, first_plain.len + second_plain.len), result.input_read);
    try t.expectEqual(second_done.output_written + trailing.len, result.output_written);
    try t.expectEqual(output_limit, result.output_written);
    try t.expectEqual(output_base + output.written, result.next_output_offset);
    try expectSkips(result, 5, 12);
    try t.expectEqual(result.output_written, encoder.snapshot().encoded_output);
    try t.expectEqual(@as(?u64, null), output.committed);
    try output.sink().finish(result.next_output_offset);
    try t.expectEqual(@as(?u64, result.next_output_offset), output.committed);
}

fn cumulativeLimits(comptime Z: type) !void {
    var output: WriteProbe = .{};
    var first: ReadProbe = .{ .bytes = "ab" };
    var second: ReadProbe = .{ .bytes = "cd" };
    var empty: ReadProbe = .{ .bytes = "" };
    var scratch: [1]u8 = undefined;
    var encoder = try Z.SourceEncoder.init(a, .{ .max_skippable_bytes = 3, .max_skippable_frames = 3 }, &scratch);
    defer encoder.deinit();
    try encoder.writeSkippableSource(0, first.source(), .{}, output.sink());
    const after_first = encoder.snapshot();
    const writes = output.calls;
    try t.expectError(error.OutputLimitExceeded, encoder.writeSkippableSource(1, second.source(), .{}, output.sink()));
    try t.expectEqual(writes, output.calls);
    try t.expectEqual(@as(usize, 0), second.calls);
    try t.expectEqualDeep(after_first, encoder.snapshot());

    try encoder.writeSkippableSource(1, second.source(), .{ .len = 1 }, output.sink());
    try encoder.writeSkippableSource(2, empty.source(), .{}, output.sink());
    const full = encoder.snapshot();
    const full_writes = output.calls;
    try expectSkips(full, 3, 3);
    try t.expectEqual(@as(u64, 27), full.output_written);
    try t.expectError(error.OutputLimitExceeded, encoder.writeSkippableSource(3, empty.source(), .{}, output.sink()));
    try t.expectEqual(full_writes, output.calls);
    try t.expectEqual(@as(usize, 0), empty.calls);
    try t.expectEqualDeep(full, encoder.snapshot());
}

fn preflight(comptime Z: type) !void {
    const Case = struct { options: Z.SourceEncoder.Options, expected: Z.SourceEncoder.Error };
    for ([_]Case{
        .{ .options = .{ .max_output_len = 8 }, .expected = error.OutputLimitExceeded },
        .{ .options = .{ .output_offset = std.math.maxInt(u64) - 8 }, .expected = error.IntegerOverflow },
        .{ .options = .{ .encode = .{ .format = .magicless, .include_content_size = false } }, .expected = error.InvalidBlockPlan },
    }) |case| {
        var output: WriteProbe = .{ .base = case.options.output_offset };
        var input: ReadProbe = .{ .bytes = "x" };
        var scratch: [1]u8 = @splat(0xa5);
        var encoder = try Z.SourceEncoder.init(a, case.options, &scratch);
        defer encoder.deinit();
        const initial = encoder.snapshot();

        try t.expectError(case.expected, encoder.writeSkippableSource(0, input.source(), .{}, output.sink()));
        try t.expectEqual(@as(usize, 0), input.calls);
        try t.expectEqual(@as(usize, 0), output.calls);
        try t.expectEqualDeep(initial, encoder.snapshot());
        try t.expectEqualSlices(u8, &.{0xa5}, &scratch);

        if (case.options.encode.format == .standard) {
            try encoder.writeSkippableSource(0, input.source(), .{ .len = 0 }, output.sink());
            try expectSkips(encoder.snapshot(), 1, 0);
            try t.expectEqual(@as(usize, 0), input.calls);
            try t.expectEqualSlices(u8, "\x50\x2a\x4d\x18\x00\x00\x00\x00", output.wire());
        }
    }

    var output: WriteProbe = .{};
    var input: ReadProbe = .{ .bytes = "x", .fail_after = 0 };
    var scratch: [1]u8 = undefined;
    var encoder = try Z.SourceEncoder.init(a, .{}, &scratch);
    defer encoder.deinit();
    const initial = encoder.snapshot();
    const max_payload: u64 = std.math.maxInt(u32);
    var wide = input.source();
    wide.len = max_payload + 1;
    try t.expectError(error.IntegerOverflow, encoder.writeSkippableSource(15, wide, .{}, output.sink()));
    try t.expectError(error.IntegerOverflow, encoder.writeSkippableSource(15, wide, .{ .offset = std.math.maxInt(u64), .len = 1 }, output.sink()));
    try t.expectError(error.TruncatedFrame, encoder.writeSkippableSource(15, input.source(), .{ .offset = 1, .len = 1 }, output.sink()));
    try t.expectEqual(@as(usize, 0), input.calls);
    try t.expectEqual(@as(usize, 0), output.calls);
    try t.expectEqualDeep(initial, encoder.snapshot());

    try t.expectError(error.SourceReadFailed, encoder.writeSkippableSource(15, wide, .{ .len = max_payload }, output.sink()));
    try t.expectEqual(@as(usize, 1), input.calls);
    try t.expectEqualSlices(u8, "\x5f\x2a\x4d\x18\xff\xff\xff\xff", output.wire());
    try expectSkips(encoder.snapshot(), 0, 0);
}

pub fn contracts(comptime Z: type) !void {
    try retryCallbacks(Z);
    try streamOrder(Z);
    try cumulativeLimits(Z);
    try preflight(Z);
}
