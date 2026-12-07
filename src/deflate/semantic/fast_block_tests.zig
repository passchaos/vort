//! Tests for the total-bit one-shot block decoder (`fast_block.zig`).
//!
//! Crafted blocks cover each copy kind, subtable codes, stride runs and the
//! error contracts. Every crafted result is checked against the semantic
//! loop, which stays the reference for the same tables, and against a model
//! of the tokens. Random inputs then compare the public decode with its
//! input across encoder levels and output sizes.

const std = @import("std");
const deflate = @import("../../deflate.zig");
const huffman = @import("../../huffman.zig");
const bits = @import("../../bitstream.zig");
const Semantic = @import("decoder.zig");
const fast_block = @import("fast_block.zig");
const tables = @import("tables.zig");

const allocator = std.testing.allocator;

const Token = union(enum) {
    literal: u8,
    match: struct { length: usize, distance: usize },
};

/// A final dynamic block with explicit code lengths. Its code-length code
/// gives all sixteen length symbols a four-bit codeword.
const Block = struct {
    literal_lengths: [286]u4 = @splat(0),
    distance_lengths: [30]u4 = @splat(0),
    tokens: []const Token,
    /// Zero bytes appended after the block, so a decode that stops early
    /// still has input behind its loop reserves.
    trailing: usize = 64,
    /// Zero bits written after the end-of-block codeword, before the byte
    /// alignment.
    pad_bits: u3 = 0,
    /// Writes every distance codeword as this single bit instead of the
    /// encoded symbol. Only meaningful for a one-bit distance code.
    distance_bit_override: ?u1 = null,
    /// The tokens may contain a match that reaches before the output start.
    /// The model output is then meaningless.
    invalid_match: bool = false,
};

/// Table encoders already store codewords in stream order.
fn writeSymbol(writer: *bits.BitWriter, encoder: anytype, symbol: usize) !void {
    try std.testing.expect(encoder.bits[symbol] > 0);
    try writer.writeBits(allocator, encoder.codes[symbol], @intCast(encoder.bits[symbol]));
}

fn lengthSymbol(length: usize) struct { symbol: u16, extra_bits: u6, extra: usize } {
    if (length == 258) return .{ .symbol = 285, .extra_bits = 0, .extra = 0 };
    for (tables.length_table, 257..) |metadata, symbol| {
        const base: usize = metadata.base;
        const span = @as(usize, 1) << @intCast(metadata.extra_bits);
        if (length >= base and length < base + span) {
            return .{ .symbol = @intCast(symbol), .extra_bits = metadata.extra_bits, .extra = length - base };
        }
    }
    unreachable;
}

fn distanceSymbol(distance: usize) struct { symbol: u16, extra_bits: u6, extra: usize } {
    for (tables.distance_table, 0..) |metadata, symbol| {
        const base: usize = metadata.base;
        const span = @as(usize, 1) << @intCast(metadata.extra_bits);
        if (distance >= base and distance < base + span) {
            return .{ .symbol = @intCast(symbol), .extra_bits = metadata.extra_bits, .extra = distance - base };
        }
    }
    unreachable;
}

fn encodeBlock(block: *const Block) !struct { wire: []u8, output: []u8, stream_bits: usize } {
    const literal_encoder = try huffman.HuffmanTable(286).Encoder.init(&block.literal_lengths);
    const distance_encoder = try huffman.HuffmanTable(30).Encoder.init(&block.distance_lengths);

    var writer: bits.BitWriter = .{};
    defer writer.deinit(allocator);
    try writer.writeBits(allocator, 0b101, 3); // final, dynamic
    try writer.writeBits(allocator, 286 - 257, 5);
    try writer.writeBits(allocator, 30 - 1, 5);
    try writer.writeBits(allocator, 19 - 4, 4);
    const order = [19]u8{ 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 };
    for (order) |symbol| {
        try writer.writeBits(allocator, if (symbol < 16) 4 else 0, 3);
    }
    for (block.literal_lengths) |length| {
        try writer.writeBits(allocator, @as(u16, @bitReverse(@as(u8, length))) >> 4, 4);
    }
    for (block.distance_lengths) |length| {
        try writer.writeBits(allocator, @as(u16, @bitReverse(@as(u8, length))) >> 4, 4);
    }

    var model: std.ArrayList(u8) = .empty;
    defer model.deinit(allocator);
    for (block.tokens) |token| {
        switch (token) {
            .literal => |byte| {
                try writeSymbol(&writer, &literal_encoder, byte);
                try model.append(allocator, byte);
            },
            .match => |match| {
                const length = lengthSymbol(match.length);
                const offset = distanceSymbol(match.distance);
                try writeSymbol(&writer, &literal_encoder, length.symbol);
                try writer.writeBits(allocator, length.extra, @intCast(length.extra_bits));
                if (block.distance_bit_override) |bit| {
                    try writer.writeBits(allocator, bit, 1);
                } else {
                    try writeSymbol(&writer, &distance_encoder, offset.symbol);
                    try writer.writeBits(allocator, offset.extra, @intCast(offset.extra_bits));
                }
                if (block.distance_bit_override == null and !block.invalid_match) {
                    try std.testing.expect(match.distance <= model.items.len);
                    for (0..match.length) |_| {
                        try model.append(allocator, model.items[model.items.len - match.distance]);
                    }
                }
            },
        }
    }
    try writeSymbol(&writer, &literal_encoder, 256);
    // Bits of the block itself, before padding and trailing bytes.
    const stream_bits = writer.bytes.items.len * 8 + writer.bit_index;
    try writer.writeBits(allocator, 0, block.pad_bits);
    try writer.alignToByte(allocator);
    try writer.bytes.appendNTimes(allocator, 0, block.trailing);
    return .{
        .wire = try writer.bytes.toOwnedSlice(allocator),
        .output = try model.toOwnedSlice(allocator),
        .stream_bits = stream_bits,
    };
}

/// Give the used symbols a complete code whose lengths differ by at most
/// one bit.
fn assignComplete(lengths: []u4, used: []const u16) void {
    @memset(lengths, 0);
    if (used.len == 1) {
        lengths[used[0]] = 1;
        return;
    }
    var width: u4 = 1;
    while ((@as(usize, 1) << @intCast(width)) < used.len) : (width += 1) {}
    const short = (@as(usize, 1) << @intCast(width)) - used.len;
    for (used, 0..) |symbol, index| {
        lengths[symbol] = if (index < short) width - 1 else width;
    }
}

const LoopOutcome = union(enum) {
    written: usize,
    failed: deflate.Error,
};

fn runFast(reader: *bits.BufferedBitReader, output: []u8, initial: usize, literal_table: *const huffman.HuffmanTable(286), distance_table: *const huffman.HuffmanTable(30)) LoopOutcome {
    var block_tables: fast_block.BlockTables = undefined;
    if (!block_tables.init(literal_table, distance_table)) return .{ .failed = error.InvalidHuffmanCode };
    if (fast_block.decodeDynamicBlock(reader, output, initial, &block_tables)) |written| {
        return .{ .written = written };
    } else |err| {
        return .{ .failed = err };
    }
}

fn runSemantic(reader: *bits.BufferedBitReader, output: []u8, initial: usize, literal_table: *const huffman.HuffmanTable(286), distance_table: *const huffman.HuffmanTable(30)) LoopOutcome {
    var decoder: Semantic.SemanticDynamicDecoder = undefined;
    if (!decoder.init(literal_table, distance_table)) return .{ .failed = error.InvalidHuffmanCode };
    if (Semantic.decodeDynamicBlockIntoLinearMode(false, false, false, false, false, reader, output, initial, &decoder)) |written| {
        return .{ .written = written };
    } else |err| {
        return .{ .failed = err };
    }
}

const Parsed = struct {
    literal_table: huffman.HuffmanTable(286),
    distance_table: huffman.HuffmanTable(30),
    reader: bits.BufferedBitReader,
};

fn parseBlock(wire: []const u8) !Parsed {
    var reader = bits.BufferedBitReader.init(wire);
    _ = try reader.readBits(u3, 3);
    const parsed = try huffman.parseDynamicLengthsAfterHeader(true, &reader);
    return .{
        .literal_table = try huffman.HuffmanTable(286).init(parsed.literal_lengths[0..parsed.header.hlit]),
        .distance_table = try huffman.HuffmanTable(30).init(parsed.distance_lengths[0..parsed.header.hdist]),
        .reader = reader,
    };
}

/// Decode one crafted block with both loops and require the same output,
/// the same bit position and the same errors.
fn compareLoops(block: *const Block, output_len: usize, initial: usize) !void {
    const encoded = try encodeBlock(block);
    defer allocator.free(encoded.wire);
    defer allocator.free(encoded.output);

    const fast_output = try allocator.alloc(u8, output_len);
    defer allocator.free(fast_output);
    const semantic_output = try allocator.alloc(u8, output_len);
    defer allocator.free(semantic_output);
    @memset(fast_output, 0xa5);
    @memset(semantic_output, 0xa5);

    const parsed = try parseBlock(encoded.wire);
    var fast_reader = parsed.reader;
    var semantic_reader = parsed.reader;
    const fast = runFast(&fast_reader, fast_output, initial, &parsed.literal_table, &parsed.distance_table);
    const semantic = runSemantic(&semantic_reader, semantic_output, initial, &parsed.literal_table, &parsed.distance_table);
    try std.testing.expectEqual(semantic, fast);
    switch (fast) {
        .written => |written| {
            // Speculative copy stores may differ past the returned length.
            try std.testing.expectEqualSlices(u8, semantic_output[0..written], fast_output[0..written]);
            try std.testing.expectEqual(semantic_reader.consumed_bits, fast_reader.consumed_bits);
            try std.testing.expectEqualSlices(u8, encoded.output, fast_output[initial..written]);
        },
        .failed => {},
    }
}

/// Decode a crafted block through the public one-shot entry point.
fn expectPublicDecode(block: *const Block) !void {
    const encoded = try encodeBlock(block);
    defer allocator.free(encoded.wire);
    defer allocator.free(encoded.output);
    const output = try allocator.alloc(u8, encoded.output.len);
    defer allocator.free(output);
    const result = try deflate.decodeRawAuto(encoded.wire, output);
    try std.testing.expectEqualSlices(u8, encoded.output, output);
    try std.testing.expectEqual(encoded.output.len, result.output_written);
    try std.testing.expectEqual((encoded.stream_bits + 7) / 8, result.input_read);
}

fn expectOutputTooSmall(block: *const Block, short_by: usize) !void {
    const encoded = try encodeBlock(block);
    defer allocator.free(encoded.wire);
    defer allocator.free(encoded.output);
    try std.testing.expect(short_by <= encoded.output.len);
    const output = try allocator.alloc(u8, encoded.output.len - short_by);
    defer allocator.free(output);
    try std.testing.expectError(error.OutputTooSmall, deflate.decodeRawAuto(encoded.wire, output));
}

fn tokenCount(tokens: []const Token) usize {
    var total: usize = 0;
    for (tokens) |token| total += switch (token) {
        .literal => 1,
        .match => |match| match.length,
    };
    return total;
}

test "total-bit tables decode every codeword of deep trees" {
    var literal_lengths: [286]u4 = @splat(0);
    // Lengths 1..15 with the last one doubled: a complete tree whose longest
    // codes need subtables.
    var symbol: usize = 0;
    var length: u4 = 1;
    while (length <= 14) : (length += 1) {
        literal_lengths[symbol] = length;
        symbol += 1;
    }
    literal_lengths[symbol] = 15;
    literal_lengths[256] = 15;
    var distance_lengths: [30]u4 = @splat(0);
    symbol = 0;
    length = 1;
    while (length <= 14) : (length += 1) {
        distance_lengths[symbol] = length;
        symbol += 1;
    }
    distance_lengths[symbol] = 15;
    distance_lengths[29] = 15;

    const literal_table = try huffman.HuffmanTable(286).init(&literal_lengths);
    const distance_table = try huffman.HuffmanTable(30).init(&distance_lengths);
    var block_tables: fast_block.BlockTables = undefined;
    try std.testing.expect(block_tables.init(&literal_table, &distance_table));
    try std.testing.expectEqual(@as(u8, 0), block_tables.stride);

    for (literal_table.entries[0..literal_table.len]) |entry| {
        var table_entry = block_tables.literal[entry.code & fast_block.literal_mask];
        var remaining = entry.bits;
        if (table_entry & fast_block.subtable_flag != 0) {
            const sub_bits: u4 = @intCast((table_entry >> 8) & 0xf);
            const start: usize = table_entry >> 16;
            table_entry = block_tables.literal_secondary[start + ((entry.code >> 11) & ((@as(usize, 1) << sub_bits) - 1))];
            remaining -= fast_block.literal_bits;
        }
        try std.testing.expectEqual(@as(u32, remaining), (table_entry >> 8) & 0xf);
        if (entry.symbol < 256) {
            try std.testing.expect(table_entry & fast_block.literal_flag != 0);
            try std.testing.expectEqual(@as(u32, remaining), table_entry & 0x3f);
            try std.testing.expectEqual(entry.symbol, @as(u16, @truncate((table_entry >> 16) & 0x7fff)));
        } else if (entry.symbol == 256) {
            try std.testing.expectEqual(fast_block.exceptional_flag | fast_block.end_flag, table_entry & 0xe000);
        } else {
            try std.testing.expectEqual(@as(u32, 0), table_entry & 0xc0000000);
            const metadata = tables.length_table[entry.symbol - 257];
            try std.testing.expectEqual(@as(u32, remaining) + metadata.extra_bits, table_entry & 0xff);
            try std.testing.expectEqual(@as(u32, metadata.base), (table_entry >> 16) & 0x7fff);
        }
    }
    for (distance_table.entries[0..distance_table.len]) |entry| {
        var table_entry = block_tables.distance[entry.code & fast_block.distance_mask];
        var remaining = entry.bits;
        if (table_entry & fast_block.subtable_flag != 0) {
            const sub_bits: u4 = @intCast((table_entry >> 8) & 0xf);
            const start: usize = table_entry >> 16;
            table_entry = block_tables.distance_secondary[start + ((entry.code >> 8) & ((@as(usize, 1) << sub_bits) - 1))];
            remaining -= fast_block.distance_bits;
        }
        const metadata = tables.distance_table[entry.symbol];
        try std.testing.expectEqual(@as(u32, remaining), (table_entry >> 8) & 0xf);
        try std.testing.expectEqual(@as(u32, remaining) + metadata.extra_bits, table_entry & 0xff);
        try std.testing.expectEqual(@as(u32, metadata.base), table_entry >> 16);
    }
}

test "total-bit stride follows the dominant literal codeword length" {
    var lengths: [286]u4 = @splat(0);
    var used: [256]u16 = undefined;
    for (0..255) |symbol| used[symbol] = @intCast(symbol);
    used[255] = 256;
    assignComplete(&lengths, &used);
    var distance_lengths: [30]u4 = @splat(0);
    assignComplete(&distance_lengths, &.{0});
    var literal_table = try huffman.HuffmanTable(286).init(&lengths);
    var distance_table = try huffman.HuffmanTable(30).init(&distance_lengths);
    var block_tables: fast_block.BlockTables = undefined;
    try std.testing.expect(block_tables.init(&literal_table, &distance_table));
    try std.testing.expectEqual(@as(u8, 8), block_tables.stride);

    // No codeword length covers half of this codespace: 42 literals of 7
    // bits, 108 of 8 bits and the rest of 9 bits.
    @memset(&lengths, 0);
    for (0..20) |symbol| lengths[symbol] = 7;
    for (20..128) |symbol| lengths[symbol] = 8;
    for (128..255) |symbol| lengths[symbol] = 9;
    lengths[256] = 9;
    for (257..279) |symbol| lengths[symbol] = 7;
    literal_table = try huffman.HuffmanTable(286).init(&lengths);
    try std.testing.expect(block_tables.init(&literal_table, &distance_table));
    try std.testing.expectEqual(@as(u8, 0), block_tables.stride);
}

test "total-bit block decodes stride runs and their interruptions" {
    var block = Block{ .tokens = &.{} };
    // 252 literals share one codeword length; eight symbols take the next.
    for (0..252) |symbol| block.literal_lengths[symbol] = 8;
    for ([_]u16{ 252, 253, 254, 255, 256, 257, 264, 285 }) |symbol| block.literal_lengths[symbol] = 9;
    assignComplete(&block.distance_lengths, &.{ 0, 8, 15 });

    var tokens: std.ArrayList(Token) = .empty;
    defer tokens.deinit(allocator);
    var prng = std.Random.DefaultPrng.init(0x8155);
    const random = prng.random();
    for (0..9000) |_| {
        try tokens.append(allocator, .{ .literal = random.intRangeAtMost(u8, 0, 251) });
        // Every few hundred literals, one of the longer codewords stops a run.
        if (random.intRangeAtMost(u8, 0, 255) < 6) {
            try tokens.append(allocator, .{ .literal = random.intRangeAtMost(u8, 252, 255) });
        }
    }
    block.tokens = tokens.items;
    try compareLoops(&block, tokens.items.len, 0);
    try expectPublicDecode(&block);

    // Runs that end in a match hand the stopped entry to the match path.
    var mixed: std.ArrayList(Token) = .empty;
    defer mixed.deinit(allocator);
    try mixed.appendSlice(allocator, tokens.items[0..2000]);
    try mixed.append(allocator, .{ .match = .{ .length = 3, .distance = 1 } });
    try mixed.appendSlice(allocator, tokens.items[2000..5000]);
    try mixed.append(allocator, .{ .literal = 255 });
    try mixed.append(allocator, .{ .match = .{ .length = 10, .distance = 20 } });
    try mixed.append(allocator, .{ .match = .{ .length = 258, .distance = 200 } });
    try mixed.appendSlice(allocator, tokens.items[5000..7000]);
    try mixed.append(allocator, .{ .match = .{ .length = 10, .distance = 17 } });
    try mixed.appendSlice(allocator, tokens.items[7000..]);
    block.tokens = mixed.items;
    try compareLoops(&block, tokenCount(mixed.items), 0);
    try expectPublicDecode(&block);
}

test "total-bit block decodes every match copy kind" {
    var block = Block{ .tokens = &.{} };
    assignComplete(&block.literal_lengths, &.{ 'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 256, 257, 264, 267, 268, 285 });
    assignComplete(&block.distance_lengths, &.{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 13, 15, 20, 29 });

    var tokens: std.ArrayList(Token) = .empty;
    defer tokens.deinit(allocator);
    // Seed enough history for every distance below.
    for (0..40000) |i| try tokens.append(allocator, .{ .literal = @intCast('a' + i % 8) });
    const matches = [_]Token{
        .{ .match = .{ .length = 3, .distance = 1 } }, // run of one byte
        .{ .match = .{ .length = 258, .distance = 1 } },
        .{ .match = .{ .length = 3, .distance = 2 } }, // overlapping, short distance
        .{ .match = .{ .length = 258, .distance = 3 } },
        .{ .match = .{ .length = 10, .distance = 7 } },
        .{ .match = .{ .length = 3, .distance = 15 } }, // short and non-overlapping
        .{ .match = .{ .length = 15, .distance = 15 } },
        .{ .match = .{ .length = 3, .distance = 16 } }, // one 16-byte copy
        .{ .match = .{ .length = 16, .distance = 16 } },
        .{ .match = .{ .length = 17, .distance = 100 } }, // chunked copy
        .{ .match = .{ .length = 258, .distance = 100 } },
        .{ .match = .{ .length = 258, .distance = 250 } },
        .{ .match = .{ .length = 258, .distance = 30000 } },
        .{ .match = .{ .length = 18, .distance = 200 } },
    };
    for (0..600) |_| {
        for (matches) |match| {
            try tokens.append(allocator, .{ .literal = 'c' });
            try tokens.append(allocator, match);
            try tokens.append(allocator, .{ .literal = 'a' });
            try tokens.append(allocator, .{ .literal = 'b' });
            try tokens.append(allocator, match);
        }
    }
    block.tokens = tokens.items;
    const expected = tokenCount(tokens.items);
    try compareLoops(&block, expected, 0);
    try expectPublicDecode(&block);
    // The same block behind earlier output keeps the whole buffer as window.
    try compareLoops(&block, expected + 777, 777);
}

test "total-bit block decodes subtable literals, lengths and distances" {
    var block = Block{ .tokens = &.{} };
    var symbol: usize = 0;
    var length: u4 = 1;
    while (length <= 14) : (length += 1) {
        block.literal_lengths[symbol] = length;
        symbol += 1;
    }
    block.literal_lengths[symbol] = 15;
    block.literal_lengths[256] = 15;
    // Long length codewords: 285 (length 258) and 268 (17..18) join the tree
    // by replacing two short literals.
    block.literal_lengths[13] = 0;
    block.literal_lengths[14] = 0;
    block.literal_lengths[285] = 14;
    block.literal_lengths[268] = 15;
    symbol = 0;
    length = 1;
    while (length <= 14) : (length += 1) {
        block.distance_lengths[symbol] = length;
        symbol += 1;
    }
    block.distance_lengths[symbol] = 15;
    block.distance_lengths[29] = 15;

    var tokens: std.ArrayList(Token) = .empty;
    defer tokens.deinit(allocator);
    // Seed enough history for the largest distance below.
    for (0..30000) |i| try tokens.append(allocator, .{ .literal = @intCast(i % 13) });
    for (0..3000) |i| {
        try tokens.append(allocator, .{ .literal = @intCast(i % 13) });
        if (i % 7 == 0) try tokens.append(allocator, .{ .literal = 12 });
        if (i % 11 == 0) try tokens.append(allocator, .{ .match = .{ .length = 258, .distance = 1 + i % 192 } });
        if (i % 13 == 0) try tokens.append(allocator, .{ .match = .{ .length = 17 + i % 2, .distance = 24577 + i } });
    }
    block.tokens = tokens.items;
    try compareLoops(&block, tokenCount(tokens.items), 0);
    try expectPublicDecode(&block);
}

test "total-bit block keeps the semantic error contracts" {
    // The unused half of a one-bit distance code is an error when used.
    {
        var tokens: [201]Token = undefined;
        for (0..200) |i| tokens[i] = .{ .literal = 'a' };
        tokens[200] = .{ .match = .{ .length = 3, .distance = 1 } };
        var block = Block{
            .tokens = &tokens,
            .distance_bit_override = 1,
            .trailing = 0,
        };
        assignComplete(&block.literal_lengths, &.{ 'a', 256, 257 });
        block.distance_lengths[0] = 1;
        // The semantic loop's compact tail cannot prove an unused codeword
        // without reading the longest codeword of its alphabet, so it reports
        // a truncated frame here. The block decoder decides from the table.
        const encoded = try encodeBlock(&block);
        defer allocator.free(encoded.wire);
        defer allocator.free(encoded.output);
        const output = try allocator.alloc(u8, 203);
        defer allocator.free(output);
        try std.testing.expectError(error.InvalidHuffmanCode, deflate.decodeRawAuto(encoded.wire, output));
        const parsed = try parseBlock(encoded.wire);
        var reader = parsed.reader;
        try std.testing.expectEqual(
            LoopOutcome{ .failed = error.InvalidHuffmanCode },
            runFast(&reader, output, 0, &parsed.literal_table, &parsed.distance_table),
        );
    }

    var block = Block{ .tokens = &.{} };
    assignComplete(&block.literal_lengths, &.{ 'a', 'b', 256, 257, 264 });
    assignComplete(&block.distance_lengths, &.{ 0, 3, 8, 29 });
    var tokens: std.ArrayList(Token) = .empty;
    defer tokens.deinit(allocator);
    for (0..100) |i| try tokens.append(allocator, .{ .literal = @intCast('a' + i % 2) });
    for (0..3000) |i| {
        try tokens.append(allocator, .{ .literal = @intCast('a' + i % 2) });
        if (i % 5 == 0) try tokens.append(allocator, .{ .match = .{ .length = 3, .distance = 1 } });
        if (i % 7 == 0) try tokens.append(allocator, .{ .match = .{ .length = 10, .distance = 20 } });
    }
    block.tokens = tokens.items;
    try expectPublicDecode(&block);
    for ([_]usize{ 1, 2, 3, 16, 17, 31, 32, 33, 40, 258, 259, 300 }) |short_by| {
        try expectOutputTooSmall(&block, short_by);
    }

    // A match that reaches before the start of the output is invalid.
    const early_tokens = [_]Token{ .{ .literal = 'a' }, .{ .literal = 'b' }, .{ .match = .{ .length = 3, .distance = 4 } } };
    var early = Block{ .tokens = &early_tokens, .invalid_match = true };
    early.literal_lengths = block.literal_lengths;
    early.distance_lengths = block.distance_lengths;
    try compareLoops(&early, 5, 0);
    const early_encoded = try encodeBlock(&early);
    defer allocator.free(early_encoded.wire);
    defer allocator.free(early_encoded.output);
    const early_output = try allocator.alloc(u8, 64);
    defer allocator.free(early_output);
    try std.testing.expectError(error.InvalidMatch, deflate.decodeRawAuto(early_encoded.wire, early_output));

    // Truncation anywhere inside the block reports the same error as the
    // semantic loop.
    const encoded = try encodeBlock(&block);
    defer allocator.free(encoded.wire);
    defer allocator.free(encoded.output);
    const output = try allocator.alloc(u8, encoded.output.len);
    defer allocator.free(output);
    const block_end = encoded.wire.len - block.trailing;
    var cut: usize = 3;
    while (cut < block_end) : (cut += 37) {
        const parsed = parseBlock(encoded.wire[0..cut]) catch |err| {
            try std.testing.expectEqual(error.TruncatedFrame, err);
            continue;
        };
        var fast_reader = parsed.reader;
        var semantic_reader = parsed.reader;
        const fast = runFast(&fast_reader, output, 0, &parsed.literal_table, &parsed.distance_table);
        const semantic = runSemantic(&semantic_reader, output, 0, &parsed.literal_table, &parsed.distance_table);
        try std.testing.expectEqual(semantic, fast);
        try std.testing.expect(fast == .failed);
    }
}

/// A literal/length tree whose end-of-block codeword is twelve bits long and
/// shares its eleven-bit prefix with two thirteen-bit literals, so its
/// subtable index needs two suffix bits. The literals 'a' to 'j' chain from
/// one to ten bits and symbol 257 takes the eleven-bit codeword.
fn assignSharedPrefixTree(block: *Block) void {
    for (97..107, 1..) |symbol, length| block.literal_lengths[symbol] = @intCast(length);
    block.literal_lengths[257] = 11;
    block.literal_lengths[256] = 12;
    block.literal_lengths['l'] = 13;
    block.literal_lengths['m'] = 13;
}

test "total-bit tail decides a short subtable codeword from the bits it needs" {
    // The end-of-block codeword ends on the last bit of the frame, so only
    // one of the two suffix bits its subtable indexes by is left to read.
    {
        const tokens = [_]Token{ .{ .literal = 'a' }, .{ .literal = 'b' }, .{ .literal = 'c' }, .{ .literal = 'd' } };
        var block = Block{ .tokens = &tokens, .trailing = 0 };
        assignSharedPrefixTree(&block);
        assignComplete(&block.distance_lengths, &.{0});
        const encoded = try encodeBlock(&block);
        defer allocator.free(encoded.wire);
        defer allocator.free(encoded.output);
        try std.testing.expectEqual(@as(usize, 170), encoded.wire.len);
        try compareLoops(&block, 4, 0);
        try expectPublicDecode(&block);
    }

    // The same frame after a block long enough to leave the loop at its
    // input reserve: the checked tail then reads the last codeword.
    {
        var tokens: std.ArrayList(Token) = .empty;
        defer tokens.deinit(allocator);
        for (0..100) |_| {
            try tokens.appendSlice(allocator, &.{ .{ .literal = 'a' }, .{ .literal = 'l' }, .{ .literal = 'm' } });
        }
        try tokens.appendNTimes(allocator, .{ .literal = 'a' }, 6);
        var block = Block{ .tokens = tokens.items, .trailing = 0 };
        assignSharedPrefixTree(&block);
        assignComplete(&block.distance_lengths, &.{0});
        const encoded = try encodeBlock(&block);
        defer allocator.free(encoded.wire);
        defer allocator.free(encoded.output);
        try std.testing.expectEqual(@as(usize, 507), encoded.wire.len);
        try compareLoops(&block, tokenCount(tokens.items), 0);
        try expectPublicDecode(&block);
    }

    // A nine-bit distance codeword shares its eight-bit prefix with two
    // ten-bit codewords. The frame is cut right after the match, so both
    // loops copy it and then report the truncated frame.
    {
        var tokens: [24]Token = @splat(.{ .literal = 'a' });
        tokens[23] = .{ .match = .{ .length = 3, .distance = 17 } };
        var block = Block{ .tokens = &tokens, .trailing = 0 };
        assignSharedPrefixTree(&block);
        for (0..9) |symbol| block.distance_lengths[symbol] = @intCast(symbol + 1);
        block.distance_lengths[9] = 10;
        block.distance_lengths[10] = 10;
        const encoded = try encodeBlock(&block);
        defer allocator.free(encoded.wire);
        defer allocator.free(encoded.output);
        try std.testing.expectEqual(@as(usize, 26), encoded.output.len);
        const parsed = try parseBlock(encoded.wire[0..173]);
        const fast_output = try allocator.alloc(u8, 64);
        defer allocator.free(fast_output);
        const semantic_output = try allocator.alloc(u8, 64);
        defer allocator.free(semantic_output);
        @memset(fast_output, 0xa5);
        @memset(semantic_output, 0xa5);
        var fast_reader = parsed.reader;
        var semantic_reader = parsed.reader;
        const fast = runFast(&fast_reader, fast_output, 0, &parsed.literal_table, &parsed.distance_table);
        const semantic = runSemantic(&semantic_reader, semantic_output, 0, &parsed.literal_table, &parsed.distance_table);
        try std.testing.expectEqual(LoopOutcome{ .failed = error.TruncatedFrame }, fast);
        try std.testing.expectEqual(semantic, fast);
        try std.testing.expectEqualSlices(u8, encoded.output, fast_output[0..encoded.output.len]);
        try std.testing.expectEqualSlices(u8, encoded.output, semantic_output[0..encoded.output.len]);
    }
}

test "total-bit tail matches the semantic loop on random deep frames and their cuts" {
    var prng = std.Random.DefaultPrng.init(0x5eed_c0de);
    const random = prng.random();
    var tokens: std.ArrayList(Token) = .empty;
    defer tokens.deinit(allocator);
    var splittable: [10]u16 = undefined;
    var literals: std.ArrayList(u16) = .empty;
    defer literals.deinit(allocator);
    var length_symbols: std.ArrayList(u16) = .empty;
    defer length_symbols.deinit(allocator);
    var distance_symbols: std.ArrayList(u16) = .empty;
    defer distance_symbols.deinit(allocator);
    // Symbols that the splits add, so the tree also gets more length
    // codewords.
    const added = [_]u16{ 265, 269, 285, 'n', 'o', 'p', 258, 'q', 273, 'r', 284, 's' };

    for (0..120) |case| {
        var block = Block{ .tokens = &.{}, .trailing = 0, .pad_bits = @intCast(case % 8) };

        // The end-of-block codeword stays twelve bits long under an
        // eleven-bit prefix it shares with two thirteen-bit literals, as in
        // the crafted frames above. Splitting another leaf keeps the tree
        // complete and moves one codeword a bit deeper; the leaves up to
        // ten bits are split, so no second codeword becomes twelve bits.
        assignSharedPrefixTree(&block);
        for (&splittable, 97..) |*symbol, value| symbol.* = @intCast(value);
        literals.clearRetainingCapacity();
        try literals.appendSlice(allocator, &splittable);
        try literals.appendSlice(allocator, &.{ 'l', 'm' });
        length_symbols.clearRetainingCapacity();
        try length_symbols.append(allocator, 257);
        for (added) |symbol| {
            const split = splittable[random.intRangeLessThan(usize, 0, splittable.len)];
            if (block.literal_lengths[split] == 15) continue;
            block.literal_lengths[split] += 1;
            block.literal_lengths[symbol] = block.literal_lengths[split];
            if (symbol < 256) try literals.append(allocator, symbol);
            if (symbol >= 257) try length_symbols.append(allocator, symbol);
        }

        block.distance_lengths[0] = 1;
        block.distance_lengths[1] = 1;
        distance_symbols.clearRetainingCapacity();
        try distance_symbols.appendSlice(allocator, &.{ 0, 1 });
        var next_distance: u16 = 2;
        for (0..case % 5) |_| {
            const split = distance_symbols.items[random.intRangeLessThan(usize, 0, distance_symbols.items.len)];
            block.distance_lengths[split] += 1;
            block.distance_lengths[next_distance] = block.distance_lengths[split];
            try distance_symbols.append(allocator, next_distance);
            next_distance += 1;
        }

        tokens.clearRetainingCapacity();
        var produced: usize = 0;
        for (0..60) |_| {
            var match: ?Token = null;
            if (length_symbols.items.len > 0 and produced >= 32 and random.boolean()) {
                const length_metadata = tables.length_table[length_symbols.items[random.intRangeLessThan(usize, 0, length_symbols.items.len)] - 257];
                const distance_metadata = tables.distance_table[distance_symbols.items[random.intRangeLessThan(usize, 0, distance_symbols.items.len)]];
                const distance = @as(usize, distance_metadata.base) + random.intRangeLessThan(usize, 0, @as(usize, 1) << @intCast(distance_metadata.extra_bits));
                if (distance <= produced) {
                    const length = @as(usize, length_metadata.base) + random.intRangeLessThan(usize, 0, @as(usize, 1) << @intCast(length_metadata.extra_bits));
                    match = .{ .match = .{ .length = length, .distance = distance } };
                }
            }
            if (match) |token| {
                try tokens.append(allocator, token);
                produced += token.match.length;
            } else {
                try tokens.append(allocator, .{ .literal = @intCast(literals.items[random.intRangeLessThan(usize, 0, literals.items.len)]) });
                produced += 1;
            }
        }
        block.tokens = tokens.items;

        const encoded = try encodeBlock(&block);
        defer allocator.free(encoded.wire);
        defer allocator.free(encoded.output);
        try compareLoops(&block, tokenCount(tokens.items), 0);
        try expectPublicDecode(&block);

        // Every cut of the frame decodes to the same outcome as the
        // semantic loop.
        const fast_output = try allocator.alloc(u8, tokenCount(tokens.items));
        defer allocator.free(fast_output);
        const semantic_output = try allocator.alloc(u8, tokenCount(tokens.items));
        defer allocator.free(semantic_output);
        var cut: usize = 1;
        while (cut < encoded.wire.len) : (cut += 1) {
            const parsed = parseBlock(encoded.wire[0..cut]) catch |err| {
                try std.testing.expectEqual(error.TruncatedFrame, err);
                continue;
            };
            @memset(fast_output, 0xa5);
            @memset(semantic_output, 0xa5);
            var fast_reader = parsed.reader;
            var semantic_reader = parsed.reader;
            const fast = runFast(&fast_reader, fast_output, 0, &parsed.literal_table, &parsed.distance_table);
            const semantic = runSemantic(&semantic_reader, semantic_output, 0, &parsed.literal_table, &parsed.distance_table);
            try std.testing.expectEqual(semantic, fast);
            if (fast == .written) {
                try std.testing.expectEqualSlices(u8, encoded.output, fast_output);
                try std.testing.expectEqualSlices(u8, encoded.output, semantic_output);
                try std.testing.expectEqual(semantic_reader.consumed_bits, fast_reader.consumed_bits);
            }
        }
    }
}

test "total-bit block keeps its stores inside a tiny output buffer" {
    // A long wire with a tiny output: the loop reserves must keep the
    // speculative 16-byte copy store out of the bytes after the buffer.
    const tokens = [_]Token{
        .{ .literal = 'a' },                           .{ .literal = 'b' }, .{ .literal = 'c' },
        .{ .match = .{ .length = 3, .distance = 3 } },
    };
    var block = Block{ .tokens = &tokens, .trailing = 200 };
    assignComplete(&block.literal_lengths, &.{ 'a', 'b', 'c', 256, 257 });
    assignComplete(&block.distance_lengths, &.{2});
    const encoded = try encodeBlock(&block);
    defer allocator.free(encoded.wire);
    defer allocator.free(encoded.output);
    try std.testing.expectEqual(@as(usize, 6), encoded.output.len);
    try std.testing.expect(encoded.wire.len > 64);

    const storage = try allocator.alloc(u8, encoded.output.len + 64);
    defer allocator.free(storage);
    @memset(storage, 0xa5);
    const output = storage[0..encoded.output.len];
    const result = try deflate.decodeRawAuto(encoded.wire, output);
    try std.testing.expectEqualSlices(u8, "abcabc", output);
    try std.testing.expectEqual(@as(usize, 6), result.output_written);
    for (storage[encoded.output.len..]) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);

    // The same block decoded by both loops with every smaller buffer.
    for (0..encoded.output.len) |size| {
        const short = try allocator.alloc(u8, size + 64);
        defer allocator.free(short);
        @memset(short, 0xa5);
        try std.testing.expectError(error.OutputTooSmall, deflate.decodeRawAuto(encoded.wire, short[0..size]));
        for (short[size..]) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
    }

    // A stride run that stops after one literal is followed by two more
    // literals and a match in the same iteration, and that match's 16-byte
    // copy store reaches thirteen bytes past its three bytes of output. Six
    // bytes of output must keep the store out of the bytes after the buffer.
    const stride_tokens = [_]Token{
        .{ .literal = 0 },
        .{ .literal = 254 },
        .{ .literal = 6 },
        .{ .match = .{ .length = 3, .distance = 3 } },
    };
    // The eight 10-bit codewords keep the block on the total-bit path, which
    // only serves blocks with codewords longer than nine bits.
    var stride_block = Block{ .tokens = &stride_tokens, .trailing = 200 };
    for (0..254) |symbol| stride_block.literal_lengths[symbol] = 8;
    for ([_]u16{ 254, 255, 256, 257, 264, 268, 269, 285 }) |symbol| stride_block.literal_lengths[symbol] = 10;
    assignComplete(&stride_block.distance_lengths, &.{2});
    const stride_encoded = try encodeBlock(&stride_block);
    defer allocator.free(stride_encoded.wire);
    defer allocator.free(stride_encoded.output);
    try std.testing.expectEqual(@as(usize, 6), stride_encoded.output.len);
    try std.testing.expectEqualSlices(u8, &.{ 0, 254, 6, 0, 254, 6 }, stride_encoded.output);
    for (0..stride_encoded.output.len + 1) |size| {
        const stride_storage = try allocator.alloc(u8, size + 64);
        defer allocator.free(stride_storage);
        @memset(stride_storage, 0xa5);
        const stride_output = stride_storage[0..size];
        if (size == stride_encoded.output.len) {
            const stride_result = try deflate.decodeRawAuto(stride_encoded.wire, stride_output);
            try std.testing.expectEqualSlices(u8, stride_encoded.output, stride_output);
            try std.testing.expectEqual(size, stride_result.output_written);
        } else {
            try std.testing.expectError(error.OutputTooSmall, deflate.decodeRawAuto(stride_encoded.wire, stride_output));
        }
        for (stride_storage[size..]) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
    }
}

test "total-bit block matches the semantic loop on encoded inputs" {
    var prng = std.Random.DefaultPrng.init(0x51de_b10c);
    const random = prng.random();
    const sizes = [_]usize{ 0, 1, 2, 3, 7, 8, 15, 16, 31, 32, 33, 63, 64, 100, 255, 256, 1000, 4096, 20000, 70000 };
    for (sizes, 0..) |size, case| {
        const input = try allocator.alloc(u8, size);
        defer allocator.free(input);
        switch (case % 5) {
            0 => random.bytes(input),
            1 => @memset(input, 'x'),
            2 => {
                // Text-like: a small alphabet with runs.
                const alphabet = "the quick brown fox jumps over the lazy dog ";
                for (input, 0..) |*byte, i| byte.* = if (random.intRangeAtMost(u8, 0, 9) == 0) alphabet[random.intRangeLessThan(usize, 0, alphabet.len)] else alphabet[i % alphabet.len];
            },
            3 => {
                // Binary-like: most bytes share one codeword length.
                for (input, 0..) |*byte, i| byte.* = if (i % 97 == 0) random.int(u8) else random.intRangeAtMost(u8, 0, 200);
            },
            else => {
                for (input, 0..) |*byte, i| byte.* = @intCast((i / 3) % 7);
            },
        }
        for ([_]u4{ 1, 4, 6, 9 }) |level| {
            const wire = try deflate.encodeRawLevelAlloc(allocator, input, level);
            defer allocator.free(wire);
            const output = try allocator.alloc(u8, size);
            defer allocator.free(output);
            const result = try deflate.decodeRawAuto(wire, output);
            try std.testing.expectEqualSlices(u8, input, output);
            try std.testing.expectEqual(size, result.output_written);
            try std.testing.expectEqual(wire.len, result.input_read);

            // Every smaller output buffer is rejected once a token no longer
            // fits, whichever loop decodes that token.
            if (size > 0) {
                for ([_]usize{ 1, 2, 3, 16, 31, 32, 33, 64, 300 }) |short_by| {
                    if (short_by > size) break;
                    const short = try allocator.alloc(u8, size - short_by);
                    defer allocator.free(short);
                    try std.testing.expectError(error.OutputTooSmall, deflate.decodeRawAuto(wire, short));
                }
            }

            // Compare both loops on the block when the stream is one final
            // dynamic block.
            if (wire.len == 0 or wire[0] & 7 != 0b101) continue;
            const parsed = try parseBlock(wire);
            const fast_output = try allocator.alloc(u8, size + 64);
            defer allocator.free(fast_output);
            const semantic_output = try allocator.alloc(u8, size + 64);
            defer allocator.free(semantic_output);
            @memset(fast_output, 0xa5);
            @memset(semantic_output, 0xa5);
            var fast_reader = parsed.reader;
            var semantic_reader = parsed.reader;
            const fast = runFast(&fast_reader, fast_output, 0, &parsed.literal_table, &parsed.distance_table);
            const semantic = runSemantic(&semantic_reader, semantic_output, 0, &parsed.literal_table, &parsed.distance_table);
            try std.testing.expect(fast == .written);
            try std.testing.expectEqual(semantic, fast);
            try std.testing.expectEqual(size, fast.written);
            try std.testing.expectEqual(semantic_reader.consumed_bits, fast_reader.consumed_bits);
            try std.testing.expectEqualSlices(u8, semantic_output[0..size], fast_output[0..size]);
        }
    }
}
