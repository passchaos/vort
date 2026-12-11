const std = @import("std");
const br = @import("../../../br.zig");
const core = @import("../../../core.zig");

const allocator = std.testing.allocator;
const expect = std.testing.expect;
const equal = std.testing.expectEqual;
const equalBytes = std.testing.expectEqualSlices;
const encoders = .{
    br.IncrementalStoredStreamEncoder,
    br.IncrementalPlannedStreamEncoder,
    br.IncrementalStaticDictionaryStreamEncoder,
};
const first = ("The quick brown fox jumps over the lazy dog. " ** 3)[0..121];
const second = "A continuation in the same Brotli stream.";

fn take(encoder: anytype, wire: *std.ArrayList(u8), limit: usize) !usize {
    const before = encoder.snapshot();
    const memory = encoder.memorySnapshot();
    const pending = encoder.pendingOutputLen();
    try equal(before.pending_output, pending);
    const count = if (limit == 0) pending else @min(limit, pending);
    const ready = encoder.pending.items[encoder.pending_offset..][0..count];
    const bytes = try encoder.takeOutput(limit);
    try equal(count, bytes.len);
    if (count != 0) try equal(ready.ptr, bytes.ptr);
    const after = encoder.snapshot();
    try equal(before.output_written + count, after.output_written);
    try equal(before.stream_output + count, after.stream_output);
    try equal(before.input_read, after.input_read);
    try equal(before.stream_input, after.stream_input);
    try equal(pending - count, encoder.pendingOutputLen());
    try equal(memory, encoder.memorySnapshot());
    if (count == 0) try equal(before, after);
    try wire.appendSlice(allocator, bytes);
    return count;
}

fn drainCopied(encoder: anytype, wire: *std.ArrayList(u8), end: core.StepResult.Status) !void {
    var output: [7]u8 = undefined;
    while (true) {
        const step = try encoder.step("", &output);
        try wire.appendSlice(allocator, output[0..step.progress.output_written]);
        if (step.status == end) return;
        try equal(.need_output, step.status);
        try expect(step.progress.output_written != 0);
    }
}

fn acceptPlain(encoder: anytype, plain: []const u8) !void {
    const result = try encoder.step(plain, &.{});
    try equal(plain.len, result.progress.input_read);
    try equal(@as(usize, 0), result.progress.output_written);
    try equal(.need_input, result.status);
}

fn drainTakenFinish(encoder: anytype, wire: *std.ArrayList(u8)) !void {
    const stream_count = encoder.snapshot().stream_count;
    while (!encoder.snapshot().done) {
        try equal(.need_output, (try encoder.step("", &.{})).status);
        const final_written = encoder.final_written;
        if (final_written and encoder.pendingOutputLen() > 1) {
            try equal(@as(usize, 1), try take(encoder, wire, 1));
            try expect(!encoder.snapshot().done);
            try equal(stream_count, encoder.snapshot().stream_count);
        }
        try expect(try take(encoder, wire, 0) != 0);
        try equal(final_written, encoder.snapshot().done);
        if (!final_written) try equal(stream_count, encoder.snapshot().stream_count);
    }
    try equal(stream_count + 1, encoder.snapshot().stream_count);
}

fn checkMixedFlushAndFinish(comptime Encoder: type) !void {
    var options: Encoder.Options = .{ .stream = .{ .metadata = "stream preamble" }, .block_len = 256 };
    if (comptime Encoder == br.IncrementalPlannedStreamEncoder) options.stream.quality = 4;
    var encoder = Encoder.initWithOptions(allocator, options);
    defer encoder.deinit();
    var copied = Encoder.initWithOptions(allocator, options);
    defer copied.deinit();
    var actual: std.ArrayList(u8) = .empty;
    defer actual.deinit(allocator);
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(allocator);

    encoder.flush();
    try equal(@as(usize, 0), try take(&encoder, &actual, 0));
    try expect(encoder.snapshot().flush_requested);
    try equal(.need_output, (try encoder.step("", &.{})).status);
    const prefix_len = encoder.pendingOutputLen();
    try expect(prefix_len > 6);
    try equal(@as(usize, 1), try take(&encoder, &actual, 1));
    try expect(encoder.snapshot().flush_requested);
    var output: [2]u8 = undefined;
    const middle = try encoder.step("", &output);
    try equal(@as(usize, 2), middle.progress.output_written);
    try equal(.need_output, middle.status);
    try actual.appendSlice(allocator, &output);
    try equal(@as(usize, 3), try take(&encoder, &actual, 3));
    try equal(prefix_len - 6, try take(&encoder, &actual, 0));
    try expect(!encoder.snapshot().flush_requested);

    copied.flush();
    try drainCopied(&copied, &expected, .need_input);
    try equalBytes(u8, expected.items, actual.items);

    try acceptPlain(&encoder, first);
    try acceptPlain(&copied, first);
    encoder.flush();
    copied.flush();
    try equal(@as(usize, 0), try take(&encoder, &actual, 0));
    try equal(first.len, encoder.snapshot().buffered_input);
    try expect(encoder.snapshot().flush_requested);
    try equal(.need_output, (try encoder.step("", &.{})).status);
    try expect(try take(&encoder, &actual, std.math.maxInt(usize)) != 0);
    try expect(!encoder.snapshot().flush_requested);
    try drainCopied(&copied, &expected, .need_input);

    try acceptPlain(&encoder, second);
    try acceptPlain(&copied, second);
    try encoder.finish();
    try copied.finish();
    try equal(@as(usize, 0), try take(&encoder, &actual, 1));
    try std.testing.expectError(error.InvalidBlockPlan, encoder.nextStream(options));
    try drainTakenFinish(&encoder, &actual);
    try drainCopied(&copied, &expected, .done);
    try equalBytes(u8, expected.items, actual.items);
    try equal(copied.snapshot(), encoder.snapshot());
    const boundary = actual.items.len;
    const decoded = try br.decodeStreamAllocExactSize(allocator, actual.items, first.len + second.len);
    defer allocator.free(decoded);
    try equalBytes(u8, first ++ second, decoded);

    try encoder.nextStream(options);
    try copied.nextStream(options);
    try equal(@as(Encoder.Counter, boundary), encoder.snapshot().output_written);
    try equal(@as(Encoder.Counter, 0), encoder.snapshot().stream_output);
    try equal(@as(Encoder.Counter, 1), encoder.snapshot().stream_index);
    try encoder.finish();
    try copied.finish();
    try drainTakenFinish(&encoder, &actual);
    try drainCopied(&copied, &expected, .done);
    try equalBytes(u8, expected.items, actual.items);
    try equal(copied.snapshot(), encoder.snapshot());
    try equal(@as(Encoder.Counter, 2), encoder.snapshot().stream_count);
    try equal(@as(Encoder.Counter, actual.items.len - boundary), encoder.snapshot().stream_output);
}

test "Brotli encoder step borrows mix copied and taken prefix, flush, and finish output" {
    inline for (encoders) |Encoder| try checkMixedFlushAndFinish(Encoder);
}

test "Brotli encoder step borrows retain the mutable planned tail until a step seals it" {
    const Encoder = br.IncrementalPlannedStreamEncoder;
    const options: Encoder.Options = .{ .stream = .{ .quality = 4 }, .block_len = 256 };
    var encoder = Encoder.initWithOptions(allocator, options);
    defer encoder.deinit();
    var copied = Encoder.initWithOptions(allocator, options);
    defer copied.deinit();
    var actual: std.ArrayList(u8) = .empty;
    defer actual.deinit(allocator);
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(allocator);

    for ([_]*Encoder{ &encoder, &copied }) |current| {
        try acceptPlain(current, first);
        current.endChunk();
        try equal(.need_output, (try current.step("", &.{})).status);
        try expect(current.codec_state.bit_index != 0);
    }
    const tail = encoder.pending.items[encoder.pending.items.len - 1];
    try expect(try take(&encoder, &actual, 0) != 0);
    try equal(@as(usize, 1), encoder.pending.items.len - encoder.pending_offset);
    try equal(tail, encoder.pending.items[encoder.pending_offset]);
    encoder.flush();
    copied.flush();
    try equal(@as(usize, 0), try take(&encoder, &actual, 1));
    try equal(tail, encoder.pending.items[encoder.pending_offset]);
    try expect(encoder.snapshot().flush_requested);
    try equal(.need_output, (try encoder.step("", &.{})).status);
    try expect(try take(&encoder, &actual, 0) != 0);
    try expect(!encoder.snapshot().flush_requested);
    try drainCopied(&copied, &expected, .need_input);

    try encoder.finish();
    try copied.finish();
    try drainTakenFinish(&encoder, &actual);
    try drainCopied(&copied, &expected, .done);
    try equalBytes(u8, expected.items, actual.items);
}

fn checkStreamedMetadata(comptime Encoder: type) !void {
    const body = "fragmented metadata";
    var encoder = Encoder.init(allocator);
    defer encoder.deinit();
    var copied = Encoder.init(allocator);
    defer copied.deinit();
    var actual: std.ArrayList(u8) = .empty;
    defer actual.deinit(allocator);
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(allocator);

    try encoder.beginMetadata(body.len);
    try equal(@as(usize, 0), try take(&encoder, &actual, 0));
    try equal(.need_output, (try encoder.stepMetadata(body, &.{})).status);
    try equal(@as(usize, 1), try take(&encoder, &actual, 1));
    try expect(try take(&encoder, &actual, 0) != 0);
    try expect(encoder.snapshot().metadata_streaming);
    try equal(body.len, encoder.snapshot().metadata_bytes);
    try std.testing.expectError(error.InvalidStreamState, encoder.finish());

    var output: [body.len]u8 = undefined;
    const part = try encoder.stepMetadata(body, output[0..3]);
    try equal(.need_output, part.status);
    try equal(@as(usize, 3), part.progress.input_read);
    try equal(@as(usize, 3), part.progress.output_written);
    try actual.appendSlice(allocator, output[0..3]);
    try equal(body.len - 3, encoder.snapshot().metadata_bytes);
    try equal(@as(usize, 0), try take(&encoder, &actual, 0));
    const rest = try encoder.stepMetadata(body[3..], &output);
    try equal(.need_input, rest.status);
    try equal(body.len - 3, rest.progress.input_read);
    try equal(body.len - 3, rest.progress.output_written);
    try actual.appendSlice(allocator, output[0..rest.progress.output_written]);
    try expect(!encoder.snapshot().metadata_pending);
    try equal(@as(Encoder.Counter, 0), encoder.snapshot().input_read);

    try copied.writeMetadata(body);
    try drainCopied(&copied, &expected, .need_input);
    try encoder.writeMetadata("queued metadata before finish");
    try copied.writeMetadata("queued metadata before finish");
    try encoder.finish();
    try copied.finish();
    try drainTakenFinish(&encoder, &actual);
    try drainCopied(&copied, &expected, .done);
    try equalBytes(u8, expected.items, actual.items);
    try equal(copied.snapshot(), encoder.snapshot());
}

test "Brotli encoder step borrows take streamed metadata headers before copying body fragments" {
    inline for (encoders) |Encoder| try checkStreamedMetadata(Encoder);
}

fn expectTakeOverflow(encoder: anytype) !void {
    const before = encoder.snapshot();
    const offset = encoder.pending_offset;
    const byte = encoder.pending.items[offset];
    try std.testing.expectError(error.IntegerOverflow, encoder.takeOutput(0));
    try equal(before, encoder.snapshot());
    try equal(offset, encoder.pending_offset);
    try equal(byte, encoder.pending.items[offset]);
}

test "Brotli encoder step borrows preserve final wire on output or stream count overflow" {
    inline for (encoders) |Encoder| {
        var encoder = Encoder.init(allocator);
        defer encoder.deinit();
        var actual: std.ArrayList(u8) = .empty;
        defer actual.deinit(allocator);
        try encoder.finish();
        try equal(.need_output, (try encoder.step("", &.{})).status);
        try expect(encoder.final_written and encoder.pendingOutputLen() != 0);

        const maximum = std.math.maxInt(Encoder.Counter);
        const base: Encoder.Counter = (1 << 32) - 1;
        encoder.total_output = maximum;
        try expectTakeOverflow(&encoder);
        encoder.total_output = base;
        encoder.stream_output = maximum;
        try expectTakeOverflow(&encoder);
        encoder.stream_output = base;
        encoder.stream_count = maximum;
        try expectTakeOverflow(&encoder);
        encoder.stream_count = maximum - 1;
        try expect(try take(&encoder, &actual, 0) != 0);
        try expect(encoder.snapshot().done);
        try equal(base + actual.items.len, encoder.snapshot().output_written);
        try equal(base + actual.items.len, encoder.snapshot().stream_output);
        try equal(maximum, encoder.snapshot().stream_count);
        try equal(@as(usize, 0), try take(&encoder, &actual, 0));
    }
}
