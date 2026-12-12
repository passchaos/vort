//! Compare one-element RAW prefix use with libzstd's streaming decoder.
const std = @import("std");
const vort = @import("vort");
const zstd = vort.zstd;
const Runtime = @import("libzstd_runtime.zig").Runtime;
const ReferenceStream = @import("source_sink_stream_reference.zig").Stream;
const Parameter = @import("reference_parameters.zig").Parameter;

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectError = std.testing.expectError;
const Decoder = zstd.SourceSinkDecoder;
const prefix_len = 4096;
const plain_len = 1024;
const skip_payload = "raw prefix metadata";
const skip = "\x55\x2a\x4d\x18\x13\x00\x00\x00" ++ skip_payload;

const Scenario = enum { single_use, skippable_consumes, rebound_after_skippable };

fn encodeFrames(allocator: std.mem.Allocator, runtime: *Runtime, prefix: []const u8, plain: []const u8) ![3][]const u8 {
    const bind = runtime.cctx_ref_prefix orelse return error.ReferenceUnavailable;
    const context = runtime.create_cctx() orelse return error.ReferenceUnavailable;
    defer _ = runtime.free_cctx(context);
    if (runtime.is_error(runtime.cctx_set_parameter(context, @intFromEnum(Parameter.level), 3)) != 0)
        return error.ReferenceEncodeFailed;
    if (runtime.is_error(runtime.cctx_set_parameter(context, @intFromEnum(Parameter.checksum), 1)) != 0)
        return error.ReferenceEncodeFailed;

    var frames: [3][]const u8 = undefined;
    for (&frames, [_]bool{ true, false, true }) |*frame, bound| {
        if (bound and runtime.is_error(bind(context, prefix.ptr, prefix.len)) != 0)
            return error.ReferenceEncodeFailed;
        const output = try allocator.alloc(u8, runtime.compress_bound(plain.len));
        const written = runtime.compress2(context, output.ptr, output.len, plain.ptr, plain.len);
        if (runtime.is_error(written) != 0) return error.ReferenceEncodeFailed;
        frame.* = output[0..written];
    }
    return frames;
}

fn expectPrefix(decoder: *const Decoder, pending: bool) !void {
    const observed = decoder.prefixSnapshot();
    const phase: @TypeOf(observed.phase) = if (pending) .pending else .none;
    try expectEqual(phase, observed.phase);
    try expectEqual(pending, observed.pending);
    try expect(!observed.active and observed.setter_eligible);
}

fn compareBoundary(
    reference: *ReferenceStream,
    decoder: *Decoder,
    sink: *vort.BufferByteSink,
    reference_output: []u8,
    expected: Decoder.Result,
) !void {
    try reference.element(reference_output, @intCast(expected.input_read), @intCast(expected.output_written));
    const got = (try decoder.pumpNext(sink.sink())) orelse return error.MissingElement;
    try expectEqual(expected, got);
    try expectEqualSlices(u8, reference_output[0..reference.written], sink.bytes.items);
    try expectPrefix(decoder, false);
}

fn compare(
    allocator: std.mem.Allocator,
    runtime: *Runtime,
    workspace: zstd.SourceFrameWorkspace,
    scratch: ?[]u8,
    scenario: Scenario,
    prefix: []const u8,
    wire: []const u8,
    first_len: usize,
) !void {
    errdefer std.debug.print("Source-to-sink prefix differential failed for {s}, verified={}\n", .{ @tagName(scenario), scratch != null });
    var reference = try ReferenceStream.init(runtime, wire);
    defer reference.deinit();
    try reference.setPrefix(prefix);

    const dictionary = zstd.NativeDictionary.initRawContent(prefix);
    var source: vort.SliceByteSource = .{ .bytes = wire };
    var sink = vort.BufferByteSink.init(allocator);
    defer sink.deinit();
    const use_initial_prefix = scenario == .skippable_consumes;
    const options: Decoder.Options = .{
        .decode = .{ .dictionary = if (use_initial_prefix) dictionary else null },
        .dictionary_usage = if (use_initial_prefix) .prefix else .persistent,
    };
    var decoder: Decoder = undefined;
    if (scratch) |frame_scratch| {
        try decoder.initVerified(source.source(), workspace, frame_scratch, options);
    } else {
        try decoder.init(source.source(), workspace, options);
    }
    if (!use_initial_prefix) try decoder.setPrefix(prefix);
    try expectPrefix(&decoder, true);

    var reference_output: [2 * plain_len]u8 = undefined;
    const skippable_first = scenario != .single_use;
    const first_written: usize = if (skippable_first) 0 else plain_len;
    try compareBoundary(&reference, &decoder, &sink, &reference_output, .{
        .input_read = first_len,
        .next_input_offset = first_len,
        .next_output_offset = first_written,
        .output_written = first_written,
        .data_frames = @intFromBool(!skippable_first),
        .skippable_frames = @intFromBool(skippable_first),
        .skippable_bytes = if (skippable_first) skip_payload.len else 0,
    });
    try expectEqualSlices(u8, prefix[prefix.len - first_written ..], sink.bytes.items);

    if (scenario != .rebound_after_skippable) {
        const checkpoint = decoder.checkpoint();
        try expectError(error.ReferenceCorruptionDetected, reference.element(&reference_output, wire.len, first_written + plain_len));
        try expectError(error.InvalidMatch, decoder.pumpNext(sink.sink()));
        try expectEqual(first_len, reference.input.pos);
        try expectEqual(first_written, reference.written);
        try expectEqual(first_written, sink.bytes.items.len);
        try expectEqual(checkpoint, decoder.checkpoint());
        return;
    }

    try reference.setPrefix(prefix);
    try decoder.setPrefixWithDictionary(dictionary);
    try expectPrefix(&decoder, true);
    try compareBoundary(&reference, &decoder, &sink, &reference_output, .{
        .input_read = wire.len,
        .next_input_offset = wire.len,
        .next_output_offset = plain_len,
        .output_written = plain_len,
        .data_frames = 1,
        .skippable_frames = 1,
        .skippable_bytes = skip_payload.len,
    });
    try expectEqualSlices(u8, prefix[prefix.len - plain_len ..], sink.bytes.items);
    try expectEqual(@as(?Decoder.Result, null), try decoder.pumpNext(sink.sink()));
}

pub fn verify(allocator: std.mem.Allocator, out: *std.Io.Writer, runtime: *Runtime, workspace: zstd.SourceFrameWorkspace) !void {
    var prefix: [prefix_len]u8 = undefined;
    var random = std.Random.DefaultPrng.init(0x5eed);
    random.random().bytes(&prefix);
    // libzstd discards overlapping history, so the input borrows its own buffer.
    const plain = prefix[prefix.len - plain_len ..][0..plain_len].*;
    const first, const unbound, const rebound = try encodeFrames(allocator, runtime, &prefix, &plain);
    try expectEqualSlices(u8, first, rebound);
    try expect(!std.mem.eql(u8, first, unbound));
    const frame = try zstd.NativeFrameBlockIterator.init(first);
    try expectEqual(0, frame.header.dictionary_id);
    try expect(frame.header.has_checksum);

    var reference = try ReferenceStream.init(runtime, unbound);
    defer reference.deinit();
    var reference_output: [plain_len]u8 = undefined;
    try reference.element(&reference_output, unbound.len, plain.len);
    try expectEqualSlices(u8, &plain, &reference_output);

    const repeated = try std.mem.concat(allocator, u8, &.{ first, rebound });
    const skipped = try std.mem.concat(allocator, u8, &.{ skip, rebound });
    var frame_scratch: [plain_len]u8 = undefined;
    for ([_]?[]u8{ null, &frame_scratch }) |scratch| {
        try compare(allocator, runtime, workspace, scratch, .single_use, &prefix, repeated, first.len);
        try compare(allocator, runtime, workspace, scratch, .skippable_consumes, &prefix, skipped, skip.len);
        try compare(allocator, runtime, workspace, scratch, .rebound_after_skippable, &prefix, skipped, skip.len);
    }
    try out.print("producer=libzstd raw_prefix_modes=2 raw_prefix_cases_per_mode=3 raw_prefix_dependent_frame={d} raw_prefix_unbound_frame={d} status=ok\n", .{ first.len, unbound.len });
}
