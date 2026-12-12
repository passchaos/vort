const std = @import("std");
const testing = std.testing;
const allocator = testing.allocator;

const marker = ";base64,";
const marker_start = 1536;
const payload_start = marker_start + marker.len;
const payload_len = 2048;
const payload_end = payload_start + payload_len;
const fixture_len = payload_end + 1536;
const split_offsets = [_]usize{ marker_start + 3, marker_start + 6, payload_start + 512, payload_start + 848 };
const before_continuation = split_offsets[split_offsets.len - 1];
const metadata = "se64,XYZ=;base64,Ignored!";

pub fn contracts(comptime B: type) !void {
    var input: [fixture_len]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(0x9f3b_f403_6a2a_a514);
    const random = prng.random();
    fillPunctuation(input[0..marker_start], random);
    @memcpy(input[marker_start..payload_start], marker);
    var raw: [payload_len * 3 / 4]u8 = undefined;
    random.bytes(&raw);
    _ = std.base64.standard.Encoder.encode(input[payload_start..payload_end], &raw);
    fillPunctuation(input[payload_end..], random);
    const chunks = splitFixture(&input);

    const local: B.PlannedStreamChunksOptions = .{
        .quality = 5,
        .window_bits = 16,
        .block_len = fixture_len,
        .adaptive_blocks = false,
        .base64 = .{ .min_region_len = payload_len, .max_regions = 1 },
    };
    var carry = local;
    carry.base64.?.cross_meta_blocks = true;

    const baseline = try B.encodePlannedStreamChunksWithOptionsAlloc(allocator, &chunks, local);
    defer allocator.free(baseline);
    const wire = try B.encodePlannedStreamChunksWithOptionsAlloc(allocator, &chunks, carry);
    defer allocator.free(wire);
    try testing.expect(wire.len < baseline.len);
    try expectPlaintext(B, &input, wire, chunks.len);
    try expectPlaintext(B, &input, baseline, chunks.len);

    try lexicalControls(B, &input, local, carry);
    try incremental(B, &input, &chunks, local, carry, wire);
    try memoryCap(B, &chunks, carry, wire);
    try retryFinalBlock(B, &chunks, carry);
    try hqIncremental(B, &input, &chunks, local, carry);
}

fn fillPunctuation(output: []u8, random: std.Random) void {
    const alphabet = ".# ,:;()[]{}!@%_";
    for (output) |*byte| byte.* = alphabet[random.uintLessThan(usize, alphabet.len)];
}

fn splitFixture(input: *const [fixture_len]u8) [split_offsets.len + 1][]const u8 {
    var slices: [split_offsets.len + 1][]const u8 = undefined;
    var start: usize = 0;
    for (split_offsets, 0..) |end, index| {
        slices[index] = input[start..end];
        start = end;
    }
    slices[slices.len - 1] = input[start..];
    return slices;
}

fn lexicalControls(comptime B: type, input: *[fixture_len]u8, local: B.PlannedStreamChunksOptions, carry: B.PlannedStreamChunksOptions) !void {
    const cases = [_]struct { offset: usize, byte: u8 }{
        .{ .offset = marker_start + 3, .byte = 'S' },
        .{ .offset = before_continuation - 1, .byte = '=' },
        .{ .offset = before_continuation - 1, .byte = '-' },
        .{ .offset = before_continuation - 1, .byte = '_' },
    };
    for (cases) |case| {
        const original = input[case.offset];
        defer input[case.offset] = original;
        input[case.offset] = case.byte;
        const chunks = splitFixture(input);
        const baseline = try B.encodePlannedStreamChunksWithOptionsAlloc(allocator, &chunks, local);
        defer allocator.free(baseline);
        const wire = try B.encodePlannedStreamChunksWithOptionsAlloc(allocator, &chunks, carry);
        defer allocator.free(wire);
        try testing.expectEqualSlices(u8, baseline, wire);
    }

    const chunks = splitFixture(input);
    const baseline = try B.encodePlannedStreamChunksWithOptionsAlloc(allocator, &chunks, local);
    defer allocator.free(baseline);
    for ([_]B.Base64LiteralOptions{
        .{ .cross_meta_blocks = true, .min_region_len = payload_len + 1, .max_regions = 1 },
        .{ .cross_meta_blocks = true, .min_region_len = payload_len, .max_regions = 0 },
    }) |base64| {
        var disabled = carry;
        disabled.base64 = base64;
        const wire = try B.encodePlannedStreamChunksWithOptionsAlloc(allocator, &chunks, disabled);
        defer allocator.free(wire);
        try testing.expectEqualSlices(u8, baseline, wire);
    }
}

fn incremental(
    comptime B: type,
    input: []const u8,
    chunks: []const []const u8,
    local: B.PlannedStreamChunksOptions,
    carry: B.PlannedStreamChunksOptions,
    batch_wire: []const u8,
) !void {
    const Encoder = B.IncrementalPlannedStreamEncoder;
    var enabled = Encoder.initWithOptions(allocator, .{ .stream = carry });
    defer enabled.deinit();
    var legacy = Encoder.initWithOptions(allocator, .{ .stream = local });
    defer legacy.deinit();

    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(allocator);
    for (chunks) |chunk| try writeChunk(&enabled, &wire, chunk, 79);
    try finish(&enabled, &wire);
    try testing.expectEqualSlices(u8, batch_wire, wire.items);

    enabled.reset();
    wire.clearRetainingCapacity();
    var baseline: std.ArrayList(u8) = .empty;
    defer baseline.deinit(allocator);
    for (chunks[0 .. chunks.len - 1], 0..) |chunk, index| {
        try feed(&enabled, &wire, chunk, 29);
        try feed(&legacy, &baseline, chunk, 103);
        switch (index) {
            0 => {
                try enabled.writeMetadata(metadata);
                try legacy.writeMetadata(metadata);
            },
            2 => {
                enabled.flush();
                legacy.flush();
            },
            else => {
                enabled.endChunk();
                legacy.endChunk();
            },
        }
        try drain(&enabled, &wire, .need_input);
        try drain(&legacy, &baseline, .need_input);
        // Up to the threshold-crossing block, every emitted byte is identical.
        try testing.expectEqualSlices(u8, baseline.items, wire.items);
    }

    const continuation = chunks[chunks.len - 1];
    try feed(&enabled, &wire, continuation, 29);
    try feed(&legacy, &baseline, continuation, 103);
    try finish(&enabled, &wire);
    try finish(&legacy, &baseline);
    try testing.expect(wire.items.len < baseline.items.len);
    try expectPlaintext(B, input, wire.items, chunks.len);
    const summary = try B.summarizeStream(wire.items);
    try testing.expectEqual(@as(B.Counter, metadata.len), summary.metadata_bytes);

    // End the previous stream inside the payload. Reusing either lifecycle
    // entry point must produce the same stream as an unmarked fresh input.
    baseline.clearRetainingCapacity();
    legacy.reset();
    try writeChunk(&legacy, &baseline, continuation, 103);
    try finish(&legacy, &baseline);
    for ([_]bool{ false, true }) |use_next_stream| {
        wire.clearRetainingCapacity();
        enabled.reset();
        for (chunks[0 .. chunks.len - 1]) |chunk| try writeChunk(&enabled, &wire, chunk, 29);
        try finish(&enabled, &wire);
        try expectPlaintext(B, input[0..before_continuation], wire.items, chunks.len - 1);

        if (use_next_stream) {
            try enabled.nextStream(.{ .stream = carry });
        } else {
            enabled.reset();
        }
        wire.clearRetainingCapacity();
        try writeChunk(&enabled, &wire, continuation, 29);
        try finish(&enabled, &wire);
        try testing.expectEqualSlices(u8, baseline.items, wire.items);
    }
}

fn memoryCap(comptime B: type, chunks: []const []const u8, carry: B.PlannedStreamChunksOptions, expected: []const u8) !void {
    var profile: B.EncodeMemoryProfile = .{};
    var measured = carry;
    measured.memory_profile = &profile;
    const wire = try B.encodePlannedStreamChunksWithOptionsAlloc(allocator, chunks, measured);
    defer allocator.free(wire);
    try testing.expectEqualSlices(u8, expected, wire);
    try testing.expect(profile.available and profile.peak_requested_bytes > 0);

    var capped = carry;
    capped.max_total_working_memory = profile.peak_requested_bytes;
    const at_cap = try B.encodePlannedStreamChunksWithOptionsAlloc(allocator, chunks, capped);
    defer allocator.free(at_cap);
    try testing.expectEqualSlices(u8, expected, at_cap);
    capped.max_total_working_memory.? -= 1;
    try testing.expectError(error.WorkingMemoryLimitExceeded, B.encodePlannedStreamChunksWithOptionsAlloc(allocator, chunks, capped));
}

fn retryFinalBlock(comptime B: type, chunks: []const []const u8, carry: B.PlannedStreamChunksOptions) !void {
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(allocator);
    var final_allocations: usize = 0;
    for ([_]bool{ false, true }) |fail| {
        var heap = testing.FailingAllocator.init(allocator, .{ .resize_fail_index = 0 });
        var encoder = B.IncrementalPlannedStreamEncoder.initWithOptions(heap.allocator(), .{ .stream = carry });
        defer encoder.deinit();
        var wire: std.ArrayList(u8) = .empty;
        defer wire.deinit(allocator);
        for (chunks[0 .. chunks.len - 1]) |chunk| try writeChunk(&encoder, &wire, chunk, 61);
        try feed(&encoder, &wire, chunks[chunks.len - 1], 61);
        try encoder.finish();

        const first_allocation = heap.alloc_index;
        if (fail) {
            // Fail the last allocation in this transition, after the final
            // block has already been analyzed with the carried payload state.
            heap.fail_index = first_allocation + final_allocations - 1;
            const before = encoder.snapshot();
            try testing.expectError(error.OutOfMemory, encoder.step("", &.{}));
            try testing.expect(heap.has_induced_failure);
            try testing.expectEqual(before, encoder.snapshot());
            heap.fail_index = std.math.maxInt(usize);
        }
        try drain(&encoder, &wire, .done);
        if (fail) {
            try testing.expectEqualSlices(u8, expected.items, wire.items);
        } else {
            final_allocations = heap.alloc_index - first_allocation;
            try testing.expect(final_allocations != 0);
            try expected.appendSlice(allocator, wire.items);
        }
    }
}

fn hqIncremental(
    comptime B: type,
    input: []const u8,
    chunks: []const []const u8,
    local: B.PlannedStreamChunksOptions,
    carry: B.PlannedStreamChunksOptions,
) !void {
    var options = local;
    options.quality = 10;
    options.hq = .{ .block_len = fixture_len, .search_depth = 8, .beam_width = 2 };
    const Encoder = B.IncrementalPlannedStreamEncoder;
    var baseline: std.ArrayList(u8) = .empty;
    defer baseline.deinit(allocator);
    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(allocator);
    for ([_]bool{ false, true }) |enabled| {
        if (enabled) options.base64 = carry.base64;
        var encoder = Encoder.initWithOptions(allocator, .{ .stream = options });
        defer encoder.deinit();
        const sink = if (enabled) &wire else &baseline;
        for (chunks[0 .. chunks.len - 1]) |chunk| try writeChunk(&encoder, sink, chunk, 67);
        try feed(&encoder, sink, chunks[chunks.len - 1], 67);
        try finish(&encoder, sink);
    }
    try testing.expect(wire.items.len < baseline.items.len);
    try expectPlaintext(B, input, wire.items, chunks.len);
}

fn writeChunk(encoder: anytype, wire: *std.ArrayList(u8), chunk: []const u8, fragment_len: usize) !void {
    try feed(encoder, wire, chunk, fragment_len);
    encoder.endChunk();
    try drain(encoder, wire, .need_input);
}

fn feed(encoder: anytype, wire: *std.ArrayList(u8), input: []const u8, fragment_len: usize) !void {
    var offset: usize = 0;
    var output: [31]u8 = undefined;
    while (offset < input.len) {
        const end = @min(input.len, offset + fragment_len);
        const step = try encoder.step(input[offset..end], &output);
        offset += step.progress.input_read;
        try testing.expect(step.progress.input_read != 0 or step.progress.output_written != 0);
        try wire.appendSlice(allocator, output[0..step.progress.output_written]);
    }
}

fn finish(encoder: anytype, wire: *std.ArrayList(u8)) !void {
    try encoder.finish();
    try drain(encoder, wire, .done);
}

fn drain(encoder: anytype, wire: *std.ArrayList(u8), until: @import("../../core.zig").StepResult.Status) !void {
    var output: [31]u8 = undefined;
    while (true) {
        const step = try encoder.step("", &output);
        try wire.appendSlice(allocator, output[0..step.progress.output_written]);
        if (step.status == until) return;
        try testing.expectEqual(.need_output, step.status);
        try testing.expect(step.progress.output_written != 0);
    }
}

fn expectPlaintext(comptime B: type, input: []const u8, wire: []const u8, data_blocks: usize) !void {
    const decoded = try B.decodeStreamAllocExactSize(allocator, wire, input.len);
    defer allocator.free(decoded);
    try testing.expectEqualSlices(u8, input, decoded);
    const summary = try B.summarizeStream(wire);
    try testing.expectEqual(@as(B.Counter, data_blocks), summary.compressed_meta_block_count + summary.uncompressed_meta_block_count);
}
