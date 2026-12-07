const std = @import("std");
const br = @import("../../br.zig");
const support = br.BrTestSupport;

const packed_command_first = support.inline_command_tree_count;
const packed_distance_first = support.inline_distance_tree_count;

fn headerWithPackedTrees(tree_count: u16) support.MinimalCompressedHeader {
    var header: support.MinimalCompressedHeader = undefined;
    header.literal_tree_count = 1;
    header.distance_tree_count = tree_count + packed_distance_first;
    header.command_block = .{ .block_type_count = tree_count + packed_command_first };
    header.distance_block = .{ .block_type_count = tree_count + packed_command_first };
    @memset(&header.packed_command_cache_indices, std.math.maxInt(u16));
    @memset(&header.packed_distance_cache_indices, std.math.maxInt(u16));
    header.packed_command_cache_active_index = std.math.maxInt(u16);
    header.packed_distance_cache_active_index = std.math.maxInt(u16);
    header.packed_command_cache_next = 0;
    header.packed_distance_cache_next = 0;
    // Each packed tree is a single-symbol code, so the expanded tree shows
    // which tree the accessor returned.
    for (0..tree_count) |i| {
        header.packed_insert_copy_trees[i] = .{ .single_symbol_plus_one = @intCast(100 + i + 1) };
        header.packed_distance_trees[i] = .{ .single_symbol_plus_one = @intCast(i + 1) };
    }
    return header;
}

test "Brotli packed tree cache returns the requested tree through more block types than slots" {
    var header = headerWithPackedTrees(12);
    // Twelve trees cannot all stay in eight slots, so every step expands.
    for (0..40) |step| {
        const tree = step % 12;
        const command_index: u16 = @intCast(packed_command_first + tree);
        const distance_index: u16 = @intCast(packed_distance_first + tree);
        header.command_block.current_type = command_index;
        try std.testing.expectEqual(@as(u16, @intCast(100 + tree)), (try support.commandPrefixForDecode(&header)).single_symbol.?);
        try std.testing.expectEqual(@as(u16, @intCast(tree)), (try support.distancePrefixForDecode(&header, distance_index)).single_symbol.?);
    }
    try std.testing.expectEqual(@as(u3, 40 % 8), header.packed_command_cache_next);
    try std.testing.expectEqual(@as(u3, 40 % 8), header.packed_distance_cache_next);
}

test "Brotli packed tree cache reuses the trees that fit its slots" {
    var header = headerWithPackedTrees(4);
    for (0..40) |step| {
        const tree = step % 4;
        const command_index: u16 = @intCast(packed_command_first + tree);
        const distance_index: u16 = @intCast(packed_distance_first + tree);
        header.command_block.current_type = command_index;
        try std.testing.expectEqual(@as(u16, @intCast(100 + tree)), (try support.commandPrefixForDecode(&header)).single_symbol.?);
        try std.testing.expectEqual(@as(u16, @intCast(tree)), (try support.distancePrefixForDecode(&header, distance_index)).single_symbol.?);
    }
    // Only the four distinct trees were expanded.
    try std.testing.expectEqual(@as(u3, 4), header.packed_command_cache_next);
    try std.testing.expectEqual(@as(u3, 4), header.packed_distance_cache_next);
}

test "Brotli packed tree cache leaves the inline tier and invalid trees alone" {
    var header = headerWithPackedTrees(2);
    header.command_block.current_type = 3;
    header.insert_copy_trees[3] = .{ .single_symbol = 77 };
    try std.testing.expectEqual(@as(u16, 77), (try support.commandPrefixForDecode(&header)).single_symbol.?);
    try std.testing.expectEqual(@as(u16, std.math.maxInt(u16)), header.packed_command_cache_active_index);
    try std.testing.expectEqual(@as(u3, 0), header.packed_command_cache_next);

    const beyond: u16 = header.distance_tree_count;
    try std.testing.expectError(error.CorruptFrame, support.distancePrefixForDecode(&header, beyond));
}
