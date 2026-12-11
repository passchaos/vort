const std = @import("std");
const fixtures = @import("hq_test_helpers.zig");
const t = std.testing;
const allocator = t.allocator;

pub fn contracts(comptime Z: type) !void {
    try emptyFrame(Z);
    try fallbacks(Z);
    try dictionaryAndRing(Z);
    try rejectedPlans(Z);
    try magiclessDictionaryChecksum(Z);
    try boundedHistory(Z);
    try appendTransaction(Z);
    try rejectedProfileAlias(Z);
}

fn expectDecoded(comptime Z: type, expected: []const u8, frame: []const u8, options: Z.FrameDecodeOptions) !void {
    const decoded = try Z.decodeFrameAllocWithOptions(allocator, frame, options);
    defer allocator.free(decoded);
    try t.expectEqualSlices(u8, expected, decoded);
}

fn emptyFrame(comptime Z: type) !void {
    const frame = try Z.encodeFrameFromSequencesAndLiteralsAlloc(allocator, "", &.{}, .{ .expected_decoded_len = 0 });
    defer allocator.free(frame);
    try expectDecoded(Z, "", frame, .{});
    try t.expectEqual(@as(?u64, 0), (try Z.inspectNativeFrameHeader(frame)).content_size);
    const block = try Z.inspectNativeFrameFirstBlock(frame);
    try t.expectEqual(Z.NativeBlockType.raw, block.block_type);
    try t.expectEqual(@as(usize, 0), block.payload_len);
    try t.expect(block.last);
}

fn fallbacks(comptime Z: type) !void {
    const sequences: []const Z.ExternalSequence = &.{
        .{ .literal_len = 7, .match_len = 3, .offset = 7 },
        .{},
        .{ .literal_len = 1, .match_len = 127, .offset = 1 },
        .{},
        .{},
        .{ .match_len = 100, .offset = 128 },
        .{ .literal_len = 1 },
    };
    const input = "abcdefgabc" ++ "z" ** 228 ++ "!";
    const frame = try Z.encodeFrameFromSequencesAndLiteralsAlloc(allocator, "abcdefgz!", sequences, .{
        .expected_decoded_len = input.len,
        .block_size_max = 128,
        .content_checksum = false,
    });
    defer allocator.free(frame);
    try expectDecoded(Z, input, frame, .{ .max_block_size = 128 });
    const header = try Z.inspectNativeFrameHeader(frame);
    try t.expectEqual(@as(?u64, input.len), header.content_size);
    try t.expect(!header.has_checksum);
    const raw = try Z.inspectNativeFrameFirstBlock(frame);
    const rle = try Z.inspectNativeFrameBlockAt(frame, raw.next_header_offset);
    const empty = try Z.inspectNativeFrameBlockAt(frame, rle.next_header_offset);
    const compressed = try Z.inspectNativeFrameBlockAt(frame, empty.next_header_offset);
    try t.expectEqual(Z.NativeBlockType.raw, raw.block_type);
    try t.expectEqual(Z.NativeBlockType.rle, rle.block_type);
    try t.expectEqual(Z.NativeBlockType.raw, empty.block_type);
    try t.expectEqual(@as(usize, 0), empty.payload_len);
    try t.expectEqual(@as(usize, 1), (try Z.inspectNativeFrameBlockSequenceModes(frame, compressed)).sequence_count);
    try t.expect(!empty.last and compressed.last);
    try t.expectEqual(frame.len, compressed.next_header_offset);
}

fn dictionaryAndRing(comptime Z: type) !void {
    const dictionary = Z.NativeDictionary.initRawContent("prelude-dict-XYZ");
    const seed = "0123456789_:;" ** 46 ++ "01";
    const first_blocks = "abcde" ++ "XYZabcde" ** 16 ++ "XYZ!" ++ seed ++ seed ++ seed[0..100];
    const input = first_blocks ++ first_blocks[first_blocks.len - 1024 ..][0..700];
    const literals = "abcde!" ++ seed;
    var sequences = [_]Z.ExternalSequence{
        .{ .literal_len = 3 },
        // This match runs from the dictionary through the preceding block
        // and current literals, then overlaps the bytes it just produced.
        .{ .literal_len = 2, .match_len = 131, .offset = 8 },
        .{ .literal_len = 1 },
        .{ .literal_len = seed.len },
        .{ .match_len = 700, .offset = seed.len },
        .{},
        .{},
        // The source straddles the first 1 KiB wrap in retained history.
        .{ .match_len = 700, .offset = 1024 },
        .{},
    };
    const options: Z.SequenceLiteralsOptions = .{
        .dictionary = dictionary,
        .window_log = 10,
        .block_size_max = 700,
    };
    const frame = try Z.encodeFrameFromSequencesAndLiteralsAlloc(allocator, literals, &sequences, options);
    defer allocator.free(frame);
    try expectDecoded(Z, input, frame, .{ .dictionary = dictionary, .max_block_size = 700 });
    try t.expectEqual(@as(u64, 1024), (try Z.inspectNativeFrameHeader(frame)).window_size);
    try t.expectEqual(@as(usize, 6), (try Z.summarizeNativeFrameBlocks(frame)).block_count);
    const first = try Z.inspectNativeFrameFirstBlock(frame);
    const second = try Z.inspectNativeFrameBlockAt(frame, first.next_header_offset);
    try t.expectEqual(@as(usize, 1), (try Z.inspectNativeFrameBlockSequenceModesWithDictionary(frame, second, dictionary)).sequence_count);

    sequences[7].offset += 1;
    try t.expectError(error.InvalidMatch, Z.encodeFrameFromSequencesAndLiteralsAlloc(allocator, literals, &sequences, options));
}

fn rejectedPlans(comptime Z: type) !void {
    const Case = struct {
        name: []const u8,
        expected: anyerror,
        sequences: []const Z.ExternalSequence,
        literals: []const u8 = "abc",
        options: Z.SequenceLiteralsOptions = .{},
    };
    const match: Z.ExternalSequence = .{ .literal_len = 3, .match_len = 3, .offset = 3 };
    const max = std.math.maxInt(usize);
    const cases = [_]Case{
        .{ .name = "no records", .expected = error.InvalidBlockPlan, .sequences = &.{} },
        .{ .name = "missing delimiter", .expected = error.InvalidBlockPlan, .sequences = &.{match} },
        .{ .name = "unused literals", .expected = error.InvalidBlockPlan, .sequences = &.{ match, .{} }, .literals = "abcd" },
        .{ .name = "missing leading literals", .expected = error.InvalidBlockPlan, .sequences = &.{ match, .{} }, .literals = "ab" },
        .{ .name = "missing trailing literals", .expected = error.InvalidBlockPlan, .sequences = &.{ match, .{ .literal_len = 1 } } },
        .{ .name = "oversized literal count", .expected = error.InvalidBlockPlan, .sequences = &.{.{ .literal_len = max }} },
        .{ .name = "oversized match count", .expected = error.InvalidBlockPlan, .sequences = &.{ .{ .literal_len = 3, .match_len = max, .offset = 3 }, .{} } },
        .{ .name = "oversized decoded block", .expected = error.InvalidBlockPlan, .sequences = &.{ match, .{} }, .options = .{ .block_size_max = 5 } },
        .{ .name = "short match", .expected = error.InvalidMatch, .sequences = &.{ .{ .literal_len = 3, .match_len = 2, .offset = 3 }, .{} } },
        .{ .name = "zero distance", .expected = error.InvalidMatch, .sequences = &.{ .{ .literal_len = 3, .match_len = 3 }, .{} } },
        .{ .name = "unavailable distance", .expected = error.InvalidMatch, .sequences = &.{ .{ .literal_len = 3, .match_len = 3, .offset = 4 }, .{} } },
        .{ .name = "offset on delimiter", .expected = error.InvalidMatch, .sequences = &.{ .{ .literal_len = 3, .offset = 1 }, .{} } },
        .{ .name = "short pledge", .expected = error.SizeMismatch, .sequences = &.{ match, .{} }, .options = .{ .expected_decoded_len = 5 } },
        .{ .name = "long pledge without size field", .expected = error.SizeMismatch, .sequences = &.{ match, .{} }, .options = .{ .expected_decoded_len = 7, .include_content_size = false } },
    };
    for (cases) |case| {
        errdefer std.debug.print("sequence literals rejection case: {s}\n", .{case.name});
        try t.expectError(case.expected, Z.encodeFrameFromSequencesAndLiteralsAlloc(allocator, case.literals, case.sequences, case.options));
    }
}

fn magiclessDictionaryChecksum(comptime Z: type) !void {
    const dictionary_bytes = try fixtures.fullDictionary(allocator);
    defer allocator.free(dictionary_bytes);
    const dictionary = (try Z.NativeDictionary.initFromStandardDictionary(dictionary_bytes)).dictionary;
    const sequences: []const Z.ExternalSequence = &.{ .{ .match_len = 64, .offset = 1 }, .{ .literal_len = 1 } };
    for ([_]bool{ true, false }) |include_id| {
        const frame = try Z.encodeFrameFromSequencesAndLiteralsAlloc(allocator, "b", sequences, .{
            .format = .magicless,
            .include_content_size = false,
            .include_dictionary_id = include_id,
            .dictionary = dictionary,
            .expected_decoded_len = fixtures.ll0_plain.len,
        });
        defer allocator.free(frame);
        const header = try Z.inspectNativeFrameHeaderWithFormat(frame, .magicless);
        try t.expect(header.has_checksum);
        try t.expectEqual(@as(?u64, null), header.content_size);
        try t.expectEqual(if (include_id) dictionary.id else 0, header.dictionary_id);
        try t.expectError(error.InvalidMagic, Z.inspectNativeFrameHeader(frame));
        const decode_options: Z.FrameDecodeOptions = .{ .format = .magicless, .dictionary = dictionary };
        try expectDecoded(Z, fixtures.ll0_plain, frame, decode_options);
        frame[frame.len - 1] ^= 1;
        try t.expectError(error.ChecksumMismatch, Z.decodeFrameAllocWithOptions(allocator, frame, decode_options));
    }
}

fn boundedHistory(comptime Z: type) !void {
    const block = "abc" ** 341;
    const block_count = 128;
    const decoded_len = block_count * block.len;
    var sequences: [2 * block_count]Z.ExternalSequence = undefined;
    for (0..block_count) |i| {
        const leading = if (i == 0) @as(usize, 3) else 0;
        sequences[2 * i] = .{ .literal_len = leading, .match_len = block.len - leading, .offset = 3 };
        sequences[2 * i + 1] = .{};
    }
    var profile: Z.EncodeMemoryProfile = .{};
    const frame = try Z.encodeFrameFromSequencesAndLiteralsAlloc(allocator, "abc", &sequences, .{
        .window_log = 20,
        .include_content_size = false,
        .block_size_max = block.len,
        .expected_decoded_len = decoded_len,
        .memory_profile = &profile,
    });
    defer allocator.free(frame);
    try t.expectEqual(@as(usize, 0), profile.live_requested_bytes);
    try t.expect(profile.peak_requested_bytes < decoded_len);
    const decoded = try Z.decodeFrameAllocWithOptions(allocator, frame, .{ .max_output_len = decoded_len });
    defer allocator.free(decoded);
    try t.expectEqual(@as(usize, decoded_len), decoded.len);
    for (0..block_count) |i| try t.expectEqualSlices(u8, block, decoded[i * block.len ..][0..block.len]);
}

fn appendTransaction(comptime Z: type) !void {
    const Case = struct {
        const literals = "de!";
        const dictionary_bytes = "dict-XYZ";
        const sequences = [_]Z.ExternalSequence{
            .{ .literal_len = 2, .match_len = 98, .offset = 5 },
            .{ .literal_len = 1 },
        };

        fn inject(test_allocator: std.mem.Allocator, expected: []const u8) !void {
            try run(test_allocator, expected, .{}, 0);
        }

        fn run(test_allocator: std.mem.Allocator, expected: []const u8, options: Z.SequenceLiteralsOptions, spare: usize) !void {
            const sequence_alignment = @alignOf(Z.ExternalSequence);
            const sequence_size = @sizeOf(@TypeOf(sequences));
            const literal_offset = sequence_alignment - 1 + sequence_size;
            const dictionary_offset = literal_offset + literals.len;
            const prefix_len = dictionary_offset + dictionary_bytes.len;
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(test_allocator);
            try out.ensureTotalCapacityPrecise(test_allocator, prefix_len + spare);
            out.items.len = prefix_len;
            @memset(out.items, 0);
            const address = @intFromPtr(out.items.ptr);
            const sequence_offset = std.mem.alignForward(usize, address, sequence_alignment) - address;
            const sequence_bytes: []align(sequence_alignment) u8 = @alignCast(out.items[sequence_offset..][0..sequence_size]);
            @memcpy(sequence_bytes, std.mem.sliceAsBytes(sequences[0..]));
            @memcpy(out.items[literal_offset..dictionary_offset], literals);
            @memcpy(out.items[dictionary_offset..], dictionary_bytes);
            const prefix = out.items[0..prefix_len].*;
            const original = out;
            var run_options = options;
            run_options.dictionary = Z.NativeDictionary.initRawContent(out.items[dictionary_offset..]);
            Z.encodeFrameFromSequencesAndLiteralsAppend(test_allocator, &out, out.items[literal_offset..dictionary_offset], std.mem.bytesAsSlice(Z.ExternalSequence, sequence_bytes), run_options) catch |err| {
                try t.expectEqual(original.items.ptr, out.items.ptr);
                try t.expectEqual(original.capacity, out.capacity);
                try t.expectEqualSlices(u8, &prefix, out.items);
                return err;
            };
            if (spare >= expected.len) try t.expectEqual(original.items.ptr, out.items.ptr);
            try t.expectEqualSlices(u8, &prefix, out.items[0..prefix_len]);
            try t.expectEqualSlices(u8, expected, out.items[prefix_len..]);
        }
    };

    const dictionary = Z.NativeDictionary.initRawContent(Case.dictionary_bytes);
    const expected = try Z.encodeFrameFromSequencesAndLiteralsAlloc(allocator, Case.literals, &Case.sequences, .{ .dictionary = dictionary });
    defer allocator.free(expected);
    try expectDecoded(Z, "de" ++ "XYZde" ** 19 ++ "XYZ!", expected, .{ .dictionary = dictionary });
    try t.checkAllAllocationFailures(allocator, Case.inject, .{expected});
    try Case.run(allocator, expected, .{}, expected.len);

    var profile: Z.EncodeMemoryProfile = .{};
    try Case.run(allocator, expected, .{ .memory_profile = &profile }, 0);
    const peak = profile.peak_requested_bytes;
    try t.expect(peak > 0);
    try t.expectEqual(@as(usize, 0), profile.live_requested_bytes);
    try Case.run(allocator, expected, .{ .max_total_working_memory = peak }, 0);
    var limited_profile: Z.EncodeMemoryProfile = .{};
    try t.expectError(error.WorkingMemoryLimitExceeded, Case.run(allocator, expected, .{
        .max_total_working_memory = peak - 1,
        .memory_profile = &limited_profile,
    }, 0));
    try t.expectEqual(@as(usize, 0), limited_profile.live_requested_bytes);
    try t.expectError(error.SizeMismatch, Case.run(allocator, expected, .{ .expected_decoded_len = 0 }, 0));
}

fn rejectedProfileAlias(comptime Z: type) !void {
    var profile: Z.EncodeMemoryProfile = .{};
    const profile_bytes = std.mem.asBytes(&profile);
    try t.expectError(error.InvalidBlockPlan, Z.encodeFrameFromSequencesAndLiteralsAlloc(allocator, profile_bytes[0..1], &.{.{ .literal_len = 1 }}, .{
        .memory_profile = &profile,
    }));
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    const prefix = "existing output";
    try out.appendSlice(allocator, prefix);
    try t.expectError(error.InvalidBlockPlan, Z.encodeFrameFromSequencesAndLiteralsAppend(allocator, &out, "", &.{}, .{
        .dictionary = Z.NativeDictionary.initRawContent(profile_bytes),
        .memory_profile = &profile,
    }));
    try t.expect(!profile.available);
    try t.expectEqualSlices(u8, prefix, out.items);
}
