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
const max_metadata_len: usize = 1 << 24;

fn borrow(encoder: anytype, input: []const u8, limit: usize) !@TypeOf(encoder.*).BorrowedStepResult {
    const before = encoder.snapshot();
    const step = try encoder.stepMetadataBorrowed(input, limit);
    const after = encoder.snapshot();
    try expect(step.output.len <= limit);
    try expect(step.progress.input_read <= @min(input.len, before.metadata_bytes));
    try equal(step.output.len, step.progress.output_written);
    try equal(before.metadata_bytes - step.progress.input_read, after.metadata_bytes);
    try equal(before.input_read, after.input_read);
    try equal(before.stream_input, after.stream_input);
    try equal(before.output_written + step.output.len, after.output_written);
    try equal(before.stream_output + step.output.len, after.stream_output);
    try equal(after.metadata_pending, after.metadata_streaming);
    if (step.progress.input_read != 0) {
        try equal(step.output.len, step.progress.input_read);
        try equal(input.ptr, step.output.ptr);
        try equalBytes(u8, input[0..step.progress.input_read], step.output);
        try equal(@as(usize, 0), after.pending_output);
    } else if (step.output.len != 0) {
        try equal(.need_output, step.status);
        try expect(after.metadata_pending);
    }
    return step;
}

fn copyRequest(encoder: anytype, body: []const u8, wire: *std.ArrayList(u8)) !void {
    try encoder.beginMetadata(body.len);
    var remaining = body;
    var scratch: [3]u8 = undefined;
    while (encoder.snapshot().metadata_pending) {
        const step = try encoder.stepMetadata(remaining, &scratch);
        remaining = remaining[step.progress.input_read..];
        try wire.appendSlice(allocator, scratch[0..step.progress.output_written]);
        if (step.status == .need_output) {
            try expect(step.progress.output_written != 0);
        } else {
            try equal(.need_input, step.status);
            try expect(!encoder.snapshot().metadata_pending);
        }
    }
    try equal(@as(usize, 0), remaining.len);
}

fn drainCopied(encoder: anytype, wire: *std.ArrayList(u8), end: core.StepResult.Status) !void {
    var scratch: [7]u8 = undefined;
    while (true) {
        const step = try encoder.step("", &scratch);
        try wire.appendSlice(allocator, scratch[0..step.progress.output_written]);
        if (step.status == end) return;
        try equal(.need_output, step.status);
        try expect(step.progress.output_written != 0);
    }
}

fn checkMixedWire(comptime Encoder: type) !void {
    const body = "ABCDEFGHIJK";
    const lead = "The quick brown fox jumps over the lazy dog. " ** 2;
    const tail = "More plaintext after the flush.";
    var options: Encoder.Options = .{
        .stream = .{ .metadata = "stream preamble" },
        .block_len = 256,
        .max_input_len = lead.len + tail.len,
    };
    if (comptime Encoder == br.IncrementalPlannedStreamEncoder) options.stream.quality = 4;
    var encoder = Encoder.initWithOptions(allocator, options);
    defer encoder.deinit();
    var copied = Encoder.initWithOptions(allocator, options);
    defer copied.deinit();
    var actual: std.ArrayList(u8) = .empty;
    defer actual.deinit(allocator);
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(allocator);

    var offer: [body.len]u8 = "ABxxxxxxxxx".*;
    try encoder.beginMetadata(offer.len);
    try equal(@as(usize, 0), (try encoder.takeOutput(0)).len);
    const prepared = try borrow(&encoder, &offer, 0);
    try equal(.need_output, prepared.status);
    try equal(@as(usize, 0), prepared.progress.input_read);
    const pending = encoder.pendingOutputLen();
    try expect(pending > 3);

    const prefix_ptr = encoder.pending.items[encoder.pending_offset..].ptr;
    const first = try borrow(&encoder, &offer, 1);
    try equal(@as(usize, 1), first.output.len);
    try equal(prefix_ptr, first.output.ptr);
    try equal(@as(usize, 0), first.progress.input_read);
    try actual.appendSlice(allocator, first.output);

    var scratch: [3]u8 = undefined;
    const prefix = try encoder.stepMetadata(&offer, scratch[0..2]);
    try equal(.need_output, prefix.status);
    try equal(@as(usize, 0), prefix.progress.input_read);
    try equal(@as(usize, 2), prefix.progress.output_written);
    try actual.appendSlice(allocator, scratch[0..2]);
    const taken = try encoder.takeOutput(0);
    try equal(pending - 3, taken.len);
    try actual.appendSlice(allocator, taken);
    try equal(offer.len, encoder.snapshot().metadata_bytes);

    const header = try borrow(&encoder, &offer, std.math.maxInt(usize));
    try expect(header.output.len != 0);
    try equal(@as(usize, 0), header.progress.input_read);
    try equal(encoder.pending.items.ptr, header.output.ptr);
    try actual.appendSlice(allocator, header.output);
    try equal(@as(usize, 0), encoder.pendingOutputLen());

    const no_input = try borrow(&encoder, "", offer.len);
    try equal(.need_input, no_input.status);
    try equal(@as(usize, 0), no_input.output.len);
    const blocked = try borrow(&encoder, &offer, 0);
    try equal(.need_output, blocked.status);
    try equal(@as(usize, 0), blocked.progress.input_read);
    const first_body = try borrow(&encoder, &offer, 2);
    try equal(.need_output, first_body.status);
    try equal(@as(usize, 2), first_body.output.len);
    try actual.appendSlice(allocator, first_body.output);
    try equal(@as(usize, 0), (try encoder.takeOutput(0)).len);

    // Reuse the original offer after consuming its borrowed prefix.
    @memset(&offer, '!');
    @memcpy(offer[0..3], body[2..5]);
    const middle = try encoder.stepMetadata(offer[0..3], &scratch);
    try equal(.need_input, middle.status);
    try equal(@as(usize, 3), middle.progress.input_read);
    try equal(@as(usize, 3), middle.progress.output_written);
    try actual.appendSlice(allocator, &scratch);
    const short = try borrow(&encoder, body[5..7], 4);
    try equal(.need_input, short.status);
    try equal(@as(usize, 2), short.output.len);
    try expect(encoder.snapshot().metadata_pending);
    try actual.appendSlice(allocator, short.output);
    const last = try borrow(&encoder, body[7..], 4);
    try equal(.need_input, last.status);
    try equal(@as(usize, 4), last.output.len);
    try expect(!encoder.snapshot().metadata_pending);
    try expect(!encoder.snapshot().flush_requested);
    try actual.appendSlice(allocator, last.output);
    try copyRequest(&copied, body, &expected);
    try equalBytes(u8, expected.items, actual.items);
    try equal(copied.snapshot(), encoder.snapshot());

    for ([_]*Encoder{ &encoder, &copied }, [_]*std.ArrayList(u8){ &actual, &expected }) |current, wire| {
        const accepted = try current.step(lead, &.{});
        try equal(.need_input, accepted.status);
        try equal(lead.len, accepted.progress.input_read);
        current.flush();
        try drainCopied(current, wire, .need_input);
        const buffered = try current.step(tail, &.{});
        try equal(.need_input, buffered.status);
        try equal(tail.len, buffered.progress.input_read);
    }

    try encoder.beginMetadata(0);
    while (true) {
        const step = try borrow(&encoder, "", 1);
        if (step.status == .need_input) {
            try equal(@as(usize, 0), step.output.len);
            try expect(!encoder.snapshot().metadata_pending);
            break;
        }
        try equal(@as(usize, 1), step.output.len);
        try actual.appendSlice(allocator, step.output);
    }
    try copyRequest(&copied, "", &expected);

    try encoder.finish();
    try copied.finish();
    while (!encoder.snapshot().done) {
        try equal(.need_output, (try encoder.step("", &.{})).status);
        const final_wire = try encoder.takeOutput(0);
        try expect(final_wire.len != 0);
        try actual.appendSlice(allocator, final_wire);
    }
    try drainCopied(&copied, &expected, .done);
    try equalBytes(u8, expected.items, actual.items);
    try equal(copied.snapshot(), encoder.snapshot());
    try equal(@as(Encoder.Counter, lead.len + tail.len), encoder.snapshot().input_read);
    try equal(@as(Encoder.Counter, actual.items.len), encoder.snapshot().output_written);
}

test "Brotli streamed metadata borrows mix with copied steps, taken output, flush and finish" {
    inline for (encoders) |Encoder| try checkMixedWire(Encoder);
}

fn reject(encoder: anytype, err: anyerror, input: []const u8, limit: usize) !void {
    const before = encoder.snapshot();
    const memory = encoder.memorySnapshot();
    const capacity = encoder.retainedCapacity();
    const active = encoder.metadata_stream;
    const prefix_written = encoder.prefix_written;
    const offset = encoder.pending_offset;
    const pending = try allocator.dupe(u8, encoder.pending.items);
    defer allocator.free(pending);
    try std.testing.expectError(err, encoder.stepMetadataBorrowed(input, limit));
    try equal(before, encoder.snapshot());
    try equal(memory, encoder.memorySnapshot());
    try equal(capacity, encoder.retainedCapacity());
    try equal(active, encoder.metadata_stream);
    try equal(prefix_written, encoder.prefix_written);
    try equal(offset, encoder.pending_offset);
    try equalBytes(u8, pending, encoder.pending.items);
}

fn rejectOverflow(encoder: anytype, input: []const u8) !void {
    const total = encoder.total_output;
    const stream = encoder.stream_output;
    const near_end = std.math.maxInt(@TypeOf(total)) - 1;
    encoder.total_output = near_end;
    defer encoder.total_output = total;
    try reject(encoder, error.IntegerOverflow, input, 2);
    encoder.total_output = total;
    encoder.stream_output = near_end;
    defer encoder.stream_output = stream;
    try reject(encoder, error.IntegerOverflow, input, 2);
}

test "Brotli streamed metadata borrowed admission preserves pending wire and body on error" {
    inline for (encoders) |Encoder| {
        var encoder = Encoder.initWithOptions(allocator, .{ .stream = .{ .metadata = "prefix" } });
        defer encoder.deinit();
        try reject(&encoder, error.InvalidStreamState, "", 0);
        try encoder.beginMetadata(4);
        try reject(&encoder, error.SizeMismatch, "ABCDE", 0);
        try reject(&encoder, error.SizeMismatch, "ABCDE", 3);
        try reject(&encoder, error.InvalidBlockPlan, std.mem.asBytes(&encoder.done), 0);
        try equal(.need_output, (try borrow(&encoder, "", 0)).status);
        try expect(encoder.pendingOutputLen() >= 2);
        try reject(&encoder, error.InvalidBlockPlan, encoder.pending.items[0..1], 1);
        try rejectOverflow(&encoder, "");

        while (true) {
            const step = try borrow(&encoder, "", 1);
            if (step.status == .need_input) break;
            try equal(@as(usize, 1), step.output.len);
        }
        try equal(@as(usize, 4), encoder.snapshot().metadata_bytes);
        try reject(&encoder, error.InvalidBlockPlan, encoder.pending.allocatedSlice()[0..1], 1);
        try rejectOverflow(&encoder, "ABCD");
        const first = try borrow(&encoder, "ABCD", 1);
        try equal(.need_output, first.status);
        try equalBytes(u8, "A", first.output);
        try reject(&encoder, error.SizeMismatch, "BCDE", 1);
        const last = try borrow(&encoder, "BCD", 3);
        try equal(.need_input, last.status);
        try equalBytes(u8, "BCD", last.output);
        try expect(!encoder.snapshot().metadata_pending);
    }
}

fn checkBoundedBody(comptime Encoder: type) !void {
    var backing: [4096]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&backing);
    var encoder = Encoder.initWithOptions(fixed.allocator(), .{
        .stream = .{ .window_bits = 16, .max_total_working_memory = backing.len },
        .max_input_len = 0,
    });
    defer encoder.deinit();
    try encoder.beginMetadata(max_metadata_len);
    var chunk: [8192]u8 = @splat(0);
    const header = try borrow(&encoder, &chunk, chunk.len);
    try equal(@as(usize, 0), header.progress.input_read);
    try equalBytes(u8, "\xec\xff\xff\x7f", header.output);
    const retained = encoder.retainedCapacity();
    const memory = encoder.memorySnapshot();
    for (0..max_metadata_len / chunk.len) |i| {
        chunk[0] = @truncate(i);
        const step = try borrow(&encoder, &chunk, chunk.len);
        try equal(.need_input, step.status);
        try equal(chunk.len, step.progress.input_read);
    }
    try equal(retained, encoder.retainedCapacity());
    try equal(memory, encoder.memorySnapshot());
    try expect(!encoder.snapshot().metadata_pending);
    try equal(@as(Encoder.Counter, 0), encoder.snapshot().input_read);
    try std.testing.expectError(error.OutputLimitExceeded, encoder.step("x", &.{}));
    try encoder.finish();
    try equal(.need_output, (try encoder.step("", &.{})).status);
    try equalBytes(u8, "\x03", try encoder.takeOutput(0));
    try expect(encoder.snapshot().done);
    try equal(@as(Encoder.Counter, max_metadata_len + 5), encoder.snapshot().output_written);
    try expect(encoder.memorySnapshot().peak_requested_bytes <= backing.len);
}

test "Brotli streamed metadata borrows the maximum body within the header memory budget" {
    inline for (encoders) |Encoder| try checkBoundedBody(Encoder);
}
