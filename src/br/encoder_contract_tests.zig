//! Encoder and dictionary contract tests moved verbatim from `br.zig`.
//! Private infrastructure is reached through `br.BrTestSupport` as `S`;
//! public declarations through `br.`. Test names and bodies are otherwise
//! unchanged.
const std = @import("std");
const br = @import("../br.zig");
const S = br.BrTestSupport;

test "Brotli distance context trees round trip across copy-length contexts" {
    const allocator = std.testing.allocator;
    const literal_len = 256;
    const samples_per_context = 32;
    var payload: std.ArrayList(u8) = .empty;
    defer payload.deinit(allocator);
    try payload.ensureTotalCapacity(allocator, literal_len + 4 * samples_per_context * 5);
    for (0..literal_len) |value| try payload.append(allocator, @intCast(value));
    var commands: std.ArrayList(S.command_plan.Command) = .empty;
    defer commands.deinit(allocator);
    // A Brotli command always carries a copy length; the opening command both
    // inserts the base literals and starts the first context.
    try payload.append(allocator, payload.items[literal_len - 1]);
    try payload.append(allocator, payload.items[literal_len]);
    try commands.append(allocator, .{
        .insert_start = 0,
        .insert_len = literal_len,
        .copy_len = 2,
        .distance = 1,
        .has_copy = true,
    });
    var used: [4]usize = @splat(0);
    for (0..4 * samples_per_context) |sample| {
        const context = sample % 4;
        const copy_len: usize = switch (context) {
            0 => 2,
            1 => 3,
            2 => 4,
            else => 5,
        };
        const distance = 1 + context * samples_per_context + (used[context] % samples_per_context);
        used[context] += 1;
        const start = payload.items.len - distance;
        for (0..copy_len) |index| try payload.append(allocator, payload.items[start + index]);
        try commands.append(allocator, .{
            .insert_start = payload.items.len - copy_len,
            .insert_len = 0,
            .copy_len = copy_len,
            .distance = distance,
            .has_copy = true,
        });
    }
    var plain_stats: S.encoder_stats.PlannedEncodeStats = .{};
    const plain = try S.encodeCommandPlanWithOptionsAlloc(allocator, payload.items, commands.items, null, &plain_stats, .{});
    defer allocator.free(plain);
    const plain_decoded = try br.decodeStreamAlloc(allocator, plain);
    defer allocator.free(plain_decoded);
    try std.testing.expectEqualSlices(u8, payload.items, plain_decoded);
    var context_stats: S.encoder_stats.PlannedEncodeStats = .{};
    const contextual = try S.encodeCommandPlanWithOptionsAlloc(allocator, payload.items, commands.items, null, &context_stats, .{
        .distance_context_trees = true,
    });
    defer allocator.free(contextual);
    // Disjoint distance ranges per copy-length context make the partitioned
    // trees smaller than one shared tree, so a context plan must be emitted.
    try std.testing.expect(!std.mem.eql(u8, plain, contextual));
    try std.testing.expect(contextual.len <= plain.len);
    const decoded = try br.decodeStreamAlloc(allocator, contextual);
    defer allocator.free(decoded);
    try std.testing.expectEqualSlices(u8, payload.items, decoded);
}

test "Brotli distance context trees emit single-symbol trees for unused contexts" {
    const allocator = std.testing.allocator;
    const payload = "abcdefgh" ++ "abc" ++ "abc" ++ "abcd";
    const commands = [_]S.command_plan.Command{
        .{ .insert_start = 0, .insert_len = 8, .copy_len = 3, .distance = 8, .has_copy = true },
        .{ .insert_start = 11, .insert_len = 0, .copy_len = 3, .distance = 11, .has_copy = true },
        .{ .insert_start = 14, .insert_len = 0, .copy_len = 4, .distance = 14, .has_copy = true },
    };
    var stats: S.encoder_stats.PlannedEncodeStats = .{};
    const contextual = try S.encodeCommandPlanWithOptionsAlloc(allocator, payload, &commands, null, &stats, .{
        .distance_context_trees = true,
    });
    defer allocator.free(contextual);
    const decoded = try br.decodeStreamAlloc(allocator, contextual);
    defer allocator.free(decoded);
    try std.testing.expectEqualStrings(payload, decoded);
}

test "Brotli large-window distance context trees round trip" {
    const allocator = std.testing.allocator;
    const literal_len = 256;
    const samples_per_context = 32;
    var payload: std.ArrayList(u8) = .empty;
    defer payload.deinit(allocator);
    try payload.ensureTotalCapacity(allocator, literal_len + 4 * samples_per_context * 5);
    for (0..literal_len) |value| try payload.append(allocator, @intCast(value));
    var commands: std.ArrayList(S.command_plan.Command) = .empty;
    defer commands.deinit(allocator);
    try payload.append(allocator, payload.items[literal_len - 1]);
    try payload.append(allocator, payload.items[literal_len]);
    try commands.append(allocator, .{
        .insert_start = 0,
        .insert_len = literal_len,
        .copy_len = 2,
        .distance = 1,
        .has_copy = true,
    });
    var used: [4]usize = @splat(0);
    for (0..4 * samples_per_context) |sample| {
        const context = sample % 4;
        const copy_len: usize = switch (context) {
            0 => 2,
            1 => 3,
            2 => 4,
            else => 5,
        };
        const distance = 1 + context * samples_per_context + (used[context] % samples_per_context);
        used[context] += 1;
        const start = payload.items.len - distance;
        for (0..copy_len) |index| try payload.append(allocator, payload.items[start + index]);
        try commands.append(allocator, .{
            .insert_start = payload.items.len - copy_len,
            .insert_len = 0,
            .copy_len = copy_len,
            .distance = distance,
            .has_copy = true,
        });
    }
    var stats: S.encoder_stats.PlannedEncodeStats = .{};
    const contextual = try S.encodeCommandPlanWithOptionsAlloc(allocator, payload.items, commands.items, null, &stats, .{
        .large_window = true,
        .window_bits = 17,
        .distance_context_trees = true,
    });
    defer allocator.free(contextual);
    const decoded = try br.decodeStreamAllocWithOptions(allocator, contextual, .{ .allow_large_window = true });
    defer allocator.free(decoded);
    try std.testing.expectEqualSlices(u8, payload.items, decoded);
}

test "br same-last distance recoding is byte-monotonic and preserves the ring" {
    const payload = "a" ** 500;
    var commands: [100]S.command_plan.Command = undefined;
    commands[0] = .{ .insert_start = 0, .insert_len = 100, .copy_len = 4, .distance = 100, .has_copy = true };
    for (commands[1..], 1..) |*command, index| command.* = .{
        .insert_start = 100 + index * 4,
        .insert_len = 0,
        .copy_len = 4,
        .distance = 100,
        .has_copy = true,
    };
    var baseline_stats: S.encoder_stats.PlannedEncodeStats = .{};
    const baseline = try S.encodeCommandPlanWithOptionsAlloc(std.testing.allocator, payload, &commands, null, &baseline_stats, .{
        .optimize_same_last_distance = false,
    });
    defer std.testing.allocator.free(baseline);
    var optimized_stats: S.encoder_stats.PlannedEncodeStats = .{};
    const optimized = try S.encodeCommandPlanWithOptionsAlloc(std.testing.allocator, payload, &commands, null, &optimized_stats, .{});
    defer std.testing.allocator.free(optimized);
    try std.testing.expect(optimized.len < baseline.len);
    const decoded = try br.decodeStreamAlloc(std.testing.allocator, optimized);
    defer std.testing.allocator.free(decoded);
    try std.testing.expectEqualSlices(u8, payload, decoded);
}

test "br same-last distance recoding keeps an unprofitable wire unchanged" {
    const payload = "abcd" ** 64;
    var commands: [63]S.command_plan.Command = undefined;
    commands[0] = .{ .insert_start = 0, .insert_len = 4, .copy_len = 4, .distance = 4, .has_copy = true };
    for (commands[1..], 1..) |*command, index| command.* = .{
        .insert_start = (index + 1) * 4,
        .insert_len = 0,
        .copy_len = 4,
        .distance = 4,
        .has_copy = true,
    };
    var stats: S.encoder_stats.PlannedEncodeStats = .{};
    const baseline = try S.encodeCommandPlanWithOptionsAlloc(std.testing.allocator, payload, &commands, null, &stats, .{
        .optimize_same_last_distance = false,
    });
    defer std.testing.allocator.free(baseline);
    const optimized = try S.encodeCommandPlanWithOptionsAlloc(std.testing.allocator, payload, &commands, null, &stats, .{});
    defer std.testing.allocator.free(optimized);
    try std.testing.expectEqualSlices(u8, baseline, optimized);
}

test "br planned wire encodes a two-type literal entropy split" {
    var payload: [4096]u8 = undefined;
    var state: u32 = 0x1234_5678;
    for (&payload, 0..) |*byte, i| {
        state = state *% 1_664_525 +% 1_013_904_223;
        const nibble: u8 = @truncate(state >> 28);
        byte.* = if (i < payload.len / 4) nibble else 240 + nibble;
    }
    const commands = [_]S.command_plan.Command{.{ .insert_start = 0, .insert_len = payload.len }};
    var stats: S.encoder_stats.PlannedEncodeStats = .{};
    const baseline = try S.encodeCommandPlanWithOptionsAlloc(std.testing.allocator, &payload, &commands, null, &stats, .{});
    defer std.testing.allocator.free(baseline);
    const split = try S.encodeCommandPlanWithOptionsAlloc(std.testing.allocator, &payload, &commands, null, &stats, .{
        .literal_split = .{ .split = payload.len / 4, .savings_bits = 0 },
    });
    defer std.testing.allocator.free(split);

    try std.testing.expect(split.len + 256 < baseline.len);
    const summary = try br.summarizeStream(split);
    try std.testing.expectEqual(@as(usize, 2), summary.max_literal_block_types);
    try std.testing.expectEqual(@as(usize, 2), summary.max_literal_context_trees);
    const decoded = try br.decodeStreamAllocExactSize(std.testing.allocator, split, payload.len);
    defer std.testing.allocator.free(decoded);
    try std.testing.expectEqualSlices(u8, &payload, decoded);
}

test "br adaptive literal split writes all 256 types and context trees" {
    const fixture = try br.IncrementalTestSupport.encodeMaximumAdaptiveLiteralTypes(std.testing.allocator);
    defer std.testing.allocator.free(fixture.encoded);
    defer std.testing.allocator.free(fixture.payload);
    const summary = try br.summarizeStream(fixture.encoded);
    try std.testing.expectEqual(@as(usize, 256), summary.max_literal_block_types);
    try std.testing.expectEqual(@as(usize, 256), summary.max_literal_context_trees);
    const decoded = try br.decodeStreamAllocExactSize(
        std.testing.allocator,
        fixture.encoded,
        fixture.payload.len,
    );
    defer std.testing.allocator.free(decoded);
    try std.testing.expectEqualSlices(u8, fixture.payload, decoded);
}

test "br joint literal plan writes dynamic 256-type context map" {
    const fixture = try br.IncrementalTestSupport.encodeMaximumJointLiteralContexts(std.testing.allocator);
    defer std.testing.allocator.free(fixture.encoded);
    defer std.testing.allocator.free(fixture.payload);
    const summary = try br.summarizeStream(fixture.encoded);
    try std.testing.expectEqual(@as(usize, 256), summary.max_literal_block_types);
    try std.testing.expectEqual(@as(usize, 256), summary.max_literal_context_trees);
    const decoded = try br.decodeStreamAllocExactSize(
        std.testing.allocator,
        fixture.encoded,
        fixture.payload.len,
    );
    defer std.testing.allocator.free(decoded);
    try std.testing.expectEqualSlices(u8, fixture.payload, decoded);
}

test "br record ratio uses one literal context tree" {
    var payload: [32 * 128]u8 = undefined;
    var row: [128]u8 = undefined;
    @memset(&row, 'a');
    row[127] = '\n';
    var state: u32 = 0x9e37_79b9;
    for (0..32) |row_index| {
        const output = payload[row_index * row.len ..][0..row.len];
        @memcpy(output, &row);
        for (0..8) |mutation| {
            state = state *% 1_664_525 +% 1_013_904_223;
            const column = (mutation * 11 + 4) % (row.len - 1);
            output[column] = 32 + @as(u8, @truncate((state >> 16) % 95));
        }
    }
    const encoded = try br.encodePlannedStreamRatioAlloc(std.testing.allocator, &payload);
    defer std.testing.allocator.free(encoded);
    const summary = try br.summarizeStream(encoded);
    try std.testing.expectEqual(@as(usize, 1), summary.max_literal_block_types);
    try std.testing.expectEqual(@as(usize, 1), summary.max_literal_context_trees);
    const decoded = try br.decodeStreamAllocExactSize(std.testing.allocator, encoded, payload.len);
    defer std.testing.allocator.free(decoded);
    try std.testing.expectEqualSlices(u8, &payload, decoded);
}

test "br stored stream rejects malformed metadata meta-blocks" {
    var reserved_bad: std.ArrayList(u8) = .empty;
    defer reserved_bad.deinit(std.testing.allocator);
    var writer = S.BitWriter{ .out = &reserved_bad };
    try S.writeWindowBits(std.testing.allocator, &writer, br.default_window_bits);
    try writer.writeBits(std.testing.allocator, 0, 1); // ISLAST = false.
    try writer.writeBits(std.testing.allocator, 0b11, 2); // MNIBBLES = 0.
    try writer.writeBits(std.testing.allocator, 1, 1); // reserved, invalid.
    try writer.writeBits(std.testing.allocator, 0, 2);
    try std.testing.expectError(error.CorruptFrame, br.decodedStreamSize(reserved_bad.items));

    var truncated = try br.encodeStoredStreamWithOptionsAlloc(std.testing.allocator, "", .{ .metadata = "metadata" });
    defer std.testing.allocator.free(truncated);
    try std.testing.expectError(error.TruncatedFrame, br.decodedStreamSize(truncated[0 .. truncated.len - 1]));
}

test "br fast bit reader preserves tail lookup symbols and positions" {
    // A dense literal table deliberately cannot host the in-tail lookup, so
    // use the same sparse high-tree shape exercised by production.
    var literal_frequencies: [256]u32 = @splat(0);
    for (0..64) |symbol| literal_frequencies[symbol] = @intCast(65 - symbol);
    const sparse_literal_lengths = S.huffman.treeCodeLengths(256, &literal_frequencies, S.huffman.max_code_bits);
    var saw_long_literal = false;
    for (sparse_literal_lengths) |bits| saw_long_literal = saw_long_literal or bits > 8;
    try std.testing.expect(saw_long_literal);
    var literal_table = try S.huffman.HuffmanTable(256).init(&sparse_literal_lengths);
    try std.testing.expect(literal_table.buildTailLookup8());
    const literal_encoder = try S.huffman.HuffmanTable(256).Encoder.init(&sparse_literal_lengths);

    const auxiliary_lengths = [_]u4{8} ** 192 ++ [_]u4{9} ** 64 ++ [_]u4{10} ** 128 ++ [_]u4{0} ** 320;
    var auxiliary_table = try S.huffman.HuffmanTable(704).init(&auxiliary_lengths);
    try std.testing.expect(auxiliary_table.buildTailLookup9());
    const auxiliary_encoder = try S.huffman.HuffmanTable(704).Encoder.init(&auxiliary_lengths);

    var writer: S.bitstream.BitWriter = .{};
    defer writer.deinit(std.testing.allocator);
    try writer.writeBits(std.testing.allocator, 0b101, 3);
    for (0..64) |symbol| try literal_encoder.writeSymbol(&writer, std.testing.allocator, symbol);
    for (0..384) |symbol| try auxiliary_encoder.writeSymbol(&writer, std.testing.allocator, symbol);
    const encoded = try writer.toOwnedSlice(std.testing.allocator);
    defer std.testing.allocator.free(encoded);

    var scalar = S.bitstream.BitReader.init(encoded);
    try scalar.skipBits(3);
    var fast = S.fast_bit_reader.Reader.initFrom(scalar);
    for (0..64) |_|
        try std.testing.expectEqual(try literal_table.decodeValueTailLookup8(&scalar), try literal_table.decodeValueTailLookup8(&fast));
    var fixed_scalar = scalar;
    var fixed_fast = fast;
    for (0..384) |_|
        try std.testing.expectEqual(try auxiliary_table.decodeValueTailLookup9(&scalar), try auxiliary_table.decodeValueTailLookup9(&fast));
    for (0..384) |_|
        try std.testing.expectEqual(try auxiliary_table.decodeValueTailLookup9(&fixed_scalar), try auxiliary_table.decodeValueTailLookup9Fixed(&fixed_fast));
    try std.testing.expectEqual(scalar.bitPosition(), fast.bitPosition());
    try std.testing.expectEqual(scalar.bitPosition(), fixed_fast.bitPosition());
    fast.syncTo(&scalar);
    try std.testing.expectEqual(fast.bitPosition(), scalar.bitPosition());

    const short = try S.huffman.HuffmanTable(704).init(&([_]u4{9} ++ [_]u4{0} ** 703));
    var short_lookup = short;
    try std.testing.expect(short_lookup.buildTailLookup9());
    var short_scalar = S.bitstream.BitReader.initBitLength(&.{0}, 8);
    var short_fast = S.fast_bit_reader.Reader.initFrom(short_scalar);
    try std.testing.expectError(error.TruncatedFrame, short_lookup.decodeValueTailLookup9(&short_scalar));
    try std.testing.expectError(error.TruncatedFrame, short_lookup.decodeValueTailLookup9(&short_fast));
    try std.testing.expectEqual(short_scalar.bitPosition(), short_fast.bitPosition());
}

test "br planned writer emits arbitrary four eight sixteen and sixty-four tree literal context maps" {
    var input: [512]u8 = undefined;
    for (&input, 0..) |*byte, index| byte.* = @truncate(index * 73 + index / 7);
    var context_map: [64]u8 = undefined;
    for ([_]u7{ 4, 8, 16, 64 }) |tree_count| {
        for (&context_map, 0..) |*tree, context| tree.* = @intCast(context % tree_count);
        const encoded = try br.IncrementalTestSupport.encodeLiteralContextMap(
            std.testing.allocator,
            &input,
            S.literal_context.mode_lsb6,
            tree_count,
            context_map,
        );
        defer std.testing.allocator.free(encoded);
        const summary = try br.summarizeStream(encoded);
        try std.testing.expectEqual(@as(usize, tree_count), summary.max_literal_context_trees);
        try std.testing.expectEqual(input.len, summary.literal_context_mode_bytes[S.literal_context.mode_lsb6]);
        const decoded = try br.decodeStreamAlloc(std.testing.allocator, encoded);
        defer std.testing.allocator.free(decoded);
        try std.testing.expectEqualSlices(u8, &input, decoded);
    }

    var missing_tree: [64]u8 = @splat(0);
    try std.testing.expectError(
        error.InvalidBlockPlan,
        br.IncrementalTestSupport.encodeLiteralContextMap(
            std.testing.allocator,
            &input,
            S.literal_context.mode_lsb6,
            4,
            missing_tree,
        ),
    );
    missing_tree[0] = 4;
    try std.testing.expectError(
        error.InvalidBlockPlan,
        br.IncrementalTestSupport.encodeLiteralContextMap(
            std.testing.allocator,
            &input,
            S.literal_context.mode_lsb6,
            4,
            missing_tree,
        ),
    );
}

test "br RAW shared dictionary decodes upstream compound fixture across public APIs" {
    const frame = [_]u8{ 0xa1, 0xa8, 0x00, 0xc0, 0x2f, 0x01, 0x10, 0xc4, 0x44, 0x09, 0x00 };
    const expected = "Kot lomom kolol slona!";
    const without_dictionary = try br.decodeStreamAlloc(std.testing.allocator, &frame);
    defer std.testing.allocator.free(without_dictionary);
    try std.testing.expectEqualSlices(u8, "alternate\" type=\"appli", without_dictionary);

    const one_options = br.DecodeOptions{
        .shared_dictionary = .{ .raw_prefixes = &.{expected} },
    };
    const one = try br.decodeStreamAllocWithOptions(std.testing.allocator, &frame, one_options);
    defer std.testing.allocator.free(one);
    try std.testing.expectEqualSlices(u8, expected, one);

    const two_options = br.DecodeOptions{
        .shared_dictionary = .{ .raw_prefixes = &.{ expected[0..13], expected[13..] } },
    };
    const exact = try br.decodeStreamAllocExactSizeWithOptions(std.testing.allocator, &frame, expected.len, two_options);
    defer std.testing.allocator.free(exact);
    try std.testing.expectEqualSlices(u8, expected, exact);

    var into: [expected.len]u8 = undefined;
    try std.testing.expectEqual(expected.len, try br.decodeStreamIntoExactSizeWithOptions(&frame, &into, expected.len, two_options));
    try std.testing.expectEqualSlices(u8, expected, &into);

    var appended: std.ArrayList(u8) = .empty;
    defer appended.deinit(std.testing.allocator);
    try appended.appendSlice(std.testing.allocator, "prefix:");
    try std.testing.expectEqual(expected.len, try br.decodeStreamAppendWithOptions(std.testing.allocator, &appended, &frame, two_options));
    try std.testing.expectEqualSlices(u8, "prefix:" ++ expected, appended.items);

    const chunks = [_][]const u8{ frame[0..1], frame[1..7], frame[7..] };
    var compressed_scratch: [frame.len]u8 = undefined;
    const chunked = try br.decodeStreamChunksAllocWithOptions(std.testing.allocator, &chunks, &compressed_scratch, two_options);
    defer std.testing.allocator.free(chunked);
    try std.testing.expectEqualSlices(u8, expected, chunked);

    const summary = try br.summarizeStreamWithOptions(&frame, two_options);
    try std.testing.expect(summary.uses_shared_dictionary);
    try std.testing.expectEqual(@as(usize, 1), summary.shared_dictionary_copy_count);
    try std.testing.expectEqual(expected.len, summary.shared_dictionary_bytes);
    try std.testing.expectEqual(@as(usize, 0), summary.static_dictionary_copy_count);
}

test "br RAW shared dictionary progressive decoder resumes across prefix and output boundaries" {
    const frame = [_]u8{ 0xa1, 0xa8, 0x00, 0xc0, 0x2f, 0x01, 0x10, 0xc4, 0x44, 0x09, 0x00 };
    const expected = "Kot lomom kolol slona!";
    const decode_options = br.DecodeOptions{
        .shared_dictionary = .{ .raw_prefixes = &.{ expected[0..4], "", expected[4..13], expected[13..] } },
    };
    var history: [32]u8 = undefined;
    var decoder = br.IncrementalCopyStreamDecoder.initWithOptions(&history, .{
        .expected_output_len = expected.len,
        .max_output_len = expected.len,
        .decode = decode_options,
    });
    var output: [expected.len]u8 = undefined;
    var input_offset: usize = 0;
    var output_offset: usize = 0;
    while (decoder.snapshot().phase != .done) {
        const input_end = @min(frame.len, input_offset + 1);
        const output_end = @min(output.len, output_offset + 1);
        const step = try decoder.step(frame[input_offset..input_end], output[output_offset..output_end]);
        input_offset += step.progress.input_read;
        output_offset += step.progress.output_written;
        if (step.status == .need_input) try std.testing.expect(input_offset < frame.len);
        if (step.status == .need_output) try std.testing.expect(output_offset < output.len);
    }
    try decoder.finish();
    try std.testing.expectEqual(frame.len, input_offset);
    try std.testing.expectEqual(expected.len, output_offset);
    try std.testing.expectEqualSlices(u8, expected, &output);
}

test "br serialized shared dictionary decodes contextual static references across public APIs" {
    var serialized_bytes: std.ArrayList(u8) = .empty;
    defer serialized_bytes.deinit(std.testing.allocator);
    try serialized_bytes.appendSlice(std.testing.allocator, &.{
        0x91, 0x00,
        3, 'r', 'a', 'w', // serialized RAW prefix
        1, // custom word lists
    });
    var bits: [28]u8 = @splat(0);
    bits[5 - S.serialized_dictionary.min_word_len] = 1;
    try serialized_bytes.appendSlice(std.testing.allocator, &bits);
    try serialized_bytes.appendSlice(std.testing.allocator, "helloworld");
    try serialized_bytes.appendSlice(std.testing.allocator, &.{
        1, // custom transform lists
        1, 0, // prefix/suffix table length
        0, // empty stringlet
        1, // transform count
        0, 0, 0, // identity
        1, // dictionary count
        0, 0, // custom words and transforms
        0, // context map disabled
    });
    const serialized = try br.parseSerializedSharedDictionary(serialized_bytes.items);
    const dictionary = br.SharedDictionary{ .serialized = &serialized };
    const options = br.DecodeOptions{ .shared_dictionary = dictionary };

    const expected = "hello";
    const commands = [_]S.command_plan.Command{.{
        .insert_start = 0,
        .insert_len = 0,
        .copy_len = expected.len,
        .has_copy = true,
        .source = .static,
        .dictionary_output_len = expected.len,
        .dictionary_address = 0,
    }};
    var stats: S.encoder_stats.PlannedEncodeStats = .{};
    const frame = try S.encodeCommandPlanWithOptionsAlloc(
        std.testing.allocator,
        expected,
        &commands,
        null,
        &stats,
        .{ .compound_dictionary_size = serialized.raw_prefix.len },
    );
    defer std.testing.allocator.free(frame);

    const decoded = try br.decodeStreamAllocExactSizeWithOptions(
        std.testing.allocator,
        frame,
        expected.len,
        options,
    );
    defer std.testing.allocator.free(decoded);
    try std.testing.expectEqualSlices(u8, expected, decoded);

    var into: [expected.len]u8 = undefined;
    try std.testing.expectEqual(
        expected.len,
        try br.decodeStreamIntoExactSizeWithOptions(frame, &into, expected.len, options),
    );
    try std.testing.expectEqualSlices(u8, expected, &into);

    var appended: std.ArrayList(u8) = .empty;
    defer appended.deinit(std.testing.allocator);
    try appended.appendSlice(std.testing.allocator, "prefix:");
    try std.testing.expectEqual(
        expected.len,
        try br.decodeStreamAppendWithOptions(
            std.testing.allocator,
            &appended,
            frame,
            options,
        ),
    );
    try std.testing.expectEqualSlices(u8, "prefix:" ++ expected, appended.items);

    const chunks = [_][]const u8{ frame[0..1], frame[1 .. frame.len - 1], frame[frame.len - 1 ..] };
    var compressed_scratch: [64]u8 = undefined;
    const chunked = try br.decodeStreamChunksAllocWithOptions(
        std.testing.allocator,
        &chunks,
        &compressed_scratch,
        options,
    );
    defer std.testing.allocator.free(chunked);
    try std.testing.expectEqualSlices(u8, expected, chunked);

    const summary = try br.summarizeStreamWithOptions(frame, options);
    try std.testing.expect(summary.uses_shared_dictionary);
    try std.testing.expectEqual(@as(usize, 1), summary.shared_dictionary_copy_count);
    try std.testing.expectEqual(expected.len, summary.shared_dictionary_bytes);
    try std.testing.expectEqual(@as(usize, 0), summary.static_dictionary_copy_count);

    var history: [32]u8 = undefined;
    var progressive = br.IncrementalCopyStreamDecoder.initWithOptions(&history, .{
        .expected_output_len = expected.len,
        .max_output_len = expected.len,
        .decode = options,
    });
    var progressive_output: [expected.len]u8 = undefined;
    var input_offset: usize = 0;
    var output_offset: usize = 0;
    while (progressive.snapshot().phase != .done) {
        const input_end = @min(frame.len, input_offset + 1);
        const output_end = @min(progressive_output.len, output_offset + 1);
        const step = try progressive.step(
            frame[input_offset..input_end],
            progressive_output[output_offset..output_end],
        );
        input_offset += step.progress.input_read;
        output_offset += step.progress.output_written;
        if (step.status == .need_input)
            try std.testing.expect(input_offset < frame.len);
        if (step.status == .need_output)
            try std.testing.expect(output_offset < progressive_output.len);
    }
    try progressive.finish();
    try std.testing.expectEqualSlices(u8, expected, &progressive_output);

    var owned = br.IncrementalStreamDecoder.initWithOptions(
        std.testing.allocator,
        .{
            .expected_compressed_len = frame.len,
            .expected_output_len = expected.len,
            .max_output_len = expected.len,
            .decode = options,
        },
    );
    defer owned.deinit();
    var owned_output: [expected.len]u8 = undefined;
    input_offset = 0;
    output_offset = 0;
    while (owned.snapshot().phase != .done) {
        const input_end = @min(frame.len, input_offset + 1);
        const output_end = @min(owned_output.len, output_offset + 1);
        const step = try owned.step(
            frame[input_offset..input_end],
            owned_output[output_offset..output_end],
        );
        input_offset += step.progress.input_read;
        output_offset += step.progress.output_written;
    }
    try owned.finish();
    try std.testing.expectEqualSlices(u8, expected, &owned_output);

    const reencoded = try br.encodePlannedStreamWithOptionsAlloc(
        std.testing.allocator,
        expected,
        .{ .shared_dictionary = dictionary },
    );
    defer std.testing.allocator.free(reencoded);
    const redecoded = try br.decodeStreamAllocExactSizeWithOptions(
        std.testing.allocator,
        reencoded,
        expected.len,
        options,
    );
    defer std.testing.allocator.free(redecoded);
    try std.testing.expectEqualSlices(u8, expected, redecoded);
}

test "br serialized shared dictionary selects custom words from output context" {
    var serialized_bytes: std.ArrayList(u8) = .empty;
    defer serialized_bytes.deinit(std.testing.allocator);
    try serialized_bytes.appendSlice(std.testing.allocator, &.{
        0x91, 0x00, 0, // magic and empty RAW prefix
        2, // custom word lists
    });
    var bits: [28]u8 = @splat(0);
    bits[4 - S.serialized_dictionary.min_word_len] = 1;
    try serialized_bytes.appendSlice(std.testing.allocator, &bits);
    try serialized_bytes.appendSlice(std.testing.allocator, "red!xxxx");
    try serialized_bytes.appendSlice(std.testing.allocator, &bits);
    try serialized_bytes.appendSlice(std.testing.allocator, "bluezzzz");
    try serialized_bytes.appendSlice(std.testing.allocator, &.{
        1, // custom transform lists
        1, 0, // prefix/suffix table length
        0, // empty stringlet
        1, // transform count
        0, 0, 0, // identity
        2, // dictionary count
        0, 0, // dictionary 0: red words
        1, 0, // dictionary 1: blue words
        1, // context map enabled
    });
    var context_map: [64]u8 = @splat(0);
    // For a preceding 'a' and implicit zero second-previous byte, these are
    // the possible contexts under the four RFC literal context modes. Keeping
    // all mapped to dictionary 1 makes the fixture independent of the writer's
    // selected mode while still proving that decoded history is consulted.
    context_map[24] = 1;
    context_map[33] = 1;
    context_map[56] = 1;
    try serialized_bytes.appendSlice(std.testing.allocator, &context_map);

    const serialized = try br.parseSerializedSharedDictionary(serialized_bytes.items);
    const options = br.DecodeOptions{
        .shared_dictionary = .{ .serialized = &serialized },
    };
    const cases = [_][]const u8{ " red!", "ablue" };
    for (cases) |expected| {
        const commands = [_]S.command_plan.Command{.{
            .insert_start = 0,
            .insert_len = 1,
            .copy_len = 4,
            .has_copy = true,
            .source = .static,
            .dictionary_output_len = 4,
            .dictionary_address = 0,
        }};
        var stats: S.encoder_stats.PlannedEncodeStats = .{};
        const frame = try S.encodeCommandPlanWithOptionsAlloc(
            std.testing.allocator,
            expected,
            &commands,
            null,
            &stats,
            .{},
        );
        defer std.testing.allocator.free(frame);
        const decoded = try br.decodeStreamAllocExactSizeWithOptions(
            std.testing.allocator,
            frame,
            expected.len,
            options,
        );
        defer std.testing.allocator.free(decoded);
        try std.testing.expectEqualSlices(u8, expected, decoded);

        const summary = try br.summarizeStreamWithOptions(frame, options);
        try std.testing.expect(summary.uses_shared_dictionary);
        try std.testing.expectEqual(@as(usize, 1), summary.shared_dictionary_copy_count);
        try std.testing.expectEqual(@as(usize, 4), summary.shared_dictionary_bytes);
    }
}

test "br serialized shared dictionary encodes across planned ownership models" {
    const dictionary_word = "abcdefghijklmnopqrstuvwxyz12345";
    const payload = dictionary_word ** 8;
    var serialized_bytes: std.ArrayList(u8) = .empty;
    defer serialized_bytes.deinit(std.testing.allocator);
    try serialized_bytes.appendSlice(std.testing.allocator, &.{
        0x91, 0x00, 0, // magic and empty RAW prefix
        1, // custom word lists
    });
    var bits: [28]u8 = @splat(0);
    bits[dictionary_word.len - S.serialized_dictionary.min_word_len] = 1;
    try serialized_bytes.appendSlice(std.testing.allocator, &bits);
    try serialized_bytes.appendSlice(std.testing.allocator, dictionary_word);
    try serialized_bytes.appendSlice(std.testing.allocator, "9876543210ZYXWVUTSRQPONMLKJIHGF");
    try serialized_bytes.appendSlice(std.testing.allocator, &.{
        1, // custom transform lists
        1, 0, 0, // one empty stringlet
        1, 0, 0, 0, // one identity transform
        1, 0, 0, // one custom/custom dictionary choice
        0, // context map disabled
    });
    const serialized = try br.parseSerializedSharedDictionary(serialized_bytes.items);
    const shared = br.SharedDictionary{ .serialized = &serialized };
    const decode_options = br.DecodeOptions{ .shared_dictionary = shared };

    const one_shot = try br.encodePlannedStreamWithOptionsAlloc(
        std.testing.allocator,
        payload,
        .{ .level = .fast, .shared_dictionary = shared },
    );
    defer std.testing.allocator.free(one_shot);
    const one_shot_summary = try br.summarizeStreamWithOptions(
        one_shot,
        decode_options,
    );
    try std.testing.expect(one_shot_summary.shared_dictionary_copy_count > 0);
    const one_shot_decoded = try br.decodeStreamAllocExactSizeWithOptions(
        std.testing.allocator,
        one_shot,
        payload.len,
        decode_options,
    );
    defer std.testing.allocator.free(one_shot_decoded);
    try std.testing.expectEqualSlices(u8, payload, one_shot_decoded);

    var reusable = br.PlannedStreamEncoder.init(std.testing.allocator);
    defer reusable.deinit();
    const reusable_wire = try reusable.encodeWithOptionsAlloc(
        std.testing.allocator,
        payload,
        .{ .level = .balanced, .shared_dictionary = shared },
    );
    defer std.testing.allocator.free(reusable_wire);
    const reusable_summary = try br.summarizeStreamWithOptions(
        reusable_wire,
        decode_options,
    );
    try std.testing.expect(reusable_summary.shared_dictionary_copy_count > 0);
    try std.testing.expect(reusable.serialized_matcher.usesIndex());
    const serialized_index_capacity = reusable.serialized_matcher.retainedCapacity();
    const reusable_wire_again = try reusable.encodeWithOptionsAlloc(
        std.testing.allocator,
        payload,
        .{ .level = .balanced, .shared_dictionary = shared },
    );
    defer std.testing.allocator.free(reusable_wire_again);
    try std.testing.expectEqualSlices(u8, reusable_wire, reusable_wire_again);
    try std.testing.expectEqual(
        serialized_index_capacity,
        reusable.serialized_matcher.retainedCapacity(),
    );

    const chunks = [_][]const u8{
        payload[0..73],
        payload[73..159],
        payload[159..],
    };
    const chunked = try reusable.encodeChunksWithOptionsAlloc(
        std.testing.allocator,
        &chunks,
        .{
            .level = .ratio,
            .block_len = payload.len,
            .shared_dictionary = shared,
        },
    );
    defer std.testing.allocator.free(chunked);
    const chunked_decoded = try br.decodeStreamAllocExactSizeWithOptions(
        std.testing.allocator,
        chunked,
        payload.len,
        decode_options,
    );
    defer std.testing.allocator.free(chunked_decoded);
    try std.testing.expectEqualSlices(u8, payload, chunked_decoded);
    try std.testing.expect(
        (try br.summarizeStreamWithOptions(chunked, decode_options))
            .shared_dictionary_copy_count > 0,
    );
    try std.testing.expect(reusable.stream_state.serialized_matcher.?.usesIndex());

    var incremental = br.IncrementalPlannedStreamEncoder.initWithOptions(
        std.testing.allocator,
        .{
            .stream = .{
                .quality = 2,
                .block_len = payload.len,
                .shared_dictionary = shared,
            },
            .block_len = payload.len,
        },
    );
    defer incremental.deinit();
    var incremental_wire: std.ArrayList(u8) = .empty;
    defer incremental_wire.deinit(std.testing.allocator);
    var input_offset: usize = 0;
    var output_scratch: [3]u8 = undefined;
    while (input_offset < payload.len) {
        const input_end = @min(payload.len, input_offset + 5);
        const step = try incremental.step(
            payload[input_offset..input_end],
            &output_scratch,
        );
        input_offset += step.progress.input_read;
        try incremental_wire.appendSlice(
            std.testing.allocator,
            output_scratch[0..step.progress.output_written],
        );
    }
    try incremental.finish();
    while (true) {
        const step = try incremental.step("", &output_scratch);
        try incremental_wire.appendSlice(
            std.testing.allocator,
            output_scratch[0..step.progress.output_written],
        );
        if (step.status == .done) break;
    }
    const incremental_decoded = try br.decodeStreamAllocExactSizeWithOptions(
        std.testing.allocator,
        incremental_wire.items,
        payload.len,
        decode_options,
    );
    defer std.testing.allocator.free(incremental_decoded);
    try std.testing.expectEqualSlices(u8, payload, incremental_decoded);
    try std.testing.expect(
        (try br.summarizeStreamWithOptions(
            incremental_wire.items,
            decode_options,
        )).shared_dictionary_copy_count > 0,
    );
}

test "br serialized encoder retains every dictionary context mode across q0 blocks" {
    const first_word = "9876543210ZYXWVUTSRQPONMLKJIHGF";
    const contextual_word = "abcdefghijklmnopqrstuvwxyz12345";
    const first_block = "0123456789012345678901234567890a";
    const payload = first_block ++ contextual_word ++ "!";
    var serialized_bytes: std.ArrayList(u8) = .empty;
    defer serialized_bytes.deinit(std.testing.allocator);
    try serialized_bytes.appendSlice(std.testing.allocator, &.{ 0x91, 0, 0, 2 });
    var bits: [28]u8 = @splat(0);
    bits[31 - S.serialized_dictionary.min_word_len] = 8;
    try serialized_bytes.appendSlice(std.testing.allocator, &bits);
    for (0..256) |_| try serialized_bytes.appendSlice(
        std.testing.allocator,
        first_word,
    );
    bits[31 - S.serialized_dictionary.min_word_len] = 1;
    try serialized_bytes.appendSlice(std.testing.allocator, &bits);
    try serialized_bytes.appendSlice(std.testing.allocator, contextual_word ** 2);
    try serialized_bytes.appendSlice(std.testing.allocator, &.{
        1, 1, 0, 0, 1, 0, 0, 0, // identity transform list
        2, 0, 0, 1, 0, // two custom/custom choices
        1, // context map enabled
    });
    const context_map_offset = serialized_bytes.items.len;
    try serialized_bytes.appendNTimes(std.testing.allocator, 0, 64);
    const chunks = [_][]const u8{payload};
    const expected_contexts = [4]u6{ 33, 24, 58, 26 };
    for (expected_contexts, 0..) |selected_context, selected_mode| {
        @memset(serialized_bytes.items[context_map_offset..][0..64], 0);
        serialized_bytes.items[context_map_offset + selected_context] = 1;
        const serialized = try br.parseSerializedSharedDictionary(serialized_bytes.items);
        const shared = br.SharedDictionary{ .serialized = &serialized };
        const encoded = try br.encodePlannedStreamChunksWithOptionsAlloc(
            std.testing.allocator,
            &chunks,
            .{
                .quality = 0,
                .block_len = first_block.len,
                .shared_dictionary = shared,
            },
        );
        defer std.testing.allocator.free(encoded);
        const decode_options = br.DecodeOptions{ .shared_dictionary = shared };
        const summary = try br.summarizeStreamWithOptions(encoded, decode_options);
        try std.testing.expect(summary.shared_dictionary_copy_count > 0);
        try std.testing.expect(summary.literal_context_mode_bytes[selected_mode] > 0);
        const decoded = try br.decodeStreamAllocExactSizeWithOptions(
            std.testing.allocator,
            encoded,
            payload.len,
            decode_options,
        );
        defer std.testing.allocator.free(decoded);
        try std.testing.expectEqualSlices(u8, payload, decoded);
    }
}

test "br serialized encoder arbitrates every RFC dictionary context mode" {
    const Test = struct {
        const candidate_word_len: usize = 8;
        const fallback_word_count: usize = 1 << 15;
        const contextual_word_count: usize = 1 << 8;

        fn word(index: usize) [candidate_word_len]u8 {
            var value: u64 = @as(u64, index) *% 0x9e37_79b9_7f4a_7c15 +%
                0xa5a5_5a5a_d3c1_b2e7;
            var result: [candidate_word_len]u8 = undefined;
            for (&result) |*byte| {
                value ^= value >> 12;
                value ^= value << 25;
                value ^= value >> 27;
                byte.* = @truncate(value);
            }
            result[0] |= 0x80;
            return result;
        }

        fn appendWords(
            allocator: std.mem.Allocator,
            encoded: *std.ArrayList(u8),
            count: usize,
            contextual: bool,
        ) !void {
            var bits: [28]u8 = @splat(0);
            bits[candidate_word_len - S.serialized_dictionary.min_word_len] =
                if (contextual) 8 else 15;
            try encoded.appendSlice(allocator, &bits);
            for (0..count) |index| {
                var bytes = word(index);
                if (!contextual) bytes[0] &= 0x7f;
                try encoded.appendSlice(allocator, &bytes);
            }
        }
    };

    var encoded_dictionary: std.ArrayList(u8) = .empty;
    defer encoded_dictionary.deinit(std.testing.allocator);
    try encoded_dictionary.appendSlice(
        std.testing.allocator,
        &.{ 0x91, 0, 0, 2 },
    );
    try Test.appendWords(
        std.testing.allocator,
        &encoded_dictionary,
        Test.fallback_word_count,
        false,
    );
    try Test.appendWords(
        std.testing.allocator,
        &encoded_dictionary,
        Test.contextual_word_count,
        true,
    );
    try encoded_dictionary.appendSlice(std.testing.allocator, &.{
        1, 1, 0, 0, 1, 0, 0, 0, // one identity transform list
        2, 0, 0, 1, 0, // fallback then contextual dictionary
        1, // context map enabled
    });
    const context_map_offset = encoded_dictionary.items.len;
    try encoded_dictionary.appendNTimes(std.testing.allocator, 0, 64);

    var payload: std.ArrayList(u8) = .empty;
    defer payload.deinit(std.testing.allocator);
    for (0..Test.contextual_word_count) |index| {
        try payload.appendSlice(std.testing.allocator, &.{ 0x30, 0x01 });
        const bytes = Test.word(index);
        try payload.appendSlice(std.testing.allocator, &bytes);
    }
    const expected_contexts = [4]u6{ 1, 0, 2, 10 };
    for (expected_contexts, 0..) |selected_context, selected_mode| {
        @memset(encoded_dictionary.items[context_map_offset..][0..64], 0);
        encoded_dictionary.items[context_map_offset + selected_context] = 1;
        const dictionary = try br.parseSerializedSharedDictionary(
            encoded_dictionary.items,
        );
        const shared = br.SharedDictionary{ .serialized = &dictionary };
        const options = br.DecodeOptions{ .shared_dictionary = shared };
        const encoded = try br.encodePlannedStreamWithOptionsAlloc(
            std.testing.allocator,
            payload.items,
            .{ .level = .fast, .shared_dictionary = shared },
        );
        defer std.testing.allocator.free(encoded);
        const summary = try br.summarizeStreamWithOptions(encoded, options);
        try std.testing.expect(summary.shared_dictionary_copy_count > 0);
        try std.testing.expect(summary.literal_context_mode_bytes[selected_mode] > 0);
        for (0..4) |mode|
            if (mode != selected_mode)
                try std.testing.expectEqual(
                    @as(usize, 0),
                    summary.literal_context_mode_bytes[mode],
                );
        const decoded = try br.decodeStreamAllocExactSizeWithOptions(
            std.testing.allocator,
            encoded,
            payload.items.len,
            options,
        );
        defer std.testing.allocator.free(decoded);
        try std.testing.expectEqualSlices(u8, payload.items, decoded);
    }
}

test "br serialized dictionary commands jointly select literal context trees" {
    const dictionary_word = "abcdefghijklmnopqrstuvwxyz12345";
    var serialized_bytes: std.ArrayList(u8) = .empty;
    defer serialized_bytes.deinit(std.testing.allocator);
    try serialized_bytes.appendSlice(std.testing.allocator, &.{ 0x91, 0, 0, 1 });
    var bits: [28]u8 = @splat(0);
    bits[dictionary_word.len - S.serialized_dictionary.min_word_len] = 1;
    try serialized_bytes.appendSlice(std.testing.allocator, &bits);
    try serialized_bytes.appendSlice(std.testing.allocator, dictionary_word);
    try serialized_bytes.appendSlice(
        std.testing.allocator,
        "9876543210ZYXWVUTSRQPONMLKJIHGF",
    );
    try serialized_bytes.appendSlice(std.testing.allocator, &.{
        1, 1, 0, 0, 1, 0, 0, 0, // one identity transform list
        1, 0, 0, // one custom/custom dictionary choice
        0, // context map disabled
    });
    const dictionary = try br.parseSerializedSharedDictionary(serialized_bytes.items);
    const shared = br.SharedDictionary{ .serialized = &dictionary };
    const decode_options = br.DecodeOptions{ .shared_dictionary = shared };

    var payload: std.ArrayList(u8) = .empty;
    defer payload.deinit(std.testing.allocator);
    try payload.appendSlice(std.testing.allocator, dictionary_word);
    for (0..256) |marker| {
        const context: u8 = @intCast(marker & 63);
        try payload.appendSlice(std.testing.allocator, &.{
            @intCast(marker),
            context,
            if (context < 32) 'A' else 'B',
        });
    }

    const commands = [_]S.command_plan.Command{
        .{
            .insert_start = 0,
            .insert_len = 0,
            .copy_len = dictionary_word.len,
            .has_copy = true,
            .source = .static,
            .dictionary_output_len = dictionary_word.len,
            .dictionary_address = 0,
        },
        .{
            .insert_start = dictionary_word.len,
            .insert_len = payload.items.len - dictionary_word.len,
        },
    };
    var plain_stats: S.encoder_stats.PlannedEncodeStats = .{};
    const plain = try S.encodeCommandPlanWithOptionsAlloc(
        std.testing.allocator,
        payload.items,
        &commands,
        null,
        &plain_stats,
        .{ .literal_context_mode = S.literal_context.mode_lsb6 },
    );
    defer std.testing.allocator.free(plain);
    const encoded = try br.encodePlannedStreamWithOptionsAlloc(
        std.testing.allocator,
        payload.items,
        .{ .level = .fast, .shared_dictionary = shared },
    );
    defer std.testing.allocator.free(encoded);
    const summary = try br.summarizeStreamWithOptions(encoded, decode_options);
    try std.testing.expect(summary.shared_dictionary_copy_count > 0);
    try std.testing.expect(summary.max_literal_context_trees >= 2);
    // The locked fixture moves from 627 to 523 bytes; retain a conservative
    // percentage invariant rather than pinning unrelated header byte details.
    try std.testing.expect(encoded.len * 100 <= plain.len * 85);
    const decoded = try br.decodeStreamAllocExactSizeWithOptions(
        std.testing.allocator,
        encoded,
        payload.items.len,
        decode_options,
    );
    defer std.testing.allocator.free(decoded);
    try std.testing.expectEqualSlices(u8, payload.items, decoded);

    var prefix: [32]u8 = undefined;
    for (&prefix, 0..) |*byte, index| byte.* = @truncate(index * 37 + 11);
    prefix[prefix.len - 2] = 0x30;
    prefix[prefix.len - 1] = 0x01;
    var second_block: std.ArrayList(u8) = .empty;
    defer second_block.deinit(std.testing.allocator);
    try second_block.appendSlice(
        std.testing.allocator,
        payload.items[dictionary_word.len..],
    );
    try second_block.appendSlice(std.testing.allocator, dictionary_word);
    const chunks = [_][]const u8{ &prefix, second_block.items };
    const chunked = try br.encodePlannedStreamChunksWithOptionsAlloc(
        std.testing.allocator,
        &chunks,
        .{
            .level = .fast,
            .block_len = 1024,
            .shared_dictionary = shared,
        },
    );
    defer std.testing.allocator.free(chunked);
    const chunked_summary = try br.summarizeStreamWithOptions(
        chunked,
        decode_options,
    );
    try std.testing.expect(chunked_summary.shared_dictionary_copy_count > 0);
    try std.testing.expect(chunked_summary.max_literal_context_trees >= 2);
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(std.testing.allocator);
    try expected.appendSlice(std.testing.allocator, &prefix);
    try expected.appendSlice(std.testing.allocator, second_block.items);
    const chunked_decoded = try br.decodeStreamAllocExactSizeWithOptions(
        std.testing.allocator,
        chunked,
        expected.items.len,
        decode_options,
    );
    defer std.testing.allocator.free(chunked_decoded);
    try std.testing.expectEqualSlices(u8, expected.items, chunked_decoded);
}

test "br serialized dictionary trainer retains held-out complete-wire wins" {
    const phrases = [_][]const u8{
        "A1b2C3d4E5f6G7h8",
        "J9k0L1m2N3p4Q5r6",
        "S7t8U9v0W1x2Y3z4",
        "B5c6D7e8F9g0H1i2",
    };
    comptime for (phrases) |phrase| std.debug.assert(phrase.len == 16);
    var training_storage: [8][68]u8 = undefined;
    var training_samples: [training_storage.len][]const u8 = undefined;
    for (&training_storage, &training_samples, 0..) |*storage, *sample, index| {
        std.mem.writeInt(u32, storage[0..4], @intCast(index), .little);
        var cursor: usize = 4;
        for (phrases) |phrase| {
            @memcpy(storage[cursor..][0..phrase.len], phrase);
            cursor += phrase.len;
        }
        sample.* = storage[0..cursor];
    }
    var validation_storage: [64][68]u8 = undefined;
    var validation_samples: [validation_storage.len][]const u8 = undefined;
    for (&validation_storage, &validation_samples, 0..) |*storage, *sample, index| {
        std.mem.writeInt(u32, storage[0..4], @intCast(0x1000 + index), .little);
        var cursor: usize = 4;
        for (phrases) |phrase| {
            @memcpy(storage[cursor..][0..phrase.len], phrase);
            cursor += phrase.len;
        }
        sample.* = storage[0..cursor];
    }
    const options = br.SerializedSharedDictionaryTrainOptions{
        .min_word_len = 16,
        .max_word_len = 16,
        .max_words_per_length = 8,
        .max_phrases_per_length = 64,
        .train_context_clustering = false,
        .train_omit_transforms = false,
        .train_prefix_suffix_transforms = false,
        .train_shift_transforms = false,
        .quality = 5,
    };
    const first = (try br.trainSerializedSharedDictionaryAlloc(
        std.testing.allocator,
        &training_samples,
        &validation_samples,
        options,
    )) orelse return error.TestUnexpectedResult;
    defer first.deinit(std.testing.allocator);
    const second = (try br.trainSerializedSharedDictionaryAlloc(
        std.testing.allocator,
        &training_samples,
        &validation_samples,
        options,
    )) orelse return error.TestUnexpectedResult;
    defer second.deinit(std.testing.allocator);
    try std.testing.expectEqualSlices(u8, first.bytes, second.bytes);
    try std.testing.expectEqual(first.id, second.id);
    try std.testing.expectEqual(first.id.asInt(), second.id.asInt());
    try std.testing.expectEqual(
        br.SerializedSharedDictionaryTransformProfile.identity,
        first.transform_profile,
    );
    try std.testing.expectEqual(
        br.SerializedSharedDictionaryWordSelectionProfile.cover,
        first.word_selection_profile,
    );
    try std.testing.expectEqual(@as(?u8, 6), first.cover_dmer_size);
    try std.testing.expectEqual(@as(?u8, 16), first.cover_hash_log);
    try std.testing.expectEqual(@as(u16, 4), first.cover_candidates_evaluated);
    try std.testing.expectEqual(@as(u5, 16), first.selected_min_word_len);
    try std.testing.expectEqual(@as(u5, 16), first.selected_max_word_len);
    try std.testing.expectEqual(@as(u16, 8), first.selected_max_words_per_length);
    try std.testing.expectEqual(@as(u16, 1), first.word_bucket_candidates_evaluated);
    try std.testing.expectEqual(
        br.SerializedSharedDictionaryContextProfile.cutoff,
        first.context_profile,
    );
    try std.testing.expectEqual(@as(u7, 2), first.context_cluster_count);
    try std.testing.expectEqual(
        @as(?u2, S.literal_context.mode_msb6),
        first.trained_context_mode,
    );
    try std.testing.expectEqual(@as(?u6, 32), first.context_cutoff);
    try std.testing.expect(first.bucket_count != 0 and first.word_count >= 2);
    try std.testing.expect(first.total_savings_bytes >= options.min_savings_bytes);
    // Locked evidence: 4,608 baseline bytes versus 2,416 frame bytes plus a
    // 266-byte dictionary. Keep a conservative complete-total improvement.
    try std.testing.expectEqual(@as(usize, 4_608), first.baseline_frame_bytes);
    try std.testing.expectEqual(@as(usize, 2_416), first.trained_frame_bytes);
    try std.testing.expectEqual(@as(usize, 266), first.charged_dictionary_bytes);
    try std.testing.expectEqual(@as(usize, 1_926), first.total_savings_bytes);
    try std.testing.expect(
        first.total_savings_bytes * 100 >= first.baseline_frame_bytes * 40,
    );
    try std.testing.expectEqual(
        first.baseline_frame_bytes - first.total_savings_bytes,
        first.trained_frame_bytes + first.charged_dictionary_bytes,
    );
    const parsed = try first.parse();
    try std.testing.expectEqual(@as(u7, 2), parsed.word_list_count);

    var baseline_cover_options = options;
    baseline_cover_options.optimize_cover_words = false;
    const baseline_cover = (try br.trainSerializedSharedDictionaryAlloc(
        std.testing.allocator,
        &training_samples,
        &validation_samples,
        baseline_cover_options,
    )) orelse return error.TestUnexpectedResult;
    defer baseline_cover.deinit(std.testing.allocator);
    try std.testing.expectEqual(
        br.SerializedSharedDictionaryWordSelectionProfile.cover,
        baseline_cover.word_selection_profile,
    );
    try std.testing.expectEqual(@as(?u8, 8), baseline_cover.cover_dmer_size);
    try std.testing.expectEqual(@as(?u8, 16), baseline_cover.cover_hash_log);
    try std.testing.expectEqual(@as(u16, 1), baseline_cover.cover_candidates_evaluated);
    try std.testing.expectEqual(@as(usize, 2_527), baseline_cover.trained_frame_bytes);
    try std.testing.expectEqual(@as(usize, 172), baseline_cover.charged_dictionary_bytes);
    try std.testing.expectEqual(@as(usize, 1_909), baseline_cover.total_savings_bytes);

    var heavy_options = options;
    heavy_options.train_cover_words = false;
    const heavy = (try br.trainSerializedSharedDictionaryAlloc(
        std.testing.allocator,
        &training_samples,
        &validation_samples,
        heavy_options,
    )) orelse return error.TestUnexpectedResult;
    defer heavy.deinit(std.testing.allocator);
    try std.testing.expectEqual(
        br.SerializedSharedDictionaryWordSelectionProfile.heavy_hitter,
        heavy.word_selection_profile,
    );
    try std.testing.expectEqual(@as(u16, 0), heavy.cover_candidates_evaluated);
    try std.testing.expectEqual(@as(usize, 2_632), heavy.trained_frame_bytes);
    try std.testing.expectEqual(@as(usize, 172), heavy.charged_dictionary_bytes);
    try std.testing.expectEqual(@as(usize, 1_804), heavy.total_savings_bytes);
}

test "br serialized dictionary trainer selects profitable context maps" {
    const Test = struct {
        fn word(group: usize, index: usize) [8]u8 {
            var value: u64 = (@as(u64, group) << 32) |
                @as(u64, index + 1);
            value *%= 0x9e37_79b9_7f4a_7c15;
            var result: [8]u8 = undefined;
            std.mem.writeInt(u64, &result, value, .little);
            result[0] |= 0x80;
            return result;
        }

        fn fill(storage: *[288]u8) []const u8 {
            var cursor: usize = 0;
            for (0..2) |group| {
                for (0..16) |index| {
                    storage[cursor] = if (group == 0) 24 else 40;
                    cursor += 1;
                    const bytes = word(group, index);
                    @memcpy(storage[cursor..][0..bytes.len], &bytes);
                    cursor += bytes.len;
                }
            }
            return storage[0..cursor];
        }
    };
    var training_storage: [8][288]u8 = undefined;
    var training_samples: [training_storage.len][]const u8 = undefined;
    for (&training_storage, &training_samples) |*storage, *sample|
        sample.* = Test.fill(storage);
    var validation_storage: [64][288]u8 = undefined;
    var validation_samples: [validation_storage.len][]const u8 = undefined;
    for (&validation_storage, &validation_samples) |*storage, *sample|
        sample.* = Test.fill(storage);
    const trained = (try br.trainSerializedSharedDictionaryAlloc(
        std.testing.allocator,
        &training_samples,
        &validation_samples,
        .{
            .min_word_len = 8,
            .max_word_len = 8,
            .max_words_per_length = 8,
            .max_phrases_per_length = 64,
            .train_context_clustering = false,
            .train_case_transforms = false,
            .train_omit_transforms = false,
            .train_prefix_suffix_transforms = false,
            .train_shift_transforms = false,
            .train_cover_words = false,
            .quality = 5,
        },
    )) orelse return error.TestUnexpectedResult;
    defer trained.deinit(std.testing.allocator);
    try std.testing.expect(trained.context_based);
    try std.testing.expectEqual(
        br.SerializedSharedDictionaryContextProfile.cutoff,
        trained.context_profile,
    );
    try std.testing.expectEqual(@as(u7, 2), trained.context_cluster_count);
    try std.testing.expectEqual(
        br.SerializedSharedDictionaryTransformProfile.identity,
        trained.transform_profile,
    );
    // Locked evidence: 17,344 baseline bytes versus 14,272 frame bytes plus a
    // 266-byte contextual dictionary.
    try std.testing.expectEqual(@as(usize, 17_344), trained.baseline_frame_bytes);
    try std.testing.expectEqual(@as(usize, 14_272), trained.trained_frame_bytes);
    try std.testing.expectEqual(@as(usize, 266), trained.charged_dictionary_bytes);
    try std.testing.expectEqual(@as(usize, 2_806), trained.total_savings_bytes);
    try std.testing.expect(
        trained.total_savings_bytes * 100 >= trained.baseline_frame_bytes * 15,
    );
    try std.testing.expectEqual(
        @as(?u2, S.literal_context.mode_msb6),
        trained.trained_context_mode,
    );
    try std.testing.expectEqual(@as(?u6, 48), trained.context_cutoff);
    const parsed = try trained.parse();
    try std.testing.expect(parsed.context_based);
    try std.testing.expectEqual(@as(u6, 0), parsed.context_map[47]);
    try std.testing.expectEqual(@as(u6, 1), parsed.context_map[48]);
}

test "br serialized dictionary trainer selects non-contiguous context clusters" {
    const Test = struct {
        const markers = [3][2]u8{
            .{ 8, 32 },
            .{ 16, 40 },
            .{ 24, 48 },
        };

        fn word(group: usize, index: usize) [8]u8 {
            var value = (@as(u64, group + 1) << 48) |
                (@as(u64, index + 1) << 8) | 0x5b;
            value *%= 0x9e37_79b9_7f4a_7c15;
            var result: [8]u8 = undefined;
            std.mem.writeInt(u64, &result, value, .little);
            result[0] |= 0x80;
            return result;
        }

        fn fill(storage: *[9]u8, ordinal: usize) []const u8 {
            const shape = ordinal % (3 * 2 * 8);
            const group = shape / 16;
            const marker_index = (shape / 8) % 2;
            const word_index = shape % 8;
            storage[0] = markers[group][marker_index];
            const bytes = word(group, word_index);
            @memcpy(storage[1..], &bytes);
            return storage;
        }
    };
    var training_storage: [192][9]u8 = undefined;
    var training_samples: [training_storage.len][]const u8 = undefined;
    for (&training_storage, &training_samples, 0..) |*storage, *sample, index|
        sample.* = Test.fill(storage, index);
    var validation_storage: [384][9]u8 = undefined;
    var validation_samples: [validation_storage.len][]const u8 = undefined;
    for (&validation_storage, &validation_samples, 0..) |*storage, *sample, index|
        sample.* = Test.fill(storage, index);
    const options = br.SerializedSharedDictionaryTrainOptions{
        .min_word_len = 8,
        .max_word_len = 8,
        .max_words_per_length = 8,
        .max_phrases_per_length = 64,
        .train_case_transforms = false,
        .train_omit_transforms = false,
        .train_prefix_suffix_transforms = false,
        .train_shift_transforms = false,
        .train_cover_words = false,
        .context_modes = &.{S.literal_context.mode_lsb6},
        .context_cluster_counts = &.{4},
        .max_context_positions_per_group = 1024,
        .max_context_signature_positions = 1024,
        .quality = 5,
    };
    const trained = (try br.trainSerializedSharedDictionaryAlloc(
        std.testing.allocator,
        &training_samples,
        &validation_samples,
        options,
    )) orelse return error.TestUnexpectedResult;
    defer trained.deinit(std.testing.allocator);
    const repeated = (try br.trainSerializedSharedDictionaryAlloc(
        std.testing.allocator,
        &training_samples,
        &validation_samples,
        options,
    )) orelse return error.TestUnexpectedResult;
    defer repeated.deinit(std.testing.allocator);
    try std.testing.expectEqualSlices(u8, trained.bytes, repeated.bytes);
    try std.testing.expectEqual(trained.id, repeated.id);
    try std.testing.expectEqual(@as(usize, 4_992), trained.baseline_frame_bytes);
    try std.testing.expectEqual(@as(usize, 3_584), trained.trained_frame_bytes);
    try std.testing.expectEqual(@as(usize, 454), trained.charged_dictionary_bytes);
    try std.testing.expectEqual(@as(usize, 954), trained.total_savings_bytes);
    try std.testing.expectEqual(
        br.SerializedSharedDictionaryContextProfile.clustered,
        trained.context_profile,
    );
    try std.testing.expectEqual(@as(u7, 4), trained.context_cluster_count);
    try std.testing.expectEqual(@as(?u6, null), trained.context_cutoff);
    try std.testing.expectEqual(
        @as(?u2, S.literal_context.mode_lsb6),
        trained.trained_context_mode,
    );
    try std.testing.expect(
        trained.total_savings_bytes * 100 >= trained.baseline_frame_bytes * 15,
    );
    const parsed = try trained.parse();
    try std.testing.expectEqual(@as(u7, 4), parsed.word_list_count);
    for (Test.markers) |pair|
        try std.testing.expectEqual(parsed.context_map[pair[0]], parsed.context_map[pair[1]]);
    try std.testing.expect(parsed.context_map[8] != parsed.context_map[16]);
    try std.testing.expect(parsed.context_map[8] != parsed.context_map[24]);
    try std.testing.expect(parsed.context_map[16] != parsed.context_map[24]);
    var scratch: [S.serialized_dictionary.max_transformed_word_len]u8 = undefined;
    const group_word = Test.word(2, 7);
    try std.testing.expect((try parsed.findLongest(24, &group_word, &scratch)) != null);
}

test "br serialized dictionary trainer clusters transform lists by context dictionary" {
    const Test = struct {
        const markers = [3][2]u8{
            .{ 8, 32 },
            .{ 16, 40 },
            .{ 24, 48 },
        };

        fn word(group: usize, index: usize) [16]u8 {
            var result: [16]u8 = undefined;
            result[0] = @intCast('a' + group);
            result[1] = @intCast('a' + index);
            for (result[2..], 2..) |*byte, position|
                byte.* = @intCast('a' + (group * 7 + index * 11 + position * 3) % 26);
            return result;
        }

        fn fillTraining(storage: *[17]u8, ordinal: usize) []const u8 {
            const shape = ordinal % (3 * 2 * 8);
            const group = shape / 16;
            storage[0] = markers[group][(shape / 8) % 2];
            const bytes = word(group, shape % 8);
            @memcpy(storage[1..], &bytes);
            return storage;
        }

        fn fillValidation(storage: *[17]u8, ordinal: usize) []const u8 {
            const shape = ordinal % (3 * 2 * 8);
            const context_group = shape / 16;
            const word_group = (context_group + 1) % 3;
            storage[0] = markers[context_group][(shape / 8) % 2];
            const bytes = word(word_group, shape % 8);
            if (context_group == 0) {
                for (bytes, 0..) |byte, position|
                    storage[position + 1] = std.ascii.toUpper(byte);
                return storage;
            }
            const word_len: usize = if (context_group == 1) 12 else bytes.len;
            @memcpy(storage[1..][0..word_len], bytes[0..word_len]);
            return storage[0 .. word_len + 1];
        }
    };
    var training_storage: [192][17]u8 = undefined;
    var training_samples: [training_storage.len][]const u8 = undefined;
    for (&training_storage, &training_samples, 0..) |*storage, *sample, index|
        sample.* = Test.fillTraining(storage, index);
    var validation_storage: [768][17]u8 = undefined;
    var validation_samples: [validation_storage.len][]const u8 = undefined;
    for (&validation_storage, &validation_samples, 0..) |*storage, *sample, index| {
        const shape = if (index < 64)
            index % 16
        else if (index < 704)
            16 + (index - 64) % 16
        else
            32 + (index - 704) % 16;
        sample.* = Test.fillValidation(storage, shape);
    }
    const options = br.SerializedSharedDictionaryTrainOptions{
        .min_word_len = 16,
        .max_word_len = 16,
        .max_words_per_length = 8,
        .max_phrases_per_length = 64,
        .train_prefix_suffix_transforms = false,
        .train_shift_transforms = false,
        .train_cover_words = false,
        .context_modes = &.{S.literal_context.mode_lsb6},
        .context_cluster_counts = &.{4},
        .max_context_positions_per_group = 1024,
        .max_context_signature_positions = 1024,
        .max_transform_scoring_positions = 16 * 1024,
        .quality = 5,
    };
    const trained = (try br.trainSerializedSharedDictionaryAlloc(
        std.testing.allocator,
        &training_samples,
        &validation_samples,
        options,
    )) orelse return error.TestUnexpectedResult;
    defer trained.deinit(std.testing.allocator);
    const repeated = (try br.trainSerializedSharedDictionaryAlloc(
        std.testing.allocator,
        &training_samples,
        &validation_samples,
        options,
    )) orelse return error.TestUnexpectedResult;
    defer repeated.deinit(std.testing.allocator);
    try std.testing.expectEqualSlices(u8, trained.bytes, repeated.bytes);
    try std.testing.expectEqual(trained.id, repeated.id);
    try std.testing.expectEqual(@as(usize, 13_568), trained.baseline_frame_bytes);
    try std.testing.expectEqual(@as(usize, 7_680), trained.trained_frame_bytes);
    try std.testing.expectEqual(@as(usize, 831), trained.charged_dictionary_bytes);
    try std.testing.expectEqual(@as(usize, 5_057), trained.total_savings_bytes);
    try std.testing.expectEqual(
        br.SerializedSharedDictionaryTransformProfile.clustered,
        trained.transform_profile,
    );
    try std.testing.expectEqual(@as(u7, 2), trained.transform_list_count);
    try std.testing.expect(
        trained.total_savings_bytes * 100 >= trained.baseline_frame_bytes * 35,
    );
    const parsed = try trained.parse();
    const identity_dictionary = parsed.context_map[Test.markers[0][0]];
    const case_dictionary = parsed.context_map[Test.markers[1][0]];
    const omit_dictionary = parsed.context_map[Test.markers[2][0]];
    const case_list = parsed.dictionaries[case_dictionary].transform_list_index;
    const omit_list = parsed.dictionaries[omit_dictionary].transform_list_index;
    const identity_list = parsed.dictionaries[identity_dictionary].transform_list_index;
    try std.testing.expectEqual(
        @as(usize, 21),
        parsed.transform_lists[case_list].transformCount(),
    );
    try std.testing.expectEqual(
        @as(usize, 19),
        parsed.transform_lists[omit_list].transformCount(),
    );
    try std.testing.expectEqual(
        @as(usize, 19),
        parsed.transform_lists[identity_list].transformCount(),
    );
    var scratch: [S.serialized_dictionary.max_transformed_word_len]u8 = undefined;
    const case_word = Test.word(1, 0);
    var uppercase_word: [16]u8 = undefined;
    for (case_word, 0..) |byte, index|
        uppercase_word[index] = std.ascii.toUpper(byte);
    try std.testing.expect((try parsed.findLongest(8, &uppercase_word, &scratch)) != null);
    const omit_word = Test.word(2, 0);
    try std.testing.expect((try parsed.findLongest(16, omit_word[0..12], &scratch)) != null);
    const identity_word = Test.word(0, 0);
    try std.testing.expect((try parsed.findLongest(24, &identity_word, &scratch)) != null);
}

test "br serialized dictionary trainer learns UTF-8 shift transforms" {
    const phrases = [_][]const u8{
        "ĀāĂăĄąĆć",
        "ĐđĒēĔĕĖė",
        "ĠġĢģĤĥĦħ",
        "İıĲĳĴĵĶķ",
    };
    comptime for (phrases) |phrase| std.debug.assert(phrase.len == 16);
    var training_storage: [4][256]u8 = undefined;
    var training_samples: [training_storage.len][]const u8 = undefined;
    for (&training_storage, &training_samples, phrases) |*storage, *sample, phrase| {
        var cursor: usize = 0;
        for (0..16) |_| {
            @memcpy(storage[cursor..][0..phrase.len], phrase);
            cursor += phrase.len;
        }
        sample.* = storage;
    }
    var validation_storage: [64][68]u8 = undefined;
    var validation_samples: [validation_storage.len][]const u8 = undefined;
    for (&validation_storage, &validation_samples, 0..) |*storage, *sample, index| {
        std.mem.writeInt(u32, storage[0..4], @intCast(0x5000 + index), .little);
        var cursor: usize = 4;
        for (phrases, 0..) |phrase, phrase_index| {
            @memcpy(storage[cursor..][0..phrase.len], phrase);
            S.serialized_dictionary.applyShiftUtf8(
                storage[cursor..][0..phrase.len],
                1,
                phrase_index >= 2,
            );
            cursor += phrase.len;
        }
        sample.* = storage[0..cursor];
    }
    const options = br.SerializedSharedDictionaryTrainOptions{
        .min_word_len = 16,
        .max_word_len = 16,
        .max_words_per_length = 8,
        .max_phrases_per_length = 64,
        .train_context_map = false,
        .train_case_transforms = false,
        .train_omit_transforms = false,
        .train_cover_words = false,
        .train_prefix_suffix_transforms = false,
        .max_shift_transforms = 2,
        .max_shift_candidates = 64,
        .max_shift_words = 16,
        .max_shift_positions = 4096,
        .quality = 5,
    };
    const trained = (try br.trainSerializedSharedDictionaryAlloc(
        std.testing.allocator,
        &training_samples,
        &validation_samples,
        options,
    )) orelse return error.TestUnexpectedResult;
    defer trained.deinit(std.testing.allocator);
    const repeated = (try br.trainSerializedSharedDictionaryAlloc(
        std.testing.allocator,
        &training_samples,
        &validation_samples,
        options,
    )) orelse return error.TestUnexpectedResult;
    defer repeated.deinit(std.testing.allocator);
    try std.testing.expectEqualSlices(u8, trained.bytes, repeated.bytes);
    try std.testing.expectEqual(trained.id, repeated.id);
    try std.testing.expectEqual(@as(usize, 3_512), trained.baseline_frame_bytes);
    try std.testing.expectEqual(@as(usize, 2_624), trained.trained_frame_bytes);
    try std.testing.expectEqual(@as(usize, 184), trained.charged_dictionary_bytes);
    try std.testing.expectEqual(@as(usize, 704), trained.total_savings_bytes);
    try std.testing.expectEqual(
        br.SerializedSharedDictionaryTransformProfile.shift,
        trained.transform_profile,
    );
    try std.testing.expectEqual(@as(usize, 1), trained.learned_shift_parameter_count);
    try std.testing.expectEqual(@as(usize, 2), trained.learned_shift_transform_count);
    try std.testing.expect(
        trained.total_savings_bytes * 100 >= trained.baseline_frame_bytes * 20,
    );
    const parsed = try trained.parse();
    try std.testing.expectEqual(@as(usize, 3), parsed.transform_lists[0].transformCount());
    var first_index: ?usize = null;
    var all_index: ?usize = null;
    for (0..parsed.transform_lists[0].transformCount()) |transform_index| {
        const transform = parsed.transform_lists[0].transform(transform_index).?;
        if (transform.parameter != 1) continue;
        if (transform.kind == 21) first_index = transform_index;
        if (transform.kind == 22) all_index = transform_index;
    }
    const words = &parsed.word_lists[0];
    const word_count = words.wordCount(16);
    var phrase_indices: [4]usize = undefined;
    for (phrases, 0..) |phrase, phrase_number| {
        for (0..word_count) |word_index| {
            if (std.mem.eql(u8, words.word(16, word_index).?, phrase)) {
                phrase_indices[phrase_number] = word_index;
                break;
            }
        } else return error.TestUnexpectedResult;
    }
    var scratch: [S.serialized_dictionary.max_transformed_word_len]u8 = undefined;
    try std.testing.expectEqualSlices(
        u8,
        validation_samples[0][4..20],
        (try parsed.resolve(
            0,
            16,
            first_index.? * word_count + phrase_indices[0],
            &scratch,
        )).bytes,
    );
    try std.testing.expectEqualSlices(
        u8,
        validation_samples[0][36..52],
        (try parsed.resolve(
            0,
            16,
            all_index.? * word_count + phrase_indices[2],
            &scratch,
        )).bytes,
    );
}

test "br RAW shared dictionary rejects invalid descriptors before output mutation" {
    const frame = [_]u8{ 0xa1, 0xa8, 0x00, 0xc0, 0x2f, 0x01, 0x10, 0xc4, 0x44, 0x09, 0x00 };
    const too_many: [S.shared_dictionary.max_raw_prefixes + 1][]const u8 = @splat("");
    const options = br.DecodeOptions{ .shared_dictionary = .{ .raw_prefixes = &too_many } };
    var output: [32]u8 = @splat(0xa5);
    try std.testing.expectError(error.CorruptFrame, br.decodeStreamIntoWithOptions(&frame, &output, options));
    try std.testing.expectEqual([_]u8{0xa5} ** output.len, output);
    var history: [32]u8 = undefined;
    var decoder = br.IncrementalCopyStreamDecoder.initWithOptions(&history, .{ .decode = options });
    try std.testing.expectError(error.CorruptFrame, decoder.step(&frame, &output));
    try std.testing.expectEqual(@as(usize, 0), decoder.snapshot().input_read);
    var owned = br.IncrementalStreamDecoder.initWithOptions(
        std.testing.allocator,
        .{ .decode = options },
    );
    defer owned.deinit();
    try std.testing.expectError(error.CorruptFrame, owned.step(&frame, &output));
    try std.testing.expectEqual(@as(usize, 0), owned.snapshot().compressed_bytes);

    const sentinel: [*]const u8 = @ptrFromInt(1);
    const overflowing_prefixes = [_][]const u8{
        sentinel[0..std.math.maxInt(usize)],
        sentinel[0..1],
    };
    const overflowing_options = br.DecodeOptions{
        .shared_dictionary = .{ .raw_prefixes = &overflowing_prefixes },
    };
    var overflowing_decoder = br.IncrementalCopyStreamDecoder.initWithOptions(
        &history,
        .{ .decode = overflowing_options },
    );
    try std.testing.expectError(error.IntegerOverflow, overflowing_decoder.step(&frame, &output));
    try std.testing.expectEqual(@as(usize, 0), overflowing_decoder.snapshot().input_read);
    var overflowing_owned = br.IncrementalStreamDecoder.initWithOptions(
        std.testing.allocator,
        .{ .decode = overflowing_options },
    );
    defer overflowing_owned.deinit();
    try std.testing.expectError(error.IntegerOverflow, overflowing_owned.step(&frame, &output));
    try std.testing.expectEqual(@as(usize, 0), overflowing_owned.snapshot().compressed_bytes);
}

test "br planned RAW shared dictionary encodes every one-shot quality and level" {
    var dictionary_bytes: [1024]u8 = undefined;
    var random_state: u32 = 0x9e37_79b9;
    for (&dictionary_bytes) |*byte| {
        random_state = random_state *% 1_664_525 +% 1_013_904_223;
        byte.* = @truncate(random_state >> 24);
    }
    const prefixes = [_][]const u8{
        dictionary_bytes[0..173],
        dictionary_bytes[173..691],
        dictionary_bytes[691..],
    };
    const dictionary = br.SharedDictionary{ .raw_prefixes = &prefixes };
    const decode_options = br.DecodeOptions{ .shared_dictionary = dictionary };

    inline for (.{ .fast, .balanced, .ratio }) |level| {
        const encoded = try br.encodePlannedStreamWithOptionsAlloc(std.testing.allocator, &dictionary_bytes, .{
            .level = level,
            .shared_dictionary = dictionary,
        });
        defer std.testing.allocator.free(encoded);
        try std.testing.expect(encoded.len < dictionary_bytes.len / 4);
        const decoded = try br.decodeStreamAllocExactSizeWithOptions(
            std.testing.allocator,
            encoded,
            dictionary_bytes.len,
            decode_options,
        );
        defer std.testing.allocator.free(decoded);
        try std.testing.expectEqualSlices(u8, &dictionary_bytes, decoded);
    }
    for (0..12) |quality| {
        const encoded = try br.encodePlannedStreamWithOptionsAlloc(std.testing.allocator, &dictionary_bytes, .{
            .quality = @intCast(quality),
            .shared_dictionary = dictionary,
        });
        defer std.testing.allocator.free(encoded);
        try std.testing.expect(encoded.len < dictionary_bytes.len / 4);
        const decoded = try br.decodeStreamAllocExactSizeWithOptions(
            std.testing.allocator,
            encoded,
            dictionary_bytes.len,
            decode_options,
        );
        defer std.testing.allocator.free(decoded);
        try std.testing.expectEqualSlices(u8, &dictionary_bytes, decoded);
    }
}

test "br planned empty shared dictionary preserves legacy wire and invalid descriptors fail early" {
    const input = "empty dictionary wire stability payload " ** 16;
    const empty_prefixes: [S.shared_dictionary.max_raw_prefixes][]const u8 = @splat("");
    const empty_dictionary = br.SharedDictionary{ .raw_prefixes = &empty_prefixes };
    inline for (.{ .fast, .balanced, .ratio }) |level| {
        const baseline = try br.encodePlannedStreamWithOptionsAlloc(std.testing.allocator, input, .{ .level = level });
        defer std.testing.allocator.free(baseline);
        const empty = try br.encodePlannedStreamWithOptionsAlloc(std.testing.allocator, input, .{
            .level = level,
            .shared_dictionary = empty_dictionary,
        });
        defer std.testing.allocator.free(empty);
        try std.testing.expectEqualSlices(u8, baseline, empty);
    }
    for (0..12) |quality| {
        const baseline = try br.encodePlannedStreamWithOptionsAlloc(std.testing.allocator, input, .{ .quality = @intCast(quality) });
        defer std.testing.allocator.free(baseline);
        const empty = try br.encodePlannedStreamWithOptionsAlloc(std.testing.allocator, input, .{
            .quality = @intCast(quality),
            .shared_dictionary = empty_dictionary,
        });
        defer std.testing.allocator.free(empty);
        try std.testing.expectEqualSlices(u8, baseline, empty);
    }
    const legacy_chunks = [_][]const u8{ input[0..97], input[97..] };
    const baseline_chunks = try br.encodePlannedStreamChunksWithOptionsAlloc(std.testing.allocator, &legacy_chunks, .{});
    defer std.testing.allocator.free(baseline_chunks);
    const empty_chunks = try br.encodePlannedStreamChunksWithOptionsAlloc(std.testing.allocator, &legacy_chunks, .{
        .shared_dictionary = empty_dictionary,
    });
    defer std.testing.allocator.free(empty_chunks);
    try std.testing.expectEqualSlices(u8, baseline_chunks, empty_chunks);
    const too_many: [S.shared_dictionary.max_raw_prefixes + 1][]const u8 = @splat("");
    const invalid = br.SharedDictionary{ .raw_prefixes = &too_many };
    try std.testing.expectError(error.InvalidBlockPlan, br.encodePlannedStreamWithOptionsAlloc(
        std.testing.allocator,
        input,
        .{ .shared_dictionary = invalid },
    ));
    const chunks = [_][]const u8{input};
    try std.testing.expectError(error.InvalidBlockPlan, br.encodedPlannedStreamChunksBoundWithOptions(
        &chunks,
        .{ .shared_dictionary = invalid },
    ));
    var incremental = br.IncrementalPlannedStreamEncoder.initWithOptions(std.testing.allocator, .{
        .stream = .{ .shared_dictionary = invalid },
    });
    defer incremental.deinit();
    var output: [8]u8 = @splat(0xa5);
    try std.testing.expectError(error.InvalidBlockPlan, incremental.step("x", &output));
    try std.testing.expectEqual([_]u8{0xa5} ** output.len, output);
}

test "br planned static dictionary wire addresses shift past RAW shared bytes" {
    const input = "world";
    const prefixes = [_][]const u8{"xyz"};
    const dictionary = br.SharedDictionary{ .raw_prefixes = &prefixes };
    const commands = [_]S.command_plan.Command{.{
        .insert_start = 0,
        .insert_len = 0,
        .copy_len = input.len,
        .has_copy = true,
        .source = .static,
        .dictionary_output_len = input.len,
        .dictionary_address = 3,
    }};
    var stats: S.encoder_stats.PlannedEncodeStats = .{};
    const encoded = try S.encodeCommandPlanWithOptionsAlloc(
        std.testing.allocator,
        input,
        &commands,
        null,
        &stats,
        .{ .compound_dictionary_size = prefixes[0].len },
    );
    defer std.testing.allocator.free(encoded);
    const decoded = try br.decodeStreamAllocExactSizeWithOptions(
        std.testing.allocator,
        encoded,
        input.len,
        .{ .shared_dictionary = dictionary },
    );
    defer std.testing.allocator.free(decoded);
    try std.testing.expectEqualSlices(u8, input, decoded);
}
