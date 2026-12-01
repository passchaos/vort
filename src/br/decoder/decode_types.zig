const std = @import("std");
const core = @import("../../core.zig");
const huffman = @import("../../huffman.zig");

/// Shared decoder declarations used by the facade and separately compiled
/// payload kernels. Keep field order and defaults identical to the facade.
pub const Error = core.Error || std.mem.Allocator.Error || error{WorkingMemoryLimitExceeded};

/// RFC 7932's 24-bit meta-block length stores the decoded length minus one.
pub const max_uncompressed_meta_block_len: usize = 1 << 24;

pub fn PrefixCode(comptime alphabet_size: usize) type {
    return struct {
        single_symbol: ?u16 = null,
        table: huffman.HuffmanTable(alphabet_size) = .{},
        /// Lazily built fixed-width lookup owned by this tree. Literal trees
        /// use nine bits to cover more codes without the canonical fallback;
        /// larger alphabets keep the smaller eight-bit table.
        prepared_lookup: [@as(usize, 1) << lookup_bits]u16 = @splat(0),
        prepared: bool = false,

        pub const lookup_bits: u4 = if (alphabet_size <= 257 or alphabet_size >= 704) 9 else 8;
        const Self = @This();

        pub fn decode(self: *const Self, reader: anytype) Error!u16 {
            if (self.single_symbol) |symbol| return symbol;
            return try self.table.decodeValue(reader);
        }

        /// Decode through an owned fixed-width lookup. Codes longer than the
        /// lookup width fall back to the canonical table scan after the same
        /// zero-padded peek, preserving truncation and malformed-code behavior.
        pub fn decodePrepared(self: *Self, reader: anytype) Error!u16 {
            if (self.single_symbol) |symbol| return symbol;
            if (!self.prepared) {
                self.buildPreparedLookup();
                self.prepared = true;
            }
            const packed_entry = self.prepared_lookup[reader.peekBitsPadded(u16, lookup_bits)];
            if (packed_entry == 0) return self.table.decodeValueLongAfterLookup(reader, lookup_bits);
            const bits: u4 = @truncate(packed_entry);
            if (!reader.hasStagedBits(bits)) return error.TruncatedFrame;
            reader.advanceBitsStagedAssumeAvailable(bits);
            return (packed_entry >> 4) - 1;
        }

        pub fn buildPreparedLookup(self: *Self) void {
            @memset(&self.prepared_lookup, 0);
            for (self.table.entries[0..self.table.len]) |entry| {
                if (entry.bits > lookup_bits) continue;
                const fill = @as(usize, 1) << @intCast(lookup_bits - entry.bits);
                const packed_entry: u16 = (@as(u16, entry.symbol) + 1) << 4 | entry.bits;
                var i: usize = 0;
                while (i < fill) : (i += 1)
                    self.prepared_lookup[entry.code | (i << entry.bits)] = packed_entry;
            }
        }

        /// Drop the prepared lookup after the owner installs a different tree.
        pub fn resetPreparedLookup(self: *Self) void {
            self.prepared = false;
        }

        pub fn prepareTailLookup(self: *Self) bool {
            if (self.single_symbol != null) return true;
            return self.table.buildTailLookup8();
        }

        pub fn canPrepareTailLookup(self: *const Self) bool {
            return self.single_symbol != null or self.table.canBuildTailLookup8();
        }

        pub inline fn decodeTailLookup(self: *const Self, reader: anytype) Error!u16 {
            if (self.single_symbol) |symbol| return symbol;
            return self.table.decodeValueTailLookup8(reader);
        }

        pub inline fn decodeTailLookup9(self: *const Self, reader: anytype) Error!u16 {
            if (self.single_symbol) |symbol| return symbol;
            return self.table.decodeValueTailLookup9(reader);
        }

        pub inline fn decodeTailLookup9Fixed(self: *const Self, reader: anytype) Error!u16 {
            if (self.single_symbol) |symbol| return symbol;
            return self.table.decodeValueTailLookup9Fixed(reader);
        }

        pub inline fn decodeTailLookup10Fixed(self: *const Self, reader: anytype) Error!u16 {
            if (self.single_symbol) |symbol| return symbol;
            return self.table.decodeValueTailLookup10Fixed(reader);
        }
    };
}

pub fn PackedPrefixCode(comptime alphabet_size: usize) type {
    return struct {
        single_symbol_plus_one: u16 = 0,
        active_entries: u16 = 0,
        lengths: [(alphabet_size + 1) / 2]u8 = @splat(0),

        const Self = @This();

        pub fn init(tree: *const PrefixCode(alphabet_size)) Self {
            var compact: Self = .{};
            if (tree.single_symbol) |symbol| {
                compact.single_symbol_plus_one = symbol + 1;
                return compact;
            }
            compact.active_entries = @intCast(tree.table.len);
            for (tree.table.entries[0..tree.table.len]) |entry| {
                const byte_index = entry.symbol / 2;
                const shift: u3 = @intCast((entry.symbol & 1) * 4);
                compact.lengths[byte_index] |= @as(u8, entry.bits) << shift;
            }
            return compact;
        }

        pub fn expand(self: *const Self) Error!PrefixCode(alphabet_size) {
            // Leave the prepared lookup undefined: the owner clears `prepared`
            // and builds the lookup on first use, so expanding a packed tree
            // must not zero or copy 512 bytes of unused slots.
            var tree: PrefixCode(alphabet_size) = undefined;
            if (self.single_symbol_plus_one != 0) {
                tree.single_symbol = self.single_symbol_plus_one - 1;
                tree.prepared = false;
                return tree;
            }
            var lengths: [alphabet_size]u4 = undefined;
            for (&lengths, 0..) |*length, symbol| {
                const shift: u3 = @intCast((symbol & 1) * 4);
                length.* = @truncate(self.lengths[symbol / 2] >> shift);
            }
            tree.single_symbol = null;
            tree.prepared = false;
            tree.table = try huffman.HuffmanTable(alphabet_size).init(&lengths);
            if (tree.table.len != self.active_entries) return error.InvalidHuffmanCode;
            return tree;
        }
    };
}

pub const inline_literal_tree_count = 64;
pub const packed_literal_cache_slots = 8;
pub const inline_command_tree_count = 32;
pub const inline_distance_tree_count = 64;

pub const max_distance_alphabet_size = 16 + 120 + (48 << 3);
// Large Window Brotli deliberately advertises 62 distance-bit groups in its
// wire alphabet. Unlike RFC 7932's 24 groups, each group has two halves, so
// the maximum wire shape is 16 + 120 + (62 << (3 + 1)) = 1128 symbols. The
// 32-bit-safe distance ceiling restricts the usable prefix to at most 544
// symbols (NPOSTFIX=3, NDIRECT=120), so decoder tables need only that bound.
pub const large_wire_max_distance_alphabet_size = 16 + 120 + (62 << (3 + 1));
pub const large_max_distance_alphabet_size = 544;
// Planned streams fix NPOSTFIX=0 and NDIRECT=15, so their distance alphabet is
// exactly 79 symbols even though the decoder accepts the RFC-wide 520-symbol
// maximum. Keep encoder scratch proportional to what its header advertises.
pub const planned_distance_alphabet_size = 16 + 15 + 48;
pub const planned_wide_distance_alphabet_size = 16 + 120 + (48 << 3);
pub const max_context_map_alphabet_size = 256 + 16;
// RFC 7932 uses the same bounded varlen uint8 count for all three block-type
// families. Real quality-11 streams already exercise more than 32 literal
// types, and keeping the complete range costs only the context-mode/map bytes
// plus the small block-switch tree; literal Huffman trees remain independently
// capped by their own complete 256-entry wire range.
pub const max_literal_block_types = 256;
// Large upstream source streams can use more than 128 literal trees. Retain
// the complete one-byte wire range; direct-to-header parsing initializes only
// declared slots, so ordinary streams do not pay per-tree setup cost.
pub const max_literal_context_trees = 256;
// Keep the common first 32 command trees in their ready-to-decode form. The
// remaining RFC range is retained as packed 4-bit code lengths and expanded
// into one cache only when a stream switches there, avoiding roughly 1 MiB of
// fixed decoder state.
pub const max_command_block_types = 256;
// RFC 7932 encodes block-type and context-tree counts with a bounded 8-bit
// varlen code. Real mixed-source libbrotli streams can exceed the former
// 64-entry implementation tier (68 distance types in the retained corpus), so
// keep the complete wire range rather than rejecting otherwise valid input.
pub const max_distance_block_types = 256;
pub const max_distance_context_trees = 256;

pub fn MinimalCompressedHeaderType(comptime literal_alphabet_capacity: usize, comptime command_alphabet_capacity: usize, comptime distance_alphabet_capacity: usize) type {
    return struct {
        npostfix: u2,
        ndirect: u16,
        literal_tree_count: u16 = 1,
        distance_tree_count: u16 = 1,
        literal_context_modes: [max_literal_block_types]u2,
        literal_block: BlockSwitchState(max_literal_block_types),
        literal_context_map: [max_literal_block_types * 64]u8,
        literal_trees: [inline_literal_tree_count]PrefixCode(literal_alphabet_capacity),
        packed_literal_trees: [max_literal_context_trees - inline_literal_tree_count]PackedPrefixCode(literal_alphabet_capacity) = @splat(.{}),
        /// Small round-robin cache of expanded packed literal trees. Alternating
        /// block types would otherwise rebuild a full Huffman table on every
        /// switch.
        packed_literal_cache: [packed_literal_cache_slots]PrefixCode(literal_alphabet_capacity) = @splat(.{}),
        packed_literal_cache_indices: [packed_literal_cache_slots]u16 = @splat(std.math.maxInt(u16)),
        packed_literal_cache_next: u3 = 0,
        command_block: BlockSwitchState(max_command_block_types),
        insert_copy_trees: [inline_command_tree_count]PrefixCode(command_alphabet_capacity),
        packed_insert_copy_trees: [max_command_block_types - inline_command_tree_count]PackedPrefixCode(command_alphabet_capacity) = @splat(.{}),
        active_packed_insert_copy_tree: PrefixCode(command_alphabet_capacity) = .{},
        active_packed_insert_copy_tree_index: u16 = std.math.maxInt(u16),
        distance_block: BlockSwitchState(max_distance_block_types),
        distance_context_map: [max_distance_block_types * 4]u8,
        distance_trees: [inline_distance_tree_count]PrefixCode(distance_alphabet_capacity),
        packed_distance_trees: [max_distance_context_trees - inline_distance_tree_count]PackedPrefixCode(distance_alphabet_capacity) = @splat(.{}),
        active_packed_distance_tree: PrefixCode(distance_alphabet_capacity) = .{},
        active_packed_distance_tree_index: u16 = std.math.maxInt(u16),
    };
}

pub const MinimalCompressedHeader = struct {
    npostfix: u2,
    ndirect: u16,
    literal_tree_count: u16 = 1,
    distance_tree_count: u16 = 1,
    literal_context_modes: [max_literal_block_types]u2,
    literal_block: BlockSwitchState(max_literal_block_types),
    literal_context_map: [max_literal_block_types * 64]u8,
    literal_trees: [inline_literal_tree_count]PrefixCode(256),
    packed_literal_trees: [max_literal_context_trees - inline_literal_tree_count]PackedPrefixCode(256) = @splat(.{}),
    /// Round-robin cache of expanded packed literal trees. Alternating block
    /// types would otherwise rebuild a full Huffman table on every switch.
    packed_literal_cache: [packed_literal_cache_slots]PrefixCode(256) = @splat(.{}),
    packed_literal_cache_indices: [packed_literal_cache_slots]u16 = @splat(std.math.maxInt(u16)),
    packed_literal_cache_next: u3 = 0,
    command_block: BlockSwitchState(max_command_block_types),
    insert_copy_trees: [inline_command_tree_count]PrefixCode(704),
    packed_insert_copy_trees: [max_command_block_types - inline_command_tree_count]PackedPrefixCode(704) = @splat(.{}),
    active_packed_insert_copy_tree: PrefixCode(704) = .{},
    active_packed_insert_copy_tree_index: u16 = std.math.maxInt(u16),
    distance_block: BlockSwitchState(max_distance_block_types),
    distance_context_map: [max_distance_block_types * 4]u8,
    distance_trees: [inline_distance_tree_count]PrefixCode(max_distance_alphabet_size),
    packed_distance_trees: [max_distance_context_trees - inline_distance_tree_count]PackedPrefixCode(max_distance_alphabet_size) = @splat(.{}),
    active_packed_distance_tree: PrefixCode(max_distance_alphabet_size) = .{},
    active_packed_distance_tree_index: u16 = std.math.maxInt(u16),
    distance_extra_bits: [max_distance_alphabet_size]u5 = undefined,
    distance_offsets: [max_distance_alphabet_size]u32 = undefined,
};
pub const large_literal_alphabet_capacity = 257;
pub const large_command_alphabet_capacity = 705;
pub const LargeWindowCompressedHeader = MinimalCompressedHeaderType(
    large_literal_alphabet_capacity,
    large_command_alphabet_capacity,
    large_max_distance_alphabet_size,
);

pub fn BlockSwitchState(comptime max_block_types: usize) type {
    return struct {
        block_type_count: u16 = 1,
        current_type: u16 = 0,
        previous_type: u16 = 1,
        remaining: usize = max_uncompressed_meta_block_len,
        type_tree: PrefixCode(max_block_types + 2) = .{},
        length_tree: PrefixCode(26) = .{},
    };
}

pub const InsertCopyLengths = struct {
    insert_len: usize,
    copy_len: usize,
    distance_symbol_zero: bool,
};

pub const DecodedBrotliDistance = struct { distance: usize, update_ring: bool };
