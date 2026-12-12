const std = @import("std");
const SliceSource = @import("../../../io/source.zig").SliceSource;
const Sink = @import("../../../io/sink.zig").Sink;
const StepStatus = @import("../../../core.zig").StepResult.Status;
const t = std.testing;

const Format = enum { raw, zlib, gzip };
const guard = 0xa5;
const seed = "seed";

fn options(comptime D: type, comptime E: type, comptime format: Format, block_len: usize) !E.Options {
    const Raw = if (format == .raw) E else @FieldType(E, "raw");
    var raw: Raw.Options = .{ .block_len = block_len, .compression = try D.optionsForZlibLevel(1) };
    raw.compression.lz77_options.window_len = 128;
    return switch (format) {
        .raw => raw,
        .zlib => .{ .raw = raw, .window_bits = 9 },
        .gzip => .{ .raw = raw },
    };
}

fn expectHistory(encoder: anytype, expected: []const u8, output: []u8) !void {
    const before = encoder.snapshot();
    try t.expectEqual(expected.len, encoder.retainedHistoryLen());
    @memset(output, guard);
    if (expected.len != 0) {
        try t.expectError(error.OutputTooSmall, encoder.copyHistory(output[0 .. expected.len - 1]));
        try t.expect(std.mem.allEqual(u8, output, guard));
    }
    const copied = try encoder.copyHistory(output);
    try t.expectEqual(output.ptr, copied.ptr);
    try t.expectEqualSlices(u8, expected, copied);
    try t.expect(std.mem.allEqual(u8, output[copied.len..], guard));
    try t.expectEqualDeep(before, encoder.snapshot());
}

fn accept(encoder: anytype, input: []const u8) !void {
    var wire: [128]u8 = undefined;
    const result = try encoder.step(input, &wire);
    try t.expectEqual(.need_input, result.status);
    try t.expectEqual(input.len, result.progress.input_read);
}

fn drain(encoder: anytype, end: StepStatus) !void {
    for (0..256) |_| {
        const result = try encoder.step("", &.{});
        if (result.status == end) return;
        try t.expectEqual(.need_output, result.status);
        try t.expect((try encoder.takeOutput(0)).len != 0);
    }
    return error.TestUnexpectedResult;
}

fn presetAndWindow(comptime D: type, comptime E: type, comptime format: Format) !void {
    const window = if (format == .raw) 32 * 1024 else 512;
    const dict_len = window + 37;
    const plain_len = window + 37;
    const input = try t.allocator.alloc(u8, dict_len + plain_len);
    defer t.allocator.free(input);
    for (input, 0..) |*byte, i| byte.* = @truncate(i * 31 + i / 257);
    const preset = input[0..dict_len];
    const plain = input[dict_len..];
    const output = try t.allocator.alloc(u8, window + 3);
    defer t.allocator.free(output);
    var encoder = E.initWithDictionary(t.allocator, try options(D, E, format, window + 128), preset);
    defer encoder.deinit();

    try expectHistory(&encoder, preset[dict_len - window ..], output);
    try accept(&encoder, plain[0..17]);
    try expectHistory(&encoder, input[dict_len + 17 - window ..][0..window], output);
    encoder.blockFlush();
    try drain(&encoder, .need_input);
    try accept(&encoder, plain[17..53]);
    try expectHistory(&encoder, input[dict_len + 53 - window ..][0..window], output);

    try accept(&encoder, plain[53..]);
    try expectHistory(&encoder, plain[plain_len - window ..], output);
    encoder.finish();
    try drain(&encoder, .done);
    try expectHistory(&encoder, plain[plain_len - window ..], output);

    if (format == .zlib) {
        // The header already published a 512-byte window.
        encoder.options.window_bits = 10;
        try expectInvalidWindow(&encoder, output);
        encoder.options.window_bits = 9;
        try expectHistory(&encoder, plain[plain_len - window ..], output);
    }
    encoder.reset();
    try expectHistory(&encoder, preset[dict_len - window ..], output);
    if (format == .zlib) {
        encoder.options.window_bits = 8;
        try expectInvalidWindow(&encoder, output);
    }
}

fn expectInvalidWindow(encoder: anytype, output: []u8) !void {
    const before = encoder.snapshot();
    @memset(output, guard);
    try t.expectEqual(@as(usize, 0), encoder.retainedHistoryLen());
    try t.expectError(error.InvalidZlibWindow, encoder.copyHistory(output));
    try t.expect(std.mem.allEqual(u8, output, guard));
    try t.expectEqualDeep(before, encoder.snapshot());
}

fn lifecycle(comptime D: type, comptime E: type, comptime format: Format) !void {
    const first = "history before the requested full flush";
    const next = "next";
    const preset = if (format == .gzip) "" else seed;
    var backing = [_]u8{guard} ** 64 ++ (seed ** 3).*;
    var profile: D.EncodeMemoryProfile = .{};
    var opts = try options(D, E, format, 64);
    if (format == .raw) opts.compression.memory_profile = &profile else opts.raw.compression.memory_profile = &profile;
    if (format == .gzip) opts.header = .{
        .extra = backing[64..68],
        .filename = backing[68..72],
        .comment = backing[72..76],
    };
    var encoder = if (format == .gzip)
        E.initWithOptions(t.allocator, opts)
    else
        E.initWithDictionary(t.allocator, opts, backing[64..68]);
    defer encoder.deinit();
    var output: [64]u8 = undefined;

    try expectHistory(&encoder, preset, &output);
    try accept(&encoder, first);
    try expectHistory(&encoder, preset ++ first, &output);
    encoder.fullFlush();
    try expectHistory(&encoder, preset ++ first, &output);
    try t.expectEqual(.need_output, (try encoder.step("", &.{})).status);
    try expectHistory(&encoder, preset ++ first, &output);
    try t.expect((try encoder.takeOutput(0)).len != 0);

    // The history reset is committed when the marker is queued.
    try t.expectEqual(.need_output, (try encoder.step("", &.{})).status);
    try t.expect(encoder.pendingOutputLen() != 0);
    try expectHistory(&encoder, "", &output);
    try drain(&encoder, .need_input);
    try accept(&encoder, next);
    try expectHistory(&encoder, next, &output);

    const before = encoder.snapshot();
    const profile_before = profile;
    const raw = if (format == .raw) &encoder else &encoder.raw;
    const spare = raw.plain.allocatedSlice()[raw.plain.items.len..][0..next.len];
    @memset(spare, guard);
    try t.expectError(error.InvalidBlockPlan, encoder.copyHistory(spare));
    try t.expect(std.mem.allEqual(u8, spare, guard));
    if (format != .raw) {
        const wrapper_spare = encoder.pending.allocatedSlice()[encoder.pending.items.len..][0..next.len];
        @memset(wrapper_spare, guard);
        try t.expectError(error.InvalidBlockPlan, encoder.copyHistory(wrapper_spare));
        try t.expect(std.mem.allEqual(u8, wrapper_spare, guard));
    }
    try t.expectError(error.InvalidBlockPlan, encoder.copyHistory(std.mem.asBytes(&encoder)));
    try t.expectError(error.InvalidBlockPlan, encoder.copyHistory(std.mem.asBytes(&profile)));
    try t.expectError(error.InvalidBlockPlan, encoder.copyHistory(backing[64..68]));
    if (format == .gzip) {
        try t.expectError(error.InvalidBlockPlan, encoder.copyHistory(backing[68..72]));
        try t.expectError(error.InvalidBlockPlan, encoder.copyHistory(backing[72..76]));
    }
    try t.expectEqualSlices(u8, seed ** 3, backing[64..]);
    // The writable prefix is disjoint even though the output includes borrows.
    try t.expectEqualSlices(u8, next, try encoder.copyHistory(&backing));
    try t.expect(std.mem.allEqual(u8, backing[next.len..64], guard));
    try t.expectEqualSlices(u8, seed ** 3, backing[64..]);
    try t.expectEqualDeep(profile_before, profile);
    try t.expectEqualDeep(before, encoder.snapshot());

    encoder.flush();
    try drain(&encoder, .need_input);
    try expectHistory(&encoder, next, &output);
    encoder.finish();
    try drain(&encoder, .done);
    try expectHistory(&encoder, next, &output);
    if (format == .gzip) try encoder.nextMember(.{}) else encoder.reset();
    try expectHistory(&encoder, preset, &output);
}

const TestSink = struct {
    fail: bool = false,

    fn sink(self: *TestSink) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen };
    }

    fn writeAt(context: *anyopaque, _: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *TestSink = @ptrCast(@alignCast(context));
        if (self.fail) return error.SinkWriteFailed;
        return bytes.len;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {}
};

fn sourceHistory(comptime D: type, comptime E: type, comptime format: Format) !void {
    const plain = "source history excludes read-ahead bytes";
    const preset = if (format == .gzip) "" else seed;
    const opts = try options(D, @FieldType(E, "encoder"), format, 16);
    var backing: [128]u8 = @splat(guard);
    const scratch = backing[64..];
    var encoder = try E.init(t.allocator, .{ .encode = opts, .dictionary = preset }, scratch);
    defer encoder.deinit();
    var input: SliceSource = .{ .bytes = plain };
    var target: TestSink = .{};
    const sink = target.sink();
    var output: [64]u8 = undefined;

    try expectHistory(&encoder, preset, &output);
    try encoder.writeSource(input.source(), .{ .len = 5 }, sink);
    try expectHistory(&encoder, preset ++ plain[0..5], &output);
    if (format == .zlib) {
        encoder.encoder.options.window_bits = 10;
        try expectInvalidWindow(&encoder, &output);
        encoder.encoder.options.window_bits = 9;
    }
    target.fail = true;
    try t.expectError(error.SinkWriteFailed, encoder.writeSource(input.source(), .{ .offset = 5 }, sink));
    const stalled = encoder.snapshot();
    try t.expectEqual(@as(u64, 16), stalled.input_read);
    try t.expectEqual(plain.len - 16, stalled.buffered_input);
    const expected = preset ++ plain[0..16];
    try expectHistory(&encoder, expected, &output);
    const scratch_before = scratch[0..64].*;
    try t.expectError(error.InvalidBlockPlan, encoder.copyHistory(scratch));
    try t.expectError(error.InvalidBlockPlan, encoder.copyHistory(std.mem.asBytes(&encoder)));
    try t.expectEqualSlices(u8, expected, try encoder.copyHistory(&backing));
    try t.expect(std.mem.allEqual(u8, backing[expected.len..64], guard));
    try t.expectEqualSlices(u8, &scratch_before, scratch);
    try t.expectEqualDeep(stalled, encoder.snapshot());

    target.fail = false;
    try encoder.writeSource(input.source(), .{ .offset = 5 }, sink);
    try expectHistory(&encoder, preset ++ plain, &output);
    try encoder.fullFlush(sink);
    try expectHistory(&encoder, "", &output);
    _ = try encoder.finish(sink);
    try encoder.nextStream(opts, null, preset);
    try expectHistory(&encoder, preset, &output);
}

pub fn contracts(comptime D: type) !void {
    inline for (.{ D.RawDeflateIncrementalFixedEncoder, D.RawDeflateIncrementalBestEncoder }) |E| {
        try presetAndWindow(D, E, .raw);
        try lifecycle(D, E, .raw);
    }
    inline for (.{ D.ZlibIncrementalFixedEncoder, D.ZlibIncrementalBestEncoder }) |E| {
        try presetAndWindow(D, E, .zlib);
        try lifecycle(D, E, .zlib);
    }
    inline for (.{ D.GzipIncrementalFixedEncoder, D.GzipIncrementalBestEncoder }) |E| try lifecycle(D, E, .gzip);
    try sourceHistory(D, D.RawDeflateSourceEncoder, .raw);
    try sourceHistory(D, D.ZlibSourceEncoder, .zlib);
    try sourceHistory(D, D.GzipSourceEncoder, .gzip);
}
