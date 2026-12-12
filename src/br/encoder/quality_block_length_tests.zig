const std = @import("std");
const testing = std.testing;
const allocator = testing.allocator;

const block_len = 16 * 1024;
const tail_len = 317;
const source_offset = 4 * 1024;
const metadata = "explicit quality block length";

pub fn contracts(comptime B: type) !void {
    const input = try allocator.alloc(u8, block_len + tail_len);
    defer allocator.free(input);
    const alphabet = "abcdefghijklmnopqrstuvwxyz012345";
    var prng = std.Random.DefaultPrng.init(0xa984_930f_4eed_b718);
    const random = prng.random();
    for (input[0..block_len]) |*byte| byte.* = alphabet[random.int(u5)];
    @memcpy(input[block_len..], input[source_offset..][0..tail_len]);

    try surfaceParity(B, input, .{
        .quality = 4,
        .window_bits = 15,
        .block_len = block_len,
        .metadata = metadata,
        .adaptive_command_split = true,
        .adaptive_literal_split = true,
        .adaptive_distance_split = false,
        .distance_parameter_search = false,
    }, true);
    try surfaceParity(B, input, .{
        .quality = 10,
        .window_bits = 15,
        .block_len = block_len,
        .metadata = metadata,
        .adaptive_distance_split = false,
        .distance_parameter_search = false,
        .command_state_max_input_kib = 0,
    }, false);

    try oneBlockControls(B, input);
}

pub fn extendedDictionaryProbeContracts(comptime B: type) !void {
    const input = ("0123456789ABCDEF" ** (block_len / 16)) ++
        ("Information about compression performance and dictionary support." ** 5);
    const chunks = [_][]const u8{ input[0..block_len], input[block_len..] };
    const probes = 64;
    for ([_]?u4{ null, 7 }) |quality| {
        const level: B.PlannedCompressionLevel = if (quality == null) .ratio else .fast;
        const options: B.PlannedEncodeOptions = .{
            .level = level,
            .quality = quality,
            .block_len = block_len,
            .extended_dictionary_probes = probes,
        };
        const stream_options: B.PlannedStreamChunksOptions = .{
            .level = level,
            .quality = quality,
            .block_len = block_len,
            .extended_dictionary_probes = probes,
        };
        const expected = try B.encodePlannedStreamChunksWithOptionsAlloc(allocator, &chunks, stream_options);
        defer allocator.free(expected);
        const owned = try B.encodePlannedStreamWithOptionsAlloc(allocator, input, options);
        defer allocator.free(owned);
        try testing.expectEqualSlices(u8, expected, owned);
        const bound = try B.encodedPlannedStreamBoundWithOptions(input.len, options);
        try testing.expectEqual(try B.encodedPlannedStreamChunksBoundWithOptions(&chunks, stream_options), bound);
        try testing.expect(owned.len <= bound);
        try expectBufferParity(B, input, options, expected, bound);
        try expectIncremental(B, input, stream_options, expected);

        var report = try B.diagnoseMetaBlocksAlloc(testing.io, allocator, owned, .{
            .max_output_len = input.len,
            .max_meta_blocks = 2,
        });
        defer report.deinit(allocator);
        try testing.expectEqualSlices(u8, input, report.output);
        try testing.expectEqual(@as(usize, 2), report.records.len);
        try testing.expectEqual(@as(B.Counter, block_len), report.records[1].decoded_start);
        try testing.expectEqual(@as(B.Counter, 0), report.records[0].stats.static_dictionary_copy_count);
        try testing.expect(report.records[1].stats.static_dictionary_copy_count > 0);

        if (quality == null) {
            var default_options = options;
            default_options.extended_dictionary_probes = 0;
            const baseline = try B.encodePlannedStreamWithOptionsAlloc(allocator, input, default_options);
            defer allocator.free(baseline);
            try testing.expect(owned.len < baseline.len);
            try testing.expectEqual(@as(B.Counter, 0), (try B.summarizeStream(baseline)).static_dictionary_copy_count);
        }
    }

    var reusable = B.PlannedStreamEncoder.init(allocator);
    defer reusable.deinit();
    const rejected = [_]B.PlannedEncodeOptions{
        .{ .quality = 7, .extended_dictionary_probes = probes },
        .{ .quality = 7, .block_len = input.len, .extended_dictionary_probes = probes },
        .{ .quality = 10, .block_len = block_len, .hq = .{}, .extended_dictionary_probes = probes },
        .{ .quality = 6, .block_len = block_len, .extended_dictionary_probes = probes },
        .{ .quality = 12, .block_len = block_len, .extended_dictionary_probes = probes },
        .{ .quality = 7, .block_len = block_len, .extended_dictionary_probes = B.max_extended_dictionary_probes + 1 },
        .{ .level = .ratio, .extended_dictionary_probes = probes },
        .{ .level = .balanced, .block_len = block_len, .extended_dictionary_probes = probes },
    };
    for (rejected) |options| {
        try testing.expectError(error.InvalidBlockPlan, B.encodedPlannedStreamBoundWithOptions(input.len, options));
        try testing.expectError(error.InvalidBlockPlan, B.encodePlannedStreamWithOptionsAlloc(allocator, input, options));
        try testing.expectError(error.InvalidBlockPlan, reusable.encodeWithOptionsAlloc(allocator, input, options));
        try testing.expectError(error.InvalidBlockPlan, reusable.encodeScratchWithOptions(input, options));
    }

    var profile: B.QualityQ8Profile = .{};
    try testing.expectError(error.InvalidBlockPlan, B.benchmarkQualityProfileAlloc(allocator, input, testing.io, .{
        .quality = 7,
        .block_len = block_len,
        .extended_dictionary_probes = probes,
    }, &profile));
}

fn surfaceParity(comptime B: type, input: []const u8, options: B.PlannedEncodeOptions, check_memory: bool) !void {
    const stream_options: B.PlannedStreamChunksOptions = .{
        .quality = options.quality,
        .window_bits = options.window_bits.?,
        .block_len = options.block_len,
        .metadata = options.metadata,
        .adaptive_command_split = options.adaptive_command_split,
        .adaptive_literal_split = options.adaptive_literal_split,
        .adaptive_distance_split = options.adaptive_distance_split,
        .distance_parameter_search = options.distance_parameter_search,
        .command_state_max_input_kib = options.command_state_max_input_kib,
    };
    const chunks = [_][]const u8{ input[0..block_len], input[block_len..] };
    const expected = try B.encodePlannedStreamChunksWithOptionsAlloc(allocator, &chunks, stream_options);
    defer allocator.free(expected);

    var profile: B.EncodeMemoryProfile = .{};
    var measured_options = options;
    if (check_memory) measured_options.memory_profile = &profile;
    const owned = try B.encodePlannedStreamWithOptionsAlloc(allocator, input, measured_options);
    defer allocator.free(owned);
    try testing.expectEqualSlices(u8, expected, owned);
    try expectPhysicalBlocks(B, input, owned, options.window_bits.?);

    const bound = try B.encodedPlannedStreamBoundWithOptions(input.len, options);
    try testing.expectEqual(try B.encodedPlannedStreamChunksBoundWithOptions(&chunks, stream_options), bound);
    try testing.expect(owned.len <= bound);
    try expectBufferParity(B, input, options, expected, bound);
    try expectIncremental(B, input, stream_options, expected);
    if (check_memory) {
        try testing.expect(profile.available and profile.peak_requested_bytes > 0);
        var capped = options;
        capped.max_total_working_memory = profile.peak_requested_bytes;
        const at_cap = try B.encodePlannedStreamWithOptionsAlloc(allocator, input, capped);
        defer allocator.free(at_cap);
        try testing.expectEqualSlices(u8, expected, at_cap);
        capped.max_total_working_memory.? -= 1;
        try testing.expectError(error.WorkingMemoryLimitExceeded, B.encodePlannedStreamWithOptionsAlloc(allocator, input, capped));
    }
}

fn expectBufferParity(comptime B: type, input: []const u8, options: B.PlannedEncodeOptions, expected: []const u8, bound: usize) !void {
    const output = try allocator.alloc(u8, bound);
    defer allocator.free(output);
    const into_len = try B.encodePlannedStreamWithOptionsInto(input, output, options);
    try testing.expectEqualSlices(u8, expected, output[0..into_len]);

    var reusable = B.PlannedStreamEncoder.init(allocator);
    defer reusable.deinit();
    const reusable_owned = try reusable.encodeWithOptionsAlloc(allocator, input, options);
    defer allocator.free(reusable_owned);
    try testing.expectEqualSlices(u8, expected, reusable_owned);
    try testing.expectEqualSlices(u8, expected, try reusable.encodeScratchWithOptions(input, options));
    const reusable_len = try reusable.encodeIntoWithOptions(input, output, options);
    try testing.expectEqualSlices(u8, expected, output[0..reusable_len]);
}

fn expectPhysicalBlocks(comptime B: type, input: []const u8, wire: []const u8, window_bits: u5) !void {
    var report = try B.diagnoseMetaBlocksAlloc(testing.io, allocator, wire, .{
        .max_output_len = input.len,
        .max_meta_blocks = 3,
    });
    defer report.deinit(allocator);
    try testing.expectEqualSlices(u8, input, report.output);
    try testing.expectEqual(window_bits, report.window_bits);
    try testing.expectEqual(@as(usize, 3), report.records.len);
    try testing.expectEqual(.metadata, report.records[0].kind);
    const metadata_end: usize = @intCast(report.records[0].payload_end / 8);
    try testing.expectEqualSlices(u8, metadata, wire[metadata_end - metadata.len .. metadata_end]);
    for (report.records[1..], [_]usize{ 0, block_len }, [_]usize{ block_len, input.len }) |record, start, end| {
        try testing.expect(record.kind != .metadata);
        try testing.expectEqual(start, record.decoded_start);
        try testing.expectEqual(end, record.decoded_end);
    }
    try testing.expectEqual(@as(usize, block_len - source_offset), report.records[2].stats.max_lz77_distance);
}

fn expectIncremental(comptime B: type, input: []const u8, options: B.PlannedStreamChunksOptions, expected: []const u8) !void {
    var encoder = B.IncrementalPlannedStreamEncoder.initWithOptions(allocator, .{ .stream = options });
    defer encoder.deinit();
    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(allocator);
    var output: [113]u8 = undefined;
    var offset: usize = 0;
    while (offset < input.len) {
        const end = @min(offset + 509, input.len);
        const step = try encoder.step(input[offset..end], &output);
        try testing.expect(step.progress.input_read != 0 or step.progress.output_written != 0);
        offset += step.progress.input_read;
        try wire.appendSlice(allocator, output[0..step.progress.output_written]);
    }
    try encoder.finish();
    while (true) {
        const step = try encoder.step("", &output);
        try wire.appendSlice(allocator, output[0..step.progress.output_written]);
        if (step.status == .done) break;
        try testing.expectEqual(.need_output, step.status);
        try testing.expect(step.progress.output_written > 0);
    }
    try testing.expectEqualSlices(u8, expected, wire.items);
}

fn oneBlockControls(comptime B: type, input: []const u8) !void {
    const default_wire = try B.encodePlannedStreamWithOptionsAlloc(allocator, input, .{ .quality = 4 });
    defer allocator.free(default_wire);
    const fits_target = try B.encodePlannedStreamWithOptionsAlloc(allocator, input, .{
        .quality = 4,
        .block_len = input.len,
    });
    defer allocator.free(fits_target);
    try testing.expectEqualSlices(u8, default_wire, fits_target);
    const summary = try B.summarizeStream(fits_target);
    try testing.expectEqual(@as(B.Counter, 1), summary.compressed_meta_block_count + summary.uncompressed_meta_block_count);

    const legacy_input = input[0..1024];
    const legacy = try B.encodePlannedStreamWithOptionsAlloc(allocator, legacy_input, .{ .block_len = block_len });
    defer allocator.free(legacy);
    const legacy_chunked = try B.encodePlannedStreamChunksWithOptionsAlloc(allocator, &.{legacy_input}, .{ .block_len = block_len });
    defer allocator.free(legacy_chunked);
    try testing.expectEqualSlices(u8, legacy_chunked, legacy);
}
