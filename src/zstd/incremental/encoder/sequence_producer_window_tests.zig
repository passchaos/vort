const std = @import("std");
const core = @import("../../../core.zig");
const allocator = std.testing.allocator;
const testing = std.testing;

const dictionary_bytes = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!@#$%^&*()-=+[]{}";
const small_window = 1024;

pub fn contracts(comptime Z: type) !void {
    try matchAtWindowEdge(Z);
    try rejectExpiredMatches(Z);
    try cappedHistoryWithDictionary(Z);
}

fn matchAtWindowEdge(comptime Z: type) !void {
    const start = small_window - 1;
    var plain: [start + dictionary_bytes.len]u8 = undefined;
    fillPrefix(plain[0..start]);
    @memcpy(plain[start..], dictionary_bytes);
    const suffix = plain[plain.len - small_window ..];

    // The match starts just before dictionary expiry and keeps copying
    // dictionary bytes as the frame's output passes the window boundary.
    try run(Z, .{}, &.{
        .{ .bytes = plain[0..start], .dictionary = dictionary_bytes },
        .{
            .bytes = plain[start..],
            .history = plain[0..start],
            .dictionary = dictionary_bytes,
            .frame_offset = start,
            .sequence = .{ .match_len = dictionary_bytes.len, .offset = start + dictionary_bytes.len },
        },
        .{
            .bytes = suffix[0..dictionary_bytes.len],
            .history = suffix,
            .frame_offset = plain.len,
            .sequence = .{ .match_len = dictionary_bytes.len, .offset = small_window },
        },
    }, .decode);
}

fn rejectExpiredMatches(comptime Z: type) !void {
    var plain: [small_window + 1]u8 = undefined;
    fillPrefix(&plain);
    const split = small_window / 2;
    for ([_]usize{ small_window - 1, small_window, small_window + 1 }) |offset| {
        // At the preceding byte the callback still sees the dictionary.
        // A leading literal then moves the match start to the boundary.
        const before_window = offset < small_window;
        const literal_len: usize = @intFromBool(before_window);
        const start = offset + literal_len;
        try run(Z, .{}, &.{
            .{ .bytes = plain[0..split], .dictionary = dictionary_bytes },
            .{
                .bytes = plain[split..offset],
                .history = plain[0..split],
                .dictionary = dictionary_bytes,
                .frame_offset = split,
            },
            .{
                .bytes = if (before_window) "!" ++ dictionary_bytes else dictionary_bytes,
                .history = plain[offset -| small_window..offset],
                .dictionary = if (before_window) dictionary_bytes else "",
                .frame_offset = offset,
                .sequence = .{
                    .literal_len = literal_len,
                    .match_len = dictionary_bytes.len,
                    .offset = start + dictionary_bytes.len,
                },
            },
        }, .reject_match);
    }

    try run(Z, .{}, &.{
        .{ .bytes = plain[0..split], .dictionary = dictionary_bytes },
        .{
            .bytes = plain[split..],
            .history = plain[0..split],
            .dictionary = dictionary_bytes,
            .frame_offset = split,
        },
        .{
            .bytes = plain[0..dictionary_bytes.len],
            .history = plain[1..],
            .frame_offset = plain.len,
            .sequence = .{ .match_len = dictionary_bytes.len, .offset = plain.len },
        },
    }, .reject_match);
}

fn cappedHistoryWithDictionary(comptime Z: type) !void {
    const config: Config = .{ .window_log = 11, .history_cap = small_window };
    const split = small_window / 2;
    var plain: [small_window + 73]u8 = undefined;
    fillPrefix(&plain);
    var across_gap: [dictionary_bytes.len + 64]u8 = undefined;
    @memcpy(across_gap[0..dictionary_bytes.len], dictionary_bytes);
    @memcpy(across_gap[dictionary_bytes.len..], plain[0..64]);

    // The wire window would allow both matches. The producer can verify
    // the dictionary-only copy, while the other copy reaches discarded bytes.
    for ([_]Outcome{ .decode, .reject_match }) |outcome| {
        const bytes: []const u8 = if (outcome == .decode) dictionary_bytes else &across_gap;
        try run(Z, config, &.{
            .{ .bytes = plain[0..split], .dictionary = dictionary_bytes },
            .{
                .bytes = plain[split..],
                .history = plain[0..split],
                .dictionary = dictionary_bytes,
                .frame_offset = split,
            },
            .{
                .bytes = bytes,
                .history = plain[plain.len - small_window ..],
                .dictionary = dictionary_bytes,
                .frame_offset = plain.len,
                .sequence = .{ .match_len = bytes.len, .offset = plain.len + dictionary_bytes.len },
            },
        }, outcome);
    }
}

fn fillPrefix(bytes: []u8) void {
    var rng = std.Random.DefaultPrng.init(0x34d6_1547_b890_361c);
    rng.random().bytes(bytes);
}

const Config = struct {
    window_log: u6 = 10,
    history_cap: ?usize = null,
};

const Outcome = enum { decode, reject_match };

fn Script(comptime Z: type) type {
    return struct {
        const Self = @This();
        const Block = struct {
            bytes: []const u8,
            history: []const u8 = "",
            dictionary: []const u8 = "",
            frame_offset: core.StreamCount = 0,
            sequence: ?Z.ExternalSequence = null,
        };

        blocks: []const Block,
        window: u64,
        seen: usize = 0,
        mismatch: ?anyerror = null,

        fn produce(context: ?*anyopaque, input: Z.SequenceProducerInput, sequences: []Z.ExternalSequence) ?usize {
            const self: *Self = @ptrCast(@alignCast(context.?));
            const index = self.seen;
            self.seen += 1;
            if (index >= self.blocks.len or sequences.len == 0) return null;

            const block = self.blocks[index];
            self.expectInput(block, input, index + 1 == self.blocks.len) catch |err| {
                self.mismatch = err;
            };
            sequences[0] = block.sequence orelse .{ .literal_len = block.bytes.len };
            return 1;
        }

        fn expectInput(self: Self, block: Block, input: Z.SequenceProducerInput, last: bool) !void {
            try testing.expectEqualSlices(u8, block.bytes, input.block);
            try testing.expectEqualSlices(u8, block.history, input.history);
            try testing.expectEqualSlices(u8, block.dictionary, input.dictionary);
            try testing.expectEqual(block.frame_offset, input.frame_offset);
            try testing.expectEqual(self.window, input.window_size);
            try testing.expectEqual(last, input.last);
        }
    };
}

fn run(comptime Z: type, config: Config, blocks: []const Script(Z).Block, outcome: Outcome) !void {
    const dictionary = Z.NativeDictionary.initRawContent(dictionary_bytes);
    var script: Script(Z) = .{ .blocks = blocks, .window = @as(u64, 1) << config.window_log };
    var encoder = try Z.NativeIncrementalFrameEncoder.initWithPresetDictionary(allocator, .{
        .include_content_size = false,
        .window_log = config.window_log,
        .block_size_max = small_window,
        .max_match_history_len = config.history_cap,
    }, dictionary);
    defer encoder.deinit();
    try encoder.setSequenceProducer(.{ .context = &script, .produce = Script(Z).produce });

    var frame: std.ArrayList(u8) = .empty;
    defer frame.deinit(allocator);
    for (blocks, 0..) |block, index| {
        try feed(&encoder, block.bytes, &frame);
        if (index + 1 < blocks.len) try drain(&encoder, .flush, .need_input, &frame);
    }
    switch (outcome) {
        .decode => try drain(&encoder, .end, .done, &frame),
        .reject_match => {
            var output: [7]u8 = undefined;
            switch (encoder.stepWithDirectiveDetailed("", &output, .end)) {
                .failure => |failure| {
                    try testing.expectEqual(error.InvalidMatch, failure.err);
                    try testing.expectEqual(core.Progress{}, failure.progress);
                },
                .result => return error.ExpectedInvalidMatch,
            }
        },
    }
    if (script.mismatch) |err| return err;
    try testing.expectEqual(blocks.len, script.seen);
    if (outcome == .decode) {
        try expectCompressedMatches(Z, frame.items, blocks, dictionary, script.window);
        try expectDecoded(Z, frame.items, blocks, dictionary);
    }
}

fn feed(encoder: anytype, bytes: []const u8, frame: *std.ArrayList(u8)) !void {
    var offset: usize = 0;
    var output: [7]u8 = undefined;
    while (offset < bytes.len) {
        const step = try encoder.step(bytes[offset..@min(bytes.len, offset + 13)], &output);
        try testing.expect(step.status != .done);
        try testing.expect(step.progress.input_read != 0 or step.progress.output_written != 0);
        try frame.appendSlice(allocator, output[0..step.progress.output_written]);
        offset += step.progress.input_read;
    }
}

fn drain(encoder: anytype, directive: @TypeOf(encoder.*).Directive, until: core.StepResult.Status, frame: *std.ArrayList(u8)) !void {
    var output: [7]u8 = undefined;
    var step = try encoder.stepWithDirective("", &output, directive);
    while (true) : (step = try encoder.step("", &output)) {
        try testing.expectEqual(@as(usize, 0), step.progress.input_read);
        try frame.appendSlice(allocator, output[0..step.progress.output_written]);
        if (step.status == until) return;
        try testing.expectEqual(core.StepResult.Status.need_output, step.status);
        try testing.expect(step.progress.output_written != 0);
    }
}

fn expectCompressedMatches(comptime Z: type, frame: []const u8, blocks: []const Script(Z).Block, dictionary: Z.NativeDictionary, window: u64) !void {
    var wire = try Z.iterateNativeFrameBlocks(frame);
    try testing.expectEqual(window, wire.header.window_size);
    for (blocks) |block| {
        const actual = (try wire.next()) orelse return error.MissingBlock;
        if (block.sequence != null) {
            try testing.expectEqual(Z.NativeBlockType.compressed, actual.block_type);
            const modes = try Z.inspectNativeFrameBlockSequenceModesWithDictionary(frame, actual, dictionary);
            try testing.expectEqual(@as(usize, 1), modes.sequence_count);
        }
    }
    try testing.expectEqual(@as(?Z.NativeFrameBlockHeader, null), try wire.next());
}

fn expectDecoded(comptime Z: type, frame: []const u8, blocks: []const Script(Z).Block, dictionary: Z.NativeDictionary) !void {
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(allocator);
    for (blocks) |block| try expected.appendSlice(allocator, block.bytes);

    var decoder = Z.NativeIncrementalFrameDecoder.initWithDictionaryAndOptions(allocator, dictionary, .{
        .input_policy = .block_stream,
    });
    defer decoder.deinit();
    var offset: usize = 0;
    var written: usize = 0;
    var output: [11]u8 = undefined;
    while (true) {
        const step = try decoder.step(frame[offset..@min(frame.len, offset + 5)], &output);
        offset += step.progress.input_read;
        try testing.expect(step.progress.output_written <= expected.items.len - written);
        try testing.expectEqualSlices(u8, expected.items[written..][0..step.progress.output_written], output[0..step.progress.output_written]);
        written += step.progress.output_written;
        if (step.status == .done) break;
        try testing.expect(step.progress.input_read != 0 or step.progress.output_written != 0);
    }
    try decoder.finish();
    try testing.expectEqual(frame.len, offset);
    try testing.expectEqual(expected.items.len, written);
}
