//! One-shot Deflate dynamic-block decoder built on total-bit entries.
//!
//! An entry's low byte is the number of bits the entry consumes (codeword plus
//! extra bits), so one shift retires a whole token. Bits 8-11 hold the
//! codeword length, which locates the extra bits inside the saved bit buffer.
//!
//! Entry layout (u32):
//!   bits 0-7    bits to consume from the current position
//!   bits 8-11   codeword bits (the extra bits start here)
//!   bit  13     end of block
//!   bit  14     subtable pointer
//!   bit  15     exceptional (end of block, subtable pointer, or unused code)
//!   bits 16-30  literal byte, length/distance base, or subtable start
//!   bit  30     (literal/length table only) a literal with the stride length
//!   bit  31     literal
//!
//! When one literal codeword length dominates the block, the loop speculatively
//! loads the entries of a whole run at that stride before any of them is
//! known. A run of stride literals then costs one dependent load instead of
//! one per literal.
//!
//! The loop relies on reserves of 32 input bytes and 32 output bytes for its
//! speculative accesses and stops when less remains. A checked loop on the
//! same tables decodes the tokens after that, and whole blocks that are
//! smaller than the reserves.

const std = @import("std");
const core = @import("../../core.zig");
const huffman = @import("../../huffman.zig");
const bitstream = @import("../../bitstream.zig");
const bit_geometry = @import("../../io/bit_count.zig");
const tables = @import("tables.zig");

const Error = core.Error;

pub const literal_bits: u4 = 11;
pub const literal_len: usize = 1 << literal_bits;
pub const literal_mask: u64 = literal_len - 1;
pub const distance_bits: u4 = 8;
pub const distance_len: usize = 1 << distance_bits;
pub const distance_mask: u64 = distance_len - 1;

pub const literal_flag: u32 = 0x8000_0000;
pub const stride_flag: u32 = 0x4000_0000;
pub const exceptional_flag: u32 = 0x0000_8000;
pub const subtable_flag: u32 = 0x0000_4000;
pub const end_flag: u32 = 0x0000_2000;
/// An unused codeword. It is only reachable through the exceptional path.
const invalid_entry: u32 = exceptional_flag;

/// A fast offset leaves at least this many consumable bits before it when no
/// refill is needed, so the offset (at most 21 bits) and the next
/// literal/length preload (11 bits, one of them from the preload slack) are
/// both covered.
const offset_refill_threshold: u32 = 31;

/// Input bytes the fast loop keeps in reserve: three refills of seven bytes
/// plus the eight-byte refill load.
const input_reserve: usize = 32;
/// Output bytes the fast loop keeps in reserve: the literals of one
/// iteration and one speculative 16-byte copy store. Longer matches check
/// their own room.
const output_reserve: usize = 32;

/// Stride lengths the loop can speculate on.
const strides = [_]u8{ 5, 6, 7, 8, 9 };
/// Stride runs without a complete run after which a block abandons stride
/// speculation.
const stride_miss_limit: u32 = 24;

pub const BlockTables = struct {
    literal: [literal_len]u32 = undefined,
    literal_secondary: [384]u32 = undefined,
    distance: [distance_len]u32 = undefined,
    distance_secondary: [256]u32 = undefined,
    compact_literal: *const huffman.HuffmanTable(286) = undefined,
    compact_distance: *const huffman.HuffmanTable(30) = undefined,
    /// Literal codeword length the loop speculates on, or 0 for none.
    stride: u8 = 0,

    /// Returns false when the tables do not fit this layout; the caller then
    /// keeps its general decoder. The literal/length tree must be complete,
    /// so every one of its primary slots is covered by a codeword.
    pub fn init(
        self: *BlockTables,
        literal_table: *const huffman.HuffmanTable(286),
        distance_table: *const huffman.HuffmanTable(30),
    ) bool {
        if (!treeIsComplete(literal_table)) return false;
        self.stride = chooseStride(literal_table);
        if (!buildTable(literal_bits, &self.literal, &self.literal_secondary, literal_table, &literal_results, self.stride)) return false;
        if (!buildTable(distance_bits, &self.distance, &self.distance_secondary, distance_table, &distance_results, 0)) return false;
        self.compact_literal = literal_table;
        self.compact_distance = distance_table;
        return true;
    }
};

fn treeIsComplete(table: anytype) bool {
    if (table.max_bits == 0) return false;
    var used: usize = 0;
    var bits: usize = 1;
    while (bits <= table.max_bits) : (bits += 1) {
        used += @as(usize, table.count_by_bits[bits]) << @intCast(@as(usize, table.max_bits) - bits);
    }
    return used == (@as(usize, 1) << @intCast(table.max_bits));
}

/// The codeword length whose literals cover the most of the codespace. The
/// cover of a length is proportional to `symbols * 2^-length`, which tracks
/// how often a stream uses those literals without needing their frequencies.
/// A length is only worth speculating on when it covers at least half.
fn chooseStride(literal_table: *const huffman.HuffmanTable(286)) u8 {
    var counts: [16]u32 = @splat(0);
    for (literal_table.entries[0..literal_table.len]) |entry| {
        if (entry.symbol < 256) counts[entry.bits] += 1;
    }
    var best: u8 = 0;
    var best_cover: u64 = 0;
    for (strides) |candidate| {
        const cover = @as(u64, counts[candidate]) << @intCast(15 - candidate);
        if (cover > best_cover) {
            best_cover = cover;
            best = candidate;
        }
    }
    return if (best_cover >= 1 << 14) best else 0;
}

const literal_results = blk: {
    var results: [286]u32 = undefined;
    for (0..256) |symbol| results[symbol] = literal_flag | (@as(u32, symbol) << 16);
    results[256] = exceptional_flag | end_flag;
    for (257..286) |symbol| {
        const metadata = tables.length_table[symbol - 257];
        results[symbol] = (@as(u32, metadata.base) << 16) | metadata.extra_bits;
    }
    break :blk results;
};

const distance_results = blk: {
    var results: [30]u32 = undefined;
    for (0..30) |symbol| {
        const metadata = tables.distance_table[symbol];
        results[symbol] = (@as(u32, metadata.base) << 16) | metadata.extra_bits;
    }
    break :blk results;
};

/// Build a primary table of `table_bits` index bits and its subtables.
///
/// A complete tree writes every primary slot exactly once, so only an
/// incomplete tree starts from the unused-code sentinel.
fn buildTable(
    comptime table_bits: u4,
    primary: []u32,
    secondary: []u32,
    table: anytype,
    results: []const u32,
    stride: u8,
) bool {
    const table_len = @as(usize, 1) << table_bits;
    // Grow the primary table one codeword length at a time: write the
    // codewords of a length, then double the table. Every slot is written
    // once per doubling instead of once per codeword it repeats. Slots that
    // no codeword reaches keep the unused-code sentinel.
    @memset(primary[0..2], invalid_entry);
    var level: u4 = 1;
    while (level <= table_bits) : (level += 1) {
        const first = table.first_by_bits[level];
        const end = first + table.count_by_bits[level];
        for (table.entries[first..end]) |entry| {
            const stride_mark: u32 = if (entry.bits == stride and results[entry.symbol] & literal_flag != 0) stride_flag else 0;
            primary[entry.code] = results[entry.symbol] + (@as(u32, entry.bits) << 8) + entry.bits + stride_mark;
        }
        if (level < table_bits) {
            const size = @as(usize, 1) << @intCast(level);
            @memcpy(primary[size..][0..size], primary[0..size]);
        }
    }

    // Long codewords share one subtable per primary prefix. The prefix list
    // stays short because every long codeword contributes at most one prefix.
    // A subtable holds at least two entries and both layouts need at most
    // 294 subtable entries in total, so 160 prefixes cannot overflow.
    var prefixes: [160]u16 = undefined;
    var prefix_count: usize = 0;
    var prefix_bits: [160]u8 = undefined;
    for (table.entries[0..table.len]) |entry| {
        if (entry.bits <= table_bits) continue;
        const prefix: u16 = @intCast(entry.code & (table_len - 1));
        const bits: u8 = entry.bits - table_bits;
        var index: usize = 0;
        while (index < prefix_count and prefixes[index] != prefix) : (index += 1) {}
        if (index == prefix_count) {
            if (prefix_count == prefixes.len) return false;
            prefixes[prefix_count] = prefix;
            prefix_bits[prefix_count] = bits;
            prefix_count += 1;
        } else {
            prefix_bits[index] = @max(prefix_bits[index], bits);
        }
    }

    var used: usize = 0;
    for (prefixes[0..prefix_count], prefix_bits[0..prefix_count]) |prefix, bits| {
        const size = @as(usize, 1) << @intCast(bits);
        if (used + size > secondary.len) return false;
        for (secondary[used..][0..size]) |*slot| slot.* = invalid_entry;
        used += size;
        primary[prefix] = exceptional_flag |
            subtable_flag |
            table_bits |
            (@as(u32, bits) << 8) |
            (@as(u32, @intCast(used - size)) << 16);
    }

    for (table.entries[0..table.len]) |entry| {
        if (entry.bits <= table_bits) continue;
        const prefix: usize = entry.code & (table_len - 1);
        const bits: u4 = entry.bits - table_bits;
        const pointer = primary[prefix];
        const start: usize = pointer >> 16;
        const subtable_bits: u4 = @intCast((pointer >> 8) & 0xf);
        const suffix = @as(usize, entry.code) >> table_bits;
        const fill = @as(usize, 1) << @intCast(subtable_bits - bits);
        const value = results[entry.symbol] + (@as(u32, bits) << 8) + bits;
        for (0..fill) |i| {
            secondary[start + suffix + (i << bits)] = value;
        }
    }
    return true;
}

inline fn refill(
    in_ptr: *[*]const u8,
    bitbuf: *u64,
    bitsleft: *u32,
) void {
    // Bits above the count mirror the input, so staging them again is
    // idempotent and only whole bytes advance the input position.
    bitbuf.* |= std.mem.readInt(u64, in_ptr.*[0..8], .little) << @intCast(bitsleft.* & 63);
    in_ptr.* += 7 - ((bitsleft.* >> 3) & 7);
    bitsleft.* = (bitsleft.* & 7) | 56;
}

/// Number of entries a stride run speculates on: the last lookup still needs
/// a full primary index inside the 64-bit buffer.
fn strideCount(comptime stride: u8) u8 {
    return @intCast(@min(8, (@as(usize, 64) - literal_bits) / stride + 1));
}

const StrideStop = struct {
    /// The first entry of the run that is not a stride literal. The bit and
    /// output positions already cover the literals before it.
    entry: u32,
    /// Complete stride runs decoded before this one.
    runs: u32,
};

const StrideExit = union(enum) {
    stopped: StrideStop,
    /// The loop reached the input or output reserve.
    bounds,
};

/// Decode runs of stride literals. Each iteration loads a whole run before
/// any entry is known, so a run costs one dependent load instead of one per
/// literal. Returns at the first run that is not entirely stride literals or
/// when the loop reserves are reached.
inline fn strideRun(
    comptime stride: u8,
    bitbuf: *u64,
    bitsleft: *u32,
    in_ptr: *[*]const u8,
    out_ptr: *[*]u8,
    in_limit: usize,
    out_limit: usize,
    lit: *const [literal_len]u32,
) StrideExit {
    const count = comptime strideCount(stride);
    var runs: u32 = 0;
    while (true) {
        if (@intFromPtr(in_ptr.*) > in_limit or @intFromPtr(out_ptr.*) > out_limit) return .bounds;

        var entries: [count]u32 = undefined;
        entries[0] = lit[@intCast(bitbuf.* & literal_mask)];
        inline for (1..count) |i| {
            entries[i] = lit[@intCast((bitbuf.* >> @intCast(i * stride)) & literal_mask)];
        }
        // Every stride literal carries the flag, so their conjunction tells
        // whether the whole run is one stride long.
        var flags = entries[0];
        inline for (1..count) |i| flags &= entries[i];
        if (flags & stride_flag == 0) {
            inline for (0..count) |i| {
                if (entries[i] & stride_flag == 0) {
                    out_ptr.* += i;
                    bitbuf.* >>= @intCast(i * stride);
                    bitsleft.* -%= i * stride;
                    return .{ .stopped = .{ .entry = entries[i], .runs = runs } };
                }
                out_ptr.*[i] = @truncate(entries[i] >> 16);
            }
            unreachable;
        }
        inline for (0..count) |i| out_ptr.*[i] = @truncate(entries[i] >> 16);
        out_ptr.* += count;
        bitbuf.* >>= count * stride;
        bitsleft.* -%= count * stride;
        runs += 1;
        refill(in_ptr, bitbuf, bitsleft);
    }
}

/// Decode one dynamic block into `output`, starting at `initial_out_pos`.
///
/// The reader may carry a reservoir staged before this call. Its accounting is
/// updated from the state delta observed here rather than from an absolute
/// offset into `reader.input`.
pub fn decodeDynamicBlock(
    reader: *bitstream.BufferedBitReader,
    output: []u8,
    initial_out_pos: usize,
    tables_: *const BlockTables,
) Error!usize {
    // A block without a stride keeps no stride state live in its loop.
    if (tables_.stride != 0) {
        return decodeBlock(true, reader, output, initial_out_pos, tables_);
    }
    return decodeBlock(false, reader, output, initial_out_pos, tables_);
}

/// Run the block loop over the block's tables. `with_stride` starts it in
/// stride mode.
noinline fn decodeBlock(
    comptime with_stride: bool,
    noalias reader: *bitstream.BufferedBitReader,
    noalias output: []u8,
    initial_out_pos: usize,
    noalias tables_: *const BlockTables,
) Error!usize {
    const input = reader.input;
    const initial_byte_index = reader.byte_index;
    const initial_bit_count = reader.bit_count;
    const initial_consumed_bits = reader.consumed_bits;
    var bitbuf = reader.bit_buffer;
    var bitsleft: u32 = @intCast(reader.bit_count);
    var in_ptr = input.ptr + reader.byte_index;
    var out_ptr = output.ptr + initial_out_pos;
    // The loop reserves room for one iteration on each side and stops when
    // less than that remains. It must also refuse to start on a smaller
    // buffer or shorter input: the saturating limits below cannot tell a
    // reserve of zero bytes from a reserve that is too small, and the loop's
    // speculative copy stores would then pass the end of the output.
    const has_reserve = input.len - initial_byte_index >= input_reserve and
        output.len - initial_out_pos >= output_reserve;
    const in_limit = @intFromPtr(input.ptr + (input.len -| input_reserve));
    const out_limit = @intFromPtr(output.ptr + (output.len -| output_reserve));
    // Room for a chunked copy, which may overrun the match by up to 15 bytes.
    const out_chunk_limit = @intFromPtr(output.ptr + output.len) -| 15;
    var end_of_block = false;
    var stride_active = with_stride;
    var stride_misses: u32 = 0;

    if (has_reserve) {
        refill(&in_ptr, &bitbuf, &bitsleft);
        const lit = &tables_.literal;
        const dist = &tables_.distance;
        var entry = lit[@intCast(bitbuf & literal_mask)];
        end_of_block = loop: while (true) {
            if (comptime with_stride) {
                if (stride_active) {
                    const exit = switch (tables_.stride) {
                        5 => strideRun(5, &bitbuf, &bitsleft, &in_ptr, &out_ptr, in_limit, out_limit, lit),
                        6 => strideRun(6, &bitbuf, &bitsleft, &in_ptr, &out_ptr, in_limit, out_limit, lit),
                        7 => strideRun(7, &bitbuf, &bitsleft, &in_ptr, &out_ptr, in_limit, out_limit, lit),
                        8 => strideRun(8, &bitbuf, &bitsleft, &in_ptr, &out_ptr, in_limit, out_limit, lit),
                        9 => strideRun(9, &bitbuf, &bitsleft, &in_ptr, &out_ptr, in_limit, out_limit, lit),
                        else => unreachable,
                    };
                    switch (exit) {
                        .bounds => break :loop false,
                        .stopped => |stopped| {
                            entry = stopped.entry;
                            refill(&in_ptr, &bitbuf, &bitsleft);
                            // A complete run shows the stride still pays.
                            stride_misses = if (stopped.runs != 0) 0 else stride_misses + 1;
                            if (stride_misses >= stride_miss_limit) stride_active = false;
                        },
                    }
                } else if (@intFromPtr(in_ptr) > in_limit or @intFromPtr(out_ptr) > out_limit) {
                    break :loop false;
                }
            } else if (@intFromPtr(in_ptr) > in_limit or @intFromPtr(out_ptr) > out_limit) {
                break :loop false;
            }

            var saved = bitbuf;
            bitbuf >>= @intCast(entry & 63);
            bitsleft -%= entry;

            if (entry & literal_flag != 0) {
                out_ptr[0] = @truncate(entry >> 16);
                out_ptr += 1;
                entry = lit[@intCast(bitbuf & literal_mask)];
                saved = bitbuf;
                bitbuf >>= @intCast(entry & 63);
                bitsleft -%= entry;
                if (entry & literal_flag != 0) {
                    out_ptr[0] = @truncate(entry >> 16);
                    out_ptr += 1;
                    entry = lit[@intCast(bitbuf & literal_mask)];
                    saved = bitbuf;
                    bitbuf >>= @intCast(entry & 63);
                    bitsleft -%= entry;
                    if (entry & literal_flag != 0) {
                        out_ptr[0] = @truncate(entry >> 16);
                        out_ptr += 1;
                        entry = lit[@intCast(bitbuf & literal_mask)];
                        refill(&in_ptr, &bitbuf, &bitsleft);
                        continue;
                    }
                }
            }

            // Not a fast literal: end of block, a subtable code, or a length.
            if (entry & exceptional_flag != 0) {
                if (entry & subtable_flag == 0) {
                    if (entry & end_flag == 0) return error.InvalidHuffmanCode;
                    break :loop true;
                }
                const sub_bits: u4 = @intCast((entry >> 8) & 0xf);
                const start: usize = entry >> 16;
                entry = tables_.literal_secondary[
                    start +
                        @as(usize, @intCast(bitbuf & ((@as(u64, 1) << sub_bits) - 1)))
                ];
                saved = bitbuf;
                bitbuf >>= @intCast(entry & 63);
                bitsleft -%= entry;
                if (entry & literal_flag != 0) {
                    out_ptr[0] = @truncate(entry >> 16);
                    out_ptr += 1;
                    refill(&in_ptr, &bitbuf, &bitsleft);
                    entry = lit[@intCast(bitbuf & literal_mask)];
                    continue;
                }
                if (entry & exceptional_flag != 0) {
                    if (entry & end_flag == 0) return error.InvalidHuffmanCode;
                    break :loop true;
                }
            }

            // Length: the entry already consumed the codeword and its extra
            // bits; the extra bits come from the saved buffer.
            const length = @as(usize, entry >> 16) +
                @as(usize, @intCast((saved & ((@as(u64, 1) << @intCast(entry & 63)) - 1)) >> @as(u6, @truncate(entry >> 8))));

            if ((bitsleft & 0xff) < offset_refill_threshold) {
                refill(&in_ptr, &bitbuf, &bitsleft);
            }
            var dentry = dist[@intCast(bitbuf & distance_mask)];
            if (dentry & exceptional_flag != 0) {
                if (dentry & subtable_flag == 0) return error.InvalidHuffmanCode;
                const sub_bits: u4 = @intCast((dentry >> 8) & 0xf);
                const start: usize = dentry >> 16;
                bitbuf >>= distance_bits;
                bitsleft -%= distance_bits;
                refill(&in_ptr, &bitbuf, &bitsleft);
                dentry = tables_.distance_secondary[
                    start +
                        @as(usize, @intCast(bitbuf & ((@as(u64, 1) << sub_bits) - 1)))
                ];
            }
            saved = bitbuf;
            bitbuf >>= @intCast(dentry & 63);
            bitsleft -%= dentry;
            const distance = @as(usize, dentry >> 16) +
                @as(usize, @intCast((saved & ((@as(u64, 1) << @intCast(dentry & 63)) - 1)) >> @as(u6, @truncate(dentry >> 8))));

            if (@intFromPtr(out_ptr) - distance < @intFromPtr(output.ptr)) return error.InvalidMatch;
            entry = lit[@intCast(bitbuf & literal_mask)];
            refill(&in_ptr, &bitbuf, &bitsleft);

            if (distance >= 16) {
                // The 16-byte source window ends before its destination.
                if (length <= 16) {
                    const chunk: [16]u8 = (out_ptr - distance)[0..16].*;
                    out_ptr[0..16].* = chunk;
                } else if (@intFromPtr(out_ptr) + length <= out_chunk_limit) {
                    var offset: usize = 0;
                    while (offset + 16 <= length) : (offset += 16) {
                        const chunk: [16]u8 = (out_ptr + offset - distance)[0..16].*;
                        out_ptr[offset..][0..16].* = chunk;
                    }
                    const tail = length - 16;
                    const chunk: [16]u8 = (out_ptr + tail - distance)[0..16].*;
                    out_ptr[tail..][0..16].* = chunk;
                } else {
                    // Near the output end no store may overrun the match.
                    if (length > output.len - out_pos_of(out_ptr, output.ptr)) return error.OutputTooSmall;
                    var offset: usize = 0;
                    while (offset + 16 <= length) : (offset += 16) {
                        const chunk: [16]u8 = (out_ptr + offset - distance)[0..16].*;
                        out_ptr[offset..][0..16].* = chunk;
                    }
                    while (offset < length) : (offset += 1) {
                        out_ptr[offset] = (out_ptr + offset - distance)[0];
                    }
                }
            } else if (distance == 1) {
                if (@intFromPtr(out_ptr) + length <= out_chunk_limit) {
                    const repeated: @Vector(16, u8) = @splat((out_ptr - 1)[0]);
                    var offset: usize = 0;
                    while (offset + 16 <= length) : (offset += 16) {
                        out_ptr[offset..][0..16].* = repeated;
                    }
                    if (offset < length) out_ptr[offset..][0..16].* = repeated;
                } else {
                    if (length > output.len - out_pos_of(out_ptr, output.ptr)) return error.OutputTooSmall;
                    @memset(out_ptr[0..length], (out_ptr - 1)[0]);
                }
            } else if (length <= distance) {
                // Short and non-overlapping: the load completes before the
                // store, so the two 16-byte windows may overlap.
                const chunk: [16]u8 = (out_ptr - distance)[0..16].*;
                out_ptr[0..16].* = chunk;
            } else if (@intFromPtr(out_ptr) + length <= out_chunk_limit) {
                // Overlapping: each 16-byte store makes `distance` more bytes
                // correct, and the next load forwards from that store.
                var covered: usize = 0;
                while (covered < length) : (covered += distance) {
                    const chunk: [16]u8 = (out_ptr + covered - distance)[0..16].*;
                    out_ptr[covered..][0..16].* = chunk;
                }
            } else {
                if (length > output.len - out_pos_of(out_ptr, output.ptr)) return error.OutputTooSmall;
                var offset: usize = 0;
                while (offset < length) : (offset += 1) {
                    out_ptr[offset] = (out_ptr + offset - distance)[0];
                }
            }
            out_ptr += length;
        };
    }

    const final_byte_index = @intFromPtr(in_ptr) - @intFromPtr(input.ptr);
    std.debug.assert(final_byte_index >= initial_byte_index);
    const newly_staged = bit_geometry.fromBytesAssumeBounded(final_byte_index - initial_byte_index);
    const staged_during_call = @as(bit_geometry.BitCount, initial_bit_count) + newly_staged;
    std.debug.assert(@as(bit_geometry.BitCount, bitsleft & 0xff) <= staged_during_call);
    reader.bit_buffer = bitbuf;
    reader.bit_count = bitsleft & 0xff;
    reader.byte_index = final_byte_index;
    reader.consumed_bits = initial_consumed_bits + staged_during_call - @as(bit_geometry.BitCount, bitsleft & 0xff);

    const out_pos = @intFromPtr(out_ptr) - @intFromPtr(output.ptr);
    if (end_of_block) return out_pos;
    return decodeTail(reader, output, out_pos, tables_);
}

/// Stage input bytes without reading past the input end.
inline fn stage(
    in_ptr: *[*]const u8,
    input_end: usize,
    bitbuf: *u64,
    bitsleft: *u32,
) void {
    if (@intFromPtr(in_ptr.*) + 8 <= input_end) {
        refill(in_ptr, bitbuf, bitsleft);
        return;
    }
    while (bitsleft.* < 56 and @intFromPtr(in_ptr.*) < input_end) : (in_ptr.* += 1) {
        bitbuf.* |= @as(u64, in_ptr.*[0]) << @intCast(bitsleft.*);
        bitsleft.* += 8;
    }
}

/// Look up a subtable entry from the staged suffix bits.
///
/// A codeword shorter than the subtable index fills every entry its own
/// suffix reaches, so the entry is decided once that suffix is staged, even
/// when the index needs more bits, as for the last codeword of a frame. When
/// the reachable entries differ, each is longer than the staged suffix and
/// the frame is truncated.
fn stagedSubtableEntry(
    secondary: []const u32,
    start: usize,
    sub_bits: u4,
    bitbuf: u64,
    bitsleft: u32,
) Error!u32 {
    if (sub_bits <= bitsleft) {
        return secondary[start + @as(usize, @intCast(bitbuf & ((@as(u64, 1) << sub_bits) - 1)))];
    }
    const reach: usize = @as(usize, 1) << @intCast(bitsleft);
    const suffix: usize = @intCast(bitbuf & ((@as(u64, 1) << @intCast(bitsleft)) - 1));
    const entry = secondary[start + suffix];
    const end: usize = @as(usize, 1) << sub_bits;
    var offset: usize = reach;
    while (offset < end) : (offset += reach) {
        if (secondary[start + suffix + offset] != entry) return error.TruncatedFrame;
    }
    return entry;
}

/// Decode the remaining tokens of a block with every access checked.
///
/// This serves the tokens after the block loop stops at its reserves, and
/// whole blocks that are smaller than them. It reads the same tables as the
/// block loop but never stages a byte past the input and never stores past a
/// match, so it needs no reserves. A token is only accepted when all of its
/// bits are staged: bits above the staged count may be stale, and a lookup
/// that needs them reports a truncated frame. A subtable codeword shorter
/// than the subtable index is decided by the entries its staged suffix
/// reaches.
noinline fn decodeTail(
    noalias reader: *bitstream.BufferedBitReader,
    noalias output: []u8,
    initial_out_pos: usize,
    noalias tables_: *const BlockTables,
) Error!usize {
    const input = reader.input;
    const input_end = @intFromPtr(input.ptr + input.len);
    const initial_byte_index = reader.byte_index;
    const initial_bit_count = reader.bit_count;
    const initial_consumed_bits = reader.consumed_bits;
    var bitbuf = reader.bit_buffer;
    var bitsleft: u32 = @intCast(reader.bit_count);
    var in_ptr = input.ptr + reader.byte_index;
    var out_pos = initial_out_pos;
    const lit = &tables_.literal;
    const dist = &tables_.distance;
    const lit_max_bits: u32 = @min(tables_.compact_literal.max_bits, literal_bits);
    const distance_max_bits: u32 = @min(tables_.compact_distance.max_bits, distance_bits);

    while (true) {
        stage(&in_ptr, input_end, &bitbuf, &bitsleft);
        var entry = lit[@intCast(bitbuf & literal_mask)];
        var saved = bitbuf;
        if (entry & exceptional_flag != 0) {
            const pointer_bits = entry & 63;
            if (entry & subtable_flag == 0) {
                if (entry & end_flag == 0) {
                    // An unused index is decisive once every codeword could
                    // have been read; earlier it may rest on stale bits.
                    if (bitsleft < lit_max_bits) return error.TruncatedFrame;
                    return error.InvalidHuffmanCode;
                }
                if (pointer_bits > bitsleft) return error.TruncatedFrame;
                bitbuf >>= @intCast(pointer_bits);
                bitsleft -= @intCast(pointer_bits);
                break;
            }
            if (pointer_bits > bitsleft) return error.TruncatedFrame;
            bitbuf >>= @intCast(pointer_bits);
            bitsleft -= @intCast(pointer_bits);
            const sub_bits: u4 = @intCast((entry >> 8) & 0xf);
            const start: usize = entry >> 16;
            stage(&in_ptr, input_end, &bitbuf, &bitsleft);
            entry = try stagedSubtableEntry(&tables_.literal_secondary, start, sub_bits, bitbuf, bitsleft);
            if (entry & exceptional_flag != 0) {
                if (entry & end_flag == 0) return error.InvalidHuffmanCode;
                const end_bits = entry & 63;
                if (end_bits > bitsleft) return error.TruncatedFrame;
                bitbuf >>= @intCast(end_bits);
                bitsleft -= @intCast(end_bits);
                break;
            }
            saved = bitbuf;
        }
        const entry_bits = entry & 63;
        if (entry_bits > bitsleft) return error.TruncatedFrame;
        bitbuf >>= @intCast(entry_bits);
        bitsleft -= @intCast(entry_bits);

        if (entry & literal_flag != 0) {
            if (out_pos == output.len) return error.OutputTooSmall;
            output[out_pos] = @truncate(entry >> 16);
            out_pos += 1;
            continue;
        }

        // Length: the extra bits follow the codeword in the saved buffer.
        const length = @as(usize, entry >> 16) +
            @as(usize, @intCast((saved & ((@as(u64, 1) << @intCast(entry_bits)) - 1)) >> @as(u6, @truncate(entry >> 8))));

        stage(&in_ptr, input_end, &bitbuf, &bitsleft);
        var dentry = dist[@intCast(bitbuf & distance_mask)];
        if (dentry & exceptional_flag != 0) {
            if (dentry & subtable_flag == 0) {
                if (bitsleft < distance_max_bits) return error.TruncatedFrame;
                return error.InvalidHuffmanCode;
            }
            if (bitsleft < distance_bits) return error.TruncatedFrame;
            bitbuf >>= distance_bits;
            bitsleft -= distance_bits;
            const sub_bits: u4 = @intCast((dentry >> 8) & 0xf);
            const start: usize = dentry >> 16;
            stage(&in_ptr, input_end, &bitbuf, &bitsleft);
            dentry = try stagedSubtableEntry(&tables_.distance_secondary, start, sub_bits, bitbuf, bitsleft);
            if (dentry & exceptional_flag != 0) return error.InvalidHuffmanCode;
        }
        const dentry_bits = dentry & 63;
        if (dentry_bits > bitsleft) return error.TruncatedFrame;
        saved = bitbuf;
        bitbuf >>= @intCast(dentry_bits);
        bitsleft -= @intCast(dentry_bits);
        const distance = @as(usize, dentry >> 16) +
            @as(usize, @intCast((saved & ((@as(u64, 1) << @intCast(dentry_bits)) - 1)) >> @as(u6, @truncate(dentry >> 8))));

        if (distance > out_pos) return error.InvalidMatch;
        if (length > output.len - out_pos) return error.OutputTooSmall;
        if (distance >= 16) {
            // The 16-byte source window ends before its destination.
            var offset: usize = 0;
            while (offset + 16 <= length) : (offset += 16) {
                const chunk: [16]u8 = (output.ptr + out_pos + offset - distance)[0..16].*;
                (output.ptr + out_pos + offset)[0..16].* = chunk;
            }
            while (offset < length) : (offset += 1) {
                output[out_pos + offset] = output[out_pos + offset - distance];
            }
        } else {
            for (0..length) |offset| {
                output[out_pos + offset] = output[out_pos + offset - distance];
            }
        }
        out_pos += length;
    }

    const final_byte_index = @intFromPtr(in_ptr) - @intFromPtr(input.ptr);
    std.debug.assert(final_byte_index >= initial_byte_index);
    const newly_staged = bit_geometry.fromBytesAssumeBounded(final_byte_index - initial_byte_index);
    const staged_during_call = @as(bit_geometry.BitCount, initial_bit_count) + newly_staged;
    std.debug.assert(bitsleft <= staged_during_call);
    reader.bit_buffer = bitbuf;
    reader.bit_count = bitsleft;
    reader.byte_index = final_byte_index;
    reader.consumed_bits = initial_consumed_bits + staged_during_call - @as(bit_geometry.BitCount, bitsleft);
    return out_pos;
}

inline fn out_pos_of(out_ptr: [*]u8, output_start: [*]u8) usize {
    return @intFromPtr(out_ptr) - @intFromPtr(output_start);
}
