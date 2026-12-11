const std = @import("std");
const core = @import("../../../core.zig");
const Source = @import("../../../io/source.zig").Source;
const t = std.testing;
const a = t.allocator;

// libbrotli 1.2.0 streaming encoder, quality 6 and LGWIN=24.
const wire = "\x0f\x06\x80window policy\x03";
const plain = "window policy";
const canary = 0xa5;
const denied = error.OutputLimitExceeded;

fn oneShot(comptime B: type) !void {
    const tight: B.DecodeOptions = .{ .max_window_bits = 23 };
    const exact: B.DecodeOptions = .{ .max_window_bits = 24 };
    var output: [plain.len]u8 = @splat(canary);
    var diagnostics: B.StreamSummaryDiagnostics = .{};
    var profile: B.DecodeMemoryProfile = .{};
    var no_alloc = t.FailingAllocator.init(a, .{ .fail_index = 0, .resize_fail_index = 0 });
    const failing = no_alloc.allocator();

    try t.expectError(denied, B.decodeStreamIntoWithOptions(wire, &output, tight));
    try t.expectError(denied, B.decodeStreamPrefixIntoWithOptions(wire ++ "tail", &output, tight));
    try t.expectError(denied, B.decodeStreamIntoExactSizeWithOptions(wire, &.{}, plain.len, tight));
    try t.expectError(denied, B.decodeStreamIntoLimitedWithOptions(wire, &output, plain.len, tight));
    try t.expectError(denied, B.StreamDecoder.initWithOptions(wire, &output, tight));
    try t.expectError(denied, B.decodeStreamAllocWithOptions(failing, wire, tight));
    try t.expectError(denied, B.decodeStreamAllocExactSizeWithOptions(failing, wire, plain.len, tight));
    try t.expectError(denied, B.decodeStreamPrefixAllocExactSizeWithOptions(failing, wire, plain.len, tight));
    try t.expectError(denied, B.decodeStreamAllocWithOptions(failing, wire, .{
        .max_window_bits = 23,
        .max_total_working_memory = 0,
        .memory_profile = &profile,
    }));
    try t.expect(profile.available);
    try t.expectEqual(@as(usize, 0), profile.peak_requested_bytes);
    try t.expectError(denied, B.summarizeStreamAllocWithOptionsAndDiagnostics(failing, wire, tight, &diagnostics));
    try t.expectEqual(.window_bits, diagnostics.phase);
    try t.expectEqual(@as(core.StreamCount, 1), diagnostics.offset);
    try t.expect(!no_alloc.has_induced_failure);
    try t.expect(std.mem.allEqual(u8, &output, canary));

    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(a);
    try list.ensureTotalCapacityPrecise(a, 3 + plain.len);
    list.appendSliceAssumeCapacity("old");
    @memset(list.unusedCapacitySlice(), canary);
    const cap = list.capacity;
    const ptr = list.items.ptr;
    try t.expectError(denied, B.decodeStreamAppendExactSizeWithOptions(failing, &list, wire, plain.len, tight));
    try t.expectError(denied, B.decodeStreamPrefixAppendExactSizeWithOptions(failing, &list, wire, plain.len, tight));
    try t.expectEqualStrings("old", list.items);
    try t.expectEqual(cap, list.capacity);
    try t.expectEqual(ptr, list.items.ptr);
    try t.expect(std.mem.allEqual(u8, list.unusedCapacitySlice(), canary));
    try t.expect(!no_alloc.has_induced_failure);

    try t.expectEqual(plain.len, try B.decodeStreamIntoWithOptions(wire, &output, exact));
    try t.expectEqualStrings(plain, &output);
    const prefix = try B.decodeStreamPrefixIntoWithOptions(wire ++ "tail", &output, exact);
    try t.expectEqual(wire.len, prefix.input_read);
    try t.expectEqual(plain.len, prefix.output_written);
    try t.expectError(error.TrailingData, B.decodeStreamIntoWithOptions(wire ++ "tail", &output, exact));
}

fn chunks(comptime B: type, input: []const u8, allow_large: bool, exact: u5, header_len: usize) !void {
    const fragments: [4][]const u8 = .{ "", input[0..1], "", input[1..] };
    const narrow: B.DecodeOptions = .{ .max_window_bits = exact - 1, .allow_large_window = allow_large };
    var scratch: [64]u8 = @splat(canary);
    var output: [plain.len]u8 = @splat(canary);
    var history: [plain.len]u8 = @splat(canary);
    const preflight: B.DecodePreflightOptions = .{ .history = &history, .decode = narrow };
    try t.expectError(error.OutputTooSmall, B.decodeStreamChunksIntoWithOptions(&fragments, scratch[0..1], &output, narrow));
    try t.expectError(error.InvalidBlockPlan, B.decodeStreamChunksIntoWithOptions(&fragments, &scratch, &scratch, narrow));
    try t.expectError(denied, B.decodeStreamChunksIntoWithOptions(&fragments, &scratch, &output, narrow));
    try t.expectError(denied, B.decodedStreamChunksSizeWithPreflight(&fragments, &scratch, preflight));
    const probe = B.probeStreamChunksWithOptions(&fragments, &scratch, narrow);
    try t.expect(!probe.ok);
    try t.expectEqualStrings("OutputLimitExceeded", probe.error_name);
    try t.expectEqual(.window_bits, probe.diagnostics.phase);
    try t.expectEqual(@as(core.StreamCount, header_len), probe.diagnostics.offset);
    const workspace = try a.create(B.DirectChunkPreflightWorkspace);
    defer a.destroy(workspace);
    try t.expectError(denied, workspace.decodeInto(&fragments, &output, .{ .preflight = preflight }));
    try t.expect(std.mem.allEqual(u8, &scratch, canary));
    try t.expect(std.mem.allEqual(u8, &output, canary));
    try t.expect(std.mem.allEqual(u8, &history, canary));
    try t.expectEqual(plain.len, try B.decodeStreamChunksIntoWithOptions(&fragments, &scratch, &output, .{
        .max_window_bits = exact,
        .allow_large_window = allow_large,
    }));
    try t.expectEqualStrings(plain, &output);
}

const GuardSource = struct {
    bytes: []const u8,
    allowed: usize,
    read: usize = 0,

    fn source(self: *GuardSource) Source {
        return .{ .context = self, .len = self.bytes.len, .read_at = readAt };
    }

    fn readAt(context: *anyopaque, offset: u64, dst: []u8) error{SourceReadFailed}!usize {
        const self: *GuardSource = @ptrCast(@alignCast(context));
        if (offset > self.allowed or dst.len > self.allowed - offset) return error.SourceReadFailed;
        @memcpy(dst, self.bytes[@intCast(offset)..][0..dst.len]);
        self.read += dst.len;
        return dst.len;
    }
};

fn sourceAdmission(comptime B: type, input: []const u8, allow_large: bool, exact: u5, header_len: usize) !void {
    const workspace = try a.create(B.DirectChunkPreflightWorkspace);
    defer a.destroy(workspace);
    var guarded = GuardSource{ .bytes = input, .allowed = header_len };
    var page: [64]u8 = undefined;
    var output: [plain.len]u8 = @splat(canary);
    var staged: [plain.len]u8 = @splat(canary);
    var history: [plain.len]u8 = @splat(canary);
    const range: B.DirectChunkPreflightWorkspace.SourceRange = .{ .source = guarded.source() };
    var options: B.DirectChunkPreflightWorkspace.Options = .{
        .preflight = .{ .history = &history, .decode = .{ .allow_large_window = allow_large, .max_window_bits = exact - 1 } },
    };
    try t.expectError(denied, workspace.decodedSourceSize(range, &page, options));
    try t.expectEqual(header_len, guarded.read);
    try t.expectError(denied, workspace.decodeVerifiedSourceInto(range, &output, &page, &staged, options));
    try t.expectEqual(2 * header_len, guarded.read);
    try t.expect(std.mem.allEqual(u8, &output, canary));
    try t.expect(std.mem.allEqual(u8, &staged, canary));
    try t.expect(std.mem.allEqual(u8, &history, canary));

    guarded.allowed = input.len;
    options.preflight.decode.max_window_bits = exact;
    try t.expectEqual(plain.len, try workspace.decodeVerifiedSourceInto(range, &output, &page, &staged, options));
    try t.expectEqualStrings(plain, &output);
}

fn incremental(comptime B: type, input: []const u8, allow_large: bool, exact: u5, header_len: usize) !void {
    for ([_]bool{ false, true }) |borrowed| {
        try incrementalVariant(B.IncrementalCopyStreamDecoder, false, borrowed, input, allow_large, exact, header_len);
        try incrementalVariant(B.IncrementalStreamDecoder, true, borrowed, input, allow_large, exact, header_len);
    }
}

fn incrementalVariant(comptime D: type, comptime owned: bool, borrowed: bool, input: []const u8, allow_large: bool, exact: u5, header_len: usize) !void {
    var history: [plain.len]u8 = @splat(canary);
    var output: [plain.len]u8 = @splat(canary);
    var opts: D.Options = .{
        .decode = .{ .allow_large_window = allow_large, .max_window_bits = exact - 1 },
        .expected_output_len = plain.len,
    };
    if (owned) opts.max_working_memory = 0;
    const d = try a.create(D);
    defer a.destroy(d);
    d.* = if (owned) D.initWithOptions(a, opts) else D.initWithOptions(&history, opts);
    defer if (owned) d.deinit();
    if (header_len == 2) {
        const first = try d.step(input[0..1], &output);
        try t.expectEqual(.need_input, first.status);
        try t.expectEqual(@as(usize, 1), first.progress.input_read);
    }
    const tail = input[header_len - 1 ..];
    if (borrowed) {
        try t.expectError(denied, d.stepBorrowed(tail, plain.len));
    } else {
        try t.expectError(denied, d.step(tail, &output));
    }
    const diagnostic = d.diagnostics();
    try t.expectEqual(@as(?core.StreamCount, header_len), diagnostic.error_input_offset);
    try t.expectEqual(@as(?core.StreamCount, 0), diagnostic.error_output_offset);
    try t.expectEqualStrings("raise_window_limit", diagnostic.recoverability_hint_name);
    try t.expectEqualDeep(core.Progress{ .input_read = 1 }, diagnostic.last_step_progress);
    try t.expect(std.mem.allEqual(u8, &output, canary));
    try t.expect(std.mem.allEqual(u8, &history, canary));
    if (owned) try t.expectEqual(@as(usize, 0), d.peakWorkingMemoryBytes());
    try t.expectError(denied, d.finish());

    opts.decode.max_window_bits = exact;
    if (owned) {
        opts.max_working_memory = plain.len;
        try d.resetWithOptions(opts);
    } else d.resetWithOptions(opts);
    const accepted = try d.step(input, &output);
    try t.expectEqual(.done, accepted.status);
    try t.expectEqual(input.len, accepted.progress.input_read);
    try t.expectEqualStrings(plain, &output);
    opts.decode.max_window_bits = exact - 1;
    try d.nextFrame(opts);
    @memset(&output, canary);
    try t.expectError(denied, d.step(input, &output));
    try t.expectEqual(@as(?core.StreamCount, input.len + header_len), d.diagnostics().error_input_offset);
    try t.expectEqual(@as(?core.StreamCount, plain.len), d.diagnostics().error_output_offset);
    try t.expect(std.mem.allEqual(u8, &output, canary));
}

fn windowGrammar(comptime B: type) !void {
    var output: [plain.len]u8 = undefined;
    const options: B.DecodeOptions = .{ .max_window_bits = 10, .allow_large_window = true };
    try t.expectError(error.TruncatedFrame, B.decodeStreamIntoWithOptions("\x11", &output, options));
    try t.expectError(error.CorruptFrame, B.decodeStreamIntoWithOptions("\x91", &output, options));
    try t.expectError(error.CorruptFrame, B.decodeStreamIntoWithOptions("\x11\x1f", &output, options));
    try t.expectError(error.CorruptFrame, B.decodeStreamIntoWithOptions("\x11\x09", &output, options));
    try t.expectError(error.InvalidBlockPlan, B.decodeStreamIntoWithOptions(wire, &output, .{ .max_window_bits = 9 }));
    try t.expectError(error.InvalidBlockPlan, B.decodeStreamIntoWithOptions(wire, &output, .{ .max_window_bits = 31 }));

    for ([_]bool{ false, true }) |extended| {
        for (10..if (extended) @as(usize, 31) else 25) |value| {
            const bits: u5 = @intCast(value);
            const encoded = try B.encodeStoredStreamWithOptionsAlloc(a, "", .{
                .window_bits = bits,
                .large_window = extended,
                .metadata = "metadata only",
            });
            defer a.free(encoded);
            const exact: B.DecodeOptions = .{ .allow_large_window = extended, .max_window_bits = bits };
            try t.expectEqual(@as(usize, 0), try B.decodeStreamIntoWithOptions(encoded, &.{}, exact));
            if (extended) try t.expectError(error.CorruptFrame, B.decodeStreamIntoWithOptions(encoded, &.{}, .{ .max_window_bits = 30 }));
            if (bits > 10)
                try t.expectError(denied, B.decodeStreamIntoWithOptions(encoded, &.{}, .{ .allow_large_window = extended, .max_window_bits = bits - 1 }));
        }
    }
}

pub fn contracts(comptime B: type) !void {
    try oneShot(B);
    try windowGrammar(B);
    const large = try B.encodeStoredStreamWithOptionsAlloc(a, plain, .{ .large_window = true, .window_bits = 30 });
    defer a.free(large);
    try chunks(B, wire, false, 24, 1);
    try chunks(B, large, true, 30, 2);
    try sourceAdmission(B, wire, false, 24, 1);
    try sourceAdmission(B, large, true, 30, 2);
    try incremental(B, wire, false, 24, 1);
    try incremental(B, large, true, 30, 2);
}
