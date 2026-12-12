const std = @import("std");
const t = std.testing;
const Source = @import("../../io/source.zig").Source;
const Sink = @import("../../io/sink.zig").Sink;
const Status = @import("../../core.zig").StepResult.Status;
const total_budget = @import("../encoder/total_budget.zig");
const TrackingAllocator = @import("../../tests/br_total_memory_helpers.zig").TrackingAllocator;

const input_base: u64 = (1 << 32) + 137;
const output_base: u64 = (1 << 33) + 891;

const Fault = struct {
    at: usize,
    mode: enum { fail, zero, excessive },
};

const Input = struct {
    bytes: []const u8,
    position: usize = 0,
    calls: usize = 0,
    max_request: usize = 0,
    max_chunk: usize = 3,
    fault: ?Fault = null,

    fn source(self: *Input) Source {
        return .{
            .context = self,
            .len = input_base + self.bytes.len,
            .read_at = readAt,
            .max_read_size = 7,
        };
    }

    fn readAt(context: *anyopaque, offset: u64, destination: []u8) error{SourceReadFailed}!usize {
        const self: *Input = @ptrCast(@alignCast(context));
        self.calls += 1;
        self.max_request = @max(self.max_request, destination.len);
        if (offset != input_base + self.position or destination.len == 0 or destination.len > self.bytes.len - self.position)
            return error.SourceReadFailed;
        var len = @min(destination.len, self.max_chunk);
        if (self.fault) |fault| {
            if (self.position == fault.at) {
                self.fault = null;
                return switch (fault.mode) {
                    .fail => error.SourceReadFailed,
                    .zero => 0,
                    .excessive => destination.len + 1,
                };
            }
            len = @min(len, fault.at - self.position);
        }
        @memcpy(destination[0..len], self.bytes[self.position..][0..len]);
        self.position += len;
        return len;
    }
};

const Output = struct {
    bytes: []u8,
    base: u64 = output_base,
    position: usize = 0,
    calls: usize = 0,
    max_request: usize = 0,
    length_commits: usize = 0,
    fault: ?Fault = null,
    body: ?struct { start: usize, end: usize, scratch: []const u8 } = null,
    pending_retry: ?struct { input: *const Input, calls: usize, end: usize } = null,

    fn sink(self: *Output) Sink {
        return .{
            .context = self,
            .write_at = writeAt,
            .set_len = setLen,
            .max_write_size = 11,
        };
    }

    fn writeAt(context: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(context));
        self.calls += 1;
        self.max_request = @max(self.max_request, bytes.len);
        if (offset != self.base + self.position or bytes.len == 0 or bytes.len > self.bytes.len - self.position)
            return error.SinkWriteFailed;
        if (self.pending_retry) |retry| {
            if (retry.input.calls != retry.calls) return error.SinkWriteFailed;
        }
        if (self.body) |body| {
            if (self.position >= body.start and self.position < body.end) {
                const start = @intFromPtr(bytes.ptr);
                const scratch_start = @intFromPtr(body.scratch.ptr);
                if (start < scratch_start or start + bytes.len > scratch_start + body.scratch.len)
                    return error.SinkWriteFailed;
            }
        }
        var len = @min(bytes.len, 2);
        if (self.fault) |fault| {
            if (self.position == fault.at) {
                self.fault = null;
                return switch (fault.mode) {
                    .fail => error.SinkWriteFailed,
                    .zero => 0,
                    .excessive => bytes.len + 1,
                };
            }
            len = @min(len, fault.at - self.position);
        }
        @memcpy(self.bytes[self.position..][0..len], bytes[0..len]);
        self.position += len;
        if (self.pending_retry) |retry| {
            if (self.position >= retry.end) self.pending_retry = null;
        }
        return len;
    }

    fn setLen(context: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        const self: *Output = @ptrCast(@alignCast(context));
        self.length_commits += 1;
    }

    fn written(self: *const Output) []const u8 {
        return self.bytes[0..self.position];
    }
};

pub fn contracts(comptime B: type) !void {
    inline for (.{
        .{ B.SourceEncoder, B.IncrementalPlannedStreamEncoder },
        .{ B.StoredSourceEncoder, B.IncrementalStoredStreamEncoder },
        .{ B.StaticDictionarySourceEncoder, B.IncrementalStaticDictionaryStreamEncoder },
    }) |pair| {
        try wireMatches(B, pair[0], pair[1]);
        try inputRetries(B, pair[0]);
        try metadataRetries(pair[0], pair[1]);
        try controlRetries(B, pair[0]);
        try configuredAliases(B, pair[0]);
        try memoryLimit(pair[0]);
    }
    try outputLimits(B.StoredSourceEncoder);
    try staticDictionaryBudgetReuse(B);
}

fn optionsAtOffset(comptime Encoder: type) Encoder.Options {
    return .{ .encode = .{ .block_len = 64 }, .output_offset = output_base };
}

fn copySteps(encoder: anytype, wire: *std.ArrayList(u8), input: []const u8, end: Status) !void {
    var scratch: [5]u8 = undefined;
    var remaining = input;
    while (true) {
        const step = try encoder.step(remaining, &scratch);
        remaining = remaining[step.progress.input_read..];
        try wire.appendSlice(t.allocator, scratch[0..step.progress.output_written]);
        if (step.status == end) {
            try t.expectEqual(@as(usize, 0), remaining.len);
            return;
        }
        try t.expectEqual(.need_output, step.status);
        try t.expect(step.progress.input_read != 0 or step.progress.output_written != 0);
    }
}

fn expectDone(encoder: anytype, result: anytype, input_len: u64, metadata_len: u64, output: *const Output) !void {
    comptime for (.{ "input_read", "metadata_read", "output_written", "next_output_offset" }) |field| {
        if (@FieldType(@TypeOf(result), field) != u64) @compileError("Brotli callback result counters must be u64");
    };
    try t.expectEqual(@TypeOf(result){
        .input_read = input_len,
        .metadata_read = metadata_len,
        .output_written = output.position,
        .next_output_offset = output_base + output.position,
    }, result);
    try t.expectEqual(@TypeOf(encoder.snapshot()){
        .input_read = input_len,
        .metadata_read = metadata_len,
        .output_written = output.position,
        .encoded_output = output.position,
        .stream_input = input_len,
        .stream_output_written = output.position,
        .stream_count = 1,
        .buffered_input = 0,
        .pending_output = 0,
        .done = true,
    }, encoder.snapshot());
    try t.expectEqual(@as(usize, 0), output.length_commits);
}

noinline fn wireMatches(comptime B: type, comptime Encoder: type, comptime CopyEncoder: type) !void {
    const head = "the quick brown fox jumps over the lazy dog. " ** 4;
    const tail = "additional information about compression and dictionaries. " ** 4;
    const prefix = "configured prefix metadata";
    const body = "metadata split across reads\x00\xff";
    var plain: Input = .{ .bytes = head ++ tail };
    var metadata: Input = .{ .bytes = body };
    var scratch: [9]u8 = undefined;
    var storage: [1024]u8 = undefined;
    var output: Output = .{ .bytes = &storage };
    var options = optionsAtOffset(Encoder);
    options.encode.max_input_len = plain.bytes.len;
    options.encode.stream.metadata = prefix;
    var copied = CopyEncoder.initWithOptions(t.allocator, options.encode);
    defer copied.deinit();

    var profile: B.EncodeMemoryProfile = .{};
    options.encode.stream.memory_profile = &profile;
    var encoder = try Encoder.init(t.allocator, options, &scratch);
    {
        defer encoder.deinit();
        try encoder.writeSource(plain.source(), .{ .offset = input_base, .len = head.len }, output.sink());
        try t.expectEqual(@as(usize, head.len), plain.position);
        try encoder.writeMetadata(metadata.source(), .{ .offset = input_base }, output.sink());
        const reads = metadata.calls;
        try encoder.writeMetadata(metadata.source(), .{ .offset = input_base + body.len }, output.sink());
        try t.expectEqual(reads, metadata.calls);
        try encoder.writeSource(plain.source(), .{ .offset = input_base + head.len }, output.sink());
        try expectDone(&encoder, try encoder.finish(output.sink()), plain.bytes.len, body.len, &output);
        try t.expect(profile.available and profile.peak_requested_bytes > 0);
    }
    try t.expectEqual(@as(usize, 0), profile.live_requested_bytes);
    try t.expectEqual(plain.source().max_read_size, plain.max_request);
    try t.expect(output.max_request > 2 and output.max_request <= output.sink().max_write_size);

    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(t.allocator);
    try copySteps(&copied, &expected, head, .need_input);
    try copied.writeMetadata(body);
    try copySteps(&copied, &expected, "", .need_input);
    try copied.writeMetadata("");
    try copySteps(&copied, &expected, "", .need_input);
    try copySteps(&copied, &expected, tail, .need_input);
    try copied.finish();
    try copySteps(&copied, &expected, "", .done);
    try t.expectEqualSlices(u8, expected.items, output.written());

    var history: [head.len + tail.len]u8 = undefined;
    var decoded: [history.len + 1]u8 = undefined;
    var captured: [prefix.len + body.len]u8 = undefined;
    var lengths: [3]usize = undefined;
    var decoder = B.IncrementalCopyStreamDecoder.initWithOptions(&history, .{
        .expected_output_len = plain.bytes.len,
        .metadata_output = &captured,
        .metadata_block_lengths = &lengths,
    });
    const step = try decoder.step(output.written(), &decoded);
    try t.expectEqual(.done, step.status);
    try t.expectEqual(plain.bytes.len, step.progress.output_written);
    try t.expectEqualSlices(u8, plain.bytes, decoded[0..step.progress.output_written]);
    try t.expectEqualSlices(u8, prefix ++ body, &captured);
    try t.expectEqual([3]usize{ prefix.len, body.len, 0 }, lengths);
}

noinline fn inputRetries(comptime B: type, comptime Encoder: type) !void {
    const plain = "one source range can survive interrupted and short reads";
    for ([_]@FieldType(Fault, "mode"){ .fail, .zero, .excessive }) |mode| {
        var input: Input = .{ .bytes = plain, .fault = .{ .at = 7, .mode = mode } };
        var scratch: [5]u8 = undefined;
        var storage: [256]u8 = undefined;
        var output: Output = .{ .bytes = &storage };
        var options = optionsAtOffset(Encoder);
        options.encode.max_input_len = plain.len;
        var encoder = try Encoder.init(t.allocator, options, &scratch);
        defer encoder.deinit();
        const source = input.source();
        const sink = output.sink();
        const range: Encoder.InputRange = .{ .offset = input_base };

        const before = encoder.snapshot();
        try t.expectError(error.TruncatedFrame, encoder.writeSource(source, .{ .offset = input_base + 1, .len = plain.len }, sink));
        try t.expectError(error.IntegerOverflow, encoder.writeSource(source, .{ .offset = std.math.maxInt(u64), .len = 1 }, sink));
        var longer = source;
        longer.len += 1;
        try t.expectError(error.OutputLimitExceeded, encoder.writeSource(longer, range, sink));
        try t.expectEqual(before, encoder.snapshot());
        try t.expectEqual(@as(usize, 0), input.calls);
        try t.expectEqual(@as(usize, 0), output.calls);

        const err = if (mode == .zero) error.TruncatedFrame else error.SourceReadFailed;
        try t.expectError(err, encoder.writeSource(source, range, sink));
        const paused = encoder.snapshot();
        try t.expectEqual(@as(usize, 7), input.position);
        try t.expectEqual(@as(u64, input.position), paused.input_read + paused.buffered_input);
        const reads = input.calls;
        const writes = output.calls;
        var replacement: Input = .{ .bytes = plain };
        try t.expectError(error.InvalidStreamState, encoder.writeSource(replacement.source(), range, sink));
        try t.expectError(error.InvalidStreamState, encoder.writeSource(source, .{ .offset = input_base + 1 }, sink));
        try t.expectError(error.InvalidStreamState, encoder.writeMetadata(source, range, sink));
        try t.expectError(error.InvalidStreamState, encoder.flush(sink));
        try t.expectError(error.InvalidStreamState, encoder.finish(sink));
        try t.expectEqual(paused, encoder.snapshot());
        try t.expectEqual(reads, input.calls);
        try t.expectEqual(@as(usize, 0), replacement.calls);
        try t.expectEqual(writes, output.calls);

        try encoder.writeSource(source, range, sink);
        try expectDone(&encoder, try encoder.finish(sink), plain.len, 0, &output);
        try t.expectEqual(scratch.len, input.max_request);
        try expectPlain(B, output.written(), plain);
    }
}

noinline fn metadataRetries(comptime Encoder: type, comptime CopyEncoder: type) !void {
    const body = "callback metadata borrows scratch across partially acknowledged spans";
    const options = optionsAtOffset(Encoder);
    var copied = CopyEncoder.initWithOptions(t.allocator, options.encode);
    defer copied.deinit();
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(t.allocator);
    try copied.writeMetadata(body);
    try copySteps(&copied, &expected, "", .need_input);
    const start = std.mem.indexOf(u8, expected.items, body) orelse return error.TestUnexpectedResult;
    try copied.finish();
    try copySteps(&copied, &expected, "", .done);

    var metadata: Input = .{ .bytes = body, .max_chunk = 6 };
    var scratch: [9]u8 = undefined;
    var storage: [256]u8 = undefined;
    var output: Output = .{
        .bytes = &storage,
        .fault = .{ .at = start + 1, .mode = .fail },
        .body = .{ .start = start, .end = start + body.len, .scratch = &scratch },
    };
    var encoder = try Encoder.init(t.allocator, options, &scratch);
    defer encoder.deinit();
    const source = metadata.source();
    const sink = output.sink();
    const range: Encoder.InputRange = .{ .offset = input_base };
    try t.expectError(error.SinkWriteFailed, encoder.writeMetadata(source, range, sink));
    const paused = encoder.snapshot();
    try t.expectEqual(@as(u64, 0), paused.input_read);
    try t.expectEqual(@as(u64, metadata.position), paused.metadata_read + paused.buffered_input);
    try t.expectEqual(@as(u64, start + 1), paused.output_written);
    try t.expectEqual(paused.encoded_output - paused.output_written, paused.pending_output);
    try t.expect(paused.pending_output > 2 and metadata.position < body.len);
    try t.expectEqualSlices(u8, expected.items[0..output.position], output.written());

    const reads = metadata.calls;
    for ([_]@FieldType(Fault, "mode"){ .zero, .excessive }) |mode| {
        output.fault = .{ .at = output.position, .mode = mode };
        try t.expectError(error.SinkWriteFailed, encoder.writeMetadata(source, range, sink));
        try t.expectEqual(paused, encoder.snapshot());
        try t.expectEqual(reads, metadata.calls);
    }
    output.pending_retry = .{ .input = &metadata, .calls = reads, .end = output.position + paused.pending_output };
    try encoder.writeMetadata(source, range, sink);
    try t.expect(output.pending_retry == null);
    try expectDone(&encoder, try encoder.finish(sink), 0, body.len, &output);
    try t.expectEqualSlices(u8, expected.items, output.written());
}

fn expectPlain(comptime B: type, wire: []const u8, expected: []const u8) !void {
    const decoded = try B.decodeStreamAllocExactSize(t.allocator, wire, expected.len);
    defer t.allocator.free(decoded);
    try t.expectEqualSlices(u8, expected, decoded);
}

noinline fn controlRetries(comptime B: type, comptime Encoder: type) !void {
    const plain = "plaintext before a flush boundary";
    var input: Input = .{ .bytes = plain };
    var scratch: [13]u8 = undefined;
    var storage: [256]u8 = undefined;
    var output: Output = .{ .bytes = &storage };
    var encoder = try Encoder.init(t.allocator, optionsAtOffset(Encoder), &scratch);
    defer encoder.deinit();
    const source = input.source();
    const sink = output.sink();
    try encoder.writeSource(source, .{ .offset = input_base }, sink);
    output.fault = .{ .at = output.position, .mode = .fail };
    try t.expectError(error.SinkWriteFailed, encoder.flush(sink));
    const flushing = encoder.snapshot();
    try t.expect(flushing.pending_output != 0 and !flushing.done);
    try t.expectError(error.InvalidStreamState, encoder.finish(sink));
    try t.expectEqual(flushing, encoder.snapshot());
    try encoder.flush(sink);
    try t.expect(output.position > flushing.output_written);
    var history: [plain.len]u8 = undefined;
    var decoded: [plain.len + 1]u8 = undefined;
    var decoder = B.IncrementalCopyStreamDecoder.init(&history);
    const flushed = try decoder.step(output.written(), &decoded);
    try t.expectEqual(.need_input, flushed.status);
    try t.expectEqual(plain.len, flushed.progress.output_written);
    try t.expectEqualSlices(u8, plain, decoded[0..plain.len]);

    output.fault = .{ .at = output.position, .mode = .fail };
    try t.expectError(error.SinkWriteFailed, encoder.finish(sink));
    const finishing = encoder.snapshot();
    try t.expect(finishing.pending_output != 0 and !finishing.done);
    try t.expectError(error.InvalidStreamState, encoder.flush(sink));
    try t.expectEqual(finishing, encoder.snapshot());
    const result = try encoder.finish(sink);
    try expectDone(&encoder, result, plain.len, 0, &output);
    const writes = output.calls;
    try t.expectEqual(result, try encoder.finish(sink));
    try t.expectEqual(writes, output.calls);
    try expectPlain(B, output.written(), plain);
}

noinline fn configuredAliases(comptime B: type, comptime Encoder: type) !void {
    var profile: B.EncodeMemoryProfile = .{};
    var options = optionsAtOffset(Encoder);
    options.encode.stream.memory_profile = &profile;
    try t.expectError(error.InvalidBlockPlan, Encoder.init(t.allocator, options, std.mem.asBytes(&profile)));
    try t.expectEqual(B.EncodeMemoryProfile{}, profile);

    var scratch: [8]u8 = @splat(0xa5);
    options = optionsAtOffset(Encoder);
    options.encode.stream.metadata = scratch[2..5];
    try t.expectError(error.InvalidBlockPlan, Encoder.init(t.allocator, options, &scratch));
    if (comptime @hasField(@TypeOf(options.encode.stream), "shared_dictionary")) {
        options = optionsAtOffset(Encoder);
        var prefixes = [_][]const u8{scratch[2..5]};
        options.encode.stream.shared_dictionary.raw_prefixes = &prefixes;
        try t.expectError(error.InvalidBlockPlan, Encoder.init(t.allocator, options, &scratch));
        prefixes[0] = "independent dictionary storage";
        try t.expectError(error.InvalidBlockPlan, Encoder.init(t.allocator, options, std.mem.asBytes(&prefixes)));
    }
    try t.expectEqual(@as([8]u8, @splat(0xa5)), scratch);
}

noinline fn outputLimits(comptime Encoder: type) !void {
    for ([_]u64{ output_base, std.math.maxInt(u64) - 2 }) |offset| {
        var input: Input = .{ .bytes = "metadata exceeds the wire budget" };
        var scratch: [9]u8 = undefined;
        var storage: [8]u8 = @splat(0xa5);
        var output: Output = .{ .bytes = &storage, .base = offset };
        var options = optionsAtOffset(Encoder);
        options.output_offset = offset;
        if (offset == output_base) options.max_output_len = 2;
        var encoder = try Encoder.init(t.allocator, options, &scratch);
        defer encoder.deinit();
        const err = if (offset == output_base) error.OutputLimitExceeded else error.IntegerOverflow;
        try t.expectError(err, encoder.writeMetadata(input.source(), .{ .offset = input_base }, output.sink()));
        const paused = encoder.snapshot();
        try t.expectEqual(@as(u64, 2), paused.output_written);
        try t.expect(paused.pending_output != 0 and !paused.done);
        try t.expectEqual(@as(usize, 2), output.position);
        try t.expectEqualSlices(u8, &(@as([6]u8, @splat(0xa5))), storage[2..]);
    }
}

noinline fn memoryLimit(comptime Encoder: type) !void {
    var scratch: [8]u8 = undefined;
    var input: Input = .{ .bytes = "bounded working memory" };
    var output: Output = .{ .bytes = &.{} };
    var options = optionsAtOffset(Encoder);
    options.encode.stream.max_total_working_memory = 0;
    var encoder = try Encoder.init(t.allocator, options, &scratch);
    defer encoder.deinit();
    try t.expectError(error.WorkingMemoryLimitExceeded, encoder.writeSource(input.source(), .{ .offset = input_base }, output.sink()));
    const paused = encoder.snapshot();
    try t.expectEqual(@as(u64, 0), paused.input_read);
    try t.expectEqual(input.position, paused.buffered_input);
    try t.expectEqual(@as(usize, 0), output.calls);
}

noinline fn staticDictionaryBudgetReuse(comptime B: type) !void {
    const Encoder = B.IncrementalStaticDictionaryStreamEncoder;
    const payload = "quot;" ** 8;
    var ledger = TrackingAllocator.init(t.allocator);
    var profile: B.EncodeMemoryProfile = .{};
    {
        var encoder = Encoder.initWithOptions(ledger.allocator(), .{ .block_len = 64 });
        defer encoder.deinit();
        var first: std.ArrayList(u8) = .empty;
        defer first.deinit(t.allocator);
        try copySteps(&encoder, &first, payload, .need_input);
        try encoder.finish();
        try copySteps(&encoder, &first, "", .done);

        const retained = ledger.live;
        try t.expect(retained > encoder.plain.capacity + encoder.pending.capacity);
        try t.expectEqual(retained, encoder.retainedCapacity());
        try t.expect(!encoder.memorySnapshot().available);
        const done = encoder.snapshot();
        const exact_budget = retained + total_budget.control_bytes;
        var next = encoder.options;
        next.stream.memory_profile = &profile;
        next.stream.max_total_working_memory = exact_budget - 1;
        try t.expectError(error.WorkingMemoryLimitExceeded, encoder.nextStream(next));
        try t.expectEqual(done, encoder.snapshot());
        try t.expectEqual(retained, ledger.live);
        try t.expect(!encoder.memorySnapshot().available);
        try t.expectEqual(retained, profile.live_requested_bytes);

        next.stream.max_total_working_memory = exact_budget;
        try encoder.nextStream(next);
        try t.expectEqual(exact_budget, ledger.live);
        try t.expectEqual(exact_budget, profile.live_requested_bytes);
        var second: std.ArrayList(u8) = .empty;
        defer second.deinit(t.allocator);
        // Keep the retained capacity charged while finishing a stream without
        // starting another dictionary plan and its transient allocations.
        try encoder.finish();
        try copySteps(&encoder, &second, "", .done);
        try expectPlain(B, second.items, "");
        try t.expectEqual(exact_budget, profile.peak_requested_bytes);
    }
    try t.expectEqual(@as(usize, 0), ledger.live);
    try t.expectEqual(@as(usize, 0), profile.live_requested_bytes);
}
