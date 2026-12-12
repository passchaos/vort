const std = @import("std");
const testing = std.testing;
const allocator = testing.allocator;

const marker = ";base64,";
const uri = "<img src=\"data:image/png" ++ marker;
const suffix = "\">\n";
const outside_len = 1536;
const marker_start = outside_len + uri.len - marker.len;
const payload_start = marker_start + marker.len;
const Base64 = std.base64.standard.Encoder;
const raw_len = 1730;
const payload_end = payload_start + Base64.calcSize(raw_len);
const fixture_len = payload_end + suffix.len + outside_len;

pub fn contracts(comptime B: type) !void {
    var input: [fixture_len]u8 = undefined;
    fillFixture(&input);

    const q5: B.PlannedEncodeOptions = .{ .quality = 5, .window_bits = 16 };
    var enabled = q5;
    enabled.base64 = .{};
    const baseline = try B.encodePlannedStreamWithOptionsAlloc(allocator, &input, q5);
    defer allocator.free(baseline);
    const wire = try B.encodePlannedStreamWithOptionsAlloc(allocator, &input, enabled);
    defer allocator.free(wire);
    try testing.expect(wire.len < baseline.len);
    try expectRoundTrip(B, &input, wire, .{});

    try controls(B, input, q5, baseline);
    try resources(B, &input, enabled, wire);
    try reusableFast(B, &input);
    try incremental(B, &input);
    try otherModes(B, &input);
}

fn reusableFast(comptime B: type, input: []const u8) !void {
    var encoder = B.PlannedStreamEncoder.init(allocator);
    defer encoder.deinit();
    const options: B.PlannedEncodeOptions = .{ .base64 = .{} };
    const owned = try encoder.encodeWithOptionsAlloc(allocator, input, options);
    defer allocator.free(owned);
    const output = try allocator.alloc(u8, try B.encodedPlannedStreamBoundWithOptions(input.len, options));
    defer allocator.free(output);
    const written = try encoder.encodeIntoWithOptions(input, output, options);
    try testing.expectEqualSlices(u8, owned, output[0..written]);
    try expectRoundTrip(B, input, output[0..written], .{});
}

fn fillFixture(input: *[fixture_len]u8) void {
    const outside_alphabet = ".# ,:;()[]{}!@%_";
    var prng = std.Random.DefaultPrng.init(0x9f3b_f403_6a2a_a514);
    const random = prng.random();
    for (input[0..outside_len]) |*byte|
        byte.* = outside_alphabet[random.uintLessThan(usize, outside_alphabet.len)];
    @memcpy(input[outside_len..payload_start], uri);
    var raw: [raw_len]u8 = undefined;
    random.bytes(&raw);
    _ = Base64.encode(input[payload_start..payload_end], &raw);
    @memcpy(input[payload_end..][0..suffix.len], suffix);
    for (input[payload_end + suffix.len ..]) |*byte|
        byte.* = outside_alphabet[random.uintLessThan(usize, outside_alphabet.len)];
}

fn controls(comptime B: type, fixture: [fixture_len]u8, q5: B.PlannedEncodeOptions, baseline: []const u8) !void {
    for ([_]B.Base64LiteralOptions{ .{ .max_regions = 0 }, .{ .min_region_len = fixture.len } }) |base64| {
        var options = q5;
        options.base64 = base64;
        const wire = try B.encodePlannedStreamWithOptionsAlloc(allocator, &fixture, options);
        defer allocator.free(wire);
        try testing.expectEqualSlices(u8, baseline, wire);
    }

    var no_marker = fixture;
    no_marker[marker_start] = ':';
    const ordinary = try B.encodePlannedStreamWithOptionsAlloc(allocator, &no_marker, q5);
    defer allocator.free(ordinary);
    var enabled = q5;
    enabled.base64 = .{};
    const unchanged = try B.encodePlannedStreamWithOptionsAlloc(allocator, &no_marker, enabled);
    defer allocator.free(unchanged);
    try testing.expectEqualSlices(u8, ordinary, unchanged);

    enabled.base64 = .{ .min_region_len = 0 };
    try testing.expectError(error.InvalidBlockPlan, B.encodedPlannedStreamBoundWithOptions(fixture.len, enabled));
    try testing.expectError(error.InvalidBlockPlan, B.encodePlannedStreamWithOptionsAlloc(allocator, &fixture, enabled));
    try testing.expectError(error.InvalidBlockPlan, B.encodedPlannedStreamChunksBoundWithOptions(&.{&fixture}, .{ .base64 = enabled.base64 }));
}

fn resources(comptime B: type, input: []const u8, options: B.PlannedEncodeOptions, expected: []const u8) !void {
    var profile: B.EncodeMemoryProfile = .{};
    var measured = options;
    measured.memory_profile = &profile;
    const profiled = try B.encodePlannedStreamWithOptionsAlloc(allocator, input, measured);
    defer allocator.free(profiled);
    try testing.expectEqualSlices(u8, expected, profiled);
    try testing.expect(profile.available and profile.peak_requested_bytes > 0);

    var capped = options;
    capped.max_total_working_memory = profile.peak_requested_bytes;
    const capped_wire = try B.encodePlannedStreamWithOptionsAlloc(allocator, input, capped);
    defer allocator.free(capped_wire);
    try testing.expectEqualSlices(u8, expected, capped_wire);
    capped.max_total_working_memory = profile.peak_requested_bytes - 1;
    try testing.expectError(error.WorkingMemoryLimitExceeded, B.encodePlannedStreamWithOptionsAlloc(allocator, input, capped));

    const Failures = struct {
        fn encode(failing: std.mem.Allocator, sample: []const u8) !void {
            const wire = try B.encodePlannedStreamWithOptionsAlloc(failing, sample, .{
                .quality = 5,
                .window_bits = 16,
                .base64 = .{ .min_region_len = 128 },
            });
            failing.free(wire);
        }
    };
    const sample = input[marker_start - 96 .. payload_start + 256];
    try testing.checkAllAllocationFailures(allocator, Failures.encode, .{sample});
}

fn incremental(comptime B: type, input: []const u8) !void {
    const split_marker = marker_start + 3;
    const split_payload = payload_start + 71;
    const chunks = [_][]const u8{ input[0..split_marker], "", input[split_marker..split_payload], input[split_payload..] };
    var stream: B.PlannedStreamChunksOptions = .{
        .quality = 5,
        .window_bits = 16,
        .block_len = input.len,
        .adaptive_blocks = false,
        .base64 = .{},
    };
    const wire = try B.encodePlannedStreamChunksWithOptionsAlloc(allocator, &.{input}, stream);
    defer allocator.free(wire);
    try expectRoundTrip(B, input, wire, .{});

    // Explicit chunks end meta-blocks. The split marker can only be modeled
    // when incremental input fragments are assembled into one meta-block.
    const separated = try B.encodePlannedStreamChunksWithOptionsAlloc(allocator, &chunks, stream);
    defer allocator.free(separated);
    try expectRoundTrip(B, input, separated, .{});

    var encoder = B.IncrementalPlannedStreamEncoder.initWithOptions(allocator, .{ .stream = stream });
    defer encoder.deinit();
    const first = try incrementalWire(&encoder, &chunks, 101);
    defer allocator.free(first);
    try testing.expectEqualSlices(u8, wire, first);

    encoder.reset();
    const second = try incrementalWire(&encoder, &.{input}, 43);
    defer allocator.free(second);
    try testing.expectEqualSlices(u8, wire, second);

    stream.base64 = null;
    const separated_baseline = try B.encodePlannedStreamChunksWithOptionsAlloc(allocator, &chunks, stream);
    defer allocator.free(separated_baseline);
    try testing.expectEqualSlices(u8, separated_baseline, separated);
    const baseline = try B.encodePlannedStreamChunksWithOptionsAlloc(allocator, &.{input}, stream);
    defer allocator.free(baseline);
    try testing.expect(wire.len < baseline.len);
    try encoder.nextStream(.{ .stream = stream });
    const disabled = try incrementalWire(&encoder, &chunks, 101);
    defer allocator.free(disabled);
    try testing.expectEqualSlices(u8, baseline, disabled);
}

fn incrementalWire(encoder: anytype, chunks: []const []const u8, max_fragment: usize) ![]u8 {
    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(allocator);
    var output: [23]u8 = undefined;
    for (chunks) |chunk| {
        var remaining = chunk;
        while (remaining.len != 0) {
            const step = try encoder.step(remaining[0..@min(remaining.len, max_fragment)], &output);
            try testing.expect(step.progress.input_read != 0 or step.progress.output_written != 0);
            remaining = remaining[step.progress.input_read..];
            try wire.appendSlice(allocator, output[0..step.progress.output_written]);
        }
    }
    try encoder.finish();
    while (true) {
        const step = try encoder.step("", &output);
        try wire.appendSlice(allocator, output[0..step.progress.output_written]);
        if (step.status == .done) break;
        try testing.expect(step.progress.output_written != 0);
    }
    return wire.toOwnedSlice(allocator);
}

fn otherModes(comptime B: type, input: []const u8) !void {
    // This smaller slice still has enough literals in both classes.
    const sample = input[marker_start - 256 .. payload_start + 512];
    const cases = [_]B.PlannedEncodeOptions{
        .{ .quality = 0, .window_bits = 16 },
        .{ .quality = 10, .mode = .text, .window_bits = 16, .hq = .{ .block_len = sample.len, .search_depth = 8, .beam_width = 2 } },
        .{ .quality = 5, .window_bits = 25, .large_window = true },
    };
    for (cases) |ordinary| {
        const baseline = try B.encodePlannedStreamWithOptionsAlloc(allocator, sample, ordinary);
        defer allocator.free(baseline);
        var enabled = ordinary;
        enabled.base64 = .{ .min_region_len = 256 };
        const wire = try B.encodePlannedStreamWithOptionsAlloc(allocator, sample, enabled);
        defer allocator.free(wire);
        try testing.expect(wire.len <= baseline.len);
        const decode: B.DecodeOptions = .{ .allow_large_window = enabled.large_window };
        const summary = try B.summarizeStreamWithOptions(wire, decode);
        try testing.expectEqual(enabled.large_window, summary.large_window);
        try testing.expectEqual(enabled.window_bits.?, summary.window_bits);
        try expectRoundTrip(B, sample, wire, decode);
    }
}

fn expectRoundTrip(comptime B: type, input: []const u8, wire: []const u8, options: B.DecodeOptions) !void {
    const decoded = try B.decodeStreamAllocExactSizeWithOptions(allocator, wire, input.len, options);
    defer allocator.free(decoded);
    try testing.expectEqualSlices(u8, input, decoded);
}
