const std = @import("std");
const core = @import("../../../core.zig");
const deflate = @import("../../../deflate.zig");
const deflate64 = @import("../../../deflate64.zig");

const t = std.testing;
const Raw = deflate.RawDeflateIncrementalStoredEncoder;
const Legacy64 = deflate64.IncrementalStoredEncoder;
const prefix_plain = "\x90" ** 4;
const prefix_bits = 3 + 9 * prefix_plain.len + 7;
const prefix_bytes = prefix_bits / 8;
const unwritten = 0xda;

fn primePrefix(encoder: anytype) !void {
    // Non-final fixed header, four copies of literal 144, and end-of-block.
    var word: u48 = 0b010;
    for (0..prefix_plain.len) |i| word |= @as(u48, 0x13) << @intCast(3 + 9 * i);
    try encoder.primeBits(16, @truncate(word));
    try encoder.primeBits(16, @truncate(word >> 16));
    try encoder.primeBits(prefix_bits - 32, @truncate(word >> 32));
}

fn expectFailure(
    outcome: anytype,
    want_progress: core.Progress,
    output: []const u8,
    golden: []const u8,
) !void {
    switch (outcome) {
        .result => return error.TestUnexpectedResult,
        .failure => |failure| {
            try t.expectEqual(error.OutOfMemory, failure.err);
            try t.expectEqualDeep(want_progress, failure.progress);
            const written = failure.progress.output_written;
            try t.expectEqualSlices(u8, golden[0..written], output[0..written]);
            try t.expect(std.mem.allEqual(u8, output[written..], unwritten));
        },
    }
}

fn expectRetained(comptime Encoder: type, encoder: *const Encoder, plain: []const u8) !void {
    const snapshot = encoder.snapshot();
    try t.expectEqual(core.stream_count.fromLocal(plain.len), snapshot.input_read);
    try t.expectEqual(core.stream_count.fromLocal(prefix_bytes), snapshot.output_written);
    try t.expectEqualSlices(u8, plain, encoder.plain.items);
    try t.expectEqual(0, snapshot.pending_output);
    try t.expectEqual(prefix_bits % 8, snapshot.pending_bits);
    try t.expectEqual(0, encoder.state.scratch);
    if (Encoder == Raw) try t.expectEqual(0, encoder.state.bytes.items.len);
}

fn finishWire(encoder: anytype, wire: []u8, start: usize) !usize {
    encoder.finish();
    var offset = start;
    for (0..wire.len) |_| {
        const result = try encoder.step("", wire[offset..][0..3]);
        offset += result.progress.output_written;
        if (result.status == .done) return offset;
        try t.expectEqual(.need_output, result.status);
        try t.expectEqual(3, result.progress.output_written);
    }
    return error.TestUnexpectedResult;
}

fn expectDecoded(comptime Encoder: type, wire: []const u8, plain: []const u8) !void {
    const decoded = if (Encoder == Raw)
        try deflate.decodeRawAutoAlloc(t.allocator, wire)
    else
        try deflate64.decodeAlloc(t.allocator, wire);
    defer t.allocator.free(decoded);
    try t.expectEqual(prefix_plain.len + plain.len, decoded.len);
    try t.expectEqualSlices(u8, prefix_plain, decoded[0..prefix_plain.len]);
    try t.expectEqualSlices(u8, plain, decoded[prefix_plain.len..]);
}

fn blockRetry(comptime Encoder: type) !void {
    const block = "0123456789abcdef" ** 4;
    const plain = block ++ "next";
    var expected = Encoder.initWithOptions(t.allocator, .{ .block_len = block.len });
    defer expected.deinit();
    try primePrefix(&expected);
    var golden: [128]u8 = undefined;
    const baseline = try expected.step(plain, &golden);
    try t.expectEqual(.need_input, baseline.status);

    var heap = t.FailingAllocator.init(t.allocator, .{ .resize_fail_index = 0 });
    var encoder = Encoder.initWithOptions(heap.allocator(), .{ .block_len = block.len });
    defer encoder.deinit();
    if (Encoder == Raw) {
        // The primed header spans two bytes. Give LEN/NLEN space to succeed
        // and let the payload append be the first writer growth.
        try encoder.state.bytes.ensureTotalCapacityPrecise(heap.allocator(), 6);
    } else {
        // Keep the priming allocation too small for the block reservation.
        try encoder.pending.ensureTotalCapacityPrecise(heap.allocator(), prefix_bytes);
    }
    try primePrefix(&encoder);
    heap.fail_index = heap.alloc_index + 1; // Accept plaintext before the write fails.
    var wire: [128]u8 = @splat(unwritten);
    const accepted: core.Progress = .{ .input_read = block.len, .output_written = prefix_bytes };
    try expectFailure(encoder.stepDetailed(plain, &wire), accepted, &wire, &golden);
    try t.expect(heap.has_induced_failure);
    try expectRetained(Encoder, &encoder, block);

    heap.fail_index = std.math.maxInt(usize);
    const resumed = try encoder.stepDetailed(plain[accepted.input_read..], wire[accepted.output_written..]).unwrap();
    try t.expectEqual(baseline.status, resumed.status);
    try t.expectEqualDeep(baseline.progress, core.Progress{
        .input_read = accepted.input_read + resumed.progress.input_read,
        .output_written = accepted.output_written + resumed.progress.output_written,
    });
    try t.expectEqualDeep(expected.snapshot(), encoder.snapshot());

    const expected_end = try finishWire(&expected, &golden, baseline.progress.output_written);
    const recovered_end = try finishWire(&encoder, &wire, accepted.output_written + resumed.progress.output_written);
    try t.expectEqualSlices(u8, golden[0..expected_end], wire[0..recovered_end]);
    try expectDecoded(Encoder, wire[0..recovered_end], plain);
}

const Boundary = enum {
    partial,
    sync,
    full,
    finish,

    fn request(self: Boundary, encoder: *Raw) void {
        switch (self) {
            .partial => encoder.partialFlush(),
            .sync => encoder.flush(),
            .full => encoder.fullFlush(),
            .finish => encoder.finish(),
        }
    }
};

fn boundaryRetry(boundary: Boundary) !void {
    var expected = Raw.init(t.allocator);
    defer expected.deinit();
    try primePrefix(&expected);
    boundary.request(&expected);
    var golden: [64]u8 = undefined;
    const baseline = try expected.step("", &golden);
    const status: core.StepResult.Status = if (boundary == .finish) .done else .need_input;
    try t.expectEqual(status, baseline.status);

    var heap = t.FailingAllocator.init(t.allocator, .{ .resize_fail_index = 0 });
    var encoder = Raw.init(heap.allocator());
    defer encoder.deinit();
    // The partial marker grows at EOB, while the stored marker grows at
    // LEN/NLEN after writing and aligning its header.
    try encoder.state.bytes.ensureTotalCapacityPrecise(heap.allocator(), if (boundary == .partial) 1 else 2);
    try primePrefix(&encoder);
    boundary.request(&encoder);
    heap.fail_index = heap.alloc_index;

    var wire: [64]u8 = @splat(unwritten);
    try expectFailure(encoder.stepDetailed("", &wire), .{ .output_written = prefix_bytes }, &wire, &golden);
    try t.expect(heap.has_induced_failure);
    try expectRetained(Raw, &encoder, "");
    try t.expectEqual(boundary != .finish, encoder.snapshot().flushing);
    try t.expectEqual(boundary == .finish, encoder.snapshot().finishing);

    heap.fail_index = std.math.maxInt(usize);
    const resumed = try encoder.stepDetailed("", wire[prefix_bytes..]).unwrap();
    try t.expectEqual(baseline.status, resumed.status);
    try t.expectEqual(0, resumed.progress.input_read);
    try t.expectEqual(baseline.progress.output_written, prefix_bytes + resumed.progress.output_written);
    try t.expectEqualDeep(expected.snapshot(), encoder.snapshot());
    const expected_end = try finishWire(&expected, &golden, baseline.progress.output_written);
    const recovered_end = try finishWire(&encoder, &wire, prefix_bytes + resumed.progress.output_written);
    try t.expectEqualSlices(u8, golden[0..expected_end], wire[0..recovered_end]);
    try expectDecoded(Raw, wire[0..recovered_end], "");
}

test "Deflate stored failure progress preserves accepted input and published output in raw and legacy encoders" {
    try blockRetry(Raw);
    try blockRetry(Legacy64);
}

test "Deflate stored failure progress retries raw partial, sync, full and final boundaries" {
    for (std.enums.values(Boundary)) |boundary| try boundaryRetry(boundary);
}
