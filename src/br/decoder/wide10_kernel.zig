//! Independently compiled generic 10-bit literal payload. Its state and lookup
//! policy match the facade's (auxiliary_tail_lookups=false, fixed_peek=false)
//! executor; existing header-owned packed/prepared caches remain authoritative.
const std = @import("std");
const types = @import("decode_types.zig");
const huffman = @import("../../huffman.zig");
const FastReader = @import("../fast_bit_reader.zig").Reader;
const literal_context = @import("../encoder/literal_context.zig");
const command_lut = @import("../command_lut.zig");
const static_dictionary = @import("../static_dictionary.zig");
const match_copy = @import("../match_copy.zig");
const block = @import("wide10_block.zig");
const distances = @import("wide10_distance.zig");

pub const ExternalLiteralLookup = huffman.PackedLookup(10);

pub inline fn process(
    reader: *FastReader,
    output: []u8,
    written: *usize,
    meta_block_end: usize,
    last_distances: *[4]usize,
    window_bits: u5,
    header: *types.MinimalCompressedHeader,
    literal_lookups: []const ExternalLiteralLookup,
) types.Error!void {
    var transformed_dictionary_word: [64]u8 = undefined;
    const utf8_context_only = allLiteralContextModesAreUtf8(header.literal_context_modes[0..header.literal_block.block_type_count]);
    // The same wrapper that prepares these lookups bounds the context map.
    const literal_lookup_ptr = literal_lookups.ptr;
    var output_cursor = written.*;
    defer written.* = output_cursor;
    while (output_cursor < meta_block_end) {
        const command_symbol = try readCommandSymbol(header, reader);
        const lengths = try readInsertCopyLengths(command_symbol, reader);
        if (lengths.insert_len > meta_block_end - output_cursor) return error.CorruptFrame;
        if (lengths.insert_len != 0) {
            var previous: u8 = if (output_cursor == 0) 0 else output[output_cursor - 1];
            var second_previous: u8 = if (output_cursor < 2) 0 else output[output_cursor - 2];
            var i: usize = 0;
            while (i < lengths.insert_len) {
                try ensureLiteralBlock(header, reader);
                const remaining_insert = lengths.insert_len - i;
                const run_len = if (header.literal_block.block_type_count > 1)
                    @min(remaining_insert, header.literal_block.remaining)
                else
                    remaining_insert;
                std.debug.assert(run_len != 0);
                const map_start = @as(usize, header.literal_block.current_type) * 64;
                const context_mode = header.literal_context_modes[header.literal_block.current_type];
                const run_end = i + run_len;
                while (i < run_end) : (i += 1) {
                    const context = if (utf8_context_only)
                        literal_context.valueUtf8Clustered(previous, second_previous)
                    else
                        literal_context.valueClustered(context_mode, previous, second_previous);
                    const tree_index = header.literal_context_map[map_start + context];
                    const lookup = &literal_lookup_ptr[tree_index];
                    const literal = (try lookup.decodeValueFast10(reader)) orelse blk: {
                        const tree = try literalPrefixForDecode(header, tree_index);
                        break :blk if (tree_index < types.inline_literal_tree_count)
                            try lookup.decodeValueLong(&tree.table, reader)
                        else
                            try tree.decode(reader);
                    };
                    if (literal > 0xff) return error.InvalidHuffmanCode;
                    output[output_cursor] = @intCast(literal);
                    output_cursor += 1;
                    second_previous = previous;
                    previous = @intCast(literal);
                }
                if (header.literal_block.block_type_count > 1)
                    header.literal_block.remaining -= run_len;
            }
        }
        if (output_cursor == meta_block_end) return;
        const decoded_distance = try distances.read(header, reader, lengths, last_distances);
        const distance = decoded_distance.distance;
        if (distance == 0) return error.InvalidMatch;
        const max_distance = distances.maxBackwardDistanceForWindow(window_bits, output_cursor);
        if (distance > max_distance) {
            const word = try minimalStaticDictionaryWord(distance, lengths.copy_len, max_distance, &transformed_dictionary_word);
            if (word.len > meta_block_end - output_cursor) return error.CorruptFrame;
            @memcpy(output[output_cursor..][0..word.len], word);
            output_cursor += word.len;
            continue;
        }
        if (decoded_distance.update_ring) distances.push(last_distances, distance);
        if (lengths.copy_len == 0 or lengths.copy_len > meta_block_end - output_cursor) return error.CorruptFrame;
        match_copy.appendWideNonZero(output, &output_cursor, distance, lengths.copy_len, meta_block_end);
    }
}

fn readCommandSymbol(header: *types.MinimalCompressedHeader, reader: *FastReader) types.Error!u16 {
    if (header.command_block.block_type_count > 1 and header.command_block.remaining == 0) {
        try block.switchBlock(types.max_command_block_types, &header.command_block, reader);
    }
    if (header.command_block.current_type >= types.max_command_block_types) return error.UnsupportedBrotliFeature;
    const tree = try commandPrefixForDecode(header);
    const symbol = try tree.decodePrepared(reader);
    if (header.command_block.remaining != 0) header.command_block.remaining -= 1;
    return symbol;
}

fn commandPrefixForDecode(header: *types.MinimalCompressedHeader) types.Error!*types.PrefixCode(704) {
    const index = header.command_block.current_type;
    if (index < types.inline_command_tree_count) return &header.insert_copy_trees[index];
    if (header.active_packed_insert_copy_tree_index != index) {
        header.active_packed_insert_copy_tree = try header.packed_insert_copy_trees[index - types.inline_command_tree_count].expand();
        header.active_packed_insert_copy_tree_index = index;
    }
    return &header.active_packed_insert_copy_tree;
}

fn readInsertCopyLengths(symbol: u16, reader: *FastReader) types.Error!types.InsertCopyLengths {
    if (symbol >= 704) return error.InvalidHuffmanCode;
    const entry = command_lut.entries[symbol];
    const insert_extra = if (entry.insert_extra_bits == 0) 0 else try reader.readBits(u32, entry.insert_extra_bits);
    const copy_extra = if (entry.copy_extra_bits == 0) 0 else try reader.readBits(u32, entry.copy_extra_bits);
    return .{
        .insert_len = entry.insert_base + insert_extra,
        .copy_len = entry.copy_base + copy_extra,
        .distance_symbol_zero = entry.distance_code == 0,
    };
}

fn ensureLiteralBlock(header: *types.MinimalCompressedHeader, reader: *FastReader) types.Error!void {
    if (header.literal_block.block_type_count > 1 and header.literal_block.remaining == 0) {
        try block.switchBlock(types.max_literal_block_types, &header.literal_block, reader);
    }
}

fn allLiteralContextModesAreUtf8(modes: []const u2) bool {
    for (modes) |mode|
        if (mode != literal_context.mode_utf8) return false;
    return true;
}

inline fn literalPrefixForDecode(header: *types.MinimalCompressedHeader, index: u16) types.Error!*types.PrefixCode(256) {
    if (index >= header.literal_tree_count) return error.CorruptFrame;
    if (index < types.inline_literal_tree_count) return &header.literal_trees[index];
    return expandPackedLiteralPrefixForDecode(header, index);
}

noinline fn expandPackedLiteralPrefixForDecode(header: *types.MinimalCompressedHeader, index: u16) types.Error!*types.PrefixCode(256) {
    std.debug.assert(index >= types.inline_literal_tree_count and index < header.literal_tree_count);
    for (header.packed_literal_cache_indices, 0..) |cached, slot| {
        if (cached == index) return &header.packed_literal_cache[slot];
    }
    const slot = header.packed_literal_cache_next;
    header.packed_literal_cache[slot] = try header.packed_literal_trees[index - types.inline_literal_tree_count].expand();
    header.packed_literal_cache_indices[slot] = index;
    header.packed_literal_cache_next = @intCast((@as(usize, slot) + 1) % types.packed_literal_cache_slots);
    return &header.packed_literal_cache[slot];
}

fn minimalStaticDictionaryWord(
    distance: usize,
    copy_len: usize,
    max_backward_distance: usize,
    transformed_scratch: []u8,
) types.Error![]const u8 {
    if (distance <= max_backward_distance) return error.InvalidMatch;
    const address = distance - max_backward_distance - 1;
    const word = static_dictionary.transform(address, copy_len, transformed_scratch) orelse return error.UnsupportedBrotliFeature;
    // Preserve libbrotli's rejection of empty direct-distance references.
    if (word.len == 0 and distance <= 120) return error.CorruptFrame;
    return word;
}
