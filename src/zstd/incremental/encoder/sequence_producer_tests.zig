const std = @import("std");
const core = @import("../../../core.zig");
const allocator = std.testing.allocator;
const testing = std.testing;

pub fn contracts(comptime Z: type) !void {
    try historyAndFlush(Z);
    try presetDictionary(Z);
    try dictionaryAcrossBlockBoundary(Z);
    try blockSelection(Z);
    try invalidResponses(Z);
    try resets(Z);
    try allocationRetries(Z);
}

fn Script(comptime Z: type) type {
    return struct {
        const Self = @This();
        const Response = union(enum) {
            sequences: []const Z.ExternalSequence,
            refuse,
            excessive_count,
        };
        const Call = struct {
            block: []const u8,
            history: []const u8 = "",
            dictionary: []const u8 = "",
            frame_offset: core.StreamCount = 0,
            last: bool = true,
            response: Response,
        };

        calls: []const Call,
        seen: usize = 0,
        matched: bool = true,
        fault: ?*testing.FailingAllocator = null,
        profile: ?*const Z.EncodeMemoryProfile = null,
        peak_at_callback: usize = 0,

        fn producer(self: *Self, fallback: bool) Z.SequenceProducer {
            return .{ .context = self, .produce = produce, .fallback_on_failure = fallback };
        }

        fn produce(context: ?*anyopaque, input: Z.SequenceProducerInput, output: []Z.ExternalSequence) ?usize {
            const self: *Self = @ptrCast(@alignCast(context.?));
            const index = self.seen;
            self.seen += 1;
            if (index >= self.calls.len) {
                self.matched = false;
                return null;
            }
            const call = self.calls[index];
            self.matched = self.matched and
                std.mem.eql(u8, call.block, input.block) and
                std.mem.eql(u8, call.history, input.history) and
                std.mem.eql(u8, call.dictionary, input.dictionary) and
                call.frame_offset == input.frame_offset and call.last == input.last and input.window_size == 1024;
            if (self.profile) |profile| self.peak_at_callback = profile.peak_requested_bytes;
            if (self.fault) |fault| {
                fault.fail_index = fault.alloc_index;
                fault.resize_fail_index = fault.resize_index;
            }
            return switch (call.response) {
                .refuse => null,
                .excessive_count => output.len + 1,
                .sequences => |records| copy: {
                    if (records.len > output.len) {
                        self.matched = false;
                        break :copy null;
                    }
                    @memcpy(output[0..records.len], records);
                    break :copy records.len;
                },
            };
        }

        fn expectCalls(self: Self, count: usize) !void {
            try testing.expectEqual(count, self.seen);
            try testing.expect(self.matched);
        }
    };
}

fn options(comptime Z: type) Z.NativeFrameOptions {
    return .{ .include_content_size = false, .window_log = 10, .block_size_max = 1024 };
}

fn historyAndFlush(comptime Z: type) !void {
    const S = Script(Z);
    const first = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ!@";
    const second = first ++ "/";
    const calls = [_]S.Call{
        .{ .block = first, .last = false, .response = .{ .sequences = &.{.{ .literal_len = first.len }} } },
        .{
            .block = second,
            .history = first,
            .frame_offset = first.len,
            .response = .{ .sequences = &.{
                .{ .match_len = first.len, .offset = first.len },
                .{ .literal_len = 1 },
            } },
        },
    };
    var script: S = .{ .calls = &calls };
    var encoder = try Z.NativeIncrementalFrameEncoder.init(allocator, options(Z));
    defer encoder.deinit();
    try encoder.setSequenceProducer(script.producer(false));

    var frame: std.ArrayList(u8) = .empty;
    defer frame.deinit(allocator);
    try feed(&encoder, first, &frame);
    try script.expectCalls(0);
    try drain(&encoder, .flush, .need_input, &frame);
    try script.expectCalls(1);
    try drain(&encoder, .flush, .need_input, &frame);
    try script.expectCalls(1);
    try feed(&encoder, second, &frame);
    encoder.finish();
    try drain(&encoder, null, .done, &frame);
    try script.expectCalls(2);

    const nonfinal = try Z.inspectNativeFrameFirstBlock(frame.items);
    try testing.expect(!nonfinal.last);
    const final = try Z.inspectNativeFrameBlockAt(frame.items, nonfinal.next_header_offset);
    try testing.expect(final.last);
    try testing.expectEqual(Z.NativeBlockType.compressed, final.block_type);
    const modes = try Z.inspectNativeFrameBlockSequenceModes(frame.items, final);
    try testing.expectEqual(@as(usize, 1), modes.sequence_count);
    try expectDecoded(Z, frame.items, first ++ second, null);
}

fn presetDictionary(comptime Z: type) !void {
    const S = Script(Z);
    const bytes = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
    const payload = ">" ++ bytes ++ "<";
    const dictionary = Z.NativeDictionary.initRawContent(bytes);
    const calls = [_]S.Call{.{
        .block = payload,
        .dictionary = bytes,
        .response = .{ .sequences = &.{
            .{ .literal_len = 1, .match_len = bytes.len, .offset = bytes.len + 1 },
            .{ .literal_len = 1 },
        } },
    }};
    var script: S = .{ .calls = &calls };
    var encoder = try Z.NativeIncrementalFrameEncoder.initWithPresetDictionary(allocator, options(Z), dictionary);
    defer encoder.deinit();
    try encoder.setSequenceProducer(script.producer(false));
    var frame: std.ArrayList(u8) = .empty;
    defer frame.deinit(allocator);
    try feed(&encoder, payload, &frame);
    try drain(&encoder, .end, .done, &frame);
    try script.expectCalls(1);
    const block = try Z.inspectNativeFrameFirstBlock(frame.items);
    try testing.expect(block.last);
    try testing.expectEqual(Z.NativeBlockType.compressed, block.block_type);
    const modes = try Z.inspectNativeFrameBlockSequenceModesWithDictionary(frame.items, block, dictionary);
    try testing.expectEqual(@as(usize, 1), modes.sequence_count);
    try testing.expectError(error.InvalidMatch, Z.decodeFrameAlloc(allocator, frame.items));
    try expectDecoded(Z, frame.items, payload, dictionary);
}

fn dictionaryAcrossBlockBoundary(comptime Z: type) !void {
    const S = Script(Z);
    const bytes = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!?";
    const first = "RETAINED!" ** 8;
    const second = bytes ++ first ++ bytes;
    const dictionary = Z.NativeDictionary.initRawContent(bytes);
    const calls = [_]S.Call{
        .{ .block = first, .dictionary = bytes, .last = false, .response = .{ .sequences = &.{.{ .literal_len = first.len }} } },
        .{
            .block = second,
            .history = first,
            .dictionary = bytes,
            .frame_offset = first.len,
            .response = .{ .sequences = &.{.{ .match_len = second.len, .offset = bytes.len + first.len }} },
        },
    };
    var script: S = .{ .calls = &calls };
    var encoder = try Z.NativeIncrementalFrameEncoder.initWithPresetDictionary(allocator, options(Z), dictionary);
    defer encoder.deinit();
    try encoder.setSequenceProducer(script.producer(false));
    var frame: std.ArrayList(u8) = .empty;
    defer frame.deinit(allocator);
    try feed(&encoder, first, &frame);
    try drain(&encoder, .flush, .need_input, &frame);
    try feed(&encoder, second, &frame);
    try drain(&encoder, .end, .done, &frame);
    try script.expectCalls(2);
    const initial = try Z.inspectNativeFrameFirstBlock(frame.items);
    const final = try Z.inspectNativeFrameBlockAt(frame.items, initial.next_header_offset);
    const modes = try Z.inspectNativeFrameBlockSequenceModesWithDictionary(frame.items, final, dictionary);
    try testing.expectEqual(@as(usize, 1), modes.sequence_count);
    try expectDecoded(Z, frame.items, first ++ second, dictionary);
}

fn blockSelection(comptime Z: type) !void {
    const S = Script(Z);
    const run = "a" ** 32;
    const calls = [_]S.Call{
        .{ .block = "x", .response = .{ .sequences = &.{.{ .literal_len = 1 }} } },
        .{ .block = run, .response = .{ .sequences = &.{.{ .literal_len = 1, .match_len = run.len - 1, .offset = 1 }} } },
    };
    var script: S = .{ .calls = &calls };
    var encoder = try Z.NativeIncrementalFrameEncoder.init(allocator, options(Z));
    defer encoder.deinit();
    try encoder.setSequenceProducer(script.producer(false));
    var frame: std.ArrayList(u8) = .empty;
    defer frame.deinit(allocator);
    for (calls, [_]Z.NativeBlockType{ .raw, .rle }) |call, kind| {
        frame.clearRetainingCapacity();
        try encodeTiny(&encoder, call.block, &frame);
        try testing.expectEqual(kind, (try Z.inspectNativeFrameFirstBlock(frame.items)).block_type);
        try expectDecoded(Z, frame.items, call.block, null);
        try encoder.nextFrame(options(Z));
    }
    try script.expectCalls(calls.len);
}

fn invalidResponses(comptime Z: type) !void {
    const S = Script(Z);
    const payload = "abcdefghabcdx";
    const cases = [_]struct { response: S.Response, expected: anyerror, fallback: bool = false }{
        .{ .response = .refuse, .expected = error.InvalidBlockPlan },
        .{ .response = .excessive_count, .expected = error.InvalidBlockPlan },
        .{ .response = .{ .sequences = &.{} }, .expected = error.InvalidBlockPlan },
        .{ .response = .{ .sequences = &.{.{ .literal_len = payload.len - 1 }} }, .expected = error.InvalidBlockPlan },
        .{ .response = .{ .sequences = &.{.{ .literal_len = payload.len + 1 }} }, .expected = error.InvalidBlockPlan },
        .{ .response = .{ .sequences = &.{ .{ .literal_len = 8 }, .{ .match_len = 5, .offset = 8 } } }, .expected = error.InvalidBlockPlan },
        .{ .response = .{ .sequences = &.{ .{ .literal_len = 8, .match_len = 2, .offset = 8 }, .{ .literal_len = 3 } } }, .expected = error.InvalidMatch },
        .{ .response = .{ .sequences = &.{.{ .literal_len = 8, .match_len = 5 }} }, .expected = error.InvalidMatch },
        .{ .response = .{ .sequences = &.{.{ .literal_len = 8, .match_len = 5, .offset = 9 }} }, .expected = error.InvalidMatch },
        .{ .response = .{ .sequences = &.{.{ .literal_len = 8, .match_len = 5, .offset = 8 }} }, .expected = error.InvalidMatch, .fallback = true },
    };
    for (cases) |case| {
        var script: S = .{ .calls = &.{.{ .block = payload, .response = case.response }} };
        var encoder = try Z.NativeIncrementalFrameEncoder.init(allocator, options(Z));
        defer encoder.deinit();
        try encoder.setSequenceProducer(script.producer(case.fallback));
        var output: [32]u8 = undefined;
        const failed = try expectFailure(encoder.stepWithDirectiveDetailed(payload, &output, .end), case.expected);
        try testing.expectEqual(payload.len, failed.input_read);
        try testing.expectEqual((try Z.inspectNativeFrameHeader(output[0..failed.output_written])).payload_offset, failed.output_written);
        try script.expectCalls(1);
    }

    var fallback: S = .{ .calls = &.{.{ .block = payload, .response = .refuse }} };
    var frame: std.ArrayList(u8) = .empty;
    defer frame.deinit(allocator);
    var builtin: std.ArrayList(u8) = .empty;
    defer builtin.deinit(allocator);
    var encoder = try Z.NativeIncrementalFrameEncoder.init(allocator, options(Z));
    defer encoder.deinit();
    try encoder.setSequenceProducer(fallback.producer(true));
    try encodeTiny(&encoder, payload, &frame);
    try fallback.expectCalls(1);
    try encoder.setSequenceProducer(null);
    try encoder.nextFrame(options(Z));
    try encodeTiny(&encoder, payload, &builtin);
    try testing.expectEqualSlices(u8, builtin.items, frame.items);
    try expectDecoded(Z, frame.items, payload, null);
}

fn resets(comptime Z: type) !void {
    const S = Script(Z);
    const payload = "reset producer context";
    const ok: S.Call = .{ .block = payload, .response = .{ .sequences = &.{.{ .literal_len = payload.len }} } };
    const calls = [_]S.Call{ .{ .block = payload, .response = .refuse }, ok, ok, ok };
    var script: S = .{ .calls = &calls };
    var raw_options = options(Z);
    raw_options.selection = .raw_or_rle;
    var raw = try Z.NativeIncrementalFrameEncoder.init(allocator, raw_options);
    defer raw.deinit();
    try testing.expectError(error.InvalidBlockPlan, raw.setSequenceProducer(script.producer(false)));

    var encoder = try Z.NativeIncrementalFrameEncoder.init(allocator, options(Z));
    defer encoder.deinit();
    try encoder.setSequenceProducer(script.producer(false));
    var output: [32]u8 = undefined;
    _ = try expectFailure(encoder.stepWithDirectiveDetailed(payload, &output, .end), error.InvalidBlockPlan);
    try script.expectCalls(1);
    encoder.resetSession();

    var frame: std.ArrayList(u8) = .empty;
    defer frame.deinit(allocator);
    try feed(&encoder, payload, &frame);
    try testing.expectError(error.InvalidStreamState, encoder.setSequenceProducer(null));
    try testing.expectError(error.InvalidStreamState, encoder.resetParameters());
    try drain(&encoder, .end, .done, &frame);
    try script.expectCalls(2);
    try expectDecoded(Z, frame.items, payload, null);

    const drained = encoder.snapshot();
    try testing.expectError(error.InvalidBlockPlan, encoder.nextFrame(raw_options));
    try testing.expectEqualDeep(drained, encoder.snapshot());
    try encoder.nextFrame(options(Z));
    frame.clearRetainingCapacity();
    try encodeTiny(&encoder, payload, &frame);
    try script.expectCalls(3);
    try expectDecoded(Z, frame.items, payload, null);

    try encoder.nextFrame(options(Z));
    frame.clearRetainingCapacity();
    try drain(&encoder, .flush, .need_input, &frame);
    try drain(&encoder, .end, .done, &frame);
    try script.expectCalls(3);
    try expectDecoded(Z, frame.items, "", null);

    try encoder.resetParameters();
    try encoder.nextFrame(options(Z));
    frame.clearRetainingCapacity();
    try encodeTiny(&encoder, payload, &frame);
    try script.expectCalls(3);
    try expectDecoded(Z, frame.items, payload, null);

    try encoder.setSequenceProducer(script.producer(false));
    try encoder.nextFrame(options(Z));
    frame.clearRetainingCapacity();
    try encodeTiny(&encoder, payload, &frame);
    try script.expectCalls(4);
    encoder.resetAll();
    frame.clearRetainingCapacity();
    try encodeTiny(&encoder, payload, &frame);
    try script.expectCalls(4);
    try expectDecoded(Z, frame.items, payload, null);
}

fn allocationRetries(comptime Z: type) !void {
    const S = Script(Z);
    const half = 350;
    var payload: [2 * half + 3]u8 = undefined;
    var rng = std.Random.DefaultPrng.init(0x490b39fbea25a0df);
    rng.random().bytes(payload[0..half]);
    @memcpy(payload[half .. 2 * half], payload[0..half]);
    @memcpy(payload[2 * half ..], "end");
    const records = [_]Z.ExternalSequence{
        .{ .literal_len = half, .match_len = half, .offset = half },
        .{ .literal_len = 3 },
    };
    const final_call: S.Call = .{ .block = &payload, .response = .{ .sequences = &records } };
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(allocator);
    var profile: Z.EncodeMemoryProfile = .{};
    var baseline: S = .{ .calls = &.{final_call}, .profile = &profile };
    var tracked = options(Z);
    tracked.memory_profile = &profile;
    {
        var encoder = try Z.NativeIncrementalFrameEncoder.init(allocator, tracked);
        defer encoder.deinit();
        try encoder.setSequenceProducer(baseline.producer(false));
        var output: [32]u8 = undefined;
        const first = try encoder.stepWithDirectiveDetailed(&payload, &output, .end).unwrap();
        try testing.expectEqual(payload.len, first.progress.input_read);
        try expected.appendSlice(allocator, output[0..first.progress.output_written]);
        if (first.status != .done) try drain(&encoder, null, .done, &expected);
        try baseline.expectCalls(1);
        try testing.expect(profile.peak_requested_bytes > baseline.peak_at_callback);
    }

    // The cap admits everything through the callback. A later refusal must
    // preserve the progress of that call and the validated plan for retry.
    tracked.memory_profile = null;
    tracked.max_total_working_memory = baseline.peak_at_callback;
    {
        var quota: S = .{ .calls = &.{final_call} };
        var encoder = try Z.NativeIncrementalFrameEncoder.init(allocator, tracked);
        defer encoder.deinit();
        try encoder.setSequenceProducer(quota.producer(false));
        var output: [32]u8 = undefined;
        const progress = try expectFailure(encoder.stepWithDirectiveDetailed(&payload, &output, .end), error.WorkingMemoryLimitExceeded);
        try testing.expectEqual(payload.len, progress.input_read);
        try testing.expect(progress.output_written != 0);
        try testing.expectEqual(core.Progress{}, try expectFailure(encoder.stepDetailed("", &output), error.WorkingMemoryLimitExceeded));
        try quota.expectCalls(1);
    }

    const tail = "another block";
    var with_tail: [payload.len + tail.len]u8 = undefined;
    @memcpy(with_tail[0..payload.len], &payload);
    @memcpy(with_tail[payload.len..], tail);
    const tail_call: S.Call = .{
        .block = tail,
        .history = &payload,
        .frame_offset = payload.len,
        .response = .{ .sequences = &.{.{ .literal_len = tail.len }} },
    };
    const Retry = enum { finish, flush, full_block, discard_unaccepted_tail };
    for ([_]Retry{ .finish, .flush, .full_block, .discard_unaccepted_tail }) |mode| {
        var failing = testing.FailingAllocator.init(allocator, .{});
        var call = final_call;
        call.last = mode == .finish;
        const calls = [_]S.Call{ call, tail_call };
        const offered_tail = mode == .full_block or mode == .discard_unaccepted_tail;
        const offered: []const u8 = if (offered_tail) &with_tail else &payload;
        var script: S = .{ .calls = if (mode == .full_block) &calls else calls[0..1], .fault = &failing };
        var frame_options = options(Z);
        if (offered_tail) frame_options.block_size_max = payload.len;
        var encoder = try Z.NativeIncrementalFrameEncoder.init(failing.allocator(), frame_options);
        defer encoder.deinit();
        try encoder.setSequenceProducer(script.producer(false));
        var output: [32]u8 = undefined;
        const directive: Z.FrameEncodeDirective = if (mode == .flush) .flush else .end;
        const progress = try expectFailure(encoder.stepWithDirectiveDetailed(offered, &output, directive), error.OutOfMemory);
        try testing.expect(failing.has_induced_failure);
        try script.expectCalls(1);
        try testing.expectEqual(payload.len, progress.input_read);
        try testing.expect(progress.output_written != 0);
        var frame: std.ArrayList(u8) = .empty;
        defer frame.deinit(allocator);
        try frame.appendSlice(allocator, output[0..progress.output_written]);

        failing.fail_index = std.math.maxInt(usize);
        failing.resize_fail_index = std.math.maxInt(usize);
        script.fault = null;
        switch (mode) {
            .finish => {
                try drain(&encoder, null, .done, &frame);
                try testing.expectEqualSlices(u8, expected.items, frame.items);
            },
            .flush => {
                try drain(&encoder, null, .need_input, &frame);
                try drain(&encoder, .end, .done, &frame);
            },
            .full_block => {
                try feed(&encoder, offered[progress.input_read..], &frame);
                try drain(&encoder, .end, .done, &frame);
            },
            .discard_unaccepted_tail => {
                // The failed call already asked the producer for a non-final
                // block. Finishing only the accepted prefix must keep that
                // block non-final and add an empty terminal block.
                try drain(&encoder, .end, .done, &frame);
                const first = try Z.inspectNativeFrameFirstBlock(frame.items);
                try testing.expect(!first.last);
                const final = try Z.inspectNativeFrameBlockAt(frame.items, first.next_header_offset);
                try testing.expect(final.last);
                try testing.expectEqual(@as(usize, 0), final.payload_len);
            },
        }
        try script.expectCalls(if (mode == .full_block) 2 else 1);
        try expectDecoded(Z, frame.items, if (mode == .discard_unaccepted_tail) &payload else offered, null);
    }
}

fn expectFailure(outcome: anytype, expected: anyerror) !core.Progress {
    switch (outcome) {
        .failure => |failure| {
            try testing.expectEqual(expected, @as(anyerror, failure.err));
            return failure.progress;
        },
        .result => return error.ExpectedFailure,
    }
}

fn encodeTiny(encoder: anytype, payload: []const u8, frame: *std.ArrayList(u8)) !void {
    try feed(encoder, payload, frame);
    try drain(encoder, .end, .done, frame);
}

fn feed(encoder: anytype, payload: []const u8, frame: *std.ArrayList(u8)) !void {
    var cursor: usize = 0;
    var output: [2]u8 = undefined;
    while (cursor < payload.len) {
        const step = try encoder.step(payload[cursor..][0..1], &output);
        try testing.expect(step.status != .done);
        try testing.expect(step.progress.input_read != 0 or step.progress.output_written != 0);
        try frame.appendSlice(allocator, output[0..step.progress.output_written]);
        cursor += step.progress.input_read;
    }
}

fn drain(encoder: anytype, directive: ?@TypeOf(encoder.*).Directive, until: core.StepResult.Status, frame: *std.ArrayList(u8)) !void {
    var output: [2]u8 = undefined;
    while (true) {
        const step = try (if (directive) |requested|
            encoder.stepWithDirectiveDetailed("", &output, requested)
        else
            encoder.stepDetailed("", &output)).unwrap();
        try testing.expectEqual(@as(usize, 0), step.progress.input_read);
        try frame.appendSlice(allocator, output[0..step.progress.output_written]);
        if (step.status == until) break;
        try testing.expectEqual(core.StepResult.Status.need_output, step.status);
        try testing.expect(step.progress.output_written != 0);
    }
}

fn expectDecoded(comptime Z: type, frame: []const u8, plain: []const u8, dictionary: ?Z.NativeDictionary) !void {
    const decoded = if (dictionary) |dict|
        try Z.decodeFrameAllocWithDictionary(allocator, frame, dict)
    else
        try Z.decodeFrameAlloc(allocator, frame);
    defer allocator.free(decoded);
    try testing.expectEqualSlices(u8, plain, decoded);
}
