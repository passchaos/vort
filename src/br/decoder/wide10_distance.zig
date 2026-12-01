//! Distance decoding owned by the independently compiled generic wide10 loop.
const std = @import("std");
const types = @import("decode_types.zig");
const block = @import("wide10_block.zig");
const FastReader = @import("../fast_bit_reader.zig").Reader;
const stream_count = @import("../../io/stream_count.zig");

pub fn read(
    header: *types.MinimalCompressedHeader,
    reader: *FastReader,
    lengths: types.InsertCopyLengths,
    last_distances: *[4]usize,
) types.Error!types.DecodedBrotliDistance {
    const symbol = if (lengths.distance_symbol_zero) 0 else blk: {
        try ensureDistanceBlock(header, reader);
        const context = distanceContext(lengths.copy_len);
        if (header.distance_block.current_type >= types.max_distance_block_types) return error.UnsupportedBrotliFeature;
        const tree_index = header.distance_context_map[@as(usize, header.distance_block.current_type) * 4 + context];
        if (tree_index >= types.max_distance_context_trees) return error.UnsupportedBrotliFeature;
        const tree = try distancePrefixForDecode(header, tree_index);
        const decoded = try tree.decodePrepared(reader);
        if (header.distance_block.remaining != 0) header.distance_block.remaining -= 1;
        break :blk decoded;
    };
    if (symbol < 16) return .{
        .distance = try resolveShortDistance(symbol, last_distances),
        .update_ring = symbol != 0,
    };
    return .{ .distance = try readPreparedDistance(header, reader, symbol), .update_ring = true };
}

fn ensureDistanceBlock(header: *types.MinimalCompressedHeader, reader: *FastReader) types.Error!void {
    if (header.distance_block.block_type_count > 1 and header.distance_block.remaining == 0) {
        try block.switchBlock(types.max_distance_block_types, &header.distance_block, reader);
    }
}

fn distanceContext(copy_len: usize) usize {
    if (copy_len <= 4) return copy_len - 2;
    return 3;
}

fn distancePrefixForDecode(header: *types.MinimalCompressedHeader, index: u16) types.Error!*types.PrefixCode(types.max_distance_alphabet_size) {
    if (index >= header.distance_tree_count) return error.CorruptFrame;
    if (index < types.inline_distance_tree_count) return &header.distance_trees[index];
    if (header.active_packed_distance_tree_index != index) {
        header.active_packed_distance_tree = try header.packed_distance_trees[index - types.inline_distance_tree_count].expand();
        header.active_packed_distance_tree_index = index;
    }
    return &header.active_packed_distance_tree;
}

fn readPreparedDistance(header: *const types.MinimalCompressedHeader, reader: *FastReader, symbol: u16) types.Error!usize {
    if (symbol >= types.max_distance_alphabet_size) return error.InvalidHuffmanCode;
    const extra_bits = header.distance_extra_bits[symbol];
    const extra = if (extra_bits == 0) 0 else try reader.readBits(u32, extra_bits);
    return @as(usize, header.distance_offsets[symbol]) + (@as(usize, extra) << header.npostfix);
}

fn resolveShortDistance(symbol: u16, last_distances: *const [4]usize) types.Error!usize {
    var distance: usize = undefined;
    try resolveShortDistanceInto(symbol, last_distances, &distance);
    return distance;
}

// Keep this complete helper in the object instead of calling the facade's
// short-distance implementation through an extern or callback boundary.
noinline fn resolveShortDistanceInto(
    symbol: u16,
    last_distances: *const [4]usize,
    distance: *usize,
) types.Error!void {
    if (symbol >= 16) return error.InvalidHuffmanCode;
    if (symbol <= 3) {
        distance.* = last_distances[3 - symbol];
        return;
    }

    const newest = symbol < 10;
    const delta_index = symbol - @as(u16, if (newest) 4 else 10);
    const packed_deltas: u24 = 0x605142;
    const encoded_delta: u4 = @truncate(packed_deltas >> @intCast(delta_index * 4));
    const delta: i8 = @as(i8, @intCast(encoded_delta)) - 3;
    distance.* = try distanceWithDelta(last_distances[if (newest) 3 else 2], delta);
}

fn distanceWithDelta(base: usize, delta: i8) types.Error!usize {
    if (delta < 0) {
        const magnitude: usize = @intCast(-delta);
        if (base <= magnitude) return error.InvalidMatch;
        return base - magnitude;
    }
    return std.math.add(usize, base, @intCast(delta)) catch return error.IntegerOverflow;
}

pub inline fn push(last_distances: *[4]usize, distance: usize) void {
    last_distances[0] = last_distances[1];
    last_distances[1] = last_distances[2];
    last_distances[2] = last_distances[3];
    last_distances[3] = distance;
}

pub fn maxBackwardDistanceForWindow(window_bits: u5, output_len: usize) usize {
    return stream_count.bounded(output_len, (@as(usize, 1) << window_bits) - 16);
}
