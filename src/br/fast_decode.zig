//! High-throughput unified Brotli (RFC 7932) decoder kernel.
//!
//! Eliminates intermediate canonical Huffman tables, per-symbol `single_symbol`
//! branches, and bit-by-bit long-code fallbacks by building 1-pass 2-level
//! fused lookup tables directly into a two-tier stack arena (`SmallArena` for
//! small/simple frames, `FullArena` for complex multi-tree meta-blocks).
//!
//! Hot-loop features:
//! - Register-resident branchless 4-instruction overlapping 64-bit refill
//!   inside the `ip < input_end - 32` safe zone.
//! - Fused 8-byte `CmdEntry` (eliminating secondary `command_lut` load) and
//!   fused 8-byte `DistEntry` (direct short-distance ring slot/delta + regular
//!   base/extra_bits).
//! - 2-byte `LitEntry` (`u16`) tables (2x denser than 4-byte reference entries)
//!   with adaptive 8-bit/9-bit root width.
//! - Lazy 10-bit `LitX2Entry` paired-symbol decode (up to 8 literals per refill)
//!   for single-tree / trivial-context literal blocks.
//! - Pre-flattened `utf8_direct[4][256]` offset table collapsing UTF-8
//!   context-dependent literal decode from 4 serial dependent loads to 2 loads.
//! - Direct `LSB6`/`MSB6`/`SIGNED` pointer tables and zero-double-copy static
//!   and RAW compound dictionary resolution.

const std = @import("std");
const builtin = @import("builtin");
const core = @import("../core.zig");
const decode_window = @import("decode/window.zig");
const block_length_format = @import("format/block_length.zig");
const command_lut = @import("command_lut.zig");
const literal_context = @import("encoder/literal_context.zig");
const static_dictionary = @import("static_dictionary.zig");
const shared_dictionary = @import("shared_dictionary.zig");
const match_copy = @import("match_copy.zig");

pub const FastError = core.Error || error{NeedFallback};

pub const PrefixResult = struct {
    input_read: usize,
    output_written: usize,
};

pub const NoopHooks = struct {
    pub inline fn onMetaBlock(
        _: usize,
        _: u16,
        _: u16,
        _: u16,
        _: u16,
        _: u16,
        _: bool,
    ) void {}
};

// ============================================================================
// Fused 2-Level Huffman Entry Formats
// ============================================================================

/// 2-byte literal entry:
/// - Direct (`(entry & 0xf) <= root_bits`): `sym = entry >> 8`, `bits = entry & 0xf`.
/// - Subtable link (`(entry & 0xf) > root_bits`):
///   `sub_offset = entry >> 4` (relative to tree root),
///   `sub_bits = (entry & 0xf) - root_bits`.
/// - Subtable leaf: `sym = entry >> 8`, `total_bits = entry & 0xf`.
pub const LitEntry = u16;

/// 4-byte paired literal entry (10-bit lookup) for trivial-context blocks.
pub const LitX2Entry = packed struct(u32) {
    bits: u8,
    count: u8, // 0 = long code (>10b), 1 = 1 sym, 2 = 2 syms
    sym0: u8,
    sym1: u8,
};

/// 8-byte fused insert-and-copy command entry (`root_bits = 9`).
pub const CmdEntry = extern struct {
    bits: u8,
    ins_extra: u8,
    copy_extra: u8,
    dist_mode: u8,
    ins_base: u16,
    copy_base: u16,
};

/// 8-byte fused distance entry (`root_bits = 8`).
pub const DistEntry = extern struct {
    bits: u8,
    extra_bits: u8,
    delta: i8,
    slot: u8,
    base: u32,
};

/// 4-byte block-type / context-map symbol entry (`root_bits = 7`).
pub const SymEntry = extern struct {
    bits: u8,
    pad: u8 = 0,
    sym: u16,
};

/// 8-byte fused block-length entry (`root_bits = 7`).
pub const BlenEntry = extern struct {
    bits: u8,
    extra_bits: u8,
    pad: u16 = 0,
    base: u32,
};

comptime {
    std.debug.assert(@sizeOf(LitEntry) == 2);
    std.debug.assert(@sizeOf(LitX2Entry) == 4);
    std.debug.assert(@sizeOf(CmdEntry) == 8);
    std.debug.assert(@sizeOf(DistEntry) == 8);
    std.debug.assert(@sizeOf(SymEntry) == 4);
    std.debug.assert(@sizeOf(BlenEntry) == 8);
}

const cmd_root_bits: u4 = 9;
const cmd_root_size: usize = 1 << cmd_root_bits;
const cmd_root_mask: usize = cmd_root_size - 1;

const dist_root_bits: u4 = 8;
const dist_root_size: usize = 1 << dist_root_bits;
const dist_root_mask: usize = dist_root_size - 1;

pub const sym_root_bits: u4 = 7;
pub const sym_root_size: usize = 1 << sym_root_bits;
pub const sym_root_mask: usize = sym_root_size - 1;

pub const blen_root_bits: u4 = 7;
pub const blen_root_size: usize = 1 << blen_root_bits;
pub const blen_root_mask: usize = blen_root_size - 1;

pub const x2_bits: u4 = 10;
pub const x2_size: usize = 1 << x2_bits;
pub const x2_mask: usize = x2_size - 1;

pub const safe_tail_guard: usize = 32;

// ============================================================================
// Safe 64-Bit Bit Reader (Headers, Trees, Metadata, and Safe <32B Tail)
// ============================================================================

pub const SafeBitReader = struct {
    input: []const u8,
    next_byte: usize,
    bit_buf: u64,
    bit_count: u8,
    /// Valid logical bit length of `input` (normally `input.len * 8`; may be
    /// smaller for sub-byte incremental header prefixes).
    bit_limit: usize,

    pub inline fn init(input: []const u8) SafeBitReader {
        var self = SafeBitReader{
            .input = input,
            .next_byte = 0,
            .bit_buf = 0,
            .bit_count = 0,
            .bit_limit = input.len << 3,
        };
        self.fill();
        return self;
    }

    pub inline fn initBitLength(input: []const u8, bit_len: usize) SafeBitReader {
        const capped_bytes = @min(input.len, (bit_len + 7) >> 3);
        var self = SafeBitReader{
            .input = input[0..capped_bytes],
            .next_byte = 0,
            .bit_buf = 0,
            .bit_count = 0,
            .bit_limit = @min(bit_len, input.len << 3),
        };
        self.fill();
        return self;
    }

    pub inline fn fill(self: *SafeBitReader) void {
        if (self.next_byte + 8 <= self.input.len and ((self.next_byte + 8) << 3) <= self.bit_limit) {
            if (self.bit_count <= 56) {
                const word = std.mem.readInt(u64, self.input[self.next_byte..][0..8], .little);
                const take_bytes: usize = (64 - @as(usize, self.bit_count)) >> 3;
                self.bit_buf |= word << @as(u6, @intCast(self.bit_count));
                self.next_byte += take_bytes;
                self.bit_count += @intCast(take_bytes << 3);
            }
            return;
        }
        self.fillTail();
    }

    noinline fn fillTail(self: *SafeBitReader) void {
        while (self.bit_count <= 56 and self.next_byte < self.input.len) {
            const bit_start = self.next_byte << 3;
            if (bit_start >= self.bit_limit) break;
            const avail: u8 = @intCast(@min(@as(usize, 8), self.bit_limit - bit_start));
            const raw: u64 = self.input[self.next_byte];
            const masked: u64 = if (avail == 8) raw else raw & ((@as(u64, 1) << @as(u6, @intCast(avail))) - 1);
            self.bit_buf |= masked << @as(u6, @intCast(self.bit_count));
            self.next_byte += 1;
            self.bit_count += avail;
        }
    }

    pub inline fn ensure(self: *SafeBitReader, n: u8) void {
        if (self.bit_count < n) self.fill();
    }

    pub inline fn readBits(self: *SafeBitReader, comptime T: type, n: u6) core.Error!T {
        if (n == 0) return 0;
        self.ensure(n);
        if (self.bit_count < n) return error.TruncatedFrame;
        const mask = (@as(u64, 1) << n) - 1;
        const val = self.bit_buf & mask;
        self.bit_buf >>= n;
        self.bit_count -= n;
        return @intCast(val);
    }

    pub inline fn bitPosition(self: SafeBitReader) usize {
        const fed_bits = @min(self.next_byte << 3, self.bit_limit);
        return fed_bits - @as(usize, self.bit_count);
    }

    pub inline fn restoreBitPosition(self: *SafeBitReader, bit_pos: usize) void {
        const byte_pos = bit_pos >> 3;
        const bit_rem: u6 = @intCast(bit_pos & 7);
        self.next_byte = byte_pos;
        self.bit_buf = 0;
        self.bit_count = 0;
        self.fill();
        if (bit_rem != 0) {
            self.bit_buf >>= bit_rem;
            self.bit_count -= bit_rem;
        }
    }

    pub inline fn alignZeroPadding(self: *SafeBitReader) core.Error!usize {
        const rem: u6 = @intCast(self.bit_count & 7);
        if (rem != 0) {
            const pad = self.bit_buf & ((@as(u64, 1) << rem) - 1);
            if (pad != 0) return error.CorruptFrame;
            self.bit_buf >>= rem;
            self.bit_count -= rem;
        }
        const byte_pos = self.next_byte - (@as(usize, self.bit_count) >> 3);
        self.next_byte = byte_pos;
        self.bit_buf = 0;
        self.bit_count = 0;
        return byte_pos;
    }

    inline fn exportHot(self: SafeBitReader, ip: *[*]const u8, bit_buf: *u64, consumed: *usize) void {
        const pos = self.bitPosition();
        const byte_pos = pos >> 3;
        const bit_rem: u6 = @intCast(pos & 7);
        const p = self.input.ptr + byte_pos;
        ip.* = p;
        consumed.* = bit_rem;
        bit_buf.* = std.mem.readInt(u64, p[0..8], .little) >> bit_rem;
    }

    inline fn importHot(self: *SafeBitReader, ip: [*]const u8, consumed: usize) void {
        const p = ip + (consumed >> 3);
        const bit_rem: u6 = @intCast(consumed & 7);
        const byte_pos = @intFromPtr(p) - @intFromPtr(self.input.ptr);
        self.next_byte = byte_pos;
        self.bit_buf = 0;
        self.bit_count = 0;
        self.fill();
        if (bit_rem != 0) {
            self.bit_buf >>= bit_rem;
            self.bit_count -= bit_rem;
        }
    }
};

/// Branchless 4-instruction overlapping 64-bit refill for `ip < ip_guard`.
pub inline fn refillHot(ip: *[*]const u8, bit_buf: *u64, consumed: *usize) void {
    const p = ip.* + (consumed.* >> 3);
    const shift: u6 = @truncate(consumed.* & 7);
    ip.* = p;
    consumed.* = shift;
    bit_buf.* = std.mem.readInt(u64, p[0..8], .little) >> shift;
}

// ============================================================================
// Direct 1-Pass 2-Level Huffman Table Builder
// ============================================================================

const code_length_order = [18]u8{ 1, 2, 3, 4, 0, 5, 17, 6, 16, 7, 8, 9, 10, 11, 12, 13, 14, 15 };
const cl_prefix_val = [16]u4{ 0, 4, 3, 2, 0, 4, 3, 1, 0, 4, 3, 2, 0, 4, 3, 5 };
const cl_prefix_bits = [16]u3{ 2, 2, 2, 3, 2, 2, 2, 4, 2, 2, 2, 3, 2, 2, 2, 4 };

inline fn getNextKey(key: u32, len: u4) u32 {
    var step: u32 = @as(u32, 1) << (len - 1);
    while ((key & step) != 0) step >>= 1;
    return (key & (step -% 1)) +% step;
}

inline fn nextSubtableBits(counts: *const [16]u16, start_len: u4, root_bits: u4) u4 {
    var left: i32 = @as(i32, 1) << (start_len - root_bits);
    var len: u4 = start_len;
    while (len < 15) : (len += 1) {
        left -= counts[len];
        if (left <= 0) break;
        left <<= 1;
    }
    return len - root_bits;
}

inline fn alphabetBits(alphabet_size: usize) u6 {
    if (alphabet_size <= 1) return 0;
    return @intCast(64 - @clz(@as(u64, alphabet_size - 1)));
}

const ClLookupEntry = packed struct(u8) {
    bits: u3,
    sym: u5,
};

fn buildCodeLengthTable(cl_lengths: *const [18]u4, table: *[32]ClLookupEntry) core.Error!void {
    var counts: [6]u8 = @splat(0);
    var sorted: [18]u8 = undefined;
    var total: usize = 0;
    for (cl_lengths) |l| {
        if (l != 0) {
            if (l > 5) return error.InvalidHuffmanCode;
            counts[l] += 1;
            total += 1;
        }
    }
    if (total == 1) {
        for (cl_lengths, 0..) |l, s| {
            if (l != 0) {
                @memset(table, .{ .bits = 0, .sym = @intCast(s) });
                return;
            }
        }
        unreachable;
    }
    var offsets: [6]u8 = @splat(0);
    var acc: u8 = 0;
    for (1..6) |l| {
        offsets[l] = acc;
        acc += counts[l];
    }
    for (cl_lengths, 0..) |l, s| {
        if (l != 0) {
            sorted[offsets[l]] = @intCast(s);
            offsets[l] += 1;
        }
    }
    var key: u32 = 0;
    var idx: usize = 0;
    for (1..6) |l_usize| {
        const l: u4 = @intCast(l_usize);
        const step: usize = @as(usize, 1) << l;
        var c = counts[l];
        while (c > 0) : (c -= 1) {
            const entry = ClLookupEntry{ .bits = @intCast(l), .sym = @intCast(sorted[idx]) };
            idx += 1;
            var slot: usize = key;
            while (slot < 32) : (slot += step) table[slot] = entry;
            key = getNextKey(key, l);
        }
    }
}

/// Build a 2-level lookup table directly from `lengths[0..sym_len]` and `counts`.
pub fn buildTableFromLengths(
    comptime Entry: type,
    comptime root_bits: u4,
    comptime max_alphabet: usize,
    lengths: []const u4,
    counts_in: *const [16]u16,
    pool: []Entry,
    pool_used: *usize,
    ctx: anytype,
    comptime makeDirect: anytype,
    comptime makeLink: anytype,
) FastError!u32 {
    const root_size: usize = @as(usize, 1) << root_bits;
    const root_mask: u32 = @intCast(root_size - 1);
    const base = pool_used.*;
    if (base + root_size > pool.len) return error.NeedFallback;

    var counts = counts_in.*;
    var offsets: [16]u16 = @splat(0);
    var total_syms: u16 = 0;
    var max_len: u4 = 0;
    for (1..16) |l_usize| {
        const l: u4 = @intCast(l_usize);
        offsets[l] = total_syms;
        if (counts[l] != 0) {
            total_syms += counts[l];
            max_len = l;
        }
    }
    if (total_syms == 1) {
        for (lengths, 0..) |l, s| {
            if (l != 0) {
                @memset(pool[base..][0..root_size], makeDirect(ctx, @intCast(s), 0));
                pool_used.* = base + root_size;
                return @intCast(base);
            }
        }
        unreachable;
    }
    if (total_syms < 2) return error.InvalidHuffmanCode;

    var sorted: [max_alphabet]u16 = undefined;
    for (lengths, 0..) |l, s| {
        if (l != 0) {
            sorted[offsets[l]] = @intCast(s);
            offsets[l] += 1;
        }
    }

    var key: u32 = 0;
    var s_idx: usize = 0;
    const root_max: u5 = @min(max_len, root_bits);
    var l_cur: u5 = 1;
    while (l_cur <= root_max) : (l_cur += 1) {
        const l4: u4 = @intCast(l_cur);
        var c = counts[l_cur];
        const step: usize = @as(usize, 1) << l4;
        while (c > 0) : (c -= 1) {
            const entry = makeDirect(ctx, sorted[s_idx], l4);
            s_idx += 1;
            var slot: usize = key;
            while (slot < root_size) : (slot += step) pool[base + slot] = entry;
            key = getNextKey(key, l4);
        }
    }

    var next_slot = base + root_size;
    if (max_len > root_bits) {
        var low: u32 = std.math.maxInt(u32);
        var sub_base: usize = 0;
        var sub_bits: u4 = 0;
        var sub_size: usize = 0;
        var len: u5 = @as(u5, root_bits) + 1;
        while (len <= max_len) : (len += 1) {
            const l4: u4 = @intCast(len);
            while (counts[len] > 0) {
                if ((key & root_mask) != low) {
                    low = key & root_mask;
                    sub_bits = nextSubtableBits(&counts, l4, root_bits);
                    sub_size = @as(usize, 1) << sub_bits;
                    if (next_slot + sub_size > pool.len) return error.NeedFallback;
                    sub_base = next_slot;
                    next_slot += sub_size;
                    pool[base + low] = makeLink(sub_base - base, root_bits + sub_bits);
                }
                const entry = makeDirect(ctx, sorted[s_idx], l4);
                s_idx += 1;
                const sub_key: usize = key >> root_bits;
                const sub_step: usize = @as(usize, 1) << (l4 - root_bits);
                var slot = sub_key;
                while (slot < sub_size) : (slot += sub_step) pool[sub_base + slot] = entry;
                key = getNextKey(key, l4);
                counts[len] -= 1;
            }
        }
    }

    pool_used.* = next_slot;
    return @intCast(base);
}

pub fn readAndBuildTable(
    comptime Entry: type,
    comptime root_bits: u4,
    comptime max_alphabet: usize,
    alphabet_size: usize,
    reader: *SafeBitReader,
    pool: []Entry,
    pool_used: *usize,
    ctx: anytype,
    comptime makeDirect: anytype,
    comptime makeLink: anytype,
) FastError!u32 {
    const root_size: usize = @as(usize, 1) << root_bits;
    const base = pool_used.*;
    if (base + root_size > pool.len) return error.NeedFallback;

    const kind = try reader.readBits(u2, 2);
    if (kind == 1) {
        const nsym = @as(usize, try reader.readBits(u2, 2)) + 1;
        const abits = alphabetBits(alphabet_size);
        var syms: [4]u16 = undefined;
        for (0..nsym) |i| {
            const sym = try reader.readBits(u16, abits);
            if (sym >= alphabet_size) return error.InvalidHuffmanCode;
            for (syms[0..i]) |prev| {
                if (prev == sym) return error.InvalidHuffmanCode;
            }
            syms[i] = sym;
        }
        if (nsym == 1) {
            @memset(pool[base..][0..root_size], makeDirect(ctx, syms[0], 0));
            pool_used.* = base + root_size;
            return @intCast(base);
        }
        var lens: [4]u4 = undefined;
        switch (nsym) {
            2 => {
                if (syms[0] > syms[1]) std.mem.swap(u16, &syms[0], &syms[1]);
                lens = .{ 1, 1, 0, 0 };
            },
            3 => {
                if (syms[1] > syms[2]) std.mem.swap(u16, &syms[1], &syms[2]);
                lens = .{ 1, 2, 2, 0 };
            },
            4 => {
                const tree_select = try reader.readBits(u1, 1);
                if (tree_select == 0) {
                    if (syms[0] > syms[1]) std.mem.swap(u16, &syms[0], &syms[1]);
                    if (syms[2] > syms[3]) std.mem.swap(u16, &syms[2], &syms[3]);
                    if (syms[0] > syms[2]) std.mem.swap(u16, &syms[0], &syms[2]);
                    if (syms[1] > syms[3]) std.mem.swap(u16, &syms[1], &syms[3]);
                    if (syms[1] > syms[2]) std.mem.swap(u16, &syms[1], &syms[2]);
                    lens = .{ 2, 2, 2, 2 };
                } else {
                    if (syms[2] > syms[3]) std.mem.swap(u16, &syms[2], &syms[3]);
                    lens = .{ 1, 2, 3, 3 };
                }
            },
            else => unreachable,
        }
        var key: u32 = 0;
        for (0..nsym) |i| {
            const len = lens[i];
            const entry = makeDirect(ctx, syms[i], len);
            const step: usize = @as(usize, 1) << len;
            var slot: usize = key;
            while (slot < root_size) : (slot += step) pool[base + slot] = entry;
            key = getNextKey(key, len);
        }
        pool_used.* = base + root_size;
        return @intCast(base);
    }

    var cl_lengths: [18]u4 = @splat(0);
    var cl_space: i32 = 32;
    var cl_nonzero: usize = 0;
    var cl_idx: usize = kind;
    while (cl_idx < 18) : (cl_idx += 1) {
        reader.ensure(4);
        const nib: usize = @intCast(reader.bit_buf & 0xf);
        const bits = cl_prefix_bits[nib];
        if (reader.bit_count < bits) return error.TruncatedFrame;
        reader.bit_buf >>= bits;
        reader.bit_count -= bits;
        const len = cl_prefix_val[nib];
        const sym = code_length_order[cl_idx];
        cl_lengths[sym] = len;
        if (len != 0) {
            cl_nonzero += 1;
            cl_space -= @intCast(@as(u32, 32) >> len);
            if (cl_space < 0) return error.InvalidHuffmanCode;
            if (cl_space == 0) {
                if (cl_nonzero < 2) return error.InvalidHuffmanCode;
                break;
            }
        }
    }
    if (cl_nonzero == 0) return error.InvalidHuffmanCode;
    if (cl_space != 0) {
        if (!(cl_idx == 18 and cl_nonzero == 1)) return error.InvalidHuffmanCode;
    }

    var cl_table: [32]ClLookupEntry = undefined;
    try buildCodeLengthTable(&cl_lengths, &cl_table);

    var counts: [16]u16 = @splat(0);
    var lengths: [max_alphabet]u4 = undefined;
    var sym_idx: usize = 0;
    var space: i32 = 32768;
    var prev_len: u4 = 8;
    var repeat: usize = 0;
    var repeat_len: u4 = 0;
    var last_code: u8 = 0;

    while (sym_idx < alphabet_size and space > 0) {
        reader.ensure(8);
        const cl_e = cl_table[@intCast(reader.bit_buf & 31)];
        if (reader.bit_count < cl_e.bits) return error.TruncatedFrame;
        reader.bit_buf >>= cl_e.bits;
        reader.bit_count -= cl_e.bits;
        const code: u8 = cl_e.sym;
        last_code = code;

        if (code < 16) {
            repeat = 0;
            const l: u4 = @intCast(code);
            lengths[sym_idx] = l;
            if (l != 0) {
                counts[l] += 1;
                prev_len = l;
                space -= @intCast(@as(u32, 32768) >> l);
                if (space < 0) return error.InvalidHuffmanCode;
            }
            sym_idx += 1;
        } else {
            const extra_bits: u6 = if (code == 16) 2 else 3;
            const new_len: u4 = if (code == 16) prev_len else 0;
            if (repeat_len != new_len) {
                repeat = 0;
                repeat_len = new_len;
            }
            const old_repeat = repeat;
            if (repeat > 0) {
                repeat = (repeat - 2) << @intCast(extra_bits);
            }
            const extra = try reader.readBits(usize, extra_bits);
            repeat += extra + 3;
            const delta = repeat - old_repeat;
            if (sym_idx + delta > alphabet_size) return error.InvalidHuffmanCode;
            if (new_len != 0) {
                const contrib: i32 = @intCast(delta * (@as(usize, 32768) >> new_len));
                if (contrib > space) return error.InvalidHuffmanCode;
                @memset(lengths[sym_idx..][0..delta], new_len);
                counts[new_len] += @intCast(delta);
                space -= contrib;
            } else {
                @memset(lengths[sym_idx..][0..delta], 0);
            }
            sym_idx += delta;
        }
    }
    if (space != 0) return error.InvalidHuffmanCode;
    if (last_code == 0 or last_code == 17) return error.InvalidHuffmanCode;

    return buildTableFromLengths(
        Entry,
        root_bits,
        max_alphabet,
        lengths[0..sym_idx],
        &counts,
        pool,
        pool_used,
        ctx,
        makeDirect,
        makeLink,
    );
}

pub inline fn makeLitDirect(_: void, sym: u16, bits: u4) LitEntry {
    return (@as(u16, sym) << 8) | bits;
}
pub inline fn makeLitLink(sub_offset: usize, total_bits: u4) LitEntry {
    return (@as(u16, @intCast(sub_offset)) << 4) | total_bits;
}

pub inline fn makeCmdDirect(_: void, sym: u16, bits: u4) CmdEntry {
    const e = command_lut.entries[sym];
    return .{
        .bits = bits,
        .ins_extra = e.insert_extra_bits,
        .copy_extra = e.copy_extra_bits,
        .dist_mode = if (e.distance_code == 0) 0 else @as(u8, e.context) + 1,
        .ins_base = @intCast(e.insert_base),
        .copy_base = @intCast(e.copy_base),
    };
}
pub inline fn makeCmdLink(sub_offset: usize, total_bits: u4) CmdEntry {
    return .{
        .bits = total_bits,
        .ins_extra = 0,
        .copy_extra = 0,
        .dist_mode = 0,
        .ins_base = @intCast(sub_offset),
        .copy_base = 0,
    };
}

pub const DistCtx = struct {
    npostfix: u2,
    ndirect: u16,
};

const short_dist_slot = [16]u8{ 0, 1, 2, 3, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1 };
const short_dist_delta = [16]i8{ 0, 0, 0, 0, -1, 1, -2, 2, -3, 3, -1, 1, -2, 2, -3, 3 };

pub inline fn makeDistDirect(ctx: DistCtx, sym: u16, bits: u4) DistEntry {
    if (sym < 16) {
        return .{
            .bits = bits,
            .extra_bits = if (sym == 0) 0x80 else 0x81,
            .delta = short_dist_delta[sym],
            .slot = short_dist_slot[sym],
            .base = 0,
        };
    }
    if (sym < 16 + ctx.ndirect) {
        return .{
            .bits = bits,
            .extra_bits = 0,
            .delta = 0,
            .slot = 0,
            .base = @intCast(sym - 15),
        };
    }
    const rel: u32 = @as(u32, sym) - 16 - @as(u32, ctx.ndirect);
    const hcode: u32 = rel >> ctx.npostfix;
    const lcode: u32 = rel & ((@as(u32, 1) << ctx.npostfix) - 1);
    const nbits: u5 = @intCast(1 + (hcode >> 1));
    const offset: u32 = ((2 + (hcode & 1)) << nbits) - 4;
    const base: u32 = @as(u32, ctx.ndirect) + (offset << ctx.npostfix) + lcode + 1;
    return .{
        .bits = bits,
        .extra_bits = nbits,
        .delta = 0,
        .slot = 0,
        .base = base,
    };
}
pub inline fn makeDistLink(sub_offset: usize, total_bits: u4) DistEntry {
    return .{
        .bits = total_bits,
        .extra_bits = 0,
        .delta = 0,
        .slot = 0,
        .base = @intCast(sub_offset),
    };
}

pub inline fn makeSymDirect(_: void, sym: u16, bits: u4) SymEntry {
    return .{ .bits = bits, .sym = sym };
}
pub inline fn makeSymLink(sub_offset: usize, total_bits: u4) SymEntry {
    return .{ .bits = total_bits, .sym = @intCast(sub_offset) };
}

pub inline fn makeBlenDirect(_: void, sym: u16, bits: u4) BlenEntry {
    const spec = block_length_format.specs[sym];
    return .{
        .bits = bits,
        .extra_bits = spec.extra_bits,
        .base = @intCast(spec.base),
    };
}
pub inline fn makeBlenLink(sub_offset: usize, total_bits: u4) BlenEntry {
    return .{
        .bits = total_bits,
        .extra_bits = 0,
        .base = @intCast(sub_offset),
    };
}

// ============================================================================
// Table Lookup Helpers (Hot & Safe)
// ============================================================================

pub inline fn decodeSymSafe(table: [*]const SymEntry, reader: *SafeBitReader) core.Error!u16 {
    reader.ensure(15);
    var e = table[@intCast(reader.bit_buf & sym_root_mask)];
    if (e.bits > sym_root_bits) {
        const sub_bits: u4 = @intCast(e.bits - sym_root_bits);
        const sub_idx: usize = @intCast((reader.bit_buf >> sym_root_bits) & ((@as(u64, 1) << sub_bits) - 1));
        e = table[@as(usize, e.sym) + sub_idx];
    }
    if (reader.bit_count < e.bits) return error.TruncatedFrame;
    reader.bit_buf >>= @as(u6, @intCast(e.bits));
    reader.bit_count -= e.bits;
    return e.sym;
}

pub inline fn decodeBlenSafe(table: [*]const BlenEntry, reader: *SafeBitReader) core.Error!usize {
    reader.ensure(15);
    var e = table[@intCast(reader.bit_buf & blen_root_mask)];
    if (e.bits > blen_root_bits) {
        const sub_bits: u4 = @intCast(e.bits - blen_root_bits);
        const sub_idx: usize = @intCast((reader.bit_buf >> blen_root_bits) & ((@as(u64, 1) << sub_bits) - 1));
        e = table[@as(usize, e.base) + sub_idx];
    }
    if (reader.bit_count < e.bits) return error.TruncatedFrame;
    reader.bit_buf >>= @as(u6, @intCast(e.bits));
    reader.bit_count -= e.bits;
    const extra = try reader.readBits(usize, @intCast(e.extra_bits));
    return @as(usize, e.base) + extra;
}

pub inline fn decodeBlenHot(table: [*]const BlenEntry, ip: *[*]const u8, bit_buf: *u64, consumed: *usize) usize {
    refillHot(ip, bit_buf, consumed);
    var e = table[@intCast(bit_buf.* & blen_root_mask)];
    if (e.bits > blen_root_bits) {
        const sub_bits: u4 = @intCast(e.bits - blen_root_bits);
        const sub_idx: usize = @intCast((bit_buf.* >> blen_root_bits) & ((@as(u64, 1) << sub_bits) - 1));
        e = table[@as(usize, e.base) + sub_idx];
    }
    bit_buf.* >>= @as(u6, @truncate(e.bits));
    consumed.* += e.bits;
    const eb: u6 = @intCast(e.extra_bits);
    const extra: usize = @intCast(bit_buf.* & ((@as(u64, 1) << eb) - 1));
    bit_buf.* >>= eb;
    consumed.* += eb;
    return @as(usize, e.base) + extra;
}

pub inline fn decodeSymHot(table: [*]const SymEntry, ip: *[*]const u8, bit_buf: *u64, consumed: *usize) u16 {
    refillHot(ip, bit_buf, consumed);
    var e = table[@intCast(bit_buf.* & sym_root_mask)];
    if (e.bits > sym_root_bits) {
        const sub_bits: u4 = @intCast(e.bits - sym_root_bits);
        const sub_idx: usize = @intCast((bit_buf.* >> sym_root_bits) & ((@as(u64, 1) << sub_bits) - 1));
        e = table[@as(usize, e.sym) + sub_idx];
    }
    bit_buf.* >>= @as(u6, @truncate(e.bits));
    consumed.* += e.bits;
    return e.sym;
}

pub inline fn decodeLitOneHot(comptime lit_root_bits: u4, tree: [*]const LitEntry, bit_buf: *u64, consumed: *usize) u8 {
    const mask: u64 = (@as(u64, 1) << lit_root_bits) - 1;
    var e = tree[@intCast(bit_buf.* & mask)];
    var bits: u8 = @truncate(e);
    if (bits > lit_root_bits) {
        @branchHint(.unlikely);
        const sub_bits: u4 = @intCast((bits & 0xf) - lit_root_bits);
        const sub_idx: usize = @intCast((bit_buf.* >> lit_root_bits) & ((@as(u64, 1) << sub_bits) - 1));
        e = tree[@as(usize, e >> 4) + sub_idx];
        bits = @truncate(e);
    }
    bit_buf.* >>= @as(u6, @truncate(bits));
    consumed.* += bits;
    return @truncate(e >> 8);
}

pub inline fn decodeLitOneHotRefill(
    comptime lit_root_bits: u4,
    tree: [*]const LitEntry,
    ip: *[*]const u8,
    bit_buf: *u64,
    consumed: *usize,
) u8 {
    const mask: u64 = (@as(u64, 1) << lit_root_bits) - 1;
    var e = tree[@intCast(bit_buf.* & mask)];
    var bits: u8 = @truncate(e);
    if (bits > lit_root_bits) {
        @branchHint(.unlikely);
        const sub_bits: u4 = @intCast((bits & 0xf) - lit_root_bits);
        const sub_idx: usize = @intCast((bit_buf.* >> lit_root_bits) & ((@as(u64, 1) << sub_bits) - 1));
        e = tree[@as(usize, e >> 4) + sub_idx];
        bits = @truncate(e);
        bit_buf.* >>= @as(u6, @truncate(bits));
        consumed.* += bits;
        refillHot(ip, bit_buf, consumed);
        return @truncate(e >> 8);
    }
    bit_buf.* >>= @as(u6, @truncate(bits));
    consumed.* += bits;
    return @truncate(e >> 8);
}

pub inline fn decodeTrivialHot(
    comptime lit_root_bits: u4,
    tree: [*]const LitEntry,
    dst_in: [*]u8,
    count: usize,
    ip: *[*]const u8,
    bit_buf: *u64,
    consumed: *usize,
) void {
    const mask: u64 = (@as(u64, 1) << lit_root_bits) - 1;
    var dst = dst_in;
    var rem = count;
    if (rem >= 5) {
        refillHot(ip, bit_buf, consumed);
        var next_p = ip.* + 7;
        var avail: usize = 56 - consumed.*;
        var bb = bit_buf.*;
        while (rem >= 5) : (rem -= 5) {
            const next_word = std.mem.readInt(u64, next_p[0..8], .little);
            const shift: u6 = @intCast(avail);
            bb = (bb & ((@as(u64, 1) << shift) - 1)) | (next_word << shift);
            const bytes_added = (63 - avail) >> 3;
            next_p += bytes_added;
            avail += bytes_added << 3;
            inline for (0..5) |k| {
                var e = tree[@intCast(bb & mask)];
                var bits: u8 = @truncate(e);
                if (bits > lit_root_bits) {
                    @branchHint(.unlikely);
                    const sub_bits: u4 = @intCast((bits & 0xf) - lit_root_bits);
                    const sub_idx: usize = @intCast((bb >> lit_root_bits) & ((@as(u64, 1) << sub_bits) - 1));
                    e = tree[@as(usize, e >> 4) + sub_idx];
                    bits = @truncate(e);
                    bb >>= @as(u6, @truncate(bits));
                    avail -= bits;
                    dst[k] = @truncate(e >> 8);
                    if (k < 4) {
                        const nw = std.mem.readInt(u64, next_p[0..8], .little);
                        const sh: u6 = @intCast(avail);
                        bb = (bb & ((@as(u64, 1) << sh) - 1)) | (nw << sh);
                        const ba = (63 - avail) >> 3;
                        next_p += ba;
                        avail += ba << 3;
                    }
                } else {
                    bb >>= @as(u6, @truncate(bits));
                    avail -= bits;
                    dst[k] = @truncate(e >> 8);
                }
            }
            dst += 5;
        }
        const back_bytes = (avail + 7) >> 3;
        ip.* = next_p - back_bytes;
        consumed.* = (back_bytes << 3) - avail;
        bit_buf.* = std.mem.readInt(u64, ip.*[0..8], .little) >> @as(u6, @intCast(consumed.*));
    }
    if (rem != 0) {
        refillHot(ip, bit_buf, consumed);
        while (rem != 0) : (rem -= 1) {
            dst[0] = decodeLitOneHotRefill(lit_root_bits, tree, ip, bit_buf, consumed);
            dst += 1;
        }
    }
}

pub inline fn decodeUtf8DirectHot(
    comptime lit_root_bits: u4,
    lpool: [*]const LitEntry,
    u8p: *const [4][256]u32,
    dst_in: [*]u8,
    count: usize,
    p1_in: u8,
    p2_in: u8,
    ip: *[*]const u8,
    bit_buf: *u64,
    consumed: *usize,
) void {
    const mask: u64 = (@as(u64, 1) << lit_root_bits) - 1;
    var p1: u8 = p1_in;
    var p2_cls: usize = literal_context.utf8_second_last_byte_table[p2_in];
    var dst = dst_in;
    var rem = count;
    if (rem >= 5) {
        refillHot(ip, bit_buf, consumed);
        var next_p = ip.* + 7;
        var avail: usize = 56 - consumed.*;
        var bb = bit_buf.*;
        while (rem >= 5) : (rem -= 5) {
            const next_word = std.mem.readInt(u64, next_p[0..8], .little);
            const shift: u6 = @intCast(avail);
            bb = (bb & ((@as(u64, 1) << shift) - 1)) | (next_word << shift);
            const bytes_added = (63 - avail) >> 3;
            next_p += bytes_added;
            avail += bytes_added << 3;
            inline for (0..5) |k| {
                const row_off = u8p[p2_cls][p1];
                const tree = lpool + row_off;
                p2_cls = literal_context.utf8_second_last_byte_table[p1];
                var e = tree[@intCast(bb & mask)];
                var bits: u8 = @truncate(e);
                if (bits > lit_root_bits) {
                    @branchHint(.unlikely);
                    const sub_bits: u4 = @intCast((bits & 0xf) - lit_root_bits);
                    const sub_idx: usize = @intCast((bb >> lit_root_bits) & ((@as(u64, 1) << sub_bits) - 1));
                    e = tree[@as(usize, e >> 4) + sub_idx];
                    bits = @truncate(e);
                    bb >>= @as(u6, @truncate(bits));
                    avail -= bits;
                    p1 = @truncate(e >> 8);
                    dst[k] = p1;
                    if (k < 4) {
                        const nw = std.mem.readInt(u64, next_p[0..8], .little);
                        const sh: u6 = @intCast(avail);
                        bb = (bb & ((@as(u64, 1) << sh) - 1)) | (nw << sh);
                        const ba = (63 - avail) >> 3;
                        next_p += ba;
                        avail += ba << 3;
                    }
                } else {
                    bb >>= @as(u6, @truncate(bits));
                    avail -= bits;
                    p1 = @truncate(e >> 8);
                    dst[k] = p1;
                }
            }
            dst += 5;
        }
        const back_bytes = (avail + 7) >> 3;
        ip.* = next_p - back_bytes;
        consumed.* = (back_bytes << 3) - avail;
        bit_buf.* = std.mem.readInt(u64, ip.*[0..8], .little) >> @as(u6, @intCast(consumed.*));
    }
    if (rem != 0) {
        refillHot(ip, bit_buf, consumed);
        while (rem != 0) : (rem -= 1) {
            const row_off = u8p[p2_cls][p1];
            const tree = lpool + row_off;
            p2_cls = literal_context.utf8_second_last_byte_table[p1];
            p1 = decodeLitOneHotRefill(lit_root_bits, tree, ip, bit_buf, consumed);
            dst[0] = p1;
            dst += 1;
        }
    }
}

pub inline fn decodeTrivialX2Hot(
    comptime lit_root_bits: u4,
    x2: [*]const LitX2Entry,
    tree: [*]const LitEntry,
    dst_in: [*]u8,
    count: usize,
    ip: *[*]const u8,
    bit_buf: *u64,
    consumed: *usize,
) void {
    const mask: u64 = (@as(u64, 1) << lit_root_bits) - 1;
    var dst = dst_in;
    var rem = count;
    if (rem >= 10) {
        refillHot(ip, bit_buf, consumed);
        var next_p = ip.* + 7;
        var avail: usize = 56 - consumed.*;
        var bb = bit_buf.*;
        while (rem >= 10) {
            const next_word = std.mem.readInt(u64, next_p[0..8], .little);
            const shift: u6 = @intCast(avail);
            bb = (bb & ((@as(u64, 1) << shift) - 1)) | (next_word << shift);
            const bytes_added = (63 - avail) >> 3;
            next_p += bytes_added;
            avail += bytes_added << 3;
            inline for (0..5) |_| {
                const raw: u32 = @bitCast(x2[@intCast(bb & x2_mask)]);
                const bits: u8 = @truncate(raw);
                if (bits != 0) {
                    const syms: u16 = @truncate(raw >> 16);
                    const cnt: usize = (raw >> 8) & 0xff;
                    std.mem.writeInt(u16, dst[0..2], syms, .little);
                    dst += cnt;
                    rem -= cnt;
                    bb >>= @as(u6, @truncate(raw));
                    avail -= bits;
                } else {
                    @branchHint(.unlikely);
                    const nw2 = std.mem.readInt(u64, next_p[0..8], .little);
                    const sh2: u6 = @intCast(avail);
                    bb = (bb & ((@as(u64, 1) << sh2) - 1)) | (nw2 << sh2);
                    const ba2 = (63 - avail) >> 3;
                    next_p += ba2;
                    avail += ba2 << 3;
                    var e = tree[@intCast(bb & mask)];
                    var lb: u8 = @truncate(e);
                    if (lb > lit_root_bits) {
                        const sub_bits: u4 = @intCast((lb & 0xf) - lit_root_bits);
                        const sub_idx: usize = @intCast((bb >> lit_root_bits) & ((@as(u64, 1) << sub_bits) - 1));
                        e = tree[@as(usize, e >> 4) + sub_idx];
                        lb = @truncate(e);
                    }
                    bb >>= @as(u6, @truncate(lb));
                    avail -= lb;
                    dst[0] = @truncate(e >> 8);
                    dst += 1;
                    rem -= 1;
                    const nw3 = std.mem.readInt(u64, next_p[0..8], .little);
                    const sh3: u6 = @intCast(avail);
                    bb = (bb & ((@as(u64, 1) << sh3) - 1)) | (nw3 << sh3);
                    const ba3 = (63 - avail) >> 3;
                    next_p += ba3;
                    avail += ba3 << 3;
                }
            }
        }
        const back_bytes = (avail + 7) >> 3;
        ip.* = next_p - back_bytes;
        consumed.* = (back_bytes << 3) - avail;
        bit_buf.* = std.mem.readInt(u64, ip.*[0..8], .little) >> @as(u6, @intCast(consumed.*));
    }
    if (rem != 0) {
        decodeTrivialHot(lit_root_bits, tree, dst, rem, ip, bit_buf, consumed);
    }
}

inline fn decodeLitOneSafe(comptime lit_root_bits: u4, tree: [*]const LitEntry, reader: *SafeBitReader) core.Error!u8 {
    const mask: u64 = (@as(u64, 1) << lit_root_bits) - 1;
    reader.ensure(15);
    var e = tree[@intCast(reader.bit_buf & mask)];
    var bits: u8 = @intCast(e & 0xf);
    if (bits > lit_root_bits) {
        @branchHint(.unlikely);
        const sub_bits: u4 = @intCast(bits - lit_root_bits);
        const sub_idx: usize = @intCast((reader.bit_buf >> lit_root_bits) & ((@as(u64, 1) << sub_bits) - 1));
        e = tree[@as(usize, e >> 4) + sub_idx];
        bits = @intCast(e & 0xf);
    }
    if (reader.bit_count < bits) return error.TruncatedFrame;
    reader.bit_buf >>= @as(u6, @truncate(bits));
    reader.bit_count -= bits;
    return @truncate(e >> 8);
}

inline fn lookupLitPlain(comptime lit_root_bits: u4, tree: [*]const LitEntry, bits_val: u64) struct { sym: u8, bits: u8 } {
    const mask: u64 = (@as(u64, 1) << lit_root_bits) - 1;
    var e = tree[@intCast(bits_val & mask)];
    var bits: u8 = @intCast(e & 0xf);
    if (bits > lit_root_bits) {
        const sub_bits: u4 = @intCast(bits - lit_root_bits);
        const sub_idx: usize = @intCast((bits_val >> lit_root_bits) & ((@as(u64, 1) << sub_bits) - 1));
        e = tree[@as(usize, e >> 4) + sub_idx];
        bits = @intCast(e & 0xf);
    }
    return .{ .sym = @truncate(e >> 8), .bits = bits };
}

pub inline fn shouldBuildLitX2(comptime lit_root_bits: u4, tree: [*]const LitEntry) bool {
    _ = lit_root_bits;
    // First 32 entries of a reversed canonical Huffman root table (size >= 256)
    // occupy one 64-byte cache line and give the exact probability mass
    // `32 * sum_{len <= 5} 2^{-len}` of symbols that can pair in a 10-bit X2 table.
    var short_hits: usize = 0;
    for (tree[0..32]) |e| {
        if (@as(u8, @truncate(e)) <= 5) short_hits += 1;
    }
    return short_hits >= 5;
}

pub fn buildLitX2(comptime lit_root_bits: u4, tree: [*]const LitEntry, out: *[x2_size]LitX2Entry) void {
    const e0 = tree[0];
    if ((e0 & 0xf) == 0) {
        const s: u8 = @truncate(e0 >> 8);
        @memset(out, .{ .bits = 0, .count = 2, .sym0 = s, .sym1 = s });
        return;
    }
    for (0..x2_size) |pattern| {
        const first = lookupLitPlain(lit_root_bits, tree, pattern);
        if (first.bits > x2_bits) {
            out[pattern] = .{ .bits = 0, .count = 0, .sym0 = 0, .sym1 = 0 };
            continue;
        }
        if (first.bits < x2_bits) {
            const second = lookupLitPlain(lit_root_bits, tree, @as(u64, pattern) >> @as(u6, @intCast(first.bits)));
            const total = first.bits + second.bits;
            if (total <= x2_bits) {
                out[pattern] = .{
                    .bits = total,
                    .count = 2,
                    .sym0 = first.sym,
                    .sym1 = second.sym,
                };
                continue;
            }
        }
        out[pattern] = .{
            .bits = first.bits,
            .count = 1,
            .sym0 = first.sym,
            .sym1 = 0,
        };
    }
}

// ============================================================================
// Header & Context Map Parsing Helpers
// ============================================================================

pub fn readBlockTypeCount(reader: *SafeBitReader) core.Error!u16 {
    if (try reader.readBits(u1, 1) == 0) return 1;
    const selector = try reader.readBits(u3, 3);
    if (selector == 0) return 2;
    const extra = try reader.readBits(u16, selector);
    return (@as(u16, 1) << selector) + 1 + extra;
}

pub fn readContextMap(reader: *SafeBitReader, cmap: []u8, ntrees: u16) FastError!void {
    if (ntrees == 0) return error.CorruptFrame;
    if (ntrees == 1) {
        @memset(cmap, 0);
        return;
    }
    const use_rle = try reader.readBits(u1, 1);
    const max_rle: u5 = if (use_rle == 0) 0 else @as(u5, try reader.readBits(u4, 4)) + 1;
    const alpha = @as(usize, ntrees) + max_rle;
    var sym_pool: [2048]SymEntry = undefined;
    var sym_used: usize = 0;
    const root_off = try readAndBuildTable(
        SymEntry,
        sym_root_bits,
        272,
        alpha,
        reader,
        &sym_pool,
        &sym_used,
        {},
        makeSymDirect,
        makeSymLink,
    );
    const tbl: [*]const SymEntry = sym_pool[root_off..].ptr;

    var i: usize = 0;
    while (i < cmap.len) {
        const code = try decodeSymSafe(tbl, reader);
        if (code == 0) {
            cmap[i] = 0;
            i += 1;
        } else if (code <= max_rle) {
            const extra = try reader.readBits(usize, @intCast(code));
            const run = (@as(usize, 1) << @intCast(code)) + extra;
            if (run > cmap.len - i) return error.CorruptFrame;
            @memset(cmap[i..][0..run], 0);
            i += run;
        } else {
            const tid = code - max_rle;
            if (tid >= ntrees) return error.CorruptFrame;
            cmap[i] = @intCast(tid);
            i += 1;
        }
    }
    if (try reader.readBits(u1, 1) != 0) {
        var mtf: [256]u8 = undefined;
        for (&mtf, 0..) |*v, idx| v.* = @intCast(idx);
        for (cmap) |*slot| {
            const idx = slot.*;
            const val = mtf[idx];
            if (idx != 0) {
                var k: usize = idx;
                while (k > 0) : (k -= 1) mtf[k] = mtf[k - 1];
                mtf[0] = val;
            }
            slot.* = val;
        }
    }
}

const MetaBlockHeader = union(enum) {
    end,
    metadata: bool,
    uncompressed: usize,
    compressed: struct { decoded_len: usize, final: bool },
};

fn readMetaBlockHeader(reader: *SafeBitReader) core.Error!MetaBlockHeader {
    const final = try reader.readBits(u1, 1) == 1;
    if (final and try reader.readBits(u1, 1) == 1) return .end;
    const mnibbles_code = try reader.readBits(u2, 2);
    if (mnibbles_code == 0b11) return .{ .metadata = final };
    const mnibbles: usize = @as(usize, mnibbles_code) + 4;
    const len_minus_one = try reader.readBits(u32, @intCast(mnibbles * 4));
    if (mnibbles > 4 and ((len_minus_one >> @intCast((mnibbles - 1) * 4)) & 0xf) == 0) {
        return error.CorruptFrame;
    }
    const decoded_len = std.math.add(usize, len_minus_one, 1) catch return error.IntegerOverflow;
    if (final) return .{ .compressed = .{ .decoded_len = decoded_len, .final = true } };
    if (try reader.readBits(u1, 1) == 1) return .{ .uncompressed = decoded_len };
    return .{ .compressed = .{ .decoded_len = decoded_len, .final = false } };
}

fn skipMetadataMetaBlock(reader: *SafeBitReader) core.Error!void {
    if (try reader.readBits(u1, 1) != 0) return error.CorruptFrame;
    const mskipbytes = try reader.readBits(u2, 2);
    var meta_len: usize = 0;
    if (mskipbytes != 0) {
        const len_minus_one = try reader.readBits(u32, @intCast(@as(usize, mskipbytes) * 8));
        if (mskipbytes > 1 and ((len_minus_one >> @intCast((@as(usize, mskipbytes) - 1) * 8)) & 0xff) == 0) {
            return error.CorruptFrame;
        }
        meta_len = std.math.add(usize, len_minus_one, 1) catch return error.IntegerOverflow;
    }
    const byte_pos = try reader.alignZeroPadding();
    if (byte_pos > reader.input.len or reader.input.len - byte_pos < meta_len) {
        return error.TruncatedFrame;
    }
    reader.next_byte = byte_pos + meta_len;
    reader.fill();
}

// ============================================================================
// Block Switch State & Two-Tier Arena Config
// ============================================================================

pub const BlockState = struct {
    num_types: u16 = 1,
    cur_type: u16 = 0,
    prev_type: u16 = 1,
    remaining: usize = std.math.maxInt(usize),
    type_off: u32 = 0,
    len_off: u32 = 0,

    pub inline fn nextType(self: *BlockState, code: u16) core.Error!void {
        const next: u16 = if (code == 0)
            self.prev_type
        else if (code == 1)
            if (self.cur_type + 1 == self.num_types) 0 else self.cur_type + 1
        else blk: {
            const explicit = code - 2;
            if (explicit >= self.num_types) return error.InvalidHuffmanCode;
            break :blk explicit;
        };
        self.prev_type = self.cur_type;
        self.cur_type = next;
    }
};

const ArenaConfig = struct {
    max_block_types: usize,
    max_lit_trees: usize,
    max_dist_trees: usize,
    lit_pool_cap: usize,
    cmd_pool_cap: usize,
    dist_pool_cap: usize,
    sym_pool_cap: usize,
    blen_pool_cap: usize,
    cmd_root_bits: u4 = 9,
    dist_root_bits: u4 = 8,
    enable_utf8_direct: bool,
    x2_cache_slots: usize,
};

const tiny_arena_cfg = ArenaConfig{
    .max_block_types = 4,
    .max_lit_trees = 8,
    .max_dist_trees = 8,
    .lit_pool_cap = 3072,
    .cmd_pool_cap = 1024,
    .dist_pool_cap = 1024,
    .sym_pool_cap = 512,
    .blen_pool_cap = 256,
    .cmd_root_bits = 7,
    .dist_root_bits = 7,
    .enable_utf8_direct = false,
    .x2_cache_slots = 0,
};

const small_arena_cfg = ArenaConfig{
    .max_block_types = 8,
    .max_lit_trees = 16,
    .max_dist_trees = 16,
    .lit_pool_cap = 9 * 1024,
    .cmd_pool_cap = 2 * 1024,
    .dist_pool_cap = 1536,
    .sym_pool_cap = 1024,
    .blen_pool_cap = 512,
    .cmd_root_bits = 8,
    .dist_root_bits = 8,
    .enable_utf8_direct = false,
    .x2_cache_slots = 1,
};

const full_arena_cfg = ArenaConfig{
    .max_block_types = 256,
    .max_lit_trees = 256,
    .max_dist_trees = 256,
    .lit_pool_cap = 192 * 1024,
    .cmd_pool_cap = 48 * 1024,
    .dist_pool_cap = 28 * 1024,
    .sym_pool_cap = 4096,
    .blen_pool_cap = 1536,
    .cmd_root_bits = 9,
    .dist_root_bits = 8,
    .enable_utf8_direct = true,
    .x2_cache_slots = 8,
};

const wide_arena_cfg = ArenaConfig{
    .max_block_types = 256,
    .max_lit_trees = 256,
    .max_dist_trees = 256,
    .lit_pool_cap = 276 * 1024,
    .cmd_pool_cap = 144 * 1024,
    .dist_pool_cap = 80 * 1024,
    .sym_pool_cap = 4096,
    .blen_pool_cap = 1536,
    .cmd_root_bits = 7,
    .dist_root_bits = 7,
    .enable_utf8_direct = true,
    .x2_cache_slots = 8,
};

pub const LitDispatchMode = enum(u3) {
    single_sym,
    trivial_x2,
    trivial,
    utf8_direct,
    lsb6,
    msb6,
    utf8_ptr,
    signed_ptr,
};

// ============================================================================
// Cohesive Meta-Block Context & Decoder
// ============================================================================

noinline fn appendOutOfWindow(
    output: []u8,
    op: *usize,
    meta_block_end: usize,
    distance: usize,
    copy_len: usize,
    max_hist: usize,
    update_ring: bool,
    dist_rb: *[4]usize,
    rb_idx: *usize,
    dictionary: ?*const shared_dictionary.Dictionary,
    dict_total_size: usize,
    single_raw_dict: ?[]const u8,
) core.Error!void {
    if (distance == 0) return error.InvalidMatch;
    const excess = distance - max_hist;
    if (excess <= dict_total_size) {
        if (copy_len > meta_block_end - op.*) return error.CorruptFrame;
        const address = dict_total_size - excess;
        if (single_raw_dict) |raw| {
            if (address > raw.len or raw.len - address < copy_len) return error.InvalidMatch;
            match_copy.copyBytesFast(output[op.*..][0..copy_len], raw[address..][0..copy_len]);
        } else {
            dictionary.?.copyInto(address, output[op.*..][0..copy_len]) catch |err| switch (err) {
                error.IntegerOverflow => return error.IntegerOverflow,
                error.CompoundDictionaryOutOfBounds => return error.InvalidMatch,
                else => return error.CorruptFrame,
            };
        }
        op.* += copy_len;
        if (update_ring) {
            rb_idx.* +%= 1;
            dist_rb[rb_idx.* & 3] = distance;
        }
        return;
    }
    const static_addr = excess - dict_total_size - 1;
    const n = static_dictionary.transformDirect(static_addr, copy_len, output[op.*..meta_block_end]) catch |err| switch (err) {
        error.InvalidMatch => return error.UnsupportedBrotliFeature,
        error.CorruptFrame => return error.CorruptFrame,
    };
    if (n == 0 and distance <= 120) return error.CorruptFrame;
    op.* += n;
}

fn MetaBlock(comptime cfg: ArenaConfig, comptime lit_root_bits: u4) type {
    return struct {
        const Self = @This();
        const c_root_bits: u4 = cfg.cmd_root_bits;
        const c_root_mask: usize = (@as(usize, 1) << c_root_bits) - 1;
        const d_root_bits: u4 = cfg.dist_root_bits;
        const d_root_mask: usize = (@as(usize, 1) << d_root_bits) - 1;

        sym_pool: [cfg.sym_pool_cap]SymEntry = undefined,
        blen_pool: [cfg.blen_pool_cap]BlenEntry = undefined,
        lit_pool: [cfg.lit_pool_cap]LitEntry = undefined,
        cmd_pool: [cfg.cmd_pool_cap]CmdEntry = undefined,
        dist_pool: [cfg.dist_pool_cap]DistEntry = undefined,

        lit_offs: [cfg.max_lit_trees]u32 = undefined,
        cmd_offs: [cfg.max_block_types]u32 = undefined,
        dist_offs: [cfg.max_dist_trees]u32 = undefined,
        lit_modes: [cfg.max_block_types]u2 = undefined,
        lit_cmap: [cfg.max_block_types * 64]u8 = undefined,
        dist_cmap: [cfg.max_block_types * 4]u8 = undefined,

        lit_block: BlockState = .{},
        cmd_block: BlockState = .{},
        dist_block: BlockState = .{},

        npostfix: u2 = 0,
        meta_block_len: usize = 0,
        meta_block_end: usize = 0,
        window_max_hist: usize = 0,
        dictionary: ?*const shared_dictionary.Dictionary = null,
        dict_total_size: usize = 0,
        single_raw_dict: ?[]const u8 = null,

        active_cmd: [*]const CmdEntry = undefined,
        active_dist_ptrs: [4][*]const DistEntry = undefined,
        active_lit_mode: LitDispatchMode = .trivial,
        active_lit_single: u8 = 0,
        active_lit_tree: [*]const LitEntry = undefined,
        active_lit_ptrs: [64][*]const LitEntry = undefined,
        active_x2: [*]const LitX2Entry = undefined,

        utf8_direct: if (cfg.enable_utf8_direct) [4][256]u32 else void = undefined,
        x2_tables: [cfg.x2_cache_slots][x2_size]LitX2Entry = undefined,
        x2_tags: [cfg.x2_cache_slots]u16 = @splat(0xffff),
        x2_next_slot: usize = 0,

        fn initHeader(
            self: *Self,
            comptime HooksType: type,
            reader: *SafeBitReader,
            meta_block_len: usize,
            meta_block_end: usize,
            window_max_hist: usize,
            dictionary: ?*const shared_dictionary.Dictionary,
            dict_total_size: usize,
            single_raw_dict: ?[]const u8,
        ) FastError!void {
            self.meta_block_len = meta_block_len;
            self.meta_block_end = meta_block_end;
            self.window_max_hist = window_max_hist;
            self.dictionary = dictionary;
            self.dict_total_size = dict_total_size;
            self.single_raw_dict = single_raw_dict;
            self.lit_block = .{};
            self.cmd_block = .{};
            self.dist_block = .{};
            self.x2_tags = @splat(0xffff);
            self.x2_next_slot = 0;

            var sym_used: usize = 0;
            var blen_used: usize = 0;
            inline for (.{ &self.lit_block, &self.cmd_block, &self.dist_block }) |blk_state| {
                const ntypes = try readBlockTypeCount(reader);
                if (ntypes > cfg.max_block_types) return error.NeedFallback;
                blk_state.num_types = ntypes;
                if (ntypes > 1) {
                    blk_state.type_off = try readAndBuildTable(
                        SymEntry,
                        sym_root_bits,
                        258,
                        @as(usize, ntypes) + 2,
                        reader,
                        &self.sym_pool,
                        &sym_used,
                        {},
                        makeSymDirect,
                        makeSymLink,
                    );
                    blk_state.len_off = try readAndBuildTable(
                        BlenEntry,
                        blen_root_bits,
                        26,
                        26,
                        reader,
                        &self.blen_pool,
                        &blen_used,
                        {},
                        makeBlenDirect,
                        makeBlenLink,
                    );
                    blk_state.remaining = try decodeBlenSafe(self.blen_pool[blk_state.len_off..].ptr, reader);
                }
            }

            const npostfix = try reader.readBits(u2, 2);
            const ndirect: u16 = @as(u16, try reader.readBits(u4, 4)) << npostfix;
            const dist_alpha: usize = 16 + @as(usize, ndirect) + (@as(usize, 48) << npostfix);
            const dist_ctx = DistCtx{ .npostfix = npostfix, .ndirect = ndirect };
            self.npostfix = npostfix;

            for (0..self.lit_block.num_types) |i| {
                self.lit_modes[i] = try reader.readBits(u2, 2);
            }

            const ntrees_l = try readBlockTypeCount(reader);
            if (ntrees_l > cfg.max_lit_trees) return error.NeedFallback;
            try readContextMap(reader, self.lit_cmap[0 .. @as(usize, self.lit_block.num_types) * 64], ntrees_l);

            const ntrees_d = try readBlockTypeCount(reader);
            if (ntrees_d > cfg.max_dist_trees) return error.NeedFallback;
            try readContextMap(reader, self.dist_cmap[0 .. @as(usize, self.dist_block.num_types) * 4], ntrees_d);

            var lit_used: usize = 0;
            for (0..ntrees_l) |t| {
                self.lit_offs[t] = try readAndBuildTable(
                    LitEntry,
                    lit_root_bits,
                    256,
                    256,
                    reader,
                    &self.lit_pool,
                    &lit_used,
                    {},
                    makeLitDirect,
                    makeLitLink,
                );
            }

            var cmd_used: usize = 0;
            for (0..self.cmd_block.num_types) |t| {
                self.cmd_offs[t] = try readAndBuildTable(
                    CmdEntry,
                    c_root_bits,
                    704,
                    704,
                    reader,
                    &self.cmd_pool,
                    &cmd_used,
                    {},
                    makeCmdDirect,
                    makeCmdLink,
                );
            }

            var dist_used: usize = 0;
            for (0..ntrees_d) |t| {
                self.dist_offs[t] = try readAndBuildTable(
                    DistEntry,
                    d_root_bits,
                    520,
                    dist_alpha,
                    reader,
                    &self.dist_pool,
                    &dist_used,
                    dist_ctx,
                    makeDistDirect,
                    makeDistLink,
                );
            }

            if (comptime builtin.is_test) {
                var all_ctx_indep = true;
                for (0..self.lit_block.num_types) |bt| {
                    const row = self.lit_cmap[bt * 64 ..][0..64];
                    const first = row[0];
                    for (row[1..]) |tid| {
                        if (tid != first) {
                            all_ctx_indep = false;
                            break;
                        }
                    }
                    if (!all_ctx_indep) break;
                }
                HooksType.onMetaBlock(
                    meta_block_len,
                    self.lit_block.num_types,
                    ntrees_l,
                    self.cmd_block.num_types,
                    self.dist_block.num_types,
                    ntrees_d,
                    all_ctx_indep,
                );
            }

            self.active_cmd = self.cmd_pool[self.cmd_offs[0]..].ptr;
            self.refreshDistPtrs(0);
            if (comptime cfg.x2_cache_slots > 0) self.active_x2 = &self.x2_tables[0];
            self.applyLitBlock(0);
        }

        inline fn refreshDistPtrs(self: *Self, bt: u16) void {
            const drow = self.dist_cmap[@as(usize, bt) * 4 ..][0..4];
            inline for (0..4) |c| {
                self.active_dist_ptrs[c] = self.dist_pool[self.dist_offs[drow[c]]..].ptr;
            }
        }

        fn applyLitBlock(self: *Self, bt: u16) void {
            const row = self.lit_cmap[@as(usize, bt) * 64 ..][0..64];
            const first = row[0];
            var trivial = true;
            for (row[1..]) |tid| {
                if (tid != first) {
                    trivial = false;
                    break;
                }
            }
            if (trivial) {
                const ptr: [*]const LitEntry = self.lit_pool[self.lit_offs[first]..].ptr;
                self.active_lit_tree = ptr;
                const e0 = ptr[0];
                if ((e0 & 0xf) == 0) {
                    self.active_lit_single = @truncate(e0 >> 8);
                    self.active_lit_mode = .single_sym;
                    return;
                }
                if (comptime cfg.x2_cache_slots > 0) {
                    if (self.meta_block_len >= 8192 and self.lit_block.remaining >= 256) {
                        for (0..cfg.x2_cache_slots) |s| {
                            if (self.x2_tags[s] == first) {
                                self.active_x2 = &self.x2_tables[s];
                                self.active_lit_mode = .trivial_x2;
                                return;
                            }
                        }
                        if (self.lit_block.remaining >= 1024 and shouldBuildLitX2(lit_root_bits, ptr)) {
                            const slot = self.x2_next_slot;
                            self.x2_next_slot = (slot + 1) % cfg.x2_cache_slots;
                            buildLitX2(lit_root_bits, ptr, &self.x2_tables[slot]);
                            self.x2_tags[slot] = first;
                            self.active_x2 = &self.x2_tables[slot];
                            self.active_lit_mode = .trivial_x2;
                            return;
                        }
                    }
                }
                self.active_lit_mode = .trivial;
                return;
            }
            const m = self.lit_modes[bt];
            if (comptime cfg.enable_utf8_direct) {
                if (m == literal_context.mode_utf8 and self.lit_block.remaining >= 256) {
                    var c_offs: [64]u32 = undefined;
                    for (0..64) |c| c_offs[c] = self.lit_offs[row[c]];
                    for (0..4) |p2c| {
                        for (0..256) |p1v| {
                            const ctx = literal_context.utf8_last_byte_table[p1v] | p2c;
                            self.utf8_direct[p2c][p1v] = c_offs[ctx];
                        }
                    }
                    self.active_lit_mode = .utf8_direct;
                    return;
                }
            }
            for (0..64) |c| {
                self.active_lit_ptrs[c] = self.lit_pool[self.lit_offs[row[c]]..].ptr;
            }
            self.active_lit_mode = switch (m) {
                literal_context.mode_lsb6 => .lsb6,
                literal_context.mode_msb6 => .msb6,
                literal_context.mode_utf8 => .utf8_ptr,
                literal_context.mode_signed => .signed_ptr,
            };
        }

        noinline fn finishLiteralsAndRestSafe(
            self: *Self,
            reader: *SafeBitReader,
            output: []u8,
            written: *usize,
            op_in: usize,
            ins_rem: usize,
            dist_mode: u8,
            copy_len: usize,
            dist_rb: *[4]usize,
            rb_idx: *usize,
        ) core.Error!void {
            var op = op_in;
            if (ins_rem != 0) {
                try self.decodeLiteralsSafe(reader, output, &op, ins_rem);
                if (op == self.meta_block_end) {
                    written.* = op;
                    return;
                }
            }
            try self.decodeCopySafe(reader, output, &op, dist_mode, copy_len, dist_rb, rb_idx);
            written.* = op;
            return self.finishCommandsSafe(reader, output, written, dist_rb, rb_idx);
        }

        fn decodeLiteralsSafe(
            self: *Self,
            reader: *SafeBitReader,
            output: []u8,
            op: *usize,
            ins_len: usize,
        ) core.Error!void {
            var rem = ins_len;
            while (rem != 0) : (rem -= 1) {
                if (self.lit_block.remaining == 0) {
                    const code = try decodeSymSafe(self.sym_pool[self.lit_block.type_off..].ptr, reader);
                    try self.lit_block.nextType(code);
                    self.lit_block.remaining = try decodeBlenSafe(self.blen_pool[self.lit_block.len_off..].ptr, reader);
                    self.applyLitBlock(self.lit_block.cur_type);
                }
                self.lit_block.remaining -= 1;
                const pos = op.*;
                const byte: u8 = switch (self.active_lit_mode) {
                    .single_sym => self.active_lit_single,
                    .trivial, .trivial_x2 => try decodeLitOneSafe(lit_root_bits, self.active_lit_tree, reader),
                    else => blk: {
                        const p1: u8 = if (pos > 0) output[pos - 1] else 0;
                        const p2: u8 = if (pos > 1) output[pos - 2] else 0;
                        const ctx = literal_context.valueClustered(self.lit_modes[self.lit_block.cur_type], p1, p2);
                        const tid = self.lit_cmap[@as(usize, self.lit_block.cur_type) * 64 + ctx];
                        break :blk try decodeLitOneSafe(lit_root_bits, self.lit_pool[self.lit_offs[tid]..].ptr, reader);
                    },
                };
                output[pos] = byte;
                op.* = pos + 1;
            }
        }

        fn decodeCopySafe(
            self: *Self,
            reader: *SafeBitReader,
            output: []u8,
            op: *usize,
            dist_mode: u8,
            copy_len: usize,
            dist_rb: *[4]usize,
            rb_idx: *usize,
        ) core.Error!void {
            var distance: usize = undefined;
            var update_ring = false;
            if (dist_mode == 0) {
                distance = dist_rb[rb_idx.* & 3];
            } else {
                if (self.dist_block.remaining == 0) {
                    const code = try decodeSymSafe(self.sym_pool[self.dist_block.type_off..].ptr, reader);
                    try self.dist_block.nextType(code);
                    self.dist_block.remaining = try decodeBlenSafe(self.blen_pool[self.dist_block.len_off..].ptr, reader);
                    self.refreshDistPtrs(self.dist_block.cur_type);
                }
                self.dist_block.remaining -= 1;
                reader.ensure(15);
                const dtree = self.active_dist_ptrs[dist_mode - 1];
                var de = dtree[@intCast(reader.bit_buf & d_root_mask)];
                if (de.bits > d_root_bits) {
                    const sub_bits: u4 = @intCast(de.bits - d_root_bits);
                    const sub_idx: usize = @intCast((reader.bit_buf >> d_root_bits) & ((@as(u64, 1) << sub_bits) - 1));
                    de = dtree[@as(usize, de.base) + sub_idx];
                }
                if (reader.bit_count < de.bits) return error.TruncatedFrame;
                reader.bit_buf >>= @as(u6, @truncate(de.bits));
                reader.bit_count -= de.bits;
                if (de.extra_bits < 0x80) {
                    const extra = try reader.readBits(usize, @intCast(de.extra_bits));
                    distance = @as(usize, de.base) + (extra << self.npostfix);
                    update_ring = true;
                } else {
                    const base_d = dist_rb[(rb_idx.* -% de.slot) & 3];
                    if (de.delta < 0) {
                        const mag: usize = @intCast(-@as(i16, de.delta));
                        if (base_d <= mag) return error.InvalidMatch;
                        distance = base_d - mag;
                    } else {
                        distance = base_d + @as(usize, @intCast(de.delta));
                    }
                    update_ring = (de.extra_bits != 0x80);
                }
            }
            const max_hist = @min(op.*, self.window_max_hist);
            if (distance <= max_hist) {
                if (distance == 0) return error.InvalidMatch;
                if (copy_len > self.meta_block_end - op.*) return error.CorruptFrame;
                if (update_ring) {
                    rb_idx.* +%= 1;
                    dist_rb[rb_idx.* & 3] = distance;
                }
                match_copy.appendFast(output, op, distance, copy_len, self.meta_block_end);
            } else {
                try appendOutOfWindow(
                    output,
                    op,
                    self.meta_block_end,
                    distance,
                    copy_len,
                    max_hist,
                    update_ring,
                    dist_rb,
                    rb_idx,
                    self.dictionary,
                    self.dict_total_size,
                    self.single_raw_dict,
                );
            }
        }

        noinline fn finishCommandsSafe(
            self: *Self,
            reader: *SafeBitReader,
            output: []u8,
            written: *usize,
            dist_rb: *[4]usize,
            rb_idx: *usize,
        ) core.Error!void {
            var op = written.*;
            while (op < self.meta_block_end) {
                if (self.cmd_block.remaining == 0) {
                    const code = try decodeSymSafe(self.sym_pool[self.cmd_block.type_off..].ptr, reader);
                    try self.cmd_block.nextType(code);
                    self.cmd_block.remaining = try decodeBlenSafe(self.blen_pool[self.cmd_block.len_off..].ptr, reader);
                    self.active_cmd = self.cmd_pool[self.cmd_offs[self.cmd_block.cur_type]..].ptr;
                }
                self.cmd_block.remaining -= 1;

                reader.ensure(15);
                var ce = self.active_cmd[@intCast(reader.bit_buf & c_root_mask)];
                if (ce.bits > c_root_bits) {
                    const sub_bits: u4 = @intCast(ce.bits - c_root_bits);
                    const sub_idx: usize = @intCast((reader.bit_buf >> c_root_bits) & ((@as(u64, 1) << sub_bits) - 1));
                    ce = self.active_cmd[@as(usize, ce.ins_base) + sub_idx];
                }
                if (reader.bit_count < ce.bits) return error.TruncatedFrame;
                reader.bit_buf >>= @as(u6, @truncate(ce.bits));
                reader.bit_count -= ce.bits;

                const ins_extra = try reader.readBits(usize, @intCast(ce.ins_extra));
                const copy_extra = try reader.readBits(usize, @intCast(ce.copy_extra));
                const insert_len = @as(usize, ce.ins_base) + ins_extra;
                const copy_len = @as(usize, ce.copy_base) + copy_extra;

                if (insert_len != 0) {
                    if (insert_len > self.meta_block_end - op) {
                        written.* = op;
                        return error.CorruptFrame;
                    }
                    try self.decodeLiteralsSafe(reader, output, &op, insert_len);
                    if (op == self.meta_block_end) {
                        written.* = op;
                        return;
                    }
                }
                try self.decodeCopySafe(reader, output, &op, ce.dist_mode, copy_len, dist_rb, rb_idx);
            }
            written.* = op;
        }

        fn decodeHot(
            self: *Self,
            reader: *SafeBitReader,
            output: []u8,
            written: *usize,
            dist_rb: *[4]usize,
            rb_idx: *usize,
        ) core.Error!void {
            var op = written.*;
            const meta_block_end = self.meta_block_end;
            const window_max_hist = self.window_max_hist;
            const npostfix = self.npostfix;

            const has_guard = reader.input.len >= safe_tail_guard;
            if (has_guard and (reader.bitPosition() >> 3) < (reader.input.len - safe_tail_guard)) {
                const ip_guard = reader.input.ptr + (reader.input.len - safe_tail_guard);
                var ip: [*]const u8 = undefined;
                var bit_buf: u64 = undefined;
                var consumed: usize = undefined;
                reader.exportHot(&ip, &bit_buf, &consumed);

                hot_cmd: while (op < meta_block_end and @intFromPtr(ip) < @intFromPtr(ip_guard)) {
                    if (self.cmd_block.remaining == 0) {
                        @branchHint(.unlikely);
                        const code = decodeSymHot(self.sym_pool[self.cmd_block.type_off..].ptr, &ip, &bit_buf, &consumed);
                        try self.cmd_block.nextType(code);
                        self.cmd_block.remaining = decodeBlenHot(self.blen_pool[self.cmd_block.len_off..].ptr, &ip, &bit_buf, &consumed);
                        self.active_cmd = self.cmd_pool[self.cmd_offs[self.cmd_block.cur_type]..].ptr;
                        if (@intFromPtr(ip) >= @intFromPtr(ip_guard)) break :hot_cmd;
                    }
                    self.cmd_block.remaining -= 1;

                    refillHot(&ip, &bit_buf, &consumed);
                    const cmd_tbl = self.active_cmd;
                    var ce = cmd_tbl[@intCast(bit_buf & c_root_mask)];
                    if (ce.bits > c_root_bits) {
                        @branchHint(.unlikely);
                        const sub_bits: u4 = @intCast(ce.bits - c_root_bits);
                        const sub_idx: usize = @intCast((bit_buf >> c_root_bits) & ((@as(u64, 1) << sub_bits) - 1));
                        ce = cmd_tbl[@as(usize, ce.ins_base) + sub_idx];
                    }
                    bit_buf >>= @as(u6, @truncate(ce.bits));
                    consumed += ce.bits;

                    const ins_eb: u6 = @intCast(ce.ins_extra);
                    const copy_eb: u6 = @intCast(ce.copy_extra);
                    const ins_extra: usize = @intCast(bit_buf & ((@as(u64, 1) << ins_eb) - 1));
                    bit_buf >>= ins_eb;
                    consumed += ins_eb;
                    if (consumed >= 32) {
                        @branchHint(.unlikely);
                        refillHot(&ip, &bit_buf, &consumed);
                    }
                    const copy_extra: usize = @intCast(bit_buf & ((@as(u64, 1) << copy_eb) - 1));
                    bit_buf >>= copy_eb;
                    consumed += copy_eb;

                    const insert_len = @as(usize, ce.ins_base) + ins_extra;
                    const copy_len = @as(usize, ce.copy_base) + copy_extra;

                    if (insert_len != 0) {
                        if (insert_len > meta_block_end - op) {
                            reader.importHot(ip, consumed);
                            written.* = op;
                            return error.CorruptFrame;
                        }
                        var ins_rem = insert_len;
                        while (ins_rem != 0) {
                            if (self.lit_block.remaining == 0) {
                                @branchHint(.unlikely);
                                if (@intFromPtr(ip) >= @intFromPtr(ip_guard)) {
                                    reader.importHot(ip, consumed);
                                    return self.finishLiteralsAndRestSafe(reader, output, written, op, ins_rem, ce.dist_mode, copy_len, dist_rb, rb_idx);
                                }
                                const code = decodeSymHot(self.sym_pool[self.lit_block.type_off..].ptr, &ip, &bit_buf, &consumed);
                                try self.lit_block.nextType(code);
                                self.lit_block.remaining = decodeBlenHot(self.blen_pool[self.lit_block.len_off..].ptr, &ip, &bit_buf, &consumed);
                                self.applyLitBlock(self.lit_block.cur_type);
                            }
                            const chunk = @min(ins_rem, self.lit_block.remaining);
                            if (self.active_lit_mode == .single_sym) {
                                match_copy.fillByte(output[op..][0..chunk], self.active_lit_single);
                                op += chunk;
                                self.lit_block.remaining -= chunk;
                                ins_rem -= chunk;
                                continue;
                            }
                            if (@intFromPtr(ip) >= @intFromPtr(ip_guard)) {
                                reader.importHot(ip, consumed);
                                return self.finishLiteralsAndRestSafe(reader, output, written, op, ins_rem, ce.dist_mode, copy_len, dist_rb, rb_idx);
                            }
                            const avail_bytes = @intFromPtr(ip_guard) - @intFromPtr(ip);
                            const safe_lits = @min(chunk, avail_bytes >> 1);
                            if (safe_lits == 0) {
                                reader.importHot(ip, consumed);
                                return self.finishLiteralsAndRestSafe(reader, output, written, op, ins_rem, ce.dist_mode, copy_len, dist_rb, rb_idx);
                            }

                            var dst = output.ptr + op;
                            switch (self.active_lit_mode) {
                                .single_sym => unreachable,
                                .trivial_x2 => {
                                    if (comptime cfg.x2_cache_slots > 0) {
                                        decodeTrivialX2Hot(lit_root_bits, self.active_x2, self.active_lit_tree, dst, safe_lits, &ip, &bit_buf, &consumed);
                                    } else unreachable;
                                },
                                .trivial => {
                                    decodeTrivialHot(lit_root_bits, self.active_lit_tree, dst, safe_lits, &ip, &bit_buf, &consumed);
                                },
                                .utf8_direct => {
                                    if (comptime cfg.enable_utf8_direct) {
                                        const p1: u8 = if (op > 0) output[op - 1] else 0;
                                        const p2: u8 = if (op > 1) output[op - 2] else 0;
                                        decodeUtf8DirectHot(lit_root_bits, self.lit_pool[0..].ptr, &self.utf8_direct, dst, safe_lits, p1, p2, &ip, &bit_buf, &consumed);
                                    } else unreachable;
                                },
                                .lsb6 => {
                                    var p1: u8 = if (op > 0) output[op - 1] else 0;
                                    var rem = safe_lits;
                                    while (rem >= 3) : (rem -= 3) {
                                        refillHot(&ip, &bit_buf, &consumed);
                                        inline for (0..3) |k| {
                                            p1 = decodeLitOneHot(lit_root_bits, self.active_lit_ptrs[p1 & 0x3f], &bit_buf, &consumed);
                                            dst[k] = p1;
                                        }
                                        dst += 3;
                                    }
                                    if (rem != 0) {
                                        refillHot(&ip, &bit_buf, &consumed);
                                        while (rem != 0) : (rem -= 1) {
                                            p1 = decodeLitOneHot(lit_root_bits, self.active_lit_ptrs[p1 & 0x3f], &bit_buf, &consumed);
                                            dst[0] = p1;
                                            dst += 1;
                                        }
                                    }
                                },
                                .msb6 => {
                                    var p1: u8 = if (op > 0) output[op - 1] else 0;
                                    var rem = safe_lits;
                                    while (rem >= 3) : (rem -= 3) {
                                        refillHot(&ip, &bit_buf, &consumed);
                                        inline for (0..3) |k| {
                                            p1 = decodeLitOneHot(lit_root_bits, self.active_lit_ptrs[p1 >> 2], &bit_buf, &consumed);
                                            dst[k] = p1;
                                        }
                                        dst += 3;
                                    }
                                    if (rem != 0) {
                                        refillHot(&ip, &bit_buf, &consumed);
                                        while (rem != 0) : (rem -= 1) {
                                            p1 = decodeLitOneHot(lit_root_bits, self.active_lit_ptrs[p1 >> 2], &bit_buf, &consumed);
                                            dst[0] = p1;
                                            dst += 1;
                                        }
                                    }
                                },
                                .utf8_ptr => {
                                    var p1: u8 = if (op > 0) output[op - 1] else 0;
                                    const p2: u8 = if (op > 1) output[op - 2] else 0;
                                    var p2_cls: usize = literal_context.utf8_second_last_byte_table[p2];
                                    var rem = safe_lits;
                                    while (rem >= 3) : (rem -= 3) {
                                        refillHot(&ip, &bit_buf, &consumed);
                                        inline for (0..3) |k| {
                                            const ctx = literal_context.utf8_last_byte_table[p1] | p2_cls;
                                            p2_cls = literal_context.utf8_second_last_byte_table[p1];
                                            p1 = decodeLitOneHot(lit_root_bits, self.active_lit_ptrs[ctx], &bit_buf, &consumed);
                                            dst[k] = p1;
                                        }
                                        dst += 3;
                                    }
                                    if (rem != 0) {
                                        refillHot(&ip, &bit_buf, &consumed);
                                        while (rem != 0) : (rem -= 1) {
                                            const ctx = literal_context.utf8_last_byte_table[p1] | p2_cls;
                                            p2_cls = literal_context.utf8_second_last_byte_table[p1];
                                            p1 = decodeLitOneHot(lit_root_bits, self.active_lit_ptrs[ctx], &bit_buf, &consumed);
                                            dst[0] = p1;
                                            dst += 1;
                                        }
                                    }
                                },
                                .signed_ptr => {
                                    var p1: u8 = if (op > 0) output[op - 1] else 0;
                                    const p2: u8 = if (op > 1) output[op - 2] else 0;
                                    var p2_bkt: usize = literal_context.signed_bucket_table[p2];
                                    var rem = safe_lits;
                                    while (rem >= 3) : (rem -= 3) {
                                        refillHot(&ip, &bit_buf, &consumed);
                                        inline for (0..3) |k| {
                                            const b1 = literal_context.signed_bucket_table[p1];
                                            const ctx = (@as(usize, b1) << 3) | p2_bkt;
                                            p2_bkt = b1;
                                            p1 = decodeLitOneHot(lit_root_bits, self.active_lit_ptrs[ctx], &bit_buf, &consumed);
                                            dst[k] = p1;
                                        }
                                        dst += 3;
                                    }
                                    if (rem != 0) {
                                        refillHot(&ip, &bit_buf, &consumed);
                                        while (rem != 0) : (rem -= 1) {
                                            const b1 = literal_context.signed_bucket_table[p1];
                                            const ctx = (@as(usize, b1) << 3) | p2_bkt;
                                            p2_bkt = b1;
                                            p1 = decodeLitOneHot(lit_root_bits, self.active_lit_ptrs[ctx], &bit_buf, &consumed);
                                            dst[0] = p1;
                                            dst += 1;
                                        }
                                    }
                                },
                            }
                            op += safe_lits;
                            self.lit_block.remaining -= safe_lits;
                            ins_rem -= safe_lits;
                        }
                        if (op == meta_block_end) {
                            reader.importHot(ip, consumed);
                            written.* = op;
                            return;
                        }
                    }

                    var distance: usize = undefined;
                    var update_ring = false;
                    if (ce.dist_mode == 0) {
                        distance = dist_rb[rb_idx.* & 3];
                    } else {
                        if (self.dist_block.remaining == 0) {
                            @branchHint(.unlikely);
                            if (@intFromPtr(ip) >= @intFromPtr(ip_guard)) {
                                reader.importHot(ip, consumed);
                                return self.finishLiteralsAndRestSafe(reader, output, written, op, 0, ce.dist_mode, copy_len, dist_rb, rb_idx);
                            }
                            const code = decodeSymHot(self.sym_pool[self.dist_block.type_off..].ptr, &ip, &bit_buf, &consumed);
                            try self.dist_block.nextType(code);
                            self.dist_block.remaining = decodeBlenHot(self.blen_pool[self.dist_block.len_off..].ptr, &ip, &bit_buf, &consumed);
                            self.refreshDistPtrs(self.dist_block.cur_type);
                        }
                        if (@intFromPtr(ip) >= @intFromPtr(ip_guard)) {
                            reader.importHot(ip, consumed);
                            return self.finishLiteralsAndRestSafe(reader, output, written, op, 0, ce.dist_mode, copy_len, dist_rb, rb_idx);
                        }
                        self.dist_block.remaining -= 1;
                        refillHot(&ip, &bit_buf, &consumed);
                        const dtree = self.active_dist_ptrs[ce.dist_mode - 1];
                        var de = dtree[@intCast(bit_buf & d_root_mask)];
                        if (de.bits > d_root_bits) {
                            @branchHint(.unlikely);
                            const sub_bits: u4 = @intCast(de.bits - d_root_bits);
                            const sub_idx: usize = @intCast((bit_buf >> d_root_bits) & ((@as(u64, 1) << sub_bits) - 1));
                            de = dtree[@as(usize, de.base) + sub_idx];
                        }
                        bit_buf >>= @as(u6, @truncate(de.bits));
                        consumed += de.bits;
                        if (de.extra_bits < 0x80) {
                            const eb: u6 = @intCast(de.extra_bits);
                            const extra: usize = @intCast(bit_buf & ((@as(u64, 1) << eb) - 1));
                            bit_buf >>= eb;
                            consumed += eb;
                            distance = @as(usize, de.base) + (extra << npostfix);
                            update_ring = true;
                        } else {
                            const base_d = dist_rb[(rb_idx.* -% de.slot) & 3];
                            if (de.delta < 0) {
                                const mag: usize = @intCast(-@as(i16, de.delta));
                                if (base_d <= mag) {
                                    reader.importHot(ip, consumed);
                                    written.* = op;
                                    return error.InvalidMatch;
                                }
                                distance = base_d - mag;
                            } else {
                                distance = base_d + @as(usize, @intCast(de.delta));
                            }
                            update_ring = (de.extra_bits != 0x80);
                        }
                    }

                    const max_hist = @min(op, window_max_hist);
                    if (distance <= max_hist) {
                        if (distance == 0) {
                            reader.importHot(ip, consumed);
                            written.* = op;
                            return error.InvalidMatch;
                        }
                        if (copy_len > meta_block_end - op) {
                            reader.importHot(ip, consumed);
                            written.* = op;
                            return error.CorruptFrame;
                        }
                        if (update_ring) {
                            rb_idx.* +%= 1;
                            dist_rb[rb_idx.* & 3] = distance;
                        }
                        match_copy.appendFast(output, &op, distance, copy_len, meta_block_end);
                    } else {
                        @branchHint(.unlikely);
                        try appendOutOfWindow(
                            output,
                            &op,
                            meta_block_end,
                            distance,
                            copy_len,
                            max_hist,
                            update_ring,
                            dist_rb,
                            rb_idx,
                            self.dictionary,
                            self.dict_total_size,
                            self.single_raw_dict,
                        );
                    }
                }
                reader.importHot(ip, consumed);
            }

            written.* = op;
            if (op == meta_block_end) return;
            return self.finishCommandsSafe(reader, output, written, dist_rb, rb_idx);
        }
    };
}

fn runMetaBlock(
    comptime cfg: ArenaConfig,
    comptime lit_root_bits: u4,
    comptime HooksType: type,
    reader: *SafeBitReader,
    output: []u8,
    written: *usize,
    meta_block_len: usize,
    window_max_hist: usize,
    dist_rb: *[4]usize,
    rb_idx: *usize,
    dictionary: ?*const shared_dictionary.Dictionary,
    dict_total_size: usize,
    single_raw_dict: ?[]const u8,
) FastError!void {
    const meta_block_end = std.math.add(usize, written.*, meta_block_len) catch return error.IntegerOverflow;
    if (meta_block_end > output.len) return error.OutputTooSmall;
    var mb: MetaBlock(cfg, lit_root_bits) = undefined;
    try mb.initHeader(
        HooksType,
        reader,
        meta_block_len,
        meta_block_end,
        window_max_hist,
        dictionary,
        dict_total_size,
        single_raw_dict,
    );
    return mb.decodeHot(reader, output, written, dist_rb, rb_idx);
}

noinline fn decodeMetaBlockTiny(
    comptime HooksType: type,
    reader: *SafeBitReader,
    output: []u8,
    written: *usize,
    meta_block_len: usize,
    window_max_hist: usize,
    dist_rb: *[4]usize,
    rb_idx: *usize,
    dictionary: ?*const shared_dictionary.Dictionary,
    dict_total_size: usize,
    single_raw_dict: ?[]const u8,
) FastError!void {
    return runMetaBlock(tiny_arena_cfg, 8, HooksType, reader, output, written, meta_block_len, window_max_hist, dist_rb, rb_idx, dictionary, dict_total_size, single_raw_dict);
}

noinline fn decodeMetaBlockSmall(
    comptime HooksType: type,
    reader: *SafeBitReader,
    output: []u8,
    written: *usize,
    meta_block_len: usize,
    window_max_hist: usize,
    dist_rb: *[4]usize,
    rb_idx: *usize,
    dictionary: ?*const shared_dictionary.Dictionary,
    dict_total_size: usize,
    single_raw_dict: ?[]const u8,
) FastError!void {
    return runMetaBlock(small_arena_cfg, 8, HooksType, reader, output, written, meta_block_len, window_max_hist, dist_rb, rb_idx, dictionary, dict_total_size, single_raw_dict);
}

noinline fn decodeMetaBlockFull9(
    comptime HooksType: type,
    reader: *SafeBitReader,
    output: []u8,
    written: *usize,
    meta_block_len: usize,
    window_max_hist: usize,
    dist_rb: *[4]usize,
    rb_idx: *usize,
    dictionary: ?*const shared_dictionary.Dictionary,
    dict_total_size: usize,
    single_raw_dict: ?[]const u8,
) FastError!void {
    return runMetaBlock(full_arena_cfg, 9, HooksType, reader, output, written, meta_block_len, window_max_hist, dist_rb, rb_idx, dictionary, dict_total_size, single_raw_dict);
}

noinline fn decodeMetaBlockFull8(
    comptime HooksType: type,
    reader: *SafeBitReader,
    output: []u8,
    written: *usize,
    meta_block_len: usize,
    window_max_hist: usize,
    dist_rb: *[4]usize,
    rb_idx: *usize,
    dictionary: ?*const shared_dictionary.Dictionary,
    dict_total_size: usize,
    single_raw_dict: ?[]const u8,
) FastError!void {
    return runMetaBlock(wide_arena_cfg, 8, HooksType, reader, output, written, meta_block_len, window_max_hist, dist_rb, rb_idx, dictionary, dict_total_size, single_raw_dict);
}

// ============================================================================
// Public Stream Prefix Decoder Entrypoint
// ============================================================================

pub fn decodeStreamPrefix(
    stream: []const u8,
    output: []u8,
    allow_large_window: bool,
    max_window_bits: ?u5,
    dictionary: ?*const shared_dictionary.Dictionary,
    dict_total_size: usize,
    comptime HooksType: type,
) FastError!PrefixResult {
    if (dictionary) |d| {
        if (d.hasSerializedStatic()) return error.NeedFallback;
    }

    var reader = SafeBitReader.init(stream);
    const win_info = try decode_window.read(&reader, allow_large_window);
    try decode_window.admit(win_info, max_window_bits);
    if (win_info.large) return error.NeedFallback;

    const window_max_hist: usize = (@as(usize, 1) << win_info.bits) - 16;

    var single_raw_dict: ?[]const u8 = null;
    if (dictionary) |d| {
        if (dict_total_size != 0) {
            var non_empty: ?[]const u8 = null;
            var count: usize = 0;
            const total_chunks = d.compoundChunkCount();
            for (0..total_chunks) |idx| {
                const chunk = d.compoundChunk(idx).?;
                if (chunk.len != 0) {
                    non_empty = chunk;
                    count += 1;
                }
            }
            if (count == 1) single_raw_dict = non_empty;
        }
    }

    var written: usize = 0;
    var dist_rb = [4]usize{ 16, 15, 11, 4 };
    var rb_idx: usize = 3;

    while (true) {
        switch (try readMetaBlockHeader(&reader)) {
            .end => {
                const read_bytes = try reader.alignZeroPadding();
                return .{ .input_read = read_bytes, .output_written = written };
            },
            .metadata => |final| {
                try skipMetadataMetaBlock(&reader);
                if (final) {
                    const read_bytes = try reader.alignZeroPadding();
                    return .{ .input_read = read_bytes, .output_written = written };
                }
            },
            .uncompressed => |meta_len| {
                const byte_pos = try reader.alignZeroPadding();
                if (output.len - written < meta_len) return error.OutputTooSmall;
                if (byte_pos > stream.len or stream.len - byte_pos < meta_len) return error.TruncatedFrame;
                match_copy.copyBytesFast(output[written..][0..meta_len], stream[byte_pos..][0..meta_len]);
                written += meta_len;
                reader.next_byte = byte_pos + meta_len;
                reader.fill();
            },
            .compressed => |hdr| {
                const saved_bit_pos = reader.bitPosition();
                const saved_written = written;
                const saved_rb = dist_rb;
                const saved_rb_idx = rb_idx;

                if (hdr.decoded_len <= 4096) {
                    decodeMetaBlockTiny(
                        HooksType,
                        &reader,
                        output,
                        &written,
                        hdr.decoded_len,
                        window_max_hist,
                        &dist_rb,
                        &rb_idx,
                        dictionary,
                        dict_total_size,
                        single_raw_dict,
                    ) catch |err| switch (err) {
                        error.NeedFallback => {
                            reader.restoreBitPosition(saved_bit_pos);
                            written = saved_written;
                            dist_rb = saved_rb;
                            rb_idx = saved_rb_idx;
                            try decodeMetaBlockFull8(
                                HooksType,
                                &reader,
                                output,
                                &written,
                                hdr.decoded_len,
                                window_max_hist,
                                &dist_rb,
                                &rb_idx,
                                dictionary,
                                dict_total_size,
                                single_raw_dict,
                            );
                        },
                        else => return err,
                    };
                } else if (hdr.decoded_len < 32 * 1024) {
                    decodeMetaBlockSmall(
                        HooksType,
                        &reader,
                        output,
                        &written,
                        hdr.decoded_len,
                        window_max_hist,
                        &dist_rb,
                        &rb_idx,
                        dictionary,
                        dict_total_size,
                        single_raw_dict,
                    ) catch |err| switch (err) {
                        error.NeedFallback => {
                            reader.restoreBitPosition(saved_bit_pos);
                            written = saved_written;
                            dist_rb = saved_rb;
                            rb_idx = saved_rb_idx;
                            try decodeMetaBlockFull8(
                                HooksType,
                                &reader,
                                output,
                                &written,
                                hdr.decoded_len,
                                window_max_hist,
                                &dist_rb,
                                &rb_idx,
                                dictionary,
                                dict_total_size,
                                single_raw_dict,
                            );
                        },
                        else => return err,
                    };
                } else {
                    decodeMetaBlockFull9(
                        HooksType,
                        &reader,
                        output,
                        &written,
                        hdr.decoded_len,
                        window_max_hist,
                        &dist_rb,
                        &rb_idx,
                        dictionary,
                        dict_total_size,
                        single_raw_dict,
                    ) catch |err| switch (err) {
                        error.NeedFallback => {
                            reader.restoreBitPosition(saved_bit_pos);
                            written = saved_written;
                            dist_rb = saved_rb;
                            rb_idx = saved_rb_idx;
                            try decodeMetaBlockFull8(
                                HooksType,
                                &reader,
                                output,
                                &written,
                                hdr.decoded_len,
                                window_max_hist,
                                &dist_rb,
                                &rb_idx,
                                dictionary,
                                dict_total_size,
                                single_raw_dict,
                            );
                        },
                        else => return err,
                    };
                }

                if (hdr.final) {
                    const read_bytes = try reader.alignZeroPadding();
                    return .{ .input_read = read_bytes, .output_written = written };
                }
            },
        }
    }
}
