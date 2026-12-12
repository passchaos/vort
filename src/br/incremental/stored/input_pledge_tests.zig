const std = @import("std");
const core = @import("../../../core.zig");

const testing = std.testing;
const allocator = testing.allocator;
const canary = 0xa5;

pub fn contracts(comptime B: type) !void {
    inline for (.{
        B.IncrementalStoredStreamEncoder,
        B.IncrementalPlannedStreamEncoder,
        B.IncrementalStaticDictionaryStreamEncoder,
    }) |Encoder| {
        try recoveryAndWire(B, Encoder);
        try lifecycle(B, Encoder);
    }
    try staticDictionaryBatch(B);
}

fn feed(encoder: anytype, wire: *std.ArrayList(u8), input: []const u8, comptime metadata: bool) !void {
    var consumed: usize = 0;
    var output: [3]u8 = undefined;
    while (consumed != input.len) {
        const step = if (metadata)
            try encoder.stepMetadata(input[consumed..], &output)
        else
            try encoder.step(input[consumed..], &output);
        try testing.expect(step.progress.input_read != 0 or step.progress.output_written != 0);
        consumed += step.progress.input_read;
        try wire.appendSlice(allocator, output[0..step.progress.output_written]);
    }
}

fn drain(encoder: anytype, wire: *std.ArrayList(u8), status: core.StepResult.Status) !void {
    var output: [3]u8 = undefined;
    while (true) {
        const step = try encoder.step("", &output);
        try testing.expectEqual(@as(usize, 0), step.progress.input_read);
        try wire.appendSlice(allocator, output[0..step.progress.output_written]);
        if (step.status == status) return;
        try testing.expectEqual(.need_output, step.status);
        try testing.expect(step.progress.output_written != 0);
    }
}

fn expectStepFailure(encoder: anytype, input: []const u8, expected: anyerror) !void {
    const before = encoder.snapshot();
    const memory = encoder.memorySnapshot();
    const untouched: [16]u8 = @splat(canary);
    var output = untouched;
    switch (encoder.stepDetailed(input, &output)) {
        .result => return error.ExpectedStepFailure,
        .failure => |failure| {
            try testing.expectEqual(expected, failure.err);
            try testing.expectEqual(core.Progress{}, failure.progress);
        },
    }
    try testing.expectEqual(before, encoder.snapshot());
    try testing.expectEqual(memory, encoder.memorySnapshot());
    try testing.expectEqualSlices(u8, &untouched, &output);
}

fn expectFinishFailure(encoder: anytype, expected: anyerror) !void {
    const before = encoder.snapshot();
    try testing.expectError(expected, encoder.finish());
    try testing.expectEqual(before, encoder.snapshot());
}

fn recoveryAndWire(comptime B: type, comptime Encoder: type) !void {
    const prefix = "preceding plaintext";
    const head = "the first part";
    const tail = " and the rest";
    const configured = "prefix metadata";
    const streamed = "streamed metadata body";
    const queued = "queued metadata";
    const input_len = head.len + tail.len;

    var reference: std.ArrayList(u8) = .empty;
    defer reference.deinit(allocator);
    var prior = B.IncrementalStoredStreamEncoder.init(allocator);
    defer prior.deinit();
    try feed(&prior, &reference, prefix, false);
    prior.flush();
    try drain(&prior, &reference, .need_input);
    const prefix_wire_len = reference.items.len;

    var actual: std.ArrayList(u8) = .empty;
    defer actual.deinit(allocator);
    try actual.appendSlice(allocator, reference.items);
    for ([_]bool{ false, true }) |pledged| {
        const wire = if (pledged) &actual else &reference;
        var encoder = Encoder.initWithOptions(allocator, .{
            .stream_offset = prefix.len,
            .stream = .{ .metadata = configured },
            .block_len = 8,
            .max_input_len = input_len + 1,
            .expected_input_len = if (pledged) input_len else null,
        });
        defer encoder.deinit();
        const blocked = try encoder.step("", &.{});
        try testing.expectEqual(.need_output, blocked.status);
        try testing.expect(encoder.pendingOutputLen() != 0);
        if (pledged) {
            try expectStepFailure(&encoder, head ++ tail ++ "!", error.SizeMismatch);
            try expectStepFailure(&encoder, head ++ tail ++ "!!", error.OutputLimitExceeded);
        }

        try feed(&encoder, wire, head, false);
        if (pledged) {
            try expectStepFailure(&encoder, tail ++ "!", error.SizeMismatch);
            try expectFinishFailure(&encoder, error.SizeMismatch);
        }
        try encoder.beginMetadata(streamed.len);
        try feed(&encoder, wire, streamed, true);
        try testing.expectEqual(@as(Encoder.Counter, head.len), encoder.snapshot().stream_input);
        try feed(&encoder, wire, tail, false);
        try encoder.writeMetadata(queued);
        try encoder.finish();
        try drain(&encoder, wire, .done);
        try testing.expectEqual(@as(Encoder.Counter, input_len), encoder.snapshot().stream_input);
        try testing.expectEqual(@as(Encoder.Counter, wire.items.len - prefix_wire_len), encoder.snapshot().stream_output);
    }
    try testing.expectEqualSlices(u8, reference.items, actual.items);

    const plain = prefix ++ head ++ tail;
    var history: [plain.len]u8 = undefined;
    var decoded: [plain.len + 1]u8 = undefined;
    var metadata: [configured.len + streamed.len + queued.len]u8 = undefined;
    var lengths: [3]usize = undefined;
    var decoder = B.IncrementalCopyStreamDecoder.initWithOptions(&history, .{
        .metadata_output = &metadata,
        .metadata_block_lengths = &lengths,
    });
    const step = try decoder.step(actual.items, &decoded);
    try testing.expectEqual(.done, step.status);
    try testing.expectEqual(actual.items.len, step.progress.input_read);
    try testing.expectEqualSlices(u8, plain, decoded[0..step.progress.output_written]);
    const captured = decoder.snapshot();
    try testing.expectEqual(@as(Encoder.Counter, 3), captured.metadata_block_count);
    try testing.expectEqualSlices(u8, configured ++ streamed ++ queued, metadata[0..captured.metadata_written]);
    try testing.expectEqualSlices(usize, &.{ configured.len, streamed.len, queued.len }, lengths[0..captured.metadata_blocks_captured]);
}

fn lifecycle(comptime B: type, comptime Encoder: type) !void {
    const invalid = [_]Encoder.Options{
        .{ .max_input_len = 1, .expected_input_len = 2 },
        .{ .stream_offset = std.math.maxInt(Encoder.Counter), .expected_input_len = 1 },
    };
    const errors = [_]anyerror{ error.InvalidBlockPlan, error.IntegerOverflow };
    for (invalid, errors) |options, err| {
        var encoder = Encoder.initWithOptions(allocator, options);
        defer encoder.deinit();
        try expectStepFailure(&encoder, "", err);
        try expectFinishFailure(&encoder, err);
    }

    var encoder = Encoder.initWithOptions(allocator, .{ .expected_input_len = 0 });
    defer encoder.deinit();
    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(allocator);
    try expectStepFailure(&encoder, "x", error.SizeMismatch);
    try encoder.finish();
    try drain(&encoder, &wire, .done);
    const empty = try B.decodeStreamAllocExactSize(allocator, wire.items, 0);
    defer allocator.free(empty);
    try testing.expectEqual(@as(usize, 0), empty.len);

    const done = encoder.snapshot();
    for (invalid, errors) |options, err| {
        try testing.expectError(err, encoder.nextStream(options));
        try testing.expectEqual(done, encoder.snapshot());
    }
    try encoder.nextStream(.{ .max_input_len = 3, .expected_input_len = 3 });
    try feed(&encoder, &wire, "abc", false);
    try encoder.finish();
    try drain(&encoder, &wire, .done);

    const second_start = wire.items.len;
    try encoder.nextStream(.{ .max_input_len = 2, .expected_input_len = 2 });
    try testing.expectEqual(@as(Encoder.Counter, 3), encoder.snapshot().input_read);
    try testing.expectEqual(@as(Encoder.Counter, 0), encoder.snapshot().stream_input);
    try expectFinishFailure(&encoder, error.SizeMismatch);
    try feed(&encoder, &wire, "yz", false);
    try encoder.finish();
    try drain(&encoder, &wire, .done);
    try testing.expectEqual(@as(Encoder.Counter, 5), encoder.snapshot().input_read);
    try testing.expectEqual(@as(Encoder.Counter, 2), encoder.snapshot().stream_input);
    try testing.expectEqual(@as(Encoder.Counter, 3), encoder.snapshot().stream_count);

    var restarted: std.ArrayList(u8) = .empty;
    defer restarted.deinit(allocator);
    encoder.reset();
    try testing.expectEqual(@as(Encoder.Counter, 0), encoder.snapshot().input_read);
    try testing.expectEqual(@as(Encoder.Counter, 0), encoder.snapshot().stream_count);
    try feed(&encoder, &restarted, "y", false);
    try expectStepFailure(&encoder, "zz", error.OutputLimitExceeded);
    try expectFinishFailure(&encoder, error.SizeMismatch);
    try feed(&encoder, &restarted, "z", false);
    try encoder.finish();
    try drain(&encoder, &restarted, .done);
    try testing.expectEqualSlices(u8, wire.items[second_start..], restarted.items);
}

fn staticDictionaryBatch(comptime B: type) !void {
    const head = "The quick brown fox ";
    const tail = "jumps over the lazy dog.";
    const chunks: []const []const u8 = &.{ "", head, "", tail };
    const input_len = head.len + tail.len;
    var options: B.StaticDictionaryStreamOptions = .{ .stream = .{ .metadata = "batch metadata" } };
    var encoder = B.StaticDictionaryStreamEncoder.init(allocator);
    defer encoder.deinit();
    const reference = try encoder.encodeChunksWithOptionsAlloc(allocator, chunks, options);
    defer allocator.free(reference);
    options.expected_input_len = input_len;
    try testing.expectEqualSlices(u8, reference, try encoder.encodeChunksScratchWithOptions(chunks, options));
    const snapshot = encoder.incremental.snapshot();
    const capacity = encoder.retainedCapacity();

    var appended: std.ArrayList(u8) = .empty;
    defer appended.deinit(allocator);
    try appended.appendSlice(allocator, "keep these bytes");
    const untouched: [128]u8 = @splat(canary);
    var output = untouched;
    const rejections = [_]struct { expected: B.Counter, max: B.Counter, offset: B.Counter = 0, err: anyerror }{
        .{ .expected = input_len - 1, .max = input_len, .err = error.SizeMismatch },
        .{ .expected = input_len + 1, .max = input_len + 1, .err = error.SizeMismatch },
        .{ .expected = input_len - 1, .max = input_len - 1, .err = error.OutputLimitExceeded },
        .{ .expected = input_len, .max = input_len - 1, .err = error.InvalidBlockPlan },
        .{ .expected = input_len, .max = input_len, .offset = std.math.maxInt(B.Counter), .err = error.IntegerOverflow },
    };
    for (rejections) |rejection| {
        options.expected_input_len = rejection.expected;
        options.max_input_len = rejection.max;
        options.stream_offset = rejection.offset;
        try testing.expectError(rejection.err, encoder.encodeChunksScratchWithOptions(chunks, options));
        try testing.expectEqualSlices(u8, reference, encoder.output.items);
        try testing.expectEqual(snapshot, encoder.incremental.snapshot());
        try testing.expectEqual(capacity, encoder.retainedCapacity());
        try testing.expectError(rejection.err, B.encodePlannedStreamStaticDictionaryChunksWithOptionsAppend(allocator, &appended, chunks, options));
        try testing.expectEqualSlices(u8, "keep these bytes", appended.items);
        try testing.expectError(rejection.err, B.encodePlannedStreamStaticDictionaryChunksWithOptionsInto(chunks, &output, options));
        try testing.expectEqualSlices(u8, &untouched, &output);
    }
}
