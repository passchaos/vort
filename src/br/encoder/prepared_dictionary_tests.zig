const std = @import("std");
const testing = std.testing;
const allocator = testing.allocator;

const raw_payload = blk: {
    var bytes: [211]u8 = undefined;
    var state: u32 = 0x5a91_be31;
    for (&bytes) |*byte| {
        state = state *% 1_664_525 +% 1_013_904_223;
        byte.* = @truncate(state >> 24);
    }
    break :blk bytes;
};

const serialized_word = "abcdefghijklmnopqrstuvwxyz12345";
const serialized_fixture = blk: {
    var size_bits: [28]u8 = @splat(0);
    size_bits[serialized_word.len - 4] = 1;
    break :blk [_]u8{ 0x91, 0, 4, 0xfa, 0xfb, 0xfc, 0xfd, 1 } ++
        size_bits ++ serialized_word.* ++ "9876543210ZYXWVUTSRQPONMLKJIHGF".* ++
        [_]u8{
            1, 1, 0, 0, 1, 0, 0, 0, // One identity transform list.
            1, 0, 0, // One custom/custom dictionary choice.
            0, // Context map disabled.
        };
};

pub fn contracts(comptime Br: type) !void {
    var raw_descriptors = [_][]const u8{ raw_payload[0..35], "", raw_payload[35..] };
    var raw = try Br.PreparedEncodeDictionary.init(allocator, .{ .raw_prefixes = &raw_descriptors });
    defer raw.deinit();
    try testing.expect(raw.dictionary().prepared == null);
    try testing.expect(raw.dictionary().raw_prefixes.ptr != raw_descriptors[0..].ptr);
    try testing.expect(raw.dictionary().raw_prefixes[0].ptr == raw_payload[0..35].ptr);
    raw_descriptors[0] = "caller reused the descriptor list";
    try testing.expectEqualSlices(u8, raw_payload[0..35], raw.dictionary().raw_prefixes[0]);
    try routes(Br, &raw_payload, &raw, &.{ 5, 10, 11 });
    try budget(Br, &raw);

    const serialized = try Br.parseSerializedSharedDictionary(&serialized_fixture);
    var static = try Br.PreparedEncodeDictionary.init(allocator, .{ .serialized = &serialized });
    defer static.deinit();
    try testing.expect(static.dictionary().serialized == &serialized);
    try routes(Br, serialized_word ** 4, &static, &.{ 5, 11 });
    try serializedOnlyInto(Br, &serialized);
    try preparationFailures(Br, &serialized, &raw);
    try writableOverlaps(Br);
    try nextStreamOverlap(Br);
}

fn serializedOnlyInto(comptime Br: type, serialized: *const Br.SerializedSharedDictionary) !void {
    var prepared = try Br.PreparedEncodeDictionary.init(allocator, .{
        .serialized = serialized,
        .append_serialized_prefix = false,
    });
    defer prepared.deinit();
    const options: Br.PlannedEncodeOptions = .{ .shared_dictionary = prepared.view() };
    const wire = try Br.encodePlannedStreamWithOptionsAlloc(allocator, serialized_word, options);
    defer allocator.free(wire);
    var output: [128]u8 = undefined;
    const written = try Br.encodePlannedStreamWithOptionsInto(serialized_word, &output, options);
    try testing.expectEqualSlices(u8, wire, output[0..written]);
    try expectDictionaryCopy(Br, serialized_word, wire, prepared.dictionary());
}

fn nextStreamOverlap(comptime Br: type) !void {
    var encoder = Br.IncrementalPlannedStreamEncoder.init(allocator);
    defer encoder.deinit();
    var output: [512]u8 = undefined;
    try testing.expectEqual(raw_payload.len, (try encoder.step(&raw_payload, &output)).progress.input_read);
    try encoder.finish();
    try testing.expectEqual(.done, (try encoder.step("", &output)).status);

    const retained = encoder.plain.allocatedSlice()[0..8];
    @memcpy(retained, raw_payload[0..retained.len]);
    var prepared = try Br.PreparedEncodeDictionary.init(allocator, .{ .raw_prefixes = &.{retained} });
    defer prepared.deinit();
    const before = encoder.snapshot();
    try testing.expectError(error.InvalidBlockPlan, encoder.nextStream(.{
        .stream = .{ .shared_dictionary = prepared.view() },
    }));
    try testing.expectEqual(before, encoder.snapshot());
    try testing.expectEqualSlices(u8, raw_payload[0..retained.len], retained);
}

fn routes(
    comptime Br: type,
    input: []const u8,
    prepared: *const Br.PreparedEncodeDictionary,
    qualities: []const u4,
) !void {
    const index_bytes = prepared.retainedCapacity();
    try testing.expect(index_bytes > 0);
    const plain = prepared.dictionary();
    const view = prepared.view();
    var reusable_plain = Br.PlannedStreamEncoder.init(allocator);
    defer reusable_plain.deinit();
    var reusable_prepared = Br.PlannedStreamEncoder.init(allocator);
    defer reusable_prepared.deinit();
    const chunks = [_][]const u8{ input[0..45], "", input[45..87], input[87..] };

    for (qualities) |quality| {
        const hq: ?Br.HqOptions = if (quality < 10) null else .{
            .block_len = 96,
            .search_depth = 8,
            .beam_width = 2,
        };
        var options: Br.PlannedEncodeOptions = .{
            .quality = quality,
            .hq = hq,
            .window_bits = 16,
            .shared_dictionary = plain,
        };
        var ordinary_hq: Br.HqProfile = .{};
        var borrowed_hq: Br.HqProfile = .{};
        if (options.hq) |*active| active.profile = &ordinary_hq;
        const one_shot_plain = try Br.encodePlannedStreamWithOptionsAlloc(allocator, input, options);
        defer allocator.free(one_shot_plain);
        options.hq = hq;
        const reused_plain = try reusable_plain.encodeWithOptionsAlloc(allocator, input, options);
        defer allocator.free(reused_plain);
        options.shared_dictionary = view;
        if (options.hq) |*active| active.profile = &borrowed_hq;
        const one_shot = try Br.encodePlannedStreamWithOptionsAlloc(allocator, input, options);
        defer allocator.free(one_shot);
        try testing.expectEqualSlices(u8, one_shot_plain, one_shot);
        try expectDictionaryCopy(Br, input, one_shot, plain);
        if (hq != null) {
            try testing.expect(ordinary_hq.passes != 0 and borrowed_hq.passes != 0);
            try testing.expect(borrowed_hq.peak_working_memory < ordinary_hq.peak_working_memory);
        }
        options.hq = hq;
        const reused = try reusable_prepared.encodeWithOptionsAlloc(allocator, input, options);
        defer allocator.free(reused);
        try testing.expectEqualSlices(u8, reused_plain, reused);
        try expectDictionaryCopy(Br, input, reused, plain);

        var stream: Br.PlannedStreamChunksOptions = .{
            .quality = quality,
            .hq = hq,
            .window_bits = 16,
            .block_len = 96,
            .shared_dictionary = plain,
        };
        const chunked_plain = try Br.encodePlannedStreamChunksWithOptionsAlloc(allocator, &chunks, stream);
        defer allocator.free(chunked_plain);
        const incremental_plain = try incrementalWire(Br, input, stream);
        defer allocator.free(incremental_plain);
        stream.shared_dictionary = view;
        const chunked = try Br.encodePlannedStreamChunksWithOptionsAlloc(allocator, &chunks, stream);
        defer allocator.free(chunked);
        try testing.expectEqualSlices(u8, chunked_plain, chunked);
        try expectDictionaryCopy(Br, input, chunked, plain);
        const reused_chunked = try reusable_prepared.encodeChunksWithOptionsAlloc(allocator, &chunks, stream);
        defer allocator.free(reused_chunked);
        try testing.expectEqualSlices(u8, chunked_plain, reused_chunked);
        const incremental = try incrementalWire(Br, input, stream);
        defer allocator.free(incremental);
        try testing.expectEqualSlices(u8, incremental_plain, incremental);
        try expectDictionaryCopy(Br, input, incremental, plain);

        const reused_again = try reusable_prepared.encodeWithOptionsAlloc(allocator, input, options);
        defer allocator.free(reused_again);
        try testing.expectEqualSlices(u8, reused, reused_again);
        try testing.expectEqual(index_bytes, prepared.retainedCapacity());
    }
}

fn incrementalWire(comptime Br: type, input: []const u8, stream: Br.PlannedStreamChunksOptions) ![]u8 {
    var encoder = Br.IncrementalPlannedStreamEncoder.initWithOptions(allocator, .{ .stream = stream });
    defer encoder.deinit();
    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(allocator);
    var offset: usize = 0;
    var output: [5]u8 = undefined;
    while (offset < input.len) {
        const end = @min(offset + 17, input.len);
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
        try testing.expect(step.progress.output_written != 0);
    }
    return wire.toOwnedSlice(allocator);
}

fn expectDictionaryCopy(comptime Br: type, input: []const u8, wire: []const u8, plain: Br.SharedDictionary) !void {
    const decode: Br.DecodeOptions = .{ .shared_dictionary = plain };
    const summary = try Br.summarizeStreamWithOptions(wire, decode);
    try testing.expect(summary.shared_dictionary_copy_count != 0);
    const decoded = try Br.decodeStreamAllocExactSizeWithOptions(allocator, wire, input.len, decode);
    defer allocator.free(decoded);
    try testing.expectEqualSlices(u8, input, decoded);
}

fn budget(comptime Br: type, prepared: *const Br.PreparedEncodeDictionary) !void {
    var ordinary: Br.EncodeMemoryProfile = .{};
    var borrowed: Br.EncodeMemoryProfile = .{};
    var options: Br.PlannedEncodeOptions = .{
        .quality = 5,
        .window_bits = 16,
        .shared_dictionary = prepared.dictionary(),
        .memory_profile = &ordinary,
    };
    const expected = try Br.encodePlannedStreamWithOptionsAlloc(allocator, &raw_payload, options);
    defer allocator.free(expected);

    options.shared_dictionary = prepared.view();
    options.memory_profile = &borrowed;
    const wire = try Br.encodePlannedStreamWithOptionsAlloc(allocator, &raw_payload, options);
    defer allocator.free(wire);
    try testing.expectEqualSlices(u8, expected, wire);
    try testing.expect(ordinary.available and borrowed.available);
    try testing.expect(borrowed.peak_requested_bytes < ordinary.peak_requested_bytes);

    options.memory_profile = null;
    options.max_total_working_memory = borrowed.peak_requested_bytes;
    const capped = try Br.encodePlannedStreamWithOptionsAlloc(allocator, &raw_payload, options);
    defer allocator.free(capped);
    try testing.expectEqualSlices(u8, expected, capped);

    options.shared_dictionary = prepared.dictionary();
    try testing.expectError(error.WorkingMemoryLimitExceeded, Br.encodePlannedStreamWithOptionsAlloc(allocator, &raw_payload, options));
}

fn preparationFailures(
    comptime Br: type,
    serialized: *const Br.SerializedSharedDictionary,
    prepared: *const Br.PreparedEncodeDictionary,
) !void {
    const too_many: [16][]const u8 = @splat("");
    try testing.expectError(error.InvalidBlockPlan, Br.PreparedEncodeDictionary.init(allocator, .{ .raw_prefixes = &too_many }));
    const Failures = struct {
        fn prepare(failing: std.mem.Allocator, dictionary: Br.SharedDictionary) !void {
            var owner = try Br.PreparedEncodeDictionary.init(failing, dictionary);
            defer owner.deinit();
        }
    };
    const combined: Br.SharedDictionary = .{ .raw_prefixes = &.{&raw_payload}, .serialized = serialized };
    try testing.checkAllAllocationFailures(allocator, Failures.prepare, .{combined});

    const view = prepared.view();
    var copied_prefix = raw_payload[0..35].*;
    var mismatched_prefixes = view.raw_prefixes[0..3].*;
    mismatched_prefixes[0] = &copied_prefix;
    var mismatched = view;
    mismatched.raw_prefixes = &mismatched_prefixes;
    try testing.expectError(error.InvalidBlockPlan, Br.encodePlannedStreamWithOptionsAlloc(
        allocator,
        &raw_payload,
        .{ .quality = 5, .shared_dictionary = mismatched },
    ));
}

fn writableOverlaps(comptime Br: type) !void {
    var output: [512]u8 = @splat(0xa5);
    @memcpy(output[64..][0..raw_payload.len], &raw_payload);
    const before = output;
    var prepared = try Br.PreparedEncodeDictionary.init(
        allocator,
        .{ .raw_prefixes = &.{output[64..][0..raw_payload.len]} },
    );
    defer prepared.deinit();
    const view = prepared.view();
    for ([_]bool{ false, true }) |tracked| {
        var profile: Br.EncodeMemoryProfile = .{};
        var reusable = Br.PlannedStreamEncoder.init(allocator);
        defer reusable.deinit();
        const stream: Br.PlannedStreamChunksOptions = .{
            .quality = 5,
            .shared_dictionary = view,
            .memory_profile = if (tracked) &profile else null,
        };
        const chunks = [_][]const u8{&raw_payload};
        try testing.expectError(error.InvalidBlockPlan, reusable.encodeChunksWithOptionsInto(&chunks, &output, stream));
        try testing.expectError(error.InvalidBlockPlan, Br.encodePlannedStreamWithOptionsInto(
            &raw_payload,
            &output,
            .{
                .quality = 10,
                .hq = .{},
                .shared_dictionary = view,
                .memory_profile = if (tracked) &profile else null,
            },
        ));
        try testing.expectEqualSlices(u8, &before, &output);

        var incremental = Br.IncrementalPlannedStreamEncoder.initWithOptions(allocator, .{ .stream = stream });
        defer incremental.deinit();
        try testing.expectError(error.InvalidBlockPlan, incremental.step(&raw_payload, &output));
        try testing.expectEqualSlices(u8, &before, &output);
        var separate_output: [32]u8 = undefined;
        try testing.expect((try incremental.step(&raw_payload, &separate_output)).progress.input_read != 0);
    }

    var encoded_backing: [256]u8 = @splat(0xa5);
    @memcpy(encoded_backing[64..][0..serialized_fixture.len], &serialized_fixture);
    const encoded_before = encoded_backing;
    const serialized = try Br.parseSerializedSharedDictionary(encoded_backing[64..][0..serialized_fixture.len]);
    var static = try Br.PreparedEncodeDictionary.init(allocator, .{
        .serialized = &serialized,
        .append_serialized_prefix = false,
    });
    defer static.deinit();
    try testing.expectError(error.InvalidBlockPlan, Br.encodePlannedStreamWithOptionsInto(
        serialized_word ** 4,
        &encoded_backing,
        .{ .quality = 5, .shared_dictionary = static.view() },
    ));
    try testing.expectEqualSlices(u8, &encoded_before, &encoded_backing);
}
