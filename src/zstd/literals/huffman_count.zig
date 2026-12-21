//! Validate four Huffman streams during decoded-size preflight, without
//! storing symbols. A failed proof leaves error reporting to the scalar cursor.
const std = @import("std");
const Reader = @import("../sequence/bit_reader.zig").Reader;
const Lookup = @import("huffman_lookup.zig").CompleteTable(11);
const Tree = std.compress.zstd.Decompress.LiteralsSection.HuffmanTree;

pub inline fn tryCount(
    section: anytype,
    comptime finish_tail: fn (Reader, *const Tree, usize) bool,
) bool {
    if (section.huffman_streams != .four or section.regenerated_size < 512) return false;
    return countFour(section, finish_tail);
}

noinline fn countFour(
    section: anytype,
    comptime finish_tail: fn (Reader, *const Tree, usize) bool,
) bool {
    const tree = if (section.huffman_tree) |*tree| tree else return false;
    var lookup: Lookup = undefined;
    if (!lookup.buildComplete(tree)) return false;

    const segment = (section.regenerated_size + 3) / 4;
    const last = section.regenerated_size - 3 * segment;
    var readers: [4]Reader = undefined;
    inline for (section.huffman_streams.four, &readers) |bytes, *reader| {
        reader.* = Reader.init(bytes) catch return false;
    }

    const width = tree.max_bit_count;
    const table_shift = Lookup.bit_width - width;
    const prefix_mask = (@as(u64, 1) << width) - 1;
    const group_bits = @as(u6, width) * 5;
    var counted: usize = 0;
    while (last - counted >= 5 and readers[0].available() >= group_bits and
        readers[1].available() >= group_bits and readers[2].available() >= group_bits and
        readers[3].available() >= group_bits) : (counted += 5)
    {
        var words: [4]u64 = undefined;
        var consumed: [4]u6 = @splat(0);
        inline for (0..4) |lane| words[lane] = readers[lane].peekBulkHuffmanFive(width);
        inline for (0..5) |_| {
            inline for (0..4) |lane| {
                const shift = group_bits - width - consumed[lane];
                const prefix: usize = @intCast((words[lane] >> shift) & prefix_mask);
                const entry = lookup.lookupAssumeComplete(prefix << table_shift);
                consumed[lane] += @intCast(entry.bit_count);
            }
        }
        inline for (0..4) |lane| readers[lane].skipBulkHuffman(consumed[lane]);
    }
    for (&readers, 0..) |*reader, lane| {
        var remaining = (if (lane == 3) last else segment) - counted;
        while (remaining != 0 and reader.available() >= width) : (remaining -= 1) {
            const prefix = reader.peekBulkHuffman(width);
            reader.skipBulkHuffman(lookup.lookupAssumeComplete(prefix << table_shift).bit_count);
        }
        if (!finish_tail(reader.*, tree, remaining)) return false;
    }
    return true;
}
