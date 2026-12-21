const std = @import("std");
const count = @import("huffman_count.zig");
const Tree = std.compress.zstd.Decompress.LiteralsSection.HuffmanTree;
const testing = std.testing;

fn parseTree(description: []const u8) !Tree {
    var reader: std.Io.Reader = .fixed(description);
    var remaining: std.Io.Limit = .limited(description.len);
    return Tree.decode(&reader, &remaining);
}

// Write codes from the last decoded symbol to the first, then the end marker.
// The mixed stream ends with three short codes to exercise canonical tail reads.
fn writeStream(bytes: []u8, tree: *const Tree, symbols: usize, lane: usize, long_only: bool) []const u8 {
    @memset(bytes, 0);
    var bits: usize = 0;
    const nodes = tree.nodes[0 .. @as(usize, tree.symbol_count_minus_one) + 1];
    for (0..symbols) |i| {
        const index = if (long_only) (i + lane) % 2 else if (i < 3) nodes.len - 1 else (i + lane) % nodes.len;
        const node = nodes[index];
        const width = Tree.weightToBitCount(node.weight, tree.max_bit_count);
        for (0..width) |j| {
            const bit: u8 = @truncate((node.prefix >> @intCast(j)) & 1);
            bytes[bits / 8] |= bit << @intCast(bits % 8);
            bits += 1;
        }
    }
    bytes[bits / 8] |= @as(u8, 1) << @intCast(bits % 8);
    return bytes[0 .. bits / 8 + 1];
}

fn makeSection(comptime S: type, tree: *const Tree, counts: [4]usize, long_only: bool, storage: *[4][256]u8) S.Section {
    var streams: [4][]const u8 = undefined;
    var regenerated: usize = 0;
    for (&streams, counts, storage, 0..) |*stream, n, *bytes, lane| {
        stream.* = writeStream(bytes, tree, n, lane, long_only);
        regenerated += n;
    }
    return .{
        .kind = .compressed,
        .size_format = 1,
        .regenerated_size = regenerated,
        .literal_payload_offset = 0,
        .huffman_stream_offset = 0,
        .huffman_streams = .{ .four = streams },
        .sequence_count = 0,
        .sequence_payload_offset = 0,
        .huffman_tree = tree.*,
    };
}

fn expectRejection(comptime S: type, section: S.Section, expected: anyerror) !void {
    try testing.expect(!count.tryCount(&section, S.finishTail));
    try testing.expectError(expected, S.scalar(&.{}, section));
    try testing.expectError(expected, S.validate(&.{}, section));
}

pub fn check(comptime S: type) !void {
    var storage: [4][256]u8 = undefined;
    // Exercise both a compact mixed-length tree and the format's full width.
    const trees = [_]Tree{
        try parseTree(&.{ 0x81, 0x11 }),
        try parseTree(&.{ 0x8a, 0x11, 0x23, 0x45, 0x67, 0x89, 0xa0 }),
    };
    for (&trees) |*tree| {
        // Includes the dispatch threshold, every last-segment length modulo
        // five, and all four possible segment-length distributions.
        for (511..533) |n| {
            const segment = (n + 3) / 4;
            for ([_]bool{ false, true }) |long_only| {
                const section = makeSection(S, tree, .{ segment, segment, segment, n - 3 * segment }, long_only, &storage);
                try testing.expectEqual(n >= 512, count.tryCount(&section, S.finishTail));
                try S.scalar(&.{}, section);
                try S.validate(&.{}, section);
            }
        }
    }

    const tree = &trees[1];
    for (0..4) |lane| {
        var section = makeSection(S, tree, .{ 130, 130, 130, 129 }, false, &storage);
        section.huffman_streams.four[lane] = &.{};
        try expectRejection(S, section, error.TruncatedFrame);
        section.huffman_streams.four[lane] = &.{0};
        try expectRejection(S, section, error.CorruptFrame);
    }
    for ([_]usize{ 128, 130 }) |last| {
        var section = makeSection(S, tree, .{ 130, 130, 130, last }, false, &storage);
        section.regenerated_size = 519; // The last stream must encode 129 literals.
        try expectRejection(S, section, error.CorruptFrame);
    }

    // Correct total count with one symbol in the wrong lane. The grouped
    // proof must decline and leave classification to the checked cursor.
    const unbalanced = makeSection(S, tree, .{ 131, 129, 130, 129 }, false, &storage);
    try testing.expect(!count.tryCount(&unbalanced, S.finishTail));
    if (S.scalar(&.{}, unbalanced)) |_| {
        try S.validate(&.{}, unbalanced);
    } else |err| try testing.expectError(err, S.validate(&.{}, unbalanced));

    // Drop the unreferenced short-code node. Only the checked lookup can
    // accept this particular bitstream with an incomplete table.
    var incomplete = makeSection(S, &trees[0], .{ 130, 130, 130, 130 }, true, &storage);
    incomplete.huffman_tree.?.symbol_count_minus_one -= 1;
    try testing.expect(!count.tryCount(&incomplete, S.finishTail));
    try S.scalar(&.{}, incomplete);
    try S.validate(&.{}, incomplete);
}
