//! Compare the external sequence entry points using a byte-at-a-time LZ77 model.
const std = @import("std");
const zstd = @import("vort").zstd;
const Runtime = @import("libzstd_runtime.zig").Runtime;

const seed_count = 32;
const first_seed = 0xf211_5312_c57f_ee91;
const seed_step = 0x9e37_79b9_7f4a_7c15;
const Sequence = zstd.ExternalSequence;

const Witness = enum {
    far_dictionary,
    dictionary_history_current_overlap,
    oldest_history,
    wrapped_history,
    empty_block,
    raw_fallback,
    rle_fallback,
};
const Witnesses = std.EnumSet(Witness);

const Block = struct {
    len: usize = 0,
    literals: usize = 0,
    matches: usize = 0,
    match_witnesses: Witnesses = .{},
};

const Model = struct {
    allocator: std.mem.Allocator,
    dictionary: []const u8,
    window: usize,
    plain: std.ArrayList(u8) = .empty,
    packed_literals: std.ArrayList(u8) = .empty,
    sequences: std.ArrayList(Sequence) = .empty,
    blocks: std.ArrayList(Block) = .empty,
    block_start: usize = 0,
    block: Block = .{},

    fn deinit(self: *Model) void {
        self.plain.deinit(self.allocator);
        self.packed_literals.deinit(self.allocator);
        self.sequences.deinit(self.allocator);
        self.blocks.deinit(self.allocator);
    }

    fn literals(self: *Model, random: std.Random, len: usize) !void {
        const start = self.packed_literals.items.len;
        try self.packed_literals.resize(self.allocator, start + len);
        const run = self.packed_literals.items[start..];
        random.bytes(run);
        try self.plain.appendSlice(self.allocator, run);
        self.block.literals += len;
    }

    fn match(self: *Model, random: std.Random, literal_len: usize, len: usize, distance: usize) !void {
        try self.literals(random, literal_len);
        const start = self.plain.items.len;
        const available = if (start < self.window) self.dictionary.len + start else self.window;
        std.debug.assert(len >= 3 and distance > 0 and distance <= available);

        // Each byte reads the concatenation of the dictionary and plaintext so
        // far, including bytes already produced by this match.
        try self.plain.ensureUnusedCapacity(self.allocator, len);
        for (0..len) |_| {
            const source = self.dictionary.len + self.plain.items.len - distance;
            const byte = if (source < self.dictionary.len)
                self.dictionary[source]
            else
                self.plain.items[source - self.dictionary.len];
            self.plain.appendAssumeCapacity(byte);
        }
        try self.sequences.append(self.allocator, .{ .literal_len = literal_len, .match_len = len, .offset = distance });
        self.block.matches += 1;

        if (distance > start) {
            if (distance > self.window) self.block.match_witnesses.insert(.far_dictionary);
            if (self.block_start != 0 and self.block_start < start and len > distance)
                self.block.match_witnesses.insert(.dictionary_history_current_overlap);
        }
        if (start == self.block_start and start > self.window and distance == self.window) {
            self.block.match_witnesses.insert(.oldest_history);
            // A block-start read at the full window distance also establishes
            // the ring capacity. This source begins near the allocation end.
            const source_index = (start - distance) % self.window;
            if (source_index + @min(len, distance) > self.window)
                self.block.match_witnesses.insert(.wrapped_history);
        }
    }

    fn endBlock(self: *Model, random: std.Random, tail_len: usize) !void {
        try self.literals(random, tail_len);
        try self.sequences.append(self.allocator, .{ .literal_len = tail_len });
        self.block.len = self.plain.items.len - self.block_start;
        try self.blocks.append(self.allocator, self.block);
        self.block_start = self.plain.items.len;
        self.block = .{};
    }

    fn fillBlock(self: *Model, random: std.Random, decoded_len: usize) !void {
        if (decoded_len < 24) return self.endBlock(random, decoded_len);
        const first_len = random.intRangeAtMost(usize, decoded_len / 3, decoded_len / 2);
        const tail = random.intRangeAtMost(usize, 0, 5);
        for ([_]usize{ first_len, decoded_len - first_len - tail }) |span| {
            const literal_len = random.intRangeAtMost(usize, 0, @min(16, span - 3));
            const available = @min(self.plain.items.len + literal_len, self.window);
            const distance = random.intRangeAtMost(usize, 1, available);
            try self.match(random, literal_len, span - literal_len, distance);
        }
        try self.endBlock(random, tail);
    }
};

pub fn verify(allocator: std.mem.Allocator, out: *std.Io.Writer, runtime: Runtime) !void {
    var counts = std.EnumArray(Witness, usize).initFill(0);
    for (0..seed_count) |index| {
        const seed = first_seed +% (seed_step *% @as(u64, @intCast(index)));
        const observed = try verifySeed(allocator, out, runtime, seed, index);
        var witness = observed.iterator();
        while (witness.next()) |kind| counts.getPtr(kind).* += 1;
    }
    const rejection_count = try verifyRejections(allocator);
    try out.print("case=packed_literals_matrix seeds={d} rejected={d} wire=identical decoded_by=libzstd", .{ seed_count, rejection_count });
    for (std.enums.values(Witness)) |kind| try out.print(" {s}={d}", .{ @tagName(kind), counts.get(kind) });
    try out.writeByte('\n');
    try out.flush();
}

fn verifySeed(allocator: std.mem.Allocator, out: *std.Io.Writer, runtime: Runtime, seed: u64, index: usize) !Witnesses {
    var prng = std.Random.DefaultPrng.init(seed);
    const random = prng.random();
    const window_log = random.intRangeAtMost(u6, 10, 11);
    const window = @as(usize, 1) << window_log;
    const block_limit = random.intRangeAtMost(usize, 640, 800);
    const dictionary = try allocator.alloc(u8, window + random.intRangeAtMost(usize, 160, 240));
    defer allocator.free(dictionary);
    random.bytes(dictionary);
    // Avoid interpreting random raw content as the trained-dictionary magic.
    dictionary[0] = 0;
    const input_dictionary = zstd.NativeDictionary.initRawContent(dictionary);
    var model: Model = .{ .allocator = allocator, .dictionary = dictionary, .window = window };
    defer model.deinit();
    var phase: []const u8 = "model";
    errdefer |err| {
        std.debug.print("case=packed_literals_matrix seed=0x{x} index={d} phase={s} error={s} window={d} block_limit={d} dictionary={d} plaintext={d} packed={d}\n", .{
            seed, index, phase, @errorName(err), window, block_limit, dictionary.len, model.plain.items.len, model.packed_literals.items.len,
        });
        for (model.sequences.items, 0..) |sequence, record| std.debug.print("  record={d} literals={d} match={d} offset={d}\n", .{
            record, sequence.literal_len, sequence.match_len, sequence.offset,
        });
    }

    try model.match(random, random.intRangeAtMost(usize, 3, 19), random.intRangeAtMost(usize, 91, 181), window + random.intRangeAtMost(usize, 21, 121));
    try model.endBlock(random, random.intRangeAtMost(usize, 0, 13));
    const lead = random.intRangeAtMost(usize, 1, 21);
    const cross_distance = model.plain.items.len + lead + random.intRangeAtMost(usize, 1, 19);
    try model.match(random, lead, cross_distance + random.intRangeAtMost(usize, 41, 129), cross_distance);
    try model.endBlock(random, random.intRangeAtMost(usize, 0, 15));

    var required = Witnesses.initMany(&.{ .far_dictionary, .dictionary_history_current_overlap, .oldest_history, .wrapped_history });
    if (index % 3 == 0) {
        try model.endBlock(random, 0);
        required.insert(.empty_block);
    }
    switch (index % 4) {
        0 => {
            try model.match(random, 7, 3, 7);
            try model.endBlock(random, 0);
            required.insert(.raw_fallback);
        },
        1 => {
            try model.match(random, 1, random.intRangeAtMost(usize, 32, 81), 1);
            try model.endBlock(random, 0);
            required.insert(.rle_fallback);
        },
        else => {},
    }

    // Arrange a full-window read from both sides of the ring's physical end.
    const to_wrap = random.intRangeAtMost(usize, 49, 139);
    const frontier = 2 * window - to_wrap;
    while (model.plain.items.len < frontier) {
        const len = @min(frontier - model.plain.items.len, random.intRangeAtMost(usize, 169, 563));
        try model.fillBlock(random, len);
    }
    try model.match(random, 0, to_wrap + random.intRangeAtMost(usize, 37, 149), window);
    try model.endBlock(random, random.intRangeAtMost(usize, 0, 15));
    try model.fillBlock(random, random.intRangeAtMost(usize, 29, 459));
    if (index % 7 == 0) {
        try model.endBlock(random, 0);
        required.insert(.empty_block);
    }

    const checksum = random.boolean();
    const include_content_size = random.boolean();
    phase = "encode_packed";
    const packed_wire = try zstd.encodeFrameFromSequencesAndLiteralsAlloc(allocator, model.packed_literals.items, model.sequences.items, .{
        .expected_decoded_len = @intCast(model.plain.items.len),
        .dictionary = input_dictionary,
        .window_log = window_log,
        .block_size_max = block_limit,
        .content_checksum = checksum,
        .include_content_size = include_content_size,
    });
    defer allocator.free(packed_wire);
    phase = "encode_plaintext";
    const plain_wire = try zstd.encodeFrameFromSequencesAlloc(allocator, model.plain.items, model.sequences.items, .{
        .block_delimiters = .explicit,
        .dictionary = input_dictionary,
        .window_log = window_log,
        .block_size_max = block_limit,
        .content_checksum = checksum,
        .include_content_size = include_content_size,
    });
    defer allocator.free(plain_wire);
    phase = "wire_identity";
    try std.testing.expectEqualSlices(u8, plain_wire, packed_wire);

    phase = "libzstd_decode";
    const decoded = try allocator.alloc(u8, model.plain.items.len);
    defer allocator.free(decoded);
    try runtime.decodeUsingDict(packed_wire, decoded, dictionary);
    try std.testing.expectEqualSlices(u8, model.plain.items, decoded);

    phase = "wire_witnesses";
    const observed = try inspectWitnesses(packed_wire, model, input_dictionary, checksum, include_content_size);
    var missing = required.differenceWith(observed).iterator();
    if (missing.next()) |first| {
        try out.print("case=packed_literals_matrix seed=0x{x} missing_witness={s}", .{ seed, @tagName(first) });
        while (missing.next()) |kind| try out.print(",{s}", .{@tagName(kind)});
        try out.writeByte('\n');
        try out.flush();
        return error.MissingMatrixWitness;
    }
    return observed;
}

fn inspectWitnesses(wire: []const u8, model: Model, dictionary: zstd.NativeDictionary, checksum: bool, include_content_size: bool) !Witnesses {
    var blocks = try zstd.iterateNativeFrameBlocks(wire);
    try std.testing.expectEqual(@as(u64, model.window), blocks.header.window_size);
    try std.testing.expectEqual(checksum, blocks.header.has_checksum);
    const expected_content_size: ?u64 = if (include_content_size) model.plain.items.len else null;
    try std.testing.expectEqual(expected_content_size, blocks.header.content_size);

    var observed: Witnesses = .{};
    for (model.blocks.items, 0..) |expected, index| {
        const block = (try blocks.next()) orelse return error.MissingMatrixBlock;
        try std.testing.expectEqual(index + 1 == model.blocks.items.len, block.last);
        switch (block.block_type) {
            .raw => {
                try std.testing.expectEqual(expected.len, block.payload_len);
                if (expected.len == 0) observed.insert(.empty_block);
                if (expected.matches != 0) observed.insert(.raw_fallback);
            },
            .rle => {
                try std.testing.expectEqual(expected.len, block.payload_len);
                if (expected.matches != 0) observed.insert(.rle_fallback);
            },
            .compressed => {
                const modes = try zstd.inspectNativeFrameBlockSequenceModesWithDictionary(wire, block, dictionary);
                if (modes.sequence_count == 0) {
                    try std.testing.expectEqual(expected.len, modes.regenerated_literals_size);
                } else {
                    try std.testing.expectEqual(expected.matches, modes.sequence_count);
                    try std.testing.expectEqual(expected.literals, modes.regenerated_literals_size);
                    observed = observed.unionWith(expected.match_witnesses);
                }
            },
        }
    }
    try std.testing.expect((try blocks.next()) == null);
    try std.testing.expectEqual(wire.len, blocks.next_header_offset);
    return observed;
}

fn verifyRejections(allocator: std.mem.Allocator) !usize {
    const Case = struct {
        name: []const u8,
        literals: []const u8,
        sequences: []const Sequence,
        options: zstd.SequenceLiteralsOptions = .{},
        expected: anyerror,
    };
    const valid: []const Sequence = &.{ .{ .literal_len = 3, .match_len = 12, .offset = 3 }, .{} };
    const cases = [_]Case{
        .{ .name = "missing_literal", .literals = "ab", .sequences = valid, .expected = error.InvalidBlockPlan },
        .{ .name = "surplus_literal", .literals = "abcd", .sequences = valid, .expected = error.InvalidBlockPlan },
        .{ .name = "incorrect_pledge", .literals = "abc", .sequences = valid, .options = .{ .expected_decoded_len = 14 }, .expected = error.SizeMismatch },
        .{
            .name = "unavailable_offset",
            .literals = "abc",
            .sequences = &.{ .{ .literal_len = 3, .match_len = 12, .offset = 4 }, .{} },
            .expected = error.InvalidMatch,
        },
        .{
            .name = "dictionary_after_window",
            .literals = "a",
            .sequences = &.{ .{ .literal_len = 1, .match_len = 1023, .offset = 1 }, .{}, .{ .match_len = 3, .offset = 1025 }, .{} },
            .options = .{ .dictionary = zstd.NativeDictionary.initRawContent("abc"), .window_log = 10, .block_size_max = 1024 },
            .expected = error.InvalidMatch,
        },
    };
    for (cases) |case| {
        errdefer std.debug.print("case=packed_literals_matrix rejection={s}\n", .{case.name});
        const result = zstd.encodeFrameFromSequencesAndLiteralsAlloc(allocator, case.literals, case.sequences, case.options);
        if (result) |wire| allocator.free(wire) else |_| {}
        try std.testing.expectError(case.expected, result);
    }
    return cases.len;
}
