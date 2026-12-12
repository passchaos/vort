const std = @import("std");
const core = @import("../../../core.zig");
const byte_sink = @import("../../../io/sink.zig");
const byte_source = @import("../../../io/source.zig");
const Directive = @import("../../prefix/binding.zig").Directive;
const target_supports_parallel = @import("../../incremental_parallel/types.zig").target_supports_parallel;
const t = std.testing;
const a = t.allocator;

const plain = "0123456789abcdefghijklmnopqrstuv" ** 18 ++ "tail";
const excess = plain ++ "!";
const second_plain = "fresh frame with a short pledge";
const block_size = 128;

pub fn contracts(comptime Z: type) !void {
    try incremental(Z, false);
    try incremental(Z, true);
    try source(Z);
}

fn streamOptions(comptime Z: type, comptime parallel: bool, frame: Z.NativeFrameOptions) if (parallel) Z.NativeIncrementalParallelFrameEncoder.Options else Z.NativeFrameOptions {
    return if (parallel) .{
        .frame = frame,
        .parallel = .{
            .io = t.io,
            .worker_count = if (target_supports_parallel) 2 else 1,
            .job_size = 211,
            .max_inflight_jobs = 3,
            .max_inflight_bytes = 768,
        },
    } else frame;
}

fn incremental(comptime Z: type, comptime parallel: bool) !void {
    const Encoder = if (parallel) Z.NativeIncrementalParallelFrameEncoder else Z.NativeIncrementalFrameEncoder;
    const frame: Z.NativeFrameOptions = .{
        .include_content_size = false,
        .content_checksum = true,
        .selection = .raw_or_rle,
        .block_size_max = block_size,
    };
    const options = streamOptions(Z, parallel, frame);
    var header_options = frame;
    header_options.include_content_size = true;
    const requires_pledge = streamOptions(Z, parallel, header_options);
    try t.expectError(error.InvalidBlockPlan, Encoder.init(a, requires_pledge));

    var pledged = try Encoder.initExactSize(a, options, plain.len);
    defer pledged.deinit();
    var unpledged = try Encoder.init(a, options);
    defer unpledged.deinit();

    var actual: std.ArrayList(u8) = .empty;
    defer actual.deinit(a);
    var reference: std.ArrayList(u8) = .empty;
    defer reference.deinit(a);

    try pledged.setPrefix("borrowed prefix");
    try unpledged.setPrefix("borrowed prefix");
    try t.expectEqual(.pending, pledged.prefixSnapshot().phase);
    try expectPledgeRefusal(&pledged, excess, .@"continue");

    // An early end must also be refused while the header is pending output.
    try t.expectEqual(.need_output, (try pledged.step("", &.{})).status);
    try expectPledgeRefusal(&pledged, plain[0 .. plain.len - 1], .end);

    const split = block_size + 7;
    try driveIncremental(&pledged, plain[0..split], .@"continue", &actual);
    try expectPledgeRefusal(&pledged, excess[split..], .@"continue");
    try driveIncremental(&pledged, plain[split..], .end, &actual);
    try driveIncremental(&unpledged, plain[0..split], .@"continue", &reference);
    try driveIncremental(&unpledged, plain[split..], .end, &reference);
    try expectFrame(Z, actual.items, reference.items, plain, .standard, Z.native_dictionary_window_len);
    const first_block = try Z.inspectNativeFrameFirstBlock(actual.items);
    try t.expectEqual(block_size, first_block.payload_len);
    try t.expect(!first_block.last);
    try t.expectEqual(.none, pledged.prefixSnapshot().phase);
    if (parallel) {
        try t.expectEqual(@as(usize, if (target_supports_parallel) 2 else 0), pledged.snapshot().parallel.profile.workers_started);
    }

    try t.expectError(error.InvalidBlockPlan, pledged.nextFrame(requires_pledge));
    var next_frame = frame;
    next_frame.format = .magicless;
    next_frame.window_log = 10;
    const next_options = streamOptions(Z, parallel, next_frame);
    try pledged.nextFrameExactSize(next_options, second_plain.len);
    try unpledged.nextFrame(next_options);
    if (parallel) {
        try t.expectEqual(unpledged.snapshot().parallel.profile.effective_job_size, pledged.snapshot().parallel.profile.effective_job_size);
    }
    actual.clearRetainingCapacity();
    reference.clearRetainingCapacity();
    try expectPledgeRefusal(&pledged, "", .end);
    try driveIncremental(&pledged, second_plain, .end, &actual);
    try driveIncremental(&unpledged, second_plain, .end, &reference);
    try expectFrame(Z, actual.items, reference.items, second_plain, .magicless, 1024);
    const snapshot = pledged.snapshot();
    try t.expectEqual(@as(core.StreamCount, 2), snapshot.frame_count);
    try t.expectEqual(@as(core.StreamCount, plain.len + second_plain.len), snapshot.input_read);
    try t.expectEqual(@as(core.StreamCount, second_plain.len), snapshot.frame_input);
}

fn expectPledgeRefusal(encoder: anytype, input: []const u8, directive: Directive) !void {
    const sentinel: [23]u8 = @splat(0xa5);
    var output = sentinel;
    const before = encoder.snapshot();
    const before_prefix = encoder.prefixSnapshot();
    if (comptime @hasDecl(@TypeOf(encoder.*), "stepWithDirectiveDetailed")) {
        switch (encoder.stepWithDirectiveDetailed(input, &output, directive)) {
            .result => return error.TestUnexpectedResult,
            .failure => |failure| {
                try t.expectEqual(error.SizeMismatch, failure.err);
                try t.expectEqual(core.Progress{}, failure.progress);
            },
        }
    } else {
        try t.expectError(error.SizeMismatch, encoder.stepWithDirective(input, &output, directive));
        try t.expectEqual(@as(?core.Progress, .{}), encoder.failedProgress());
    }
    const after = encoder.snapshot();
    try t.expectEqual(before.input_read, after.input_read);
    try t.expectEqual(before.output_written, after.output_written);
    try t.expectEqual(before.finishing, after.finishing);
    try t.expectEqual(before_prefix, encoder.prefixSnapshot());
    try t.expectEqualSlices(u8, &sentinel, &output);
}

fn driveIncremental(encoder: anytype, input: []const u8, directive: Directive, wire: *std.ArrayList(u8)) !void {
    var consumed: usize = 0;
    const target: core.StepResult.Status = if (directive == .end) .done else .need_input;
    for (0..256) |_| {
        var output: [37]u8 = undefined;
        const step = try encoder.stepWithDirective(input[consumed..], &output, directive);
        consumed += step.progress.input_read;
        try wire.appendSlice(a, output[0..step.progress.output_written]);
        if (step.status == target) {
            try t.expectEqual(input.len, consumed);
            return;
        }
        try t.expectEqual(.need_output, step.status);
    }
    return error.TestUnexpectedResult;
}

fn source(comptime Z: type) !void {
    const frame: Z.NativeFrameOptions = .{
        .include_content_size = false,
        .content_checksum = true,
        .selection = .raw_or_rle,
        .block_size_max = block_size,
    };
    var header_options = frame;
    header_options.include_content_size = true;
    var scratch: [61]u8 = undefined;
    var reference_scratch: [61]u8 = undefined;
    try t.expectError(error.InvalidBlockPlan, Z.SourceEncoder.init(a, .{ .encode = header_options }, &scratch));
    var pledged = try Z.SourceEncoder.init(a, .{ .encode = frame, .expected_input_len = plain.len }, &scratch);
    defer pledged.deinit();
    var unpledged = try Z.SourceEncoder.init(a, .{ .encode = frame }, &reference_scratch);
    defer unpledged.deinit();

    var input: byte_source.SliceSource = .{ .bytes = excess };
    var unreadable = input.source();
    unreadable.read_at = rejectRead;
    var actual = byte_sink.BufferSink.init(a);
    defer actual.deinit();
    var reference = byte_sink.BufferSink.init(a);
    defer reference.deinit();

    const initial = pledged.snapshot();
    try t.expectError(error.SizeMismatch, pledged.writeSource(unreadable, .{}, actual.sink()));
    try t.expectEqualDeep(initial, pledged.snapshot());
    try t.expectEqual(@as(usize, 0), actual.bytes.items.len);

    const split = block_size + 7;
    try pledged.writeSource(input.source(), .{ .len = split }, actual.sink());
    const partial = pledged.snapshot();
    try t.expectError(error.SizeMismatch, pledged.finish(actual.sink()));
    try t.expectError(error.SizeMismatch, pledged.writeSource(unreadable, .{ .offset = split }, actual.sink()));
    try t.expectEqualDeep(partial, pledged.snapshot());
    try t.expectEqual(partial.output_written, @as(u64, actual.bytes.items.len));
    try pledged.writeSource(input.source(), .{ .offset = split, .len = plain.len - split }, actual.sink());
    const result = try pledged.finish(actual.sink());
    try t.expectEqual(@as(u64, plain.len), result.input_read);

    try unpledged.writeSource(input.source(), .{ .len = plain.len }, reference.sink());
    _ = try unpledged.finish(reference.sink());
    try expectFrame(Z, actual.bytes.items, reference.bytes.items, plain, .standard, Z.native_dictionary_window_len);
    const boundary = actual.bytes.items.len;

    try t.expectError(error.InvalidBlockPlan, pledged.nextFrame(header_options, null, null));
    try pledged.nextFrame(frame, 0, null);
    try unpledged.nextFrame(frame, null, null);
    try t.expectError(error.SizeMismatch, pledged.writeSource(unreadable, .{ .len = 1 }, actual.sink()));
    const final = try pledged.finish(actual.sink());
    _ = try unpledged.finish(reference.sink());
    try t.expectEqual(result.input_read, final.input_read);
    try t.expectEqual(@as(u64, 2), final.frame_count);
    try expectFrame(Z, actual.bytes.items[boundary..], reference.bytes.items[boundary..], "", .standard, Z.native_dictionary_window_len);
}

fn rejectRead(_: *anyopaque, _: u64, _: []u8) error{SourceReadFailed}!usize {
    return error.SourceReadFailed;
}

fn expectFrame(comptime Z: type, actual: []const u8, reference: []const u8, expected: []const u8, format: Z.FrameFormat, window_size: u64) !void {
    try t.expectEqualSlices(u8, reference, actual);
    const header = try Z.inspectNativeFrameHeaderWithFormat(actual, format);
    try t.expectEqual(@as(?u64, null), header.content_size);
    try t.expectEqual(window_size, header.window_size);
    try t.expect(header.has_checksum);
    const decoded = try Z.decodeFrameAllocWithOptions(a, actual, .{ .format = format });
    defer a.free(decoded);
    try t.expectEqualSlices(u8, expected, decoded);
}
