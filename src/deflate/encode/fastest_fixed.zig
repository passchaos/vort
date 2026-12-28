//! Deflate ladder rung `fastest` (numeric level 0): one-pass greedy emission.
//!
//! The rung is a strategy, not a faster copy of level 1:
//!
//! * one hash slot per position (`fast_hash`), probed once, no chain walk and
//!   no lazy second probe;
//! * one constant Huffman tree, trained once on a declared PNG-filtered corpus
//!   and shipped as compile-time code lengths - the block writer never counts
//!   symbols, never builds a dynamic tree and never prices one. The tree header
//!   is a compile-time bit string, so a block pays a few pushes for it rather
//!   than a histogram plus a canonical-code build;
//! * the caller compares the emitted fixed size with the stored size and keeps
//!   the smaller one, so incompressible blocks fall back to stored blocks.
//!
//! Codes are packed straight into a 64-bit reservoir that is written to the
//! caller's reserved output capacity, so a literal costs one table load and one
//! reservoir store instead of a token append plus two later token passes. The
//! emitted wire is a valid RFC 1951 dynamic block whose tree is the trained
//! constant; only the token list and the per-block tree work are elided.
const std = @import("std");
const bitstream = @import("../../bitstream.zig");
const core = @import("../../core.zig");
const count = core.stream_count;
const huffman = @import("../../huffman.zig");
const lz77 = @import("../../lz77.zig");
const fast_hash = @import("../incremental/encoder/match_finder/fast_hash.zig");
const tables = @import("../semantic/tables.zig");
const code_length_rle = @import("../dynamic/code_length_rle.zig");
const static_table = @import("fastest_static_table.zig");

pub const Options = struct {
    window_len: usize = lz77.default_window_len,
    min_match: usize = 4,
    max_match: usize = lz77.max_match_len,
    /// Mean bits per literal implied by the trained table's own lengths. A
    /// match only pays when its two codes plus extra bits beat the literals it
    /// replaces by `min_savings_bits`.
    average_literal_bits: usize = 6,
    min_savings_bits: usize = 4,
};

pub const Emitted = struct {
    /// RFC 1951 bits of the block, header through end-of-block symbol.
    bits: usize,
    /// Complete bytes appended to `writer.bytes`.
    bytes: usize,
};

const LiteralEmission = struct { code: u16, bits: u8 };
const LengthEmission = struct { code: u16, bits: u8, extra_bits: u8, base: u16 };
const DistanceEmission = struct { code: u16, bits: u8, extra_bits: u8, base: u16 };

const static_codes = blk: {
    const LiteralEncoder = huffman.HuffmanTable(static_table.literal_lengths.len).Encoder;
    const DistanceEncoder = huffman.HuffmanTable(static_table.distance_lengths.len).Encoder;
    break :blk .{
        .literal = LiteralEncoder.init(&static_table.literal_lengths) catch unreachable,
        .distance = DistanceEncoder.init(&static_table.distance_lengths) catch unreachable,
    };
};

const literal_emission: [static_table.literal_lengths.len]LiteralEmission = blk: {
    var out: [static_table.literal_lengths.len]LiteralEmission = undefined;
    for (&out, 0..) |*entry, symbol| {
        entry.* = .{
            .code = static_codes.literal.codes[symbol],
            .bits = static_codes.literal.bits[symbol],
        };
    }
    break :blk out;
};

const length_emission: [lz77.max_match_len + 1]LengthEmission = blk: {
    @setEvalBranchQuota(10_000);
    var out: [lz77.max_match_len + 1]LengthEmission = undefined;
    for (tables.length_table, 0..) |entry, index| {
        const symbol = 257 + index;
        const span: usize = @as(usize, 1) << @intCast(entry.extra_bits);
        var length: usize = entry.base;
        while (length < @as(usize, entry.base) + span) : (length += 1) {
            out[length] = .{
                .code = static_codes.literal.codes[symbol],
                .bits = static_codes.literal.bits[symbol],
                .extra_bits = entry.extra_bits,
                .base = entry.base,
            };
        }
    }
    break :blk out;
};

const distance_emission: [distance_index_count]DistanceEmission = blk: {
    @setEvalBranchQuota(4_000_000);
    var out: [distance_index_count]DistanceEmission = undefined;
    for (1..lz77.default_window_len + 1) |distance| {
        var symbol: usize = 0;
        while (symbol < tables.distance_table.len) : (symbol += 1) {
            const entry = tables.distance_table[symbol];
            const span: usize = @as(usize, 1) << @intCast(entry.extra_bits);
            if (distance >= entry.base and distance < @as(usize, entry.base) + span) break;
        }
        const entry = tables.distance_table[symbol];
        out[distanceIndex(distance)] = .{
            .code = static_codes.distance.codes[symbol],
            .bits = static_codes.distance.bits[symbol],
            .extra_bits = entry.extra_bits,
            .base = entry.base,
        };
    }
    break :blk out;
};

/// The block's dynamic-tree header is a compile-time bit string: HLIT, HDIST,
/// HCLEN, the code-length codes and the run-length encoded lengths are all
/// fixed by the trained table, and BFINAL is the only per-block bit. The
/// encoder therefore emits no histogram and builds no tree at run time.
const static_header = blk: {
    @setEvalBranchQuota(4_000_000);
    const hlit: usize = static_table.literal_lengths.len;
    const hdist: usize = static_table.distance_lengths.len;
    const plan = code_length_rle.build(&static_table.literal_lengths, &static_table.distance_lengths) catch unreachable;
    var code_len_freqs = plan.frequencies;
    var code_len_active: usize = 0;
    for (code_len_freqs) |frequency| {
        if (frequency != 0) code_len_active += 1;
    }
    // RFC 1951 needs at least two code-length codes to build their tree.
    if (code_len_active < 2) {
        for (&code_len_freqs) |*frequency| {
            if (frequency.* == 0) {
                frequency.* = 1;
                code_len_active += 1;
                if (code_len_active >= 2) break;
            }
        }
    }
    const code_len_lengths = huffman.treeCodeLengths(19, &code_len_freqs, 7);
    const code_len_encoder = huffman.CodeLengthTable.Encoder.init(&code_len_lengths) catch unreachable;
    var hclen: usize = 4;
    for (huffman.code_length_order, 0..) |symbol, index| {
        if (code_len_lengths[symbol] != 0) hclen = @max(hclen, index + 1);
    }

    var header = StaticHeader{};
    header.pack(hlit - 257, 5);
    header.pack(hdist - 1, 5);
    header.pack(hclen - 4, 4);
    for (huffman.code_length_order[0..hclen]) |symbol| header.pack(code_len_lengths[symbol], 3);
    for (plan.slice()) |op| {
        header.pack(code_len_encoder.codes[op.symbol], code_len_encoder.bits[op.symbol]);
        if (op.extra_bits != 0) header.pack(op.extra_value, op.extra_bits);
    }
    break :blk header;
};

const StaticHeader = struct {
    const capacity = 256;
    const max_bits = (capacity - 4) * 8;

    bytes: [capacity]u8 = @splat(0),
    bits: usize = 0,

    fn pack(self: *StaticHeader, value: anytype, width: usize) void {
        const widened: u32 = @intCast(value);
        var index: usize = 0;
        while (index < width) : (index += 1) {
            const target = self.bits + index;
            if (((widened >> @intCast(index)) & 1) != 0) {
                self.bytes[target >> 3] |= @as(u8, 1) << @intCast(target & 7);
            }
        }
        self.bits += width;
        std.debug.assert(self.bits <= max_bits);
    }
};

comptime {
    if (static_header.bits > StaticHeader.max_bits) @compileError("fastest static header exceeds its bit buffer");
    if (static_header.bits == 0) @compileError("fastest static header must not be empty");
}

/// The generic writer indexes small distances directly and folds the rest into
/// 7-bit buckets; the packed table uses the same 512 entries.
const distance_index_count: usize = 512;

inline fn distanceIndex(distance: usize) usize {
    const value = distance - 1;
    return if (value < 256) value else 256 + (value >> 7);
}

/// Emit one fixed-Huffman block for `block`, matching against `history`.
///
/// The writer is left with the emitted bytes appended and the partial byte in
/// its scratch state. On a stored-block choice the caller restores its own
/// writer snapshot and emits stored blocks instead; the index has already
/// claimed the block, which stays valid because stored blocks carry exactly the
/// same bytes at exactly the same positions.
pub fn emitFixedBlock(
    allocator: std.mem.Allocator,
    writer: *bitstream.BitWriter,
    index: *fast_hash.Index,
    block: []const u8,
    history: []const u8,
    base: core.StreamCount,
    final: bool,
    options: Options,
) (core.Error || std.mem.Allocator.Error)!Emitted {
    const window = @min(options.window_len, lz77.default_window_len);
    const maximum = @max(@as(usize, 3), @min(options.max_match, lz77.max_match_len));
    const minimum = @max(@as(usize, 3), @min(options.min_match, maximum));

    try index.begin(allocator, base, history, window);
    const relative_base = index.relativeBase(base);

    const start_len = writer.bytes.items.len;
    const start_pending: usize = writer.bit_index;
    // Every literal costs nine bits at worst, so this reserves the complete
    // fixed block plus the eight-byte spill of each reservoir store.
    const worst_bits = std.math.add(usize, std.math.mul(usize, block.len, 9) catch return error.IntegerOverflow, 10) catch
        return error.IntegerOverflow;
    const bound = std.math.add(usize, (start_pending + worst_bits) / 8, 8) catch return error.IntegerOverflow;
    try writer.bytes.ensureTotalCapacity(allocator, std.math.add(usize, start_len, bound) catch return error.IntegerOverflow);

    var sink = Sink{
        .out = writer.bytes.items.ptr + start_len,
        .reservoir = writer.scratch,
        .pending = start_pending,
    };
    emitStaticHeader(&sink, final);

    const history_len = history.len;
    var pos: usize = 0;
    while (pos < block.len) {
        const remaining = block.len - pos;
        if (remaining >= fast_hash.anchor_len) {
            const allowed_distance = @min(window, history_len + pos);
            const distance = index.probeAndInsert(block, pos, relative_base + @as(u32, @intCast(pos)), allowed_distance);
            if (distance != 0) {
                const length = matchLength(block, history, pos, distance, @min(maximum, remaining));
                if (length >= minimum and profitable(length, distance, options)) {
                    emitMatch(&sink, length, distance);
                    // Sparse tail: the last four positions of the match stay
                    // reachable for the bytes that follow, which keeps long
                    // runs and repeated rows anchored without indexing every
                    // skipped byte.
                    const end = pos + length;
                    var insert_pos = @max(pos + 1, end -| 4);
                    while (insert_pos < end and insert_pos + fast_hash.anchor_len <= block.len) : (insert_pos += 1) {
                        index.insert(block, insert_pos, relative_base + @as(u32, @intCast(insert_pos)));
                    }
                    pos = end;
                    continue;
                }
            }
        }
        const literal = literal_emission[block[pos]];
        sink.push(literal.code, literal.bits);
        pos += 1;
    }
    const eob = literal_emission[256];
    sink.push(eob.code, eob.bits);

    const total_bits = sink.written * 8 + sink.pending - start_pending;
    writer.bytes.items.len = start_len + sink.written;
    writer.scratch = @truncate(sink.reservoir);
    writer.bit_index = @intCast(sink.pending);
    index.claimUntil(try count.addLocal(base, block.len));
    return .{ .bits = total_bits, .bytes = sink.written };
}

/// LSB-first reservoir that publishes complete bytes straight into reserved
/// caller capacity. Each store writes eight bytes, which is why the caller
/// reserves eight bytes of slack past the block.
const Sink = struct {
    out: [*]u8,
    reservoir: u64,
    pending: usize,
    written: usize = 0,

    inline fn push(self: *Sink, value: u32, width: usize) void {
        self.reservoir |= @as(u64, value) << @intCast(self.pending);
        self.pending += width;
        const complete = self.pending >> 3;
        std.mem.writeInt(u64, self.out[self.written..][0..8], self.reservoir, .little);
        self.written += complete;
        self.reservoir >>= @intCast(complete * 8);
        self.pending &= 7;
    }
};

/// BFINAL plus the compile-time dynamic-tree header, pushed in 32-bit chunks.
inline fn emitStaticHeader(sink: *Sink, final: bool) void {
    sink.push(@as(u32, @intFromBool(final)) | (2 << 1), 3);
    var offset: usize = 0;
    while (offset + 32 <= static_header.bits) : (offset += 32) {
        sink.push(std.mem.readInt(u32, static_header.bytes[offset / 8 ..][0..4], .little), 32);
    }
    const tail = static_header.bits - offset;
    if (tail != 0) {
        const value = std.mem.readInt(u32, static_header.bytes[offset / 8 ..][0..4], .little);
        sink.push(value & ((@as(u32, 1) << @intCast(tail)) - 1), tail);
    }
}

/// A match only pays when its length code, distance code and both extra-bit
/// fields beat the literals they replace. Without this check the greedy probe
/// keeps far, short matches that cost more than the bytes they cover.
inline fn profitable(length: usize, distance: usize, options: Options) bool {
    const length_entry = length_emission[length];
    const distance_entry = distance_emission[distanceIndex(distance)];
    const match_bits = @as(usize, length_entry.bits) + length_entry.extra_bits +
        @as(usize, distance_entry.bits) + distance_entry.extra_bits;
    const literal_bits = length * options.average_literal_bits;
    return match_bits + options.min_savings_bits <= literal_bits;
}

inline fn emitMatch(sink: *Sink, length: usize, distance: usize) void {
    const length_entry = length_emission[length];
    const length_extra = length - length_entry.base;
    sink.push(
        @as(u32, length_entry.code) | (@as(u32, @intCast(length_extra)) << @intCast(length_entry.bits)),
        @as(usize, length_entry.bits) + length_entry.extra_bits,
    );
    const distance_entry = distance_emission[distanceIndex(distance)];
    const distance_extra = distance - distance_entry.base;
    sink.push(
        @as(u32, distance_entry.code) | (@as(u32, @intCast(distance_extra)) << @intCast(distance_entry.bits)),
        @as(usize, distance_entry.bits) + distance_entry.extra_bits,
    );
}

/// Length of the match at `pos` with `distance`, capped at `limit`.
///
/// A match always compares bytes the input already holds, so overlapping
/// distances need no special case: the decoder reproduces exactly the same run.
inline fn matchLength(block: []const u8, history: []const u8, pos: usize, distance: usize, limit: usize) usize {
    if (distance <= pos) {
        return commonPrefix(block[pos - distance ..], block[pos..], limit);
    }
    const history_span = distance - pos;
    const first_limit = @min(limit, history_span);
    const head_len = commonPrefix(history[history.len - history_span ..], block[pos..], first_limit);
    if (head_len < first_limit) return head_len;
    return head_len + commonPrefix(block, block[pos + head_len ..], limit - head_len);
}

inline fn commonPrefix(left: []const u8, right: []const u8, limit: usize) usize {
    var offset: usize = 0;
    while (offset + 8 <= limit) : (offset += 8) {
        const difference = std.mem.readInt(u64, left[offset..][0..8], .little) ^
            std.mem.readInt(u64, right[offset..][0..8], .little);
        if (difference != 0) return offset + (@ctz(difference) >> 3);
    }
    while (offset < limit and left[offset] == right[offset]) : (offset += 1) {}
    return offset;
}

test "fastest rung packs codes from the trained static table" {
    for (&literal_emission, 0..) |entry, symbol| {
        try std.testing.expectEqual(static_codes.literal.codes[symbol], entry.code);
        try std.testing.expectEqual(static_codes.literal.bits[symbol], entry.bits);
        try std.testing.expect(entry.bits >= 1 and entry.bits <= 15);
    }
    for (lz77.min_match_len..lz77.max_match_len + 1) |length| {
        const entry = length_emission[length];
        try std.testing.expect(length >= entry.base);
        try std.testing.expect(length < @as(usize, entry.base) + (@as(usize, 1) << @intCast(entry.extra_bits)));
        try std.testing.expect(entry.bits + entry.extra_bits <= 20);
    }
    for (1..lz77.default_window_len + 1) |distance| {
        const entry = distance_emission[distanceIndex(distance)];
        try std.testing.expect(distance >= entry.base);
        try std.testing.expect(distance < @as(usize, entry.base) + (@as(usize, 1) << @intCast(entry.extra_bits)));
        try std.testing.expect(entry.bits + entry.extra_bits <= 28);
        try std.testing.expect(entry.code < (@as(u16, 1) << @intCast(entry.bits)));
    }
}

test "fastest rung header is a complete dynamic tree over every symbol" {
    // Every legal literal/length and distance symbol carries a code, so no
    // input can reach an unencodable symbol.
    for (static_table.literal_lengths) |length| try std.testing.expect(length >= 1);
    for (static_table.distance_lengths) |length| try std.testing.expect(length >= 1);
    // The compile-time header names the full alphabets and fits its buffer.
    try std.testing.expect(static_header.bits >= 3 + 5 + 5 + 4);
    try std.testing.expect(static_header.bits <= StaticHeader.max_bits);
}

test "fastest rung match length handles overlap and history" {
    // Overlapping distance-one run.
    const run = [_]u8{ 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7 };
    try std.testing.expectEqual(@as(usize, 11), matchLength(&run, &.{}, 1, 1, 11));
    // A match whose source starts in history and continues into the block.
    const history = [_]u8{ 1, 2, 3, 4 };
    const block = [_]u8{ 1, 2, 3, 4, 1, 2, 3, 4, 9 };
    try std.testing.expectEqual(@as(usize, 4), matchLength(&block, &history, 0, 4, 4));
    try std.testing.expectEqual(@as(usize, 8), matchLength(&block, &history, 0, 4, 8));
    // A mismatch stops the run.
    const mixed = [_]u8{ 1, 2, 3, 4, 1, 2, 9, 4 };
    try std.testing.expectEqual(@as(usize, 2), matchLength(&mixed, &.{}, 4, 4, 4));
}
