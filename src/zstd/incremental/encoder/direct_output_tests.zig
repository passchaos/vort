const std = @import("std");
const core = @import("../../../core.zig");
const budget = @import("../../encode/total_budget.zig");
const t = std.testing;
const a = t.allocator;
const guard: u8 = 0xa5;

pub fn contracts(comptime Z: type) !void {
    try rawAndRleTransactions(Z);
    try stableWithoutAllocations(Z);
    try compressedWire(Z);
    try dictionaryAndEmptyWire(Z);
    try pendingAndAliasedOutput(Z);
    try scratchFailure(Z);
    try producerAcrossRetry(Z);
}

fn rawAndRleTransactions(comptime Z: type) !void {
    const raw = "0123456789abcdef";
    const run = "R" ** raw.len;
    const tail = "tail";
    const plain = raw ++ run ++ tail;
    const options: Z.NativeFrameOptions = .{ .selection = .raw_or_rle, .block_size_max = raw.len, .content_checksum = true };
    var reference: [plain.len + 32]u8 = undefined;
    const wire = try bufferedWire(Z, options, plain, &reference, null);
    const header = try Z.inspectNativeFrameHeader(wire);
    const first = try Z.inspectNativeFrameBlockAt(wire, header.payload_offset);
    const second = try Z.inspectNativeFrameBlockAt(wire, first.next_header_offset);
    const final = try Z.inspectNativeFrameBlockAt(wire, second.next_header_offset);
    try t.expect(header.has_checksum);
    try t.expect(!first.last and !second.last and final.last);
    try t.expectEqual(Z.NativeBlockType.raw, first.block_type);
    try t.expectEqual(Z.NativeBlockType.rle, second.block_type);
    try t.expectEqual(Z.NativeBlockType.raw, final.block_type);
    try t.expectEqual(@as(usize, 4), wire.len - final.next_header_offset);

    var encoder = try Z.NativeIncrementalFrameEncoder.initExactSize(a, options, plain.len);
    defer encoder.deinit();
    var short_header: [32]u8 = @splat(guard);
    const header_room = header.payload_offset - 1;
    const fresh = encoder.snapshot();
    try expectFailure(error.OutputTooSmall, .{}, encoder.stepDirectDetailed(plain, short_header[1..][0..header_room], .end));
    try expectGuards(&short_header, header_room);
    try t.expectEqualDeep(fresh, encoder.snapshot());
    try t.expect(!encoder.header_written);

    var initial: [reference.len + 2]u8 = @splat(guard);
    const first_end = first.next_header_offset;
    const accepted = raw.len + run.len;
    try expectFailure(error.OutputTooSmall, .{ .input_read = accepted, .output_written = first_end }, encoder.stepDirectDetailed(plain, initial[1..][0..first_end], .end));
    try expectGuards(&initial, first_end);
    try t.expectEqualSlices(u8, wire[0..first_end], initial[1..][0..first_end]);
    try t.expectEqual(run.len, encoder.snapshot().buffered_input);
    try t.expectEqual(@as(core.StreamCount, first_end), encoder.snapshot().frame_output);
    try expectNoPending(&encoder);

    var middle: [reference.len + 2]u8 = @splat(guard);
    const final_start = second.next_header_offset;
    const middle_room = wire.len - first_end - 1;
    try expectFailure(error.OutputTooSmall, .{ .input_read = tail.len, .output_written = final_start - first_end }, encoder.stepDirectDetailed(plain[accepted..], middle[1..][0..middle_room], .end));
    try expectGuards(&middle, middle_room);
    try t.expectEqualSlices(u8, wire[first_end..final_start], middle[1..][0 .. final_start - first_end]);
    try t.expectEqual(tail.len, encoder.snapshot().buffered_input);
    try t.expectEqual(@as(core.StreamCount, final_start), encoder.snapshot().output_written);
    try t.expectEqual(@as(core.StreamCount, 0), encoder.snapshot().frame_count);
    try t.expect(!encoder.final_written);
    try expectNoPending(&encoder);

    var ending: [32]u8 = @splat(guard);
    const final_len = wire.len - final_start;
    encoder.stream_output = std.math.maxInt(core.StreamCount) - core.stream_count.fromLocal(final_len) + 1;
    const before_overflow = encoder.snapshot();
    try expectFailure(error.IntegerOverflow, .{}, encoder.stepDirectDetailed("", ending[1..][0..final_len], .end));
    try t.expectEqualDeep(before_overflow, encoder.snapshot());
    try expectGuards(&ending, final_len);
    encoder.stream_output = final_start;
    @memset(&ending, guard);

    const result = try encoder.stepDirect("", ending[1..][0..final_len], .end);
    try expectStep(.done, .{ .output_written = final_len }, result);
    try expectGuards(&ending, final_len);
    try t.expectEqualSlices(u8, wire[final_start..], ending[1..][0..final_len]);
    try t.expectEqualSlices(u8, wire[0..first_end], initial[1..][0..first_end]);
    try t.expectEqualSlices(u8, wire[first_end..final_start], middle[1..][0 .. final_start - first_end]);
    try t.expectEqual(@as(core.StreamCount, wire.len), encoder.snapshot().frame_output);
    try t.expectEqual(@as(core.StreamCount, 1), encoder.snapshot().frame_count);
    try expectNoPending(&encoder);
    try expectDecoded(Z, wire, plain, null);
}

fn stableWithoutAllocations(comptime Z: type) !void {
    const first = "s" ** 16;
    const tail = "borrowed tail";
    const plain = first ++ tail;
    const options: Z.NativeFrameOptions = .{ .selection = .raw_or_rle, .content_checksum = true };
    const Encoder = Z.NativeIncrementalFrameEncoder;
    var buffered = try Encoder.initExactSize(a, options, plain.len);
    defer buffered.deinit();
    var reference: [plain.len + 32]u8 = undefined;
    const flush = try buffered.stepWithDirective(first, &reference, .flush);
    try t.expectEqual(.need_input, flush.status);
    const flush_end = flush.progress.output_written;
    const finish = try buffered.stepWithDirective(tail, reference[flush_end..], .end);
    try t.expectEqual(.done, finish.status);
    const wire = reference[0 .. flush_end + finish.progress.output_written];
    const header_len = (try Z.inspectNativeFrameHeader(wire)).payload_offset;

    var failing = t.FailingAllocator.init(a, .{ .fail_index = 0, .resize_fail_index = 0 });
    var encoder = try Encoder.initExactSize(failing.allocator(), options, plain.len);
    defer encoder.deinit();
    var storage: [plain.len + 9]u8 = @splat(guard);
    @memcpy(storage[0..plain.len], plain);
    try encoder.bindStableInput(&storage);

    var output: [reference.len + 2]u8 = @splat(guard);
    const partial = try encoder.stepStableInputDirect(3, output[1..][0..header_len], .@"continue");
    try expectStep(.need_input, .{ .input_read = 3, .output_written = header_len }, partial);
    try expectGuards(&output, header_len);
    try t.expectEqualSlices(u8, wire[0..header_len], output[1..][0..header_len]);

    const active = encoder.snapshot();
    try expectFailure(error.InvalidBlockPlan, .{}, encoder.stepStableInputDirectDetailed(first.len, storage[plain.len..], .flush));
    try t.expectEqualDeep(active, encoder.snapshot());
    try t.expect(std.mem.allEqual(u8, storage[plain.len..], guard));

    var short: [8]u8 = @splat(guard);
    const flush_len = flush_end - header_len;
    try expectFailure(error.OutputTooSmall, .{ .input_read = first.len - 3 }, encoder.stepStableInputDirectDetailed(first.len, short[1..][0 .. flush_len - 1], .flush));
    try expectGuards(&short, flush_len - 1);
    try t.expectEqual(first.len, encoder.snapshot().buffered_input);
    const flushed = try encoder.stepStableInputDirect(first.len, output[1 + header_len ..][0..flush_len], .flush);
    try expectStep(.need_input, .{ .output_written = flush_len }, flushed);
    try t.expectEqual(@as(usize, 0), encoder.snapshot().buffered_input);
    const ended = try encoder.stepStableInputDirect(plain.len, output[1 + flush_end ..][0..finish.progress.output_written], .end);
    try expectStep(.done, .{ .input_read = tail.len, .output_written = finish.progress.output_written }, ended);
    try expectGuards(&output, wire.len);
    try t.expectEqualSlices(u8, wire, output[1..][0..wire.len]);
    try t.expectEqualSlices(u8, plain, storage[0..plain.len]);
    try expectDecoded(Z, output[1..][0..wire.len], plain, null);
    try expectNoPending(&encoder);
    try t.expectEqual(@as(usize, 0), encoder.block.capacity);
    try t.expectEqual(@as(usize, 0), encoder.history.bytes.capacity);
    try t.expectEqual(@as(usize, 0), failing.allocated_bytes);
    try t.expect(!failing.has_induced_failure);
}

const compressible = "fruit=apple,year=2026; fruit=pear,year=2025\n" ** 9;

fn compressedWire(comptime Z: type) !void {
    const plain = compressible ++ compressible ++ "short duplicate " ** 4;
    for ([_]Z.NativeFrameOptions{
        .{ .selection = .fast_compressed, .block_size_max = compressible.len },
        .{ .strategy = .greedy, .window_log = 11, .block_size_max = compressible.len },
        .{ .strategy = .btopt, .window_log = 11, .block_size_max = compressible.len, .hq = .{ .search_depth = 8, .nice_len = 32 } },
    }) |options| {
        var reference: [plain.len + 32]u8 = undefined;
        const wire = try bufferedWire(Z, options, plain, &reference, null);
        const first = try Z.inspectNativeFrameFirstBlock(wire);
        try t.expectEqual(Z.NativeBlockType.compressed, first.block_type);
        try t.expect(!first.last);

        var output: [reference.len + 2]u8 = @splat(guard);
        try expectExactFit(Z, options, plain, wire, &output, null);
        @memset(&output, guard);

        var encoder = try Z.NativeIncrementalFrameEncoder.initExactSize(a, options, plain.len);
        defer encoder.deinit();
        var short: [reference.len + 2]u8 = @splat(guard);
        const room = first.next_header_offset - 1;
        const header_len = first.header_offset;
        try expectFailure(error.OutputTooSmall, .{ .input_read = compressible.len, .output_written = header_len }, encoder.stepDirectDetailed(plain, short[1..][0..room], .end));
        try expectGuards(&short, room);
        try t.expectEqualSlices(u8, wire[0..header_len], short[1..][0..header_len]);
        try t.expectEqual(compressible.len, encoder.snapshot().buffered_input);
        try t.expectEqual(@as(core.StreamCount, 0), encoder.history.absolute_end);
        @memcpy(output[1..][0..header_len], short[1..][0..header_len]);
        const retry = try encoder.stepDirect(plain[compressible.len..], output[1 + header_len ..][0 .. wire.len - header_len], .end);
        try expectStep(.done, .{ .input_read = plain.len - compressible.len, .output_written = wire.len - header_len }, retry);
        try expectGuards(&output, wire.len);
        try t.expectEqualSlices(u8, wire, output[1..][0..wire.len]);
        try expectNoPending(&encoder);
        try expectDecoded(Z, output[1..][0..wire.len], plain, null);
    }
}

fn dictionaryAndEmptyWire(comptime Z: type) !void {
    const dictionary = Z.NativeDictionary.initRawContent("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789" ** 6);
    const plain = "prefix: " ++ "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789" ++ "!";
    const options: Z.NativeFrameOptions = .{ .selection = .literal_only, .window_log = 10, .include_content_size = false };
    var reference: [plain.len + 32]u8 = undefined;
    var output: [reference.len + 2]u8 = @splat(guard);
    const wire = try bufferedWire(Z, options, plain, &reference, dictionary);
    const block = try Z.inspectNativeFrameFirstBlock(wire);
    try t.expectEqual(Z.NativeBlockType.compressed, block.block_type);
    try expectExactFit(Z, options, plain, wire, &output, dictionary);
    try t.expectError(error.InvalidMatch, Z.decodeFrameAlloc(a, output[1..][0..wire.len]));
    try expectDecoded(Z, output[1..][0..wire.len], plain, dictionary);

    @memset(&output, guard);
    const empty_options: Z.NativeFrameOptions = .{ .selection = .raw_or_rle, .content_checksum = false };
    const empty_wire = try bufferedWire(Z, empty_options, "", &reference, null);
    try expectExactFit(Z, empty_options, "", empty_wire, &output, null);
    try expectDecoded(Z, output[1..][0..empty_wire.len], "", null);
}

fn pendingAndAliasedOutput(comptime Z: type) !void {
    const plain = "disjoint data";
    const options: Z.NativeFrameOptions = .{ .selection = .raw_or_rle };
    var reference: [plain.len + 32]u8 = undefined;
    const wire = try bufferedWire(Z, options, plain, &reference, null);
    var encoder = try Z.NativeIncrementalFrameEncoder.initExactSize(a, options, plain.len);
    defer encoder.deinit();

    var source: [plain.len + 4]u8 = @splat(guard);
    @memcpy(source[0..plain.len], plain);
    const fresh = encoder.snapshot();
    try expectFailure(error.InvalidBlockPlan, .{}, encoder.stepDirectDetailed(source[0..plain.len], source[1..], .end));
    try t.expectEqualDeep(fresh, encoder.snapshot());
    try t.expectEqualSlices(u8, plain, source[0..plain.len]);
    try t.expect(std.mem.allEqual(u8, source[plain.len..], guard));

    const queued = try encoder.stepWithDirective("", &.{}, .@"continue");
    try expectStep(.need_output, .{}, queued);
    const before = encoder.snapshot();
    var output: [reference.len + 2]u8 = @splat(guard);
    try expectFailure(error.InvalidStreamState, .{}, encoder.stepDirectDetailed(plain, &output, .end));
    try t.expectEqualDeep(before, encoder.snapshot());
    try t.expect(std.mem.allEqual(u8, &output, guard));

    const header = try encoder.takeOutput(0);
    try t.expect(header.len != 0);
    @memcpy(output[1..][0..header.len], header);
    const result = try encoder.stepDirect(plain, output[1 + header.len ..][0 .. wire.len - header.len], .end);
    try expectStep(.done, .{ .input_read = plain.len, .output_written = wire.len - header.len }, result);
    try t.expectEqualSlices(u8, wire, output[1..][0..wire.len]);
    try expectGuards(&output, wire.len);
    try t.expectEqual(@as(usize, 0), encoder.pendingOutputLen());

    try encoder.beginSkippable(0, 1);
    const skippable = encoder.snapshot();
    @memset(&output, guard);
    try expectFailure(error.InvalidStreamState, .{}, encoder.stepDirectDetailed("", &output, .@"continue"));
    try t.expectEqualDeep(skippable, encoder.snapshot());
    try t.expect(std.mem.allEqual(u8, &output, guard));
    const skipped = try encoder.stepSkippable("x", &output);
    try expectStep(.done, .{ .input_read = 1, .output_written = 9 }, skipped);
}

fn scratchFailure(comptime Z: type) !void {
    const Encoder = Z.NativeIncrementalFrameEncoder;
    const options: Z.NativeFrameOptions = .{ .strategy = .greedy, .window_log = 10 };
    var reference: [compressible.len + 32]u8 = undefined;
    const wire = try bufferedWire(Z, options, compressible, &reference, null);
    const header_len = (try Z.inspectNativeFrameHeader(wire)).payload_offset;
    var failing = t.FailingAllocator.init(a, .{ .fail_index = 0 });

    for ([_]anyerror{ error.OutOfMemory, error.WorkingMemoryLimitExceeded }) |expected| {
        var capped = options;
        if (expected == error.WorkingMemoryLimitExceeded) capped.max_total_working_memory = budget.control_bytes;
        var encoder = try Encoder.initExactSize(if (expected == error.OutOfMemory) failing.allocator() else a, capped, compressible.len);
        defer encoder.deinit();
        try encoder.bindStableInput(compressible);
        var output: [reference.len + 2]u8 = @splat(guard);
        try expectFailure(expected, .{ .input_read = compressible.len, .output_written = header_len }, encoder.stepStableInputDirectDetailed(compressible.len, output[1..][0..wire.len], .end));
        try expectGuards(&output, wire.len);
        try t.expectEqualSlices(u8, wire[0..header_len], output[1..][0..header_len]);
        try t.expectEqual(compressible.len, encoder.snapshot().buffered_input);
        try expectNoPending(&encoder);

        failing.fail_index = std.math.maxInt(usize);
        encoder.options.max_total_working_memory = null;
        @memset(output[1 + header_len ..], guard);
        const resumed = try encoder.stepStableInputDirect(compressible.len, output[1 + header_len ..][0 .. wire.len - header_len], .end);
        try expectStep(.done, .{ .output_written = wire.len - header_len }, resumed);
        try t.expectEqualSlices(u8, wire, output[1..][0..wire.len]);
        try expectGuards(&output, wire.len);
    }
}

fn producerAcrossRetry(comptime Z: type) !void {
    const Probe = struct {
        calls: usize = 0,

        fn produce(context: ?*anyopaque, input: Z.SequenceProducerInput, output: []Z.ExternalSequence) ?usize {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            self.calls += 1;
            output[0] = .{ .literal_len = input.block.len };
            return 1;
        }
    };
    const plain = "x";
    const options: Z.NativeFrameOptions = .{ .content_checksum = true };
    var reference: [32]u8 = undefined;
    const wire = try bufferedWire(Z, options, plain, &reference, null);
    const header_len = (try Z.inspectNativeFrameHeader(wire)).payload_offset;
    var probe: Probe = .{};
    var encoder = try Z.NativeIncrementalFrameEncoder.initExactSize(a, options, plain.len);
    defer encoder.deinit();
    try encoder.setSequenceProducer(.{ .context = &probe, .produce = Probe.produce });

    var output: [34]u8 = @splat(guard);
    try expectFailure(error.OutputTooSmall, .{ .input_read = plain.len, .output_written = header_len }, encoder.stepDirectDetailed(plain, output[1..][0 .. wire.len - 1], .end));
    try t.expectEqual(@as(usize, 1), probe.calls);
    try expectGuards(&output, wire.len - 1);
    @memset(output[1 + header_len ..], guard);
    const result = try encoder.stepDirect("", output[1 + header_len ..][0 .. wire.len - header_len], .end);
    try expectStep(.done, .{ .output_written = wire.len - header_len }, result);
    try t.expectEqual(@as(usize, 1), probe.calls);
    try t.expectEqualSlices(u8, wire, output[1..][0..wire.len]);
    try expectGuards(&output, wire.len);
    try expectNoPending(&encoder);
}

fn bufferedWire(comptime Z: type, options: Z.NativeFrameOptions, plain: []const u8, output: []u8, dictionary: ?Z.NativeDictionary) ![]const u8 {
    var encoder = try initEncoder(Z, options, plain.len, dictionary);
    defer encoder.deinit();
    const result = try encoder.stepWithDirective(plain, output, .end);
    try t.expectEqual(.done, result.status);
    try t.expectEqual(plain.len, result.progress.input_read);
    return output[0..result.progress.output_written];
}

fn expectExactFit(comptime Z: type, options: Z.NativeFrameOptions, plain: []const u8, wire: []const u8, output: []u8, dictionary: ?Z.NativeDictionary) !void {
    var encoder = try initEncoder(Z, options, plain.len, dictionary);
    defer encoder.deinit();
    const result = try encoder.stepDirect(plain, output[1..][0..wire.len], .end);
    try expectStep(.done, .{ .input_read = plain.len, .output_written = wire.len }, result);
    try t.expectEqualSlices(u8, wire, output[1..][0..wire.len]);
    try expectGuards(output, wire.len);
    try expectNoPending(&encoder);
}

fn initEncoder(comptime Z: type, options: Z.NativeFrameOptions, len: usize, dictionary: ?Z.NativeDictionary) !Z.NativeIncrementalFrameEncoder {
    const Encoder = Z.NativeIncrementalFrameEncoder;
    return if (dictionary) |dict| Encoder.initExactSizeWithPresetDictionary(a, options, len, dict) else Encoder.initExactSize(a, options, len);
}

fn expectGuards(storage: []const u8, offered: usize) !void {
    try t.expectEqual(guard, storage[0]);
    try t.expect(std.mem.allEqual(u8, storage[1 + offered ..], guard));
}

fn expectNoPending(encoder: anytype) !void {
    try t.expectEqual(@as(usize, 0), encoder.pendingOutputLen());
    try t.expectEqual(@as(usize, 0), encoder.pending.capacity);
}

fn expectFailure(expected: anyerror, progress: core.Progress, outcome: anytype) !void {
    switch (outcome) {
        .failure => |failure| {
            try t.expectEqual(expected, failure.err);
            try t.expectEqual(progress, failure.progress);
        },
        .result => return error.TestUnexpectedResult,
    }
}

fn expectStep(status: core.StepResult.Status, progress: core.Progress, result: core.StepResult) !void {
    try t.expectEqual(status, result.status);
    try t.expectEqual(progress, result.progress);
}

fn expectDecoded(comptime Z: type, wire: []const u8, plain: []const u8, dictionary: ?Z.NativeDictionary) !void {
    const decoded = try if (dictionary) |dict| Z.decodeFrameAllocWithDictionary(a, wire, dict) else Z.decodeFrameAlloc(a, wire);
    defer a.free(decoded);
    try t.expectEqualSlices(u8, plain, decoded);
}
