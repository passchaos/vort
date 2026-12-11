const std = @import("std");
const fixtures = @import("hq_test_helpers.zig");
const total_budget = @import("total_budget.zig");
const t = std.testing;
const allocator = t.allocator;

pub fn contracts(comptime Zstd: type) !void {
    try implicitBlocks(Zstd);
    try explicitBlocks(Zstd);
    try largeSequenceBlock(Zstd);
    try rejectedSequences(Zstd);
    try dictionaries(Zstd);
    try dictionaryWindow(Zstd);
    try magiclessChecksum(Zstd);
    try memoryBudget(Zstd);
    try appendTransaction(Zstd);
    try rejectedProfileAliases(Zstd);
}

fn expectDecoded(comptime Zstd: type, input: []const u8, frame: []const u8, options: Zstd.FrameDecodeOptions) !void {
    const decoded = try Zstd.decodeFrameAllocWithOptions(allocator, frame, options);
    defer allocator.free(decoded);
    try t.expectEqualSlices(u8, input, decoded);
}

fn implicitBlocks(comptime Zstd: type) !void {
    const literals = "z" ** 60 ++ "abc";
    const match = "abc" ** 43 ++ "a";
    const input = literals ++ match ++ "tail";
    const sequences: []const Zstd.ExternalSequence = &.{.{
        .literal_len = literals.len,
        .match_len = match.len,
        .offset = 3,
    }};

    // The first block has room for one or two match bytes. The match also
    // overlaps its source and continues through the middle blocks.
    for ([_]usize{ 64, 65 }) |max_block_size| {
        const frame = try Zstd.encodeFrameFromSequencesAlloc(allocator, input, sequences, .{ .block_size_max = max_block_size });
        defer allocator.free(frame);
        try expectDecoded(Zstd, input, frame, .{ .max_block_size = max_block_size });
        const summary = try Zstd.summarizeNativeFrameBlocks(frame);
        try t.expectEqual(@as(usize, 4), summary.block_count);
        const first = try Zstd.inspectNativeFrameFirstBlock(frame);
        const second = try Zstd.inspectNativeFrameBlockAt(frame, first.next_header_offset);
        const modes = try Zstd.inspectNativeFrameBlockSequenceModes(frame, second);
        try t.expectEqual(@as(usize, 1), modes.sequence_count);
    }

    for ([_][]const u8{ "", "literal-only input" }) |literal_only| {
        const frame = try Zstd.encodeFrameFromSequencesAlloc(allocator, literal_only, &.{}, .{});
        defer allocator.free(frame);
        try expectDecoded(Zstd, literal_only, frame, .{});
        try t.expectEqual(@as(?u64, literal_only.len), (try Zstd.inspectNativeFrameHeader(frame)).content_size);
        try t.expectEqual(@as(usize, 1), (try Zstd.summarizeNativeFrameBlocks(frame)).block_count);
    }
}

fn explicitBlocks(comptime Zstd: type) !void {
    const input = "abc" ** 22 ++ "tail" ++ "abc" ** 20 ++ "!";
    const sequences: []const Zstd.ExternalSequence = &.{
        .{ .literal_len = 3, .match_len = 63, .offset = 3 },
        .{ .literal_len = 4 },
        .{},
        .{ .match_len = 60, .offset = 64 },
        .{ .literal_len = 1 },
        .{},
    };
    const frame = try Zstd.encodeFrameFromSequencesAlloc(allocator, input, sequences, .{
        .block_delimiters = .explicit,
        .block_size_max = 70,
        .content_checksum = false,
    });
    defer allocator.free(frame);
    try expectDecoded(Zstd, input, frame, .{ .max_block_size = 70 });
    try t.expect(!(try Zstd.inspectNativeFrameHeader(frame)).has_checksum);
    try t.expectEqual(@as(usize, 4), (try Zstd.summarizeNativeFrameBlocks(frame)).block_count);
    const first = try Zstd.inspectNativeFrameFirstBlock(frame);
    const second = try Zstd.inspectNativeFrameBlockAt(frame, first.next_header_offset);
    const third = try Zstd.inspectNativeFrameBlockAt(frame, second.next_header_offset);
    const fourth = try Zstd.inspectNativeFrameBlockAt(frame, third.next_header_offset);
    try t.expectEqual(@as(usize, 0), second.payload_len);
    try t.expectEqual(@as(usize, 0), fourth.payload_len);
    try t.expect(!second.last and fourth.last);
    try t.expectEqual(frame.len, fourth.next_header_offset);
    const modes = try Zstd.inspectNativeFrameBlockSequenceModes(frame, third);
    try t.expectEqual(@as(usize, 1), modes.sequence_count);
    try t.expectEqual(@as(usize, 1), modes.regenerated_literals_size);
}

fn largeSequenceBlock(comptime Zstd: type) !void {
    const pattern = "vort: external sequence!";
    const sequence_count = 600;
    const input = pattern ** (sequence_count + 1);
    var sequences: [sequence_count]Zstd.ExternalSequence = @splat(.{ .match_len = pattern.len, .offset = pattern.len });
    sequences[0].literal_len = pattern.len;
    const frame = try Zstd.encodeFrameFromSequencesAlloc(allocator, input, &sequences, .{});
    defer allocator.free(frame);
    const block = try Zstd.inspectNativeFrameFirstBlock(frame);
    try t.expect(block.last);
    const modes = try Zstd.inspectNativeFrameBlockSequenceModes(frame, block);
    try t.expectEqual(@as(usize, sequence_count), modes.sequence_count);
    try expectDecoded(Zstd, input, frame, .{});
}

fn rejectedSequences(comptime Zstd: type) !void {
    const max = std.math.maxInt(usize);
    const Case = struct {
        expected: anyerror,
        sequences: []const Zstd.ExternalSequence,
        input: []const u8 = "abcabc",
        options: Zstd.ExternalSequenceOptions = .{},
    };
    const explicit: Zstd.ExternalSequenceOptions = .{ .block_delimiters = .explicit };
    const cases = [_]Case{
        .{ .expected = error.InvalidMatch, .sequences = &.{.{ .literal_len = 3, .match_len = 2, .offset = 3 }} },
        .{ .expected = error.InvalidMatch, .sequences = &.{.{ .literal_len = 3, .match_len = 3 }} },
        .{ .expected = error.InvalidMatch, .sequences = &.{.{ .literal_len = 3, .match_len = 3, .offset = 4 }} },
        .{ .expected = error.InvalidMatch, .sequences = &.{.{ .literal_len = 3, .match_len = 3, .offset = max }} },
        .{ .expected = error.InvalidMatch, .input = "abcabd", .sequences = &.{.{ .literal_len = 3, .match_len = 3, .offset = 3 }} },
        .{
            .expected = error.InvalidMatch,
            .input = "abc" ++ "z" ** 1022 ++ "abc",
            .sequences = &.{.{ .literal_len = 1025, .match_len = 3, .offset = 1025 }},
            .options = .{ .window_log = 10 },
        },
        .{ .expected = error.InvalidBlockPlan, .sequences = &.{.{ .literal_len = max, .match_len = 3, .offset = 3 }} },
        .{ .expected = error.InvalidBlockPlan, .sequences = &.{.{ .literal_len = 3, .match_len = max, .offset = 3 }} },
        .{ .expected = error.InvalidBlockPlan, .sequences = &.{.{ .literal_len = 3, .match_len = 4, .offset = 3 }} },
        .{ .expected = error.InvalidBlockPlan, .sequences = &.{.{ .literal_len = 6 }} },
        .{ .expected = error.InvalidBlockPlan, .sequences = &.{}, .options = explicit },
        .{ .expected = error.InvalidBlockPlan, .sequences = &.{.{ .literal_len = 3, .match_len = 3, .offset = 3 }}, .options = explicit },
        .{ .expected = error.InvalidBlockPlan, .sequences = &.{.{ .literal_len = 5 }}, .options = explicit },
        .{ .expected = error.InvalidBlockPlan, .sequences = &.{ .{ .literal_len = 6 }, .{ .literal_len = 1 } }, .options = explicit },
        .{ .expected = error.InvalidBlockPlan, .sequences = &.{.{ .literal_len = max }}, .options = explicit },
        .{
            .expected = error.InvalidBlockPlan,
            .sequences = &.{ .{ .literal_len = 3, .match_len = 3, .offset = 3 }, .{} },
            .options = .{ .block_delimiters = .explicit, .block_size_max = 5 },
        },
    };
    for (cases, 0..) |case, index| {
        errdefer std.debug.print("external sequence rejection case {d}\n", .{index});
        try t.expectError(case.expected, Zstd.encodeFrameFromSequencesAlloc(allocator, case.input, case.sequences, case.options));
    }
}

fn dictionaries(comptime Zstd: type) !void {
    const raw = Zstd.NativeDictionary.initRawContent("unused-prefix-abc");
    const raw_input = "abc" ** 64 ++ "!";
    const raw_sequences: []const Zstd.ExternalSequence = &.{.{ .match_len = raw_input.len - 1, .offset = 3 }};
    const raw_frame = try Zstd.encodeFrameFromSequencesAlloc(allocator, raw_input, raw_sequences, .{ .dictionary = raw });
    defer allocator.free(raw_frame);
    try t.expectEqual(@as(u32, 0), (try Zstd.inspectNativeFrameHeader(raw_frame)).dictionary_id);
    const raw_block = try Zstd.inspectNativeFrameFirstBlock(raw_frame);
    const raw_modes = try Zstd.inspectNativeFrameBlockSequenceModesWithDictionary(raw_frame, raw_block, raw);
    try t.expectEqual(@as(usize, 1), raw_modes.sequence_count);
    try expectDecoded(Zstd, raw_input, raw_frame, .{ .dictionary = raw });
    try t.expectError(error.InvalidMatch, Zstd.encodeFrameFromSequencesAlloc(allocator, raw_input, raw_sequences, .{}));

    const bytes = try fixtures.fullDictionary(allocator);
    defer allocator.free(bytes);
    const full = (try Zstd.NativeDictionary.initFromStandardDictionary(bytes)).dictionary;
    const full_input = fixtures.ll0_plain;
    const full_sequences: []const Zstd.ExternalSequence = &.{.{ .match_len = full_input.len - 1, .offset = 1 }};
    for ([_]bool{ true, false }) |include_id| {
        const frame = try Zstd.encodeFrameFromSequencesAlloc(allocator, full_input, full_sequences, .{
            .dictionary = full,
            .include_dictionary_id = include_id,
        });
        defer allocator.free(frame);
        try t.expectEqual(if (include_id) full.id else 0, (try Zstd.inspectNativeFrameHeader(frame)).dictionary_id);
        const block = try Zstd.inspectNativeFrameFirstBlock(frame);
        const modes = try Zstd.inspectNativeFrameBlockSequenceModesWithDictionary(frame, block, full);
        try t.expectEqual(@as(usize, 1), modes.sequence_count);
        try expectDecoded(Zstd, full_input, frame, .{ .dictionary = full });
    }
}

fn dictionaryWindow(comptime Zstd: type) !void {
    const window_size = 1024;
    const content = "abcdefg" ** 220;
    const raw = Zstd.NativeDictionary.initRawContent(content);
    const options: Zstd.ExternalSequenceOptions = .{ .window_log = 10, .dictionary = raw };
    const expired = "x" ** window_size ++ content[content.len - 3 ..];
    try t.expectError(error.InvalidMatch, Zstd.encodeFrameFromSequencesAlloc(allocator, expired, &.{.{
        .literal_len = window_size,
        .match_len = 3,
        .offset = window_size + 3,
    }}, options));

    // The match starts in dictionary history. Its second fragment begins at
    // the filled window, so the encoder must represent it as literals.
    const input = content ++ "!";
    const frame = try Zstd.encodeFrameFromSequencesAlloc(allocator, input, &.{.{
        .match_len = content.len,
        .offset = content.len,
    }}, options);
    defer allocator.free(frame);
    try t.expectEqual(@as(u64, window_size), (try Zstd.inspectNativeFrameHeader(frame)).window_size);
    const first = try Zstd.inspectNativeFrameFirstBlock(frame);
    const second = try Zstd.inspectNativeFrameBlockAt(frame, first.next_header_offset);
    try t.expect(!first.last and second.last);
    const first_modes = try Zstd.inspectNativeFrameBlockSequenceModesWithDictionary(frame, first, raw);
    const second_modes = try Zstd.inspectNativeFrameBlockSequenceModesWithDictionary(frame, second, raw);
    try t.expectEqual(@as(usize, 1), first_modes.sequence_count);
    try t.expectEqual(@as(usize, 0), second_modes.sequence_count);
    try expectDecoded(Zstd, input, frame, .{ .dictionary = raw });
}

const repeat_input = "abc" ** 64 ++ "!";

fn repeatSequences(comptime Zstd: type) []const Zstd.ExternalSequence {
    return &.{.{ .literal_len = 3, .match_len = repeat_input.len - 4, .offset = 3 }};
}

fn magiclessChecksum(comptime Zstd: type) !void {
    const frame = try Zstd.encodeFrameFromSequencesAlloc(allocator, repeat_input, repeatSequences(Zstd), .{
        .format = .magicless,
        .include_content_size = false,
    });
    defer allocator.free(frame);
    const header = try Zstd.inspectNativeFrameHeaderWithFormat(frame, .magicless);
    try t.expect(header.has_checksum);
    try t.expectEqual(@as(?u64, null), header.content_size);
    try t.expectError(error.InvalidMagic, Zstd.inspectNativeFrameHeader(frame));
    try expectDecoded(Zstd, repeat_input, frame, .{ .format = .magicless });
    frame[frame.len - 1] ^= 1;
    try t.expectError(error.ChecksumMismatch, Zstd.decodeFrameAllocWithOptions(allocator, frame, .{ .format = .magicless }));
}

fn memoryBudget(comptime Zstd: type) !void {
    var profile: Zstd.EncodeMemoryProfile = .{};
    const frame = try Zstd.encodeFrameFromSequencesAlloc(allocator, repeat_input, repeatSequences(Zstd), .{ .memory_profile = &profile });
    defer allocator.free(frame);
    const peak = profile.peak_requested_bytes;
    try t.expect(peak > 0);
    try t.expectEqual(@as(usize, 0), profile.live_requested_bytes);
    const exact = try Zstd.encodeFrameFromSequencesAlloc(allocator, repeat_input, repeatSequences(Zstd), .{ .max_total_working_memory = peak });
    defer allocator.free(exact);
    try t.expectEqualSlices(u8, frame, exact);
    try t.expectError(error.WorkingMemoryLimitExceeded, Zstd.encodeFrameFromSequencesAlloc(allocator, repeat_input, repeatSequences(Zstd), .{
        .max_total_working_memory = peak - 1,
    }));
}

fn appendTransaction(comptime Zstd: type) !void {
    const Case = struct {
        fn run(test_allocator: std.mem.Allocator, expected_frame: []const u8) !void {
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(test_allocator);
            try out.ensureTotalCapacityPrecise(test_allocator, repeat_input.len);
            out.appendSliceAssumeCapacity(repeat_input);
            const original = out;
            _ = Zstd.encodeFrameFromSequencesAppend(test_allocator, &out, out.items, repeatSequences(Zstd), .{}) catch |err| {
                try t.expectEqual(original.items.ptr, out.items.ptr);
                try t.expectEqual(original.capacity, out.capacity);
                try t.expectEqualSlices(u8, repeat_input, out.items);
                return err;
            };
            try t.expectEqualSlices(u8, repeat_input, out.items[0..repeat_input.len]);
            try t.expectEqualSlices(u8, expected_frame, out.items[repeat_input.len..]);
        }
    };
    const expected = try Zstd.encodeFrameFromSequencesAlloc(allocator, repeat_input, repeatSequences(Zstd), .{});
    defer allocator.free(expected);
    try t.checkAllAllocationFailures(allocator, Case.run, .{expected});

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    try out.ensureTotalCapacityPrecise(allocator, repeat_input.len);
    out.appendSliceAssumeCapacity(repeat_input);
    const original = out;
    try t.expectError(error.WorkingMemoryLimitExceeded, Zstd.encodeFrameFromSequencesAppend(allocator, &out, out.items, repeatSequences(Zstd), .{
        .max_total_working_memory = 0,
    }));
    try t.expectError(error.InvalidMatch, Zstd.encodeFrameFromSequencesAppend(allocator, &out, out.items, &.{.{
        .literal_len = 3,
        .match_len = 3,
        .offset = 2,
    }}, .{}));
    // The first explicit block can already be staged when a later match fails.
    try t.expectError(error.InvalidMatch, Zstd.encodeFrameFromSequencesAppend(allocator, &out, out.items, &.{
        .{ .literal_len = 3 },
        .{ .match_len = 3, .offset = 2 },
        .{ .literal_len = repeat_input.len - 6 },
    }, .{ .block_delimiters = .explicit }));
    try t.expectEqual(original.items.ptr, out.items.ptr);
    try t.expectEqual(original.capacity, out.capacity);
    try t.expectEqualSlices(u8, repeat_input, out.items);
}

fn rejectedProfileAliases(comptime Zstd: type) !void {
    var profile: Zstd.EncodeMemoryProfile = .{};
    const input = std.mem.asBytes(&profile.available);
    const encoded = Zstd.encodeFrameFromSequencesAlloc(allocator, input, &.{}, .{ .memory_profile = &profile });
    if (encoded) |wire| {
        allocator.free(wire);
        return error.ExpectedProfileAliasRejection;
    } else |err| try t.expectEqual(error.InvalidBlockPlan, err);
    try t.expectEqualDeep(Zstd.EncodeMemoryProfile{}, profile);

    // The effective profile can be inherited even when the options omit it.
    var parent = try total_budget.Entry.init(allocator, Zstd.ExternalSequenceOptions{ .memory_profile = &profile });
    defer parent.deinit();
    const before = profile;
    const borrowed = std.mem.asBytes(&profile.live_requested_bytes);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(parent.allocator());
    try t.expectError(error.InvalidBlockPlan, Zstd.encodeFrameFromSequencesAppend(parent.allocator(), &out, borrowed, &.{}, .{}));
    try t.expectEqualDeep(before, profile);
    try t.expectEqual(@as(usize, 0), out.capacity);

    // Spare destination bytes can also contain a profile. Appending would
    // overwrite it when the frame is published.
    var backing: [1024]u8 align(@alignOf(Zstd.EncodeMemoryProfile)) = undefined;
    var storage = std.heap.FixedBufferAllocator.init(&backing);
    var destination: std.ArrayList(u8) = .empty;
    defer destination.deinit(storage.allocator());
    try destination.ensureTotalCapacityPrecise(storage.allocator(), 256);
    const spare_profile: *Zstd.EncodeMemoryProfile = @ptrCast(@alignCast(destination.allocatedSlice().ptr));
    spare_profile.* = .{};
    try t.expectError(error.InvalidBlockPlan, Zstd.encodeFrameFromSequencesAppend(storage.allocator(), &destination, "", &.{}, .{ .memory_profile = spare_profile }));
    try t.expectEqualDeep(Zstd.EncodeMemoryProfile{}, spare_profile.*);
    try t.expectEqual(@as(usize, 0), destination.items.len);
    try t.expectEqual(@as(usize, 256), destination.capacity);
}
