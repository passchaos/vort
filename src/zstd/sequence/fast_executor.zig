//! Unified branchless-bitstream, wildcopy-32 Zstd sequence execution kernel.
//!
//! All four Zstd sequence symbol modes (compressed FSE, predefined FSE, RLE,
//! and repeat) lower to a uniform `[*]const Symbol` table pointer (`RLE` uses a
//! single-entry table with `next_state = 0, state_bits = 0`).
//!
//! Key microarchitectural invariants:
//! - Entries are consumed on demand (never keeping all 12 unpacked fields of
//!   LL/OF/ML live simultaneously) so x86-64 registers do not spill.
//! - Bitstream `container` is loaded at the top of each iteration and dead
//!   across literal/match copies.
//! - All 6 bit extractions per sequence are branchless (`shrx` + `bzhi` on BMI2).
//! - Literal and match copies use `WILDCOPY_OVERLENGTH = 32` (`copy16` then
//!   unrolled `2 x 16B` wildcopy with zero trailing remainder branch).
//! - Rare short-offset matches (`offset < 16`) run an out-of-line `overlapCopy8`
//!   + `wildcopy8` kernel so the main loop stays compact and DSB-resident.
const builtin = @import("builtin");
const std = @import("std");
const core = @import("../../core.zig");
const bit_reader = @import("bit_reader.zig");
const predefined = @import("predefined.zig");
const literals_copy = @import("../literals/copy.zig");

pub const Symbol = predefined.Symbol;
pub const Error = core.Error;

/// Optional compile-time observation hooks for internal unit tests.
/// All hooks are no-ops in non-test builds and compile to zero instructions.
pub const NoopHooks = struct {
    pub inline fn observeFastStep() void {}
    pub inline fn observeDirectOffset(_: usize, _: usize) void {}
    pub inline fn observeShortLiteral() void {}
    pub inline fn observeRawWildcopy() void {}
};

inline fn copy16(dst: [*]u8, src: [*]const u8) void {
    const chunk: @Vector(16, u8) = src[0..16].*;
    dst[0..16].* = chunk;
}

inline fn copy8(dst: [*]u8, src: [*]const u8) void {
    const chunk: @Vector(8, u8) = src[0..8].*;
    dst[0..8].* = chunk;
}

inline fn copy4(dst: [*]u8, src: [*]const u8) void {
    const chunk: @Vector(4, u8) = src[0..4].*;
    dst[0..4].* = chunk;
}

/// Wildcopy in 2 x 16-byte unrolled forward chunks.
/// Safe for non-overlapping buffers and for overlapping matches with
/// `dst - src >= 16` because the second 16-byte load reads only after the first
/// 16-byte store completes. Writes at most 31 bytes past `dst + len`.
inline fn wildcopy16(dst_start: [*]u8, src_start: [*]const u8, len: usize) void {
    std.debug.assert(len > 0);
    var d = dst_start;
    var s = src_start;
    const d_end = dst_start + len;
    while (true) {
        copy16(d, s);
        copy16(d + 16, s + 16);
        d += 32;
        s += 32;
        if (@intFromPtr(d) >= @intFromPtr(d_end)) break;
    }
}

/// Wildcopy in 2 x 8-byte unrolled forward chunks for `dst - src >= 8`.
/// Writes at most 15 bytes past `dst + len`.
inline fn wildcopy8(dst_start: [*]u8, src_start: [*]const u8, len: usize) void {
    std.debug.assert(len > 0);
    var d = dst_start;
    var s = src_start;
    const d_end = dst_start + len;
    while (true) {
        copy8(d, s);
        copy8(d + 8, s + 8);
        d += 16;
        s += 16;
        if (@intFromPtr(d) >= @intFromPtr(d_end)) break;
    }
}

/// Inline cold short-offset (`1 <= offset < 16`) wildcopy match kernel.
/// Keeping this inline (rather than a `noinline` call) eliminates ABI clobber
/// of all 9 caller-saved registers inside the sequence loop, while LLVM still
/// places the unlikely basic block after the hot loop's back-edge.
inline fn copyShortOffsetWildcopy(o_lit_end: [*]u8, match_offset: usize, match_len: usize) void {
    std.debug.assert(match_offset >= 1 and match_offset < 16);
    if (match_offset == 1) {
        const b = (o_lit_end - 1)[0];
        const v16: @Vector(16, u8) = @splat(b);
        o_lit_end[0..16].* = v16;
        if (match_len > 16) {
            if (comptime builtin.cpu.arch == .x86_64) {
                if (match_len >= 256) {
                    var dst_ptr = o_lit_end + 16;
                    var count = match_len - 16;
                    asm volatile ("rep stosb"
                        : [dst] "={di}" (dst_ptr),
                          [cnt] "={cx}" (count),
                        : [dst_in] "0" (dst_ptr),
                          [cnt_in] "1" (count),
                          [val] "{al}" (b),
                        : .{ .memory = true });
                    return;
                }
            }
            const v32: @Vector(32, u8) = @splat(b);
            var p = o_lit_end + 16;
            const end = o_lit_end + match_len;
            while (@intFromPtr(p) < @intFromPtr(end)) : (p += 32) {
                p[0..32].* = v32;
                asm volatile ("" ::: .{ .memory = true });
            }
        }
        return;
    }
    var op = o_lit_end;
    var ip: [*]const u8 = o_lit_end - match_offset;
    if (match_offset < 8) {
        const dec32 = [8]u8{ 0, 1, 2, 1, 4, 4, 4, 4 };
        const dec64 = [8]u8{ 8, 8, 8, 7, 8, 9, 10, 11 };
        const sub2 = dec64[match_offset];
        op[0] = ip[0];
        op[1] = ip[1];
        op[2] = ip[2];
        op[3] = ip[3];
        ip += dec32[match_offset];
        copy4(op + 4, ip);
        ip -= sub2;
    } else {
        copy8(op, ip);
    }
    op += 8;
    ip += 8;
    if (match_len > 8) {
        wildcopy8(op, ip, match_len - 8);
    }
}

/// Branchless bit extraction from a 64-bit little-endian window.
/// `pos` is the low bit index (`old_bits_left - width`). When `width == 0`,
/// `mask == 0` so the result is always `0` even if `pos == 64`.
inline fn extractBits(container: u64, pos: usize, width: usize) usize {
    std.debug.assert(width <= 32);
    std.debug.assert(pos <= 64);
    const shifted = container >> @as(u6, @truncate(pos));
    const mask = (@as(u64, 1) << @as(u6, @intCast(width))) - 1;
    return @intCast(shifted & mask);
}

inline fn addOffsetParts(a: usize, b: usize) Error!usize {
    if (comptime @bitSizeOf(usize) >= 64) return a + b;
    return std.math.add(usize, a, b) catch return error.IntegerOverflow;
}

inline fn resolveOffset(
    of_base: usize,
    of_ab: u8,
    of_extra: usize,
    literal_len: usize,
    rep: *[3]usize,
) Error!usize {
    if (of_ab > 1) {
        const offset = try addOffsetParts(of_base, of_extra);
        rep[2] = rep[1];
        rep[1] = rep[0];
        rep[0] = offset;
        return offset;
    }
    const ll0: usize = @intFromBool(literal_len == 0);
    if (of_ab == 0) {
        const offset = rep[ll0];
        rep[1] = rep[1 - ll0];
        rep[0] = offset;
        return offset;
    }
    // of_ab == 1: of_base == 1, of_extra in {0, 1}, ll0 in {0, 1} -> raw in {1, 2, 3}.
    const raw = of_base + ll0 + of_extra;
    if (raw == 3) {
        const offset = rep[0] -| 1;
        rep[2] = rep[1];
        rep[1] = rep[0];
        rep[0] = offset;
        return offset;
    }
    if (raw > 2) return error.CorruptFrame;
    const offset = rep[raw];
    if (raw == 2) rep[2] = rep[1];
    rep[1] = rep[0];
    rep[0] = offset;
    return offset;
}

/// Inline cold ring-history fallback (wrap-around or overlap into `block_start`).
/// Uses explicit byte loops instead of `@memcpy` so LLVM emits ZERO `call`
/// instructions inside `runFastLoopFromStruct(..., ring_history=true)`, preventing
/// caller-saved register spills of `of_state` and `bits` across the hot loop.
inline fn copyRingMatchCold(
    history_ptr: [*]const u8,
    history_len: usize,
    history_oldest: usize,
    block_start: [*]u8,
    o_lit_end: [*]u8,
    match_offset: usize,
    match_len: usize,
) void {
    const local_avail = @intFromPtr(o_lit_end) - @intFromPtr(block_start);
    const back = match_offset - local_avail;
    std.debug.assert(back >= 1 and back <= history_len);
    const ring_pos = if (history_oldest >= back) history_oldest - back else history_oldest + history_len - back;
    const seed_len = @min(match_len, back);
    const first_span = @min(seed_len, history_len - ring_pos);
    var i: usize = 0;
    while (i < first_span) : (i += 1) {
        o_lit_end[i] = history_ptr[ring_pos + i];
    }
    if (seed_len > first_span) {
        const second_span = seed_len - first_span;
        var j: usize = 0;
        while (j < second_span) : (j += 1) {
            o_lit_end[first_span + j] = history_ptr[j];
        }
    }
    if (match_len > seed_len) {
        const rem = match_len - seed_len;
        const dst = o_lit_end + seed_len;
        const src: [*]const u8 = dst - match_offset;
        if (match_offset >= 16) {
            copy16(dst, src);
            if (rem > 16) wildcopy16(dst + 16, src + 16, rem - 16);
        } else {
            copyShortOffsetWildcopy(dst, match_offset, rem);
        }
    }
}

inline fn copyOverlappingExact(output: []u8, dst_start: usize, src_start: usize, match_offset: usize, len: usize) void {
    if (match_offset >= len) {
        literals_copy.copyBytesFast(output[dst_start..][0..len], output[src_start..][0..len]);
    } else if (match_offset == 1) {
        literals_copy.fillByte(output[dst_start..][0..len], output[src_start]);
    } else if (match_offset >= 32) {
        var i: usize = 0;
        while (i + 32 <= len) : (i += 32) {
            const v: @Vector(32, u8) = output[src_start + i ..][0..32].*;
            output[dst_start + i ..][0..32].* = v;
        }
        while (i + 8 <= len) : (i += 8) {
            output[dst_start + i ..][0..8].* = output[src_start + i ..][0..8].*;
        }
        while (i < len) : (i += 1) {
            output[dst_start + i] = output[src_start + i];
        }
    } else if (match_offset >= 8) {
        var i: usize = 0;
        while (i + 8 <= len) : (i += 8) {
            output[dst_start + i ..][0..8].* = output[src_start + i ..][0..8].*;
        }
        while (i < len) : (i += 1) {
            output[dst_start + i] = output[src_start + i];
        }
    } else {
        var i: usize = 0;
        while (i < len) : (i += 1) {
            output[dst_start + i] = output[src_start + i];
        }
    }
}

noinline fn copyRingExactCold(
    output: []u8,
    out_cursor: *usize,
    window_limit: usize,
    ring_history: []const u8,
    ring_oldest: usize,
    local_avail: usize,
    match_offset: usize,
    match_len: usize,
) Error!void {
    const back = match_offset - local_avail;
    if (match_offset == 0 or match_offset > window_limit or back > ring_history.len) return error.InvalidMatch;
    if (output.len - out_cursor.* < match_len) return error.OutputTooSmall;
    const ring_pos = if (ring_oldest >= back) ring_oldest - back else ring_oldest + ring_history.len - back;
    const seed_len = @min(match_len, back);
    const first_span = @min(seed_len, ring_history.len - ring_pos);
    literals_copy.copyBytesFast(output[out_cursor.*..][0..first_span], ring_history[ring_pos..][0..first_span]);
    if (seed_len > first_span) {
        const second_span = seed_len - first_span;
        literals_copy.copyBytesFast(output[out_cursor.* + first_span ..][0..second_span], ring_history[0..second_span]);
    }
    out_cursor.* += seed_len;
    const rem = match_len - seed_len;
    if (rem != 0) {
        const dst_start = out_cursor.*;
        const src_start = dst_start - match_offset;
        copyOverlappingExact(output, dst_start, src_start, match_offset, rem);
        out_cursor.* = dst_start + rem;
    }
}

inline fn executeExactSequence(
    literals_ptr: [*]const u8,
    regenerated_size: usize,
    output: []u8,
    out_cursor: *usize,
    frame_output_start: usize,
    window_limit: usize,
    ring_history: []const u8,
    ring_oldest: usize,
    lit_offset: *usize,
    literal_len: usize,
    match_offset: usize,
    match_len: usize,
) Error!void {
    if (literal_len > regenerated_size - lit_offset.*) return error.CorruptFrame;
    if (output.len - out_cursor.* < literal_len) return error.OutputTooSmall;
    if (literal_len != 0) {
        literals_copy.copyBytesFast(output[out_cursor.*..][0..literal_len], literals_ptr[lit_offset.*..][0..literal_len]);
        out_cursor.* += literal_len;
        lit_offset.* += literal_len;
    }
    const local_avail = out_cursor.* - frame_output_start;
    if (ring_history.len != 0 and match_offset > local_avail) {
        @branchHint(.unlikely);
        return copyRingExactCold(output, out_cursor, window_limit, ring_history, ring_oldest, local_avail, match_offset, match_len);
    }
    const available = @min(local_avail, window_limit);
    if (match_offset == 0 or match_offset > available) return error.InvalidMatch;
    if (output.len - out_cursor.* < match_len) return error.OutputTooSmall;
    const dst_start = out_cursor.*;
    const src_start = dst_start - match_offset;
    copyOverlappingExact(output, dst_start, src_start, match_offset, match_len);
    out_cursor.* = dst_start + match_len;
}

/// Packed execution state passed by pointer so `noinline` entry points take
/// 2–4 register arguments instead of spilling 11 stack arguments.
pub const ExecContext = struct {
    literals_ptr: [*]const u8,
    regenerated_size: usize,
    lit_wildcopy_limit_len: usize,
    has_lit_wildcopy_padding: bool,
    output: []u8,
    written: usize,
    frame_output_start: usize,
    window_limit: usize = std.math.maxInt(usize),
    ring_history: []const u8 = &.{},
    ring_oldest: usize = 0,
    reader: bit_reader.Reader,
    remaining: usize,
    ll_state: usize,
    ml_state: usize,
    of_state: usize,
    repeated_offsets: [3]usize,
};

inline fn resolveOffsetScalars(
    of_base: usize,
    of_ab: u8,
    of_extra: usize,
    literal_len: usize,
    rep0: *usize,
    rep1: *usize,
    rep2: *usize,
) Error!usize {
    if (of_ab > 1) {
        const offset = try addOffsetParts(of_base, of_extra);
        rep2.* = rep1.*;
        rep1.* = rep0.*;
        rep0.* = offset;
        return offset;
    }
    if (of_ab == 0) {
        // Branchless swap when literal_len == 0 (avoids mispredicts on
        // unpredictable ll==0 sequences).
        const ll0 = (literal_len == 0);
        const old0 = rep0.*;
        const old1 = rep1.*;
        const offset = if (ll0) old1 else old0;
        rep1.* = if (ll0) old0 else old1;
        rep0.* = offset;
        return offset;
    }
    // of_ab == 1: of_base == 1, of_extra in {0, 1}, ll0 in {0, 1} -> raw in {1, 2, 3}.
    // Direct branches instead of a 4-way switch avoid emitting an indirect jump table.
    const raw = of_base + @intFromBool(literal_len == 0) + of_extra;
    if (raw == 1) {
        const offset = rep1.*;
        rep1.* = rep0.*;
        rep0.* = offset;
        return offset;
    }
    if (raw == 2) {
        const offset = rep2.*;
        rep2.* = rep1.*;
        rep1.* = rep0.*;
        rep0.* = offset;
        return offset;
    }
    if (raw == 3) {
        @branchHint(.unlikely);
        const offset = rep0.* -| 1;
        rep2.* = rep1.*;
        rep1.* = rep0.*;
        rep0.* = offset;
        return offset;
    }
    if (raw == 0) return rep0.*;
    return error.CorruptFrame;
}

const FastLoopStatus = enum(u8) {
    done,
    pending_exact,
    invalid_match,
    corrupt,
};

const FastLoopExit = struct {
    lit_offset: usize = 0,
    pending_literal_len: usize = 0,
    pending_match_offset: usize = 0,
    pending_match_len: usize = 0,
    status: FastLoopStatus = .done,
};

/// Dedicated zero-call inner loop kernel. Separating this from the exact-bounds
/// tail loop (which calls `executeExactSequence` and clobbers all caller-saved
/// registers) lets LLVM keep `ll_state`, `ml_state`, `of_state`, `fast_rem`,
/// and `rep0..2` in registers instead of spilling them across the hot loop.
inline fn runFastLoopImpl(
    comptime Hooks: type,
    comptime bounded_window: bool,
    comptime ring_history: bool,
    ll_entries: [*]const Symbol,
    of_entries: [*]const Symbol,
    ml_entries: [*]const Symbol,
    ctx: *ExecContext,
    exit_out: *FastLoopExit,
) void {
    const end_byte = (ctx.reader.remaining_bits + 7) >> 3;
    const bytes_base = ctx.reader.bytes.ptr;
    const limit_ptr = bytes_base + 8;
    var ptr = bytes_base + (end_byte - 8);
    var bits_left: usize = 64 - (end_byte * 8 - ctx.reader.remaining_bits);

    const output = ctx.output;
    const frame_start = output.ptr + ctx.frame_output_start;
    const window_limit = ctx.window_limit;
    const history_ptr = ctx.ring_history.ptr;
    const history_len = ctx.ring_history.len;
    const history_oldest = ctx.ring_oldest;
    const o_wildcopy_limit = output.ptr + (output.len - 32);
    const literals_ptr = ctx.literals_ptr;
    const lit_wildcopy_limit = literals_ptr + ctx.lit_wildcopy_limit_len;
    var op = output.ptr + ctx.written;
    var lit_ptr = literals_ptr;

    var fast_rem = ctx.remaining - 1;
    var ll_state = ctx.ll_state;
    var ml_state = ctx.ml_state;
    var of_state = ctx.of_state;
    var rep0 = ctx.repeated_offsets[0];
    var rep1 = ctx.repeated_offsets[1];
    var rep2 = ctx.repeated_offsets[2];

    if (@intFromPtr(op) <= @intFromPtr(o_wildcopy_limit)) {
        var bits: u64 = std.mem.readInt(u64, ptr[0..8], .little);
        while (fast_rem != 0 and @intFromPtr(ptr) >= @intFromPtr(limit_ptr)) {
            fast_rem -= 1;

            Hooks.observeFastStep();

            const of_ptr = &of_entries[of_state];
            const ml_ptr = &ml_entries[ml_state];
            const ll_ptr = &ll_entries[ll_state];

            const of_ab: usize = of_ptr.additional_bits;
            const ml_ab: usize = ml_ptr.additional_bits;
            const ll_ab: usize = ll_ptr.additional_bits;

            var match_offset: usize = undefined;
            var match_len: usize = ml_ptr.base;
            var literal_len: usize = ll_ptr.base;

            // At loop entry bits_left is always in 57..64, and max FSE
            // transition sum is 9 + 9 + 8 = 26. When of_ab + ml_ab + ll_ab <= 31
            // (~99.9% of sequences), no mid-sequence reload is ever needed.
            if (of_ab + ml_ab + ll_ab <= 31) {
                bits_left -= of_ab;
                const of_extra = extractBits(bits, bits_left, of_ab);

                if (ml_ab != 0) {
                    bits_left -= ml_ab;
                    match_len += extractBits(bits, bits_left, ml_ab);
                }
                if (ll_ab != 0) {
                    bits_left -= ll_ab;
                    literal_len += extractBits(bits, bits_left, ll_ab);
                }

                const of_base: usize = of_ptr.base;
                if (of_ab > 1) Hooks.observeDirectOffset(literal_len, match_len);
                match_offset = resolveOffsetScalars(of_base, @intCast(of_ab), of_extra, literal_len, &rep0, &rep1, &rep2) catch {
                    ctx.written = @intFromPtr(op) - @intFromPtr(output.ptr);
                    ctx.reader.remaining_bits = (@intFromPtr(ptr) - @intFromPtr(bytes_base)) * 8 + bits_left;
                    ctx.remaining = fast_rem + 1;
                    ctx.ll_state = ll_state;
                    ctx.ml_state = ml_state;
                    ctx.of_state = of_state;
                    ctx.repeated_offsets = .{ rep0, rep1, rep2 };
                    exit_out.* = .{ .lit_offset = @intFromPtr(lit_ptr) - @intFromPtr(literals_ptr), .status = .corrupt };
                    return;
                };
            } else {
                @branchHint(.unlikely);
                if (@intFromPtr(ptr) < @intFromPtr(bytes_base) + 14) {
                    ctx.written = @intFromPtr(op) - @intFromPtr(output.ptr);
                    ctx.reader.remaining_bits = (@intFromPtr(ptr) - @intFromPtr(bytes_base)) * 8 + bits_left;
                    ctx.remaining = fast_rem + 2;
                    ctx.ll_state = ll_state;
                    ctx.ml_state = ml_state;
                    ctx.of_state = of_state;
                    ctx.repeated_offsets = .{ rep0, rep1, rep2 };
                    exit_out.* = .{ .lit_offset = @intFromPtr(lit_ptr) - @intFromPtr(literals_ptr), .status = .done };
                    return;
                }
                bits_left -= of_ab;
                const of_extra = extractBits(bits, bits_left, of_ab);

                if (ml_ab != 0) {
                    bits_left -= ml_ab;
                    match_len += extractBits(bits, bits_left, ml_ab);
                }

                const consumed_mid = 64 - bits_left;
                ptr -= consumed_mid >> 3;
                bits_left += consumed_mid & ~@as(usize, 7);
                bits = std.mem.readInt(u64, ptr[0..8], .little);

                if (ll_ab != 0) {
                    bits_left -= ll_ab;
                    literal_len += extractBits(bits, bits_left, ll_ab);
                }

                const of_base: usize = of_ptr.base;
                if (of_ab > 1) Hooks.observeDirectOffset(literal_len, match_len);
                match_offset = resolveOffsetScalars(of_base, @intCast(of_ab), of_extra, literal_len, &rep0, &rep1, &rep2) catch {
                    ctx.written = @intFromPtr(op) - @intFromPtr(output.ptr);
                    ctx.reader.remaining_bits = (@intFromPtr(ptr) - @intFromPtr(bytes_base)) * 8 + bits_left;
                    ctx.remaining = fast_rem + 1;
                    ctx.ll_state = ll_state;
                    ctx.ml_state = ml_state;
                    ctx.of_state = of_state;
                    ctx.repeated_offsets = .{ rep0, rep1, rep2 };
                    exit_out.* = .{ .lit_offset = @intFromPtr(lit_ptr) - @intFromPtr(literals_ptr), .status = .corrupt };
                    return;
                };
            }

            // Update all 3 FSE states and preload next iteration's `bits`
            // BEFORE literal/match copies to overlap load latency with copies.
            const ll_sb: usize = ll_ptr.state_bits;
            bits_left -= ll_sb;
            ll_state = @as(usize, ll_ptr.next_state) + extractBits(bits, bits_left, ll_sb);

            const ml_sb: usize = ml_ptr.state_bits;
            bits_left -= ml_sb;
            ml_state = @as(usize, ml_ptr.next_state) + extractBits(bits, bits_left, ml_sb);

            const of_sb: usize = of_ptr.state_bits;
            bits_left -= of_sb;
            of_state = @as(usize, of_ptr.next_state) + extractBits(bits, bits_left, of_sb);

            const consumed_end = 64 - bits_left;
            ptr -= consumed_end >> 3;
            bits_left += consumed_end & ~@as(usize, 7);
            bits = std.mem.readInt(u64, ptr[0..8], .little);

            // Bounds guard for 32-byte wildcopy margin.
            const o_lit_end = op + literal_len;
            const o_match_end = o_lit_end + match_len;
            const lit_next = lit_ptr + literal_len;
            const out_of_fast_bounds = if (comptime @bitSizeOf(usize) >= 64)
                @intFromPtr(lit_next) > @intFromPtr(lit_wildcopy_limit) or
                    @intFromPtr(o_match_end) > @intFromPtr(o_wildcopy_limit)
            else
                literal_len > (@intFromPtr(lit_wildcopy_limit) - @intFromPtr(lit_ptr)) or
                    literal_len + match_len > (@intFromPtr(o_wildcopy_limit) - @intFromPtr(op));
            if (out_of_fast_bounds) {
                @branchHint(.unlikely);
                ctx.written = @intFromPtr(op) - @intFromPtr(output.ptr);
                ctx.reader.remaining_bits = (@intFromPtr(ptr) - @intFromPtr(bytes_base)) * 8 + bits_left;
                ctx.remaining = fast_rem + 1;
                ctx.ll_state = ll_state;
                ctx.ml_state = ml_state;
                ctx.of_state = of_state;
                ctx.repeated_offsets = .{ rep0, rep1, rep2 };
                exit_out.* = .{
                    .lit_offset = @intFromPtr(lit_ptr) - @intFromPtr(literals_ptr),
                    .pending_literal_len = literal_len,
                    .pending_match_offset = match_offset,
                    .pending_match_len = match_len,
                    .status = .pending_exact,
                };
                return;
            }

            // Literals — unconditional 16B copy + >16 wildcopy / AVX2 bulk copy.
            if (literal_len <= 16) Hooks.observeShortLiteral();
            Hooks.observeRawWildcopy();
            copy16(op, lit_ptr);
            if (literal_len > 16) {
                @branchHint(.unlikely);
                if (literal_len > 64) {
                    literals_copy.copyBytesFast(op[16..literal_len], lit_ptr[16..literal_len]);
                } else {
                    wildcopy16(op + 16, lit_ptr + 16, literal_len - 16);
                }
            }
            lit_ptr = lit_next;

            // Validate offset against frame history (or ring history).
            if (comptime ring_history) {
                const local_avail = @intFromPtr(o_lit_end) - @intFromPtr(frame_start);
                const fast_avail = if (comptime bounded_window) @min(local_avail, window_limit) else local_avail;
                if (match_offset -% 1 >= fast_avail) {
                    @branchHint(if (bounded_window) .unlikely else .none);
                    const exceeds_window = if (comptime bounded_window) match_offset > window_limit else false;
                    if (match_offset == 0 or exceeds_window) {
                        @branchHint(.unlikely);
                        ctx.written = @intFromPtr(o_lit_end) - @intFromPtr(output.ptr);
                        ctx.reader.remaining_bits = (@intFromPtr(ptr) - @intFromPtr(bytes_base)) * 8 + bits_left;
                        ctx.remaining = fast_rem + 1;
                        ctx.ll_state = ll_state;
                        ctx.ml_state = ml_state;
                        ctx.of_state = of_state;
                        ctx.repeated_offsets = .{ rep0, rep1, rep2 };
                        exit_out.* = .{
                            .lit_offset = @intFromPtr(lit_ptr) - @intFromPtr(literals_ptr),
                            .status = .invalid_match,
                        };
                        return;
                    }
                    const back = match_offset - local_avail;
                    if (back > history_len) {
                        @branchHint(.unlikely);
                        ctx.written = @intFromPtr(o_lit_end) - @intFromPtr(output.ptr);
                        ctx.reader.remaining_bits = (@intFromPtr(ptr) - @intFromPtr(bytes_base)) * 8 + bits_left;
                        ctx.remaining = fast_rem + 1;
                        ctx.ll_state = ll_state;
                        ctx.ml_state = ml_state;
                        ctx.of_state = of_state;
                        ctx.repeated_offsets = .{ rep0, rep1, rep2 };
                        exit_out.* = .{
                            .lit_offset = @intFromPtr(lit_ptr) - @intFromPtr(literals_ptr),
                            .status = .invalid_match,
                        };
                        return;
                    }
                    const ring_pos = if (history_oldest >= back) history_oldest - back else history_oldest + history_len - back;
                    const contig_avail = history_len - ring_pos;
                    if (match_len <= back and contig_avail >= match_len + 32) {
                        const match_ptr: [*]const u8 = history_ptr + ring_pos;
                        copy16(o_lit_end, match_ptr);
                        if (match_len > 16) {
                            @branchHint(.unlikely);
                            wildcopy16(o_lit_end + 16, match_ptr + 16, match_len - 16);
                        }
                    } else {
                        @branchHint(.unlikely);
                        copyRingMatchCold(history_ptr, history_len, history_oldest, frame_start, o_lit_end, match_offset, match_len);
                    }
                    op = o_match_end;
                    continue;
                }
            } else {
                const available = if (comptime bounded_window)
                    @min(@intFromPtr(o_lit_end) - @intFromPtr(frame_start), window_limit)
                else
                    @intFromPtr(o_lit_end) - @intFromPtr(frame_start);
                if (match_offset -% 1 >= available) {
                    @branchHint(.unlikely);
                    ctx.written = @intFromPtr(o_lit_end) - @intFromPtr(output.ptr);
                    ctx.reader.remaining_bits = (@intFromPtr(ptr) - @intFromPtr(bytes_base)) * 8 + bits_left;
                    ctx.remaining = fast_rem + 1;
                    ctx.ll_state = ll_state;
                    ctx.ml_state = ml_state;
                    ctx.of_state = of_state;
                    ctx.repeated_offsets = .{ rep0, rep1, rep2 };
                    exit_out.* = .{
                        .lit_offset = @intFromPtr(lit_ptr) - @intFromPtr(literals_ptr),
                        .status = .invalid_match,
                    };
                    return;
                }
            }

            // Match copy — unconditional 16B + >16 wildcopy for offset >= 16,
            // inline cold overlapCopy8 + wildcopy8 for short offsets (< 16).
            if (match_offset < 16) {
                @branchHint(.unlikely);
                copyShortOffsetWildcopy(o_lit_end, match_offset, match_len);
            } else {
                const match_ptr: [*]const u8 = o_lit_end - match_offset;
                copy16(o_lit_end, match_ptr);
                if (match_len > 16) {
                    @branchHint(.unlikely);
                    wildcopy16(o_lit_end + 16, match_ptr + 16, match_len - 16);
                }
            }
            op = o_match_end;
        }
    }

    ctx.written = @intFromPtr(op) - @intFromPtr(output.ptr);
    ctx.reader.remaining_bits = (@intFromPtr(ptr) - @intFromPtr(bytes_base)) * 8 + bits_left;
    ctx.remaining = fast_rem + 1;
    ctx.ll_state = ll_state;
    ctx.ml_state = ml_state;
    ctx.of_state = of_state;
    ctx.repeated_offsets = .{ rep0, rep1, rep2 };
    exit_out.* = .{
        .lit_offset = @intFromPtr(lit_ptr) - @intFromPtr(literals_ptr),
        .status = .done,
    };
}

const FastLoopRunner = if (builtin.target.ofmt == .wasm) struct {
    noinline fn fromStruct(
        comptime Tables: type,
        comptime ll_field: []const u8,
        comptime of_field: []const u8,
        comptime ml_field: []const u8,
        comptime bounded_window: bool,
        comptime ring_history: bool,
        tables: *const Tables,
        ctx: *ExecContext,
        exit_out: *FastLoopExit,
    ) void {
        const ll_entries: [*]const Symbol = &@field(tables, ll_field).entries;
        const of_entries: [*]const Symbol = &@field(tables, of_field).entries;
        const ml_entries: [*]const Symbol = &@field(tables, ml_field).entries;
        runFastLoopImpl(NoopHooks, bounded_window, ring_history, ll_entries, of_entries, ml_entries, ctx, exit_out);
    }

    noinline fn separate(
        comptime bounded_window: bool,
        comptime ring_history: bool,
        ll_entries: [*]const Symbol,
        of_entries: [*]const Symbol,
        ml_entries: [*]const Symbol,
        ctx: *ExecContext,
        exit_out: *FastLoopExit,
    ) void {
        runFastLoopImpl(NoopHooks, bounded_window, ring_history, ll_entries, of_entries, ml_entries, ctx, exit_out);
    }
} else struct {
    noinline fn fromStruct(
        comptime Tables: type,
        comptime ll_field: []const u8,
        comptime of_field: []const u8,
        comptime ml_field: []const u8,
        comptime bounded_window: bool,
        comptime ring_history: bool,
        tables: *const Tables,
        ctx: *ExecContext,
        exit_out: *FastLoopExit,
    ) align(64) void {
        const ll_entries: [*]const Symbol = &@field(tables, ll_field).entries;
        const of_entries: [*]const Symbol = &@field(tables, of_field).entries;
        const ml_entries: [*]const Symbol = &@field(tables, ml_field).entries;
        runFastLoopImpl(NoopHooks, bounded_window, ring_history, ll_entries, of_entries, ml_entries, ctx, exit_out);
    }

    noinline fn separate(
        comptime bounded_window: bool,
        comptime ring_history: bool,
        ll_entries: [*]const Symbol,
        of_entries: [*]const Symbol,
        ml_entries: [*]const Symbol,
        ctx: *ExecContext,
        exit_out: *FastLoopExit,
    ) align(64) void {
        runFastLoopImpl(NoopHooks, bounded_window, ring_history, ll_entries, of_entries, ml_entries, ctx, exit_out);
    }
};

const runFastLoopFromStruct = FastLoopRunner.fromStruct;
const runFastLoopSeparate = FastLoopRunner.separate;

noinline fn finishExactTail(
    ll_entries: [*]const Symbol,
    of_entries: [*]const Symbol,
    ml_entries: [*]const Symbol,
    ctx: *ExecContext,
    exit_state: FastLoopExit,
) Error!void {
    var lit_offset = exit_state.lit_offset;
    switch (exit_state.status) {
        .done => {},
        .invalid_match => return error.InvalidMatch,
        .corrupt => return error.CorruptFrame,
        .pending_exact => {
            try executeExactSequence(
                ctx.literals_ptr,
                ctx.regenerated_size,
                ctx.output,
                &ctx.written,
                ctx.frame_output_start,
                ctx.window_limit,
                ctx.ring_history,
                ctx.ring_oldest,
                &lit_offset,
                exit_state.pending_literal_len,
                exit_state.pending_match_offset,
                exit_state.pending_match_len,
            );
        },
    }

    var reader = ctx.reader;
    var rem = ctx.remaining;
    var ll_state = ctx.ll_state;
    var ml_state = ctx.ml_state;
    var of_state = ctx.of_state;
    var rep = ctx.repeated_offsets;
    var out_cursor = ctx.written;
    defer {
        ctx.written = out_cursor;
        ctx.reader = reader;
        ctx.remaining = rem;
        ctx.ll_state = ll_state;
        ctx.ml_state = ml_state;
        ctx.of_state = of_state;
        ctx.repeated_offsets = rep;
    }

    while (rem > 0 and reader.remaining_bits > 64) {
        const ll_entry = ll_entries[ll_state];
        const of_entry = of_entries[of_state];
        const ml_entry = ml_entries[ml_state];
        rem -= 1;

        const of_ab = of_entry.additional_bits;
        const ml_ab = ml_entry.additional_bits;
        const ll_ab = ll_entry.additional_bits;
        const of_extra = try reader.readSequenceField(of_ab);
        const ml_extra = try reader.readSequenceField(ml_ab);
        const ll_extra = try reader.readSequenceField(ll_ab);
        if (rem != 0) {
            const ll_delta = try reader.readSequenceField(ll_entry.state_bits);
            const ml_delta = try reader.readSequenceField(ml_entry.state_bits);
            const of_delta = try reader.readSequenceField(of_entry.state_bits);
            ll_state = @as(usize, ll_entry.next_state) + ll_delta;
            ml_state = @as(usize, ml_entry.next_state) + ml_delta;
            of_state = @as(usize, of_entry.next_state) + of_delta;
        } else {
            try reader.expectEnd();
        }

        const literal_len = @as(usize, ll_entry.base) + ll_extra;
        const match_len = @as(usize, ml_entry.base) + ml_extra;
        const match_offset = try resolveOffset(
            @as(usize, of_entry.base),
            of_ab,
            of_extra,
            literal_len,
            &rep,
        );
        try executeExactSequence(
            ctx.literals_ptr,
            ctx.regenerated_size,
            ctx.output,
            &out_cursor,
            ctx.frame_output_start,
            ctx.window_limit,
            ctx.ring_history,
            ctx.ring_oldest,
            &lit_offset,
            literal_len,
            match_offset,
            match_len,
        );
    }

    if (rem > 0) {
        var bits_left = reader.remaining_bits;
        var bits: u64 = 0;
        if (reader.bytes.len >= 8) {
            bits = std.mem.readInt(u64, reader.bytes[0..8], .little);
        } else {
            const byte_count = (bits_left + 7) >> 3;
            for (0..byte_count) |i| {
                bits |= @as(u64, reader.bytes[i]) << @intCast(i * 8);
            }
        }
        while (rem > 0) {
            const ll_entry = ll_entries[ll_state];
            const of_entry = of_entries[of_state];
            const ml_entry = ml_entries[ml_state];
            rem -= 1;

            const of_ab = of_entry.additional_bits;
            const ml_ab = ml_entry.additional_bits;
            const ll_ab = ll_entry.additional_bits;
            const field_bits = @as(usize, of_ab) + ml_ab + ll_ab;
            if (field_bits > bits_left) return error.TruncatedFrame;
            bits_left -= of_ab;
            const of_extra = extractBits(bits, bits_left, of_ab);
            bits_left -= ml_ab;
            const ml_extra = extractBits(bits, bits_left, ml_ab);
            bits_left -= ll_ab;
            const ll_extra = extractBits(bits, bits_left, ll_ab);
            if (rem != 0) {
                const state_bits = @as(usize, ll_entry.state_bits) + ml_entry.state_bits + of_entry.state_bits;
                if (state_bits > bits_left) return error.TruncatedFrame;
                bits_left -= ll_entry.state_bits;
                const ll_delta = extractBits(bits, bits_left, ll_entry.state_bits);
                bits_left -= ml_entry.state_bits;
                const ml_delta = extractBits(bits, bits_left, ml_entry.state_bits);
                bits_left -= of_entry.state_bits;
                const of_delta = extractBits(bits, bits_left, of_entry.state_bits);
                ll_state = @as(usize, ll_entry.next_state) + ll_delta;
                ml_state = @as(usize, ml_entry.next_state) + ml_delta;
                of_state = @as(usize, of_entry.next_state) + of_delta;
            } else if (bits_left != 0) {
                return error.CorruptFrame;
            }

            const literal_len = @as(usize, ll_entry.base) + ll_extra;
            const match_len = @as(usize, ml_entry.base) + ml_extra;
            const match_offset = try resolveOffset(
                @as(usize, of_entry.base),
                of_ab,
                of_extra,
                literal_len,
                &rep,
            );
            try executeExactSequence(
                ctx.literals_ptr,
                ctx.regenerated_size,
                ctx.output,
                &out_cursor,
                ctx.frame_output_start,
                ctx.window_limit,
                ctx.ring_history,
                ctx.ring_oldest,
                &lit_offset,
                literal_len,
                match_offset,
                match_len,
            );
        }
        reader.remaining_bits = bits_left;
    }

    if (ctx.regenerated_size < lit_offset) return error.CorruptFrame;
    const last_literals = ctx.regenerated_size - lit_offset;
    if (ctx.output.len - out_cursor < last_literals) return error.OutputTooSmall;
    if (last_literals != 0) {
        literals_copy.copyBytesFast(ctx.output[out_cursor..][0..last_literals], ctx.literals_ptr[lit_offset..][0..last_literals]);
        out_cursor += last_literals;
    }
}

/// Execute all remaining sequences when all three FSE tables live at fixed
/// compile-time byte offsets inside a single base struct `Tables` (e.g.
/// `SequenceTables`). Passing ONE base pointer instead of three independent
/// pointers frees 2 GPRs inside the inner loop on x86-64.
pub fn executeFromStruct(
    comptime Tables: type,
    comptime ll_field: []const u8,
    comptime of_field: []const u8,
    comptime ml_field: []const u8,
    comptime allow_wildcopy: bool,
    tables: *const Tables,
    ctx: *ExecContext,
) Error!void {
    std.debug.assert(ctx.lit_wildcopy_limit_len <= ctx.regenerated_size);
    var exit_state: FastLoopExit = .{};
    if (comptime allow_wildcopy) {
        const end_byte = (ctx.reader.remaining_bits + 7) >> 3;
        if (ctx.has_lit_wildcopy_padding and ctx.remaining > 1 and end_byte >= 16 and ctx.output.len >= 32) {
            if (ctx.ring_history.len != 0) {
                if (ctx.window_limit == std.math.maxInt(usize)) {
                    runFastLoopFromStruct(Tables, ll_field, of_field, ml_field, false, true, tables, ctx, &exit_state);
                } else {
                    runFastLoopFromStruct(Tables, ll_field, of_field, ml_field, true, true, tables, ctx, &exit_state);
                }
            } else if (ctx.window_limit == std.math.maxInt(usize)) {
                runFastLoopFromStruct(Tables, ll_field, of_field, ml_field, false, false, tables, ctx, &exit_state);
            } else {
                runFastLoopFromStruct(Tables, ll_field, of_field, ml_field, true, false, tables, ctx, &exit_state);
            }
        }
    }
    const ll_entries: [*]const Symbol = &@field(tables, ll_field).entries;
    const of_entries: [*]const Symbol = &@field(tables, of_field).entries;
    const ml_entries: [*]const Symbol = &@field(tables, ml_field).entries;
    return finishExactTail(ll_entries, of_entries, ml_entries, ctx, exit_state);
}

/// Execute all remaining sequences against three independent table pointers
/// (mixed predefined / RLE / repeat-from-separate-storage blocks).
pub fn executeSeparate(
    comptime allow_wildcopy: bool,
    ll_entries: [*]const Symbol,
    of_entries: [*]const Symbol,
    ml_entries: [*]const Symbol,
    ctx: *ExecContext,
) Error!void {
    std.debug.assert(ctx.lit_wildcopy_limit_len <= ctx.regenerated_size);
    var exit_state: FastLoopExit = .{};
    if (comptime allow_wildcopy) {
        const end_byte = (ctx.reader.remaining_bits + 7) >> 3;
        if (ctx.has_lit_wildcopy_padding and ctx.remaining > 1 and end_byte >= 16 and ctx.output.len >= 32) {
            if (ctx.ring_history.len != 0) {
                if (ctx.window_limit == std.math.maxInt(usize)) {
                    runFastLoopSeparate(false, true, ll_entries, of_entries, ml_entries, ctx, &exit_state);
                } else {
                    runFastLoopSeparate(true, true, ll_entries, of_entries, ml_entries, ctx, &exit_state);
                }
            } else if (ctx.window_limit == std.math.maxInt(usize)) {
                runFastLoopSeparate(false, false, ll_entries, of_entries, ml_entries, ctx, &exit_state);
            } else {
                runFastLoopSeparate(true, false, ll_entries, of_entries, ml_entries, ctx, &exit_state);
            }
        }
    }
    return finishExactTail(ll_entries, of_entries, ml_entries, ctx, exit_state);
}

/// Execute all remaining sequences in a compressed block against contiguous
/// literals (`literals_ptr[0..regenerated_size]`).
///
/// `lit_wildcopy_limit_len` must satisfy:
/// - `lit_wildcopy_limit_len <= regenerated_size`
/// - When `has_lit_wildcopy_padding` is true, `literals_ptr[0 .. lit_wildcopy_limit_len + 32]`
///   is readable memory.
pub inline fn execute(
    comptime Hooks: type,
    comptime allow_wildcopy: bool,
    ll_entries: [*]const Symbol,
    of_entries: [*]const Symbol,
    ml_entries: [*]const Symbol,
    literals_ptr: [*]const u8,
    regenerated_size: usize,
    lit_wildcopy_limit_len: usize,
    has_lit_wildcopy_padding: bool,
    output: []u8,
    written: *usize,
    frame_output_start: usize,
    reader_ptr: *bit_reader.Reader,
    remaining_ptr: *usize,
    ll_state_ptr: *usize,
    ml_state_ptr: *usize,
    of_state_ptr: *usize,
    repeated_offsets_ptr: *[3]usize,
) Error!void {
    return executeImpl(
        Hooks,
        allow_wildcopy,
        ll_entries,
        of_entries,
        ml_entries,
        literals_ptr,
        regenerated_size,
        lit_wildcopy_limit_len,
        has_lit_wildcopy_padding,
        output,
        written,
        frame_output_start,
        reader_ptr,
        remaining_ptr,
        ll_state_ptr,
        ml_state_ptr,
        of_state_ptr,
        repeated_offsets_ptr,
    );
}

inline fn executeImpl(
    comptime Hooks: type,
    comptime allow_wildcopy: bool,
    ll_entries: [*]const Symbol,
    of_entries: [*]const Symbol,
    ml_entries: [*]const Symbol,
    literals_ptr: [*]const u8,
    regenerated_size: usize,
    lit_wildcopy_limit_len: usize,
    has_lit_wildcopy_padding: bool,
    output: []u8,
    written: *usize,
    frame_output_start: usize,
    reader_ptr: *bit_reader.Reader,
    remaining_ptr: *usize,
    ll_state_ptr: *usize,
    ml_state_ptr: *usize,
    of_state_ptr: *usize,
    repeated_offsets_ptr: *[3]usize,
) Error!void {
    std.debug.assert(lit_wildcopy_limit_len <= regenerated_size);
    var reader = reader_ptr.*;
    var rem = remaining_ptr.*;
    var ll_state = ll_state_ptr.*;
    var ml_state = ml_state_ptr.*;
    var of_state = of_state_ptr.*;
    var rep = repeated_offsets_ptr.*;
    var out_cursor = written.*;
    var lit_offset: usize = 0;
    defer {
        written.* = out_cursor;
        reader_ptr.* = reader;
        remaining_ptr.* = rem;
        ll_state_ptr.* = ll_state;
        ml_state_ptr.* = ml_state;
        of_state_ptr.* = of_state;
        repeated_offsets_ptr.* = rep;
    }

    if (comptime allow_wildcopy) {
        // Require >= 14 bytes before `ptr` so both a rare mid-sequence reload
        // (<= 6 bytes) and an end-of-sequence reload (<= 8 bytes) stay strictly
        // in bounds of `reader.bytes`.
        const end_byte = (reader.remaining_bits + 7) >> 3;
        if (has_lit_wildcopy_padding and rem > 1 and end_byte >= 22 and output.len >= 32) {
            const bytes_base = reader.bytes.ptr;
            const limit_ptr = bytes_base + 14;
            var ptr = bytes_base + (end_byte - 8);
            var bits_left: usize = 64 - (end_byte * 8 - reader.remaining_bits);

            const frame_start = output.ptr + frame_output_start;
            const o_wildcopy_limit = output.ptr + (output.len - 32);
            const lit_wildcopy_limit = literals_ptr + lit_wildcopy_limit_len;
            var op = output.ptr + out_cursor;
            var lit_ptr = literals_ptr;

            if (@intFromPtr(op) <= @intFromPtr(o_wildcopy_limit)) {
                var bits: u64 = std.mem.readInt(u64, ptr[0..8], .little);
                while (rem > 1 and @intFromPtr(ptr) >= @intFromPtr(limit_ptr)) {
                    rem -= 1;

                    Hooks.observeFastStep();

                    const of_ptr = &of_entries[of_state];
                    const ml_ptr = &ml_entries[ml_state];
                    const ll_ptr = &ll_entries[ll_state];

                    const of_ab: usize = of_ptr.additional_bits;
                    const ml_ab: usize = ml_ptr.additional_bits;
                    const ll_ab: usize = ll_ptr.additional_bits;

                    var match_offset: usize = undefined;
                    var match_len: usize = ml_ptr.base;
                    var literal_len: usize = ll_ptr.base;

                    // At loop entry bits_left is always in 57..64, and max FSE
                    // transition sum is 9 + 9 + 8 = 26. When of_ab + ml_ab + ll_ab <= 31
                    // (~99.9% of sequences), no mid-sequence reload is ever needed,
                    // keeping a single SSA `bits` value and zero dependency on bits_left.
                    if (of_ab + ml_ab + ll_ab <= 31) {
                        bits_left -= of_ab;
                        const of_extra = extractBits(bits, bits_left, of_ab);

                        if (ml_ab != 0) {
                            bits_left -= ml_ab;
                            match_len += extractBits(bits, bits_left, ml_ab);
                        }
                        if (ll_ab != 0) {
                            bits_left -= ll_ab;
                            literal_len += extractBits(bits, bits_left, ll_ab);
                        }

                        const of_base: usize = of_ptr.base;
                        if (of_ab > 1) Hooks.observeDirectOffset(literal_len, match_len);
                        match_offset = try resolveOffset(of_base, @intCast(of_ab), of_extra, literal_len, &rep);
                    } else {
                        @branchHint(.unlikely);
                        bits_left -= of_ab;
                        const of_extra = extractBits(bits, bits_left, of_ab);

                        if (ml_ab != 0) {
                            bits_left -= ml_ab;
                            match_len += extractBits(bits, bits_left, ml_ab);
                        }

                        const consumed_mid = 64 - bits_left;
                        ptr -= consumed_mid >> 3;
                        bits_left += consumed_mid & ~@as(usize, 7);
                        bits = std.mem.readInt(u64, ptr[0..8], .little);

                        if (ll_ab != 0) {
                            bits_left -= ll_ab;
                            literal_len += extractBits(bits, bits_left, ll_ab);
                        }

                        const of_base: usize = of_ptr.base;
                        if (of_ab > 1) Hooks.observeDirectOffset(literal_len, match_len);
                        match_offset = try resolveOffset(of_base, @intCast(of_ab), of_extra, literal_len, &rep);
                    }

                    // Step 4: Update all 3 FSE states and reload next iteration's
                    // `bits` BEFORE literal/match copies to hide load latency.
                    const ll_sb: usize = ll_ptr.state_bits;
                    bits_left -= ll_sb;
                    ll_state = @as(usize, ll_ptr.next_state) + extractBits(bits, bits_left, ll_sb);

                    const ml_sb: usize = ml_ptr.state_bits;
                    bits_left -= ml_sb;
                    ml_state = @as(usize, ml_ptr.next_state) + extractBits(bits, bits_left, ml_sb);

                    const of_sb: usize = of_ptr.state_bits;
                    bits_left -= of_sb;
                    of_state = @as(usize, of_ptr.next_state) + extractBits(bits, bits_left, of_sb);

                    const consumed_end = 64 - bits_left;
                    ptr -= consumed_end >> 3;
                    bits_left += consumed_end & ~@as(usize, 7);
                    bits = std.mem.readInt(u64, ptr[0..8], .little);

                    // Step 5: Bounds guard for 32-byte wildcopy margin.
                    const o_lit_end = op + literal_len;
                    const o_match_end = o_lit_end + match_len;
                    const lit_next = lit_ptr + literal_len;
                    const out_of_fast_bounds = if (comptime @bitSizeOf(usize) >= 64)
                        @intFromPtr(lit_next) > @intFromPtr(lit_wildcopy_limit) or
                            @intFromPtr(o_match_end) > @intFromPtr(o_wildcopy_limit)
                    else
                        literal_len > (@intFromPtr(lit_wildcopy_limit) - @intFromPtr(lit_ptr)) or
                            literal_len + match_len > (@intFromPtr(o_wildcopy_limit) - @intFromPtr(op));
                    if (out_of_fast_bounds) {
                        @branchHint(.unlikely);
                        out_cursor = @intFromPtr(op) - @intFromPtr(output.ptr);
                        lit_offset = @intFromPtr(lit_ptr) - @intFromPtr(literals_ptr);
                        reader.remaining_bits = (@intFromPtr(ptr) - @intFromPtr(bytes_base)) * 8 + bits_left;
                        try executeExactSequence(
                            literals_ptr,
                            regenerated_size,
                            output,
                            &out_cursor,
                            frame_output_start,
                            std.math.maxInt(usize),
                            &.{},
                            0,
                            &lit_offset,
                            literal_len,
                            match_offset,
                            match_len,
                        );
                        op = output.ptr + out_cursor;
                        lit_ptr = literals_ptr + lit_offset;
                        break;
                    }

                    // Step 6: Literals — unconditional 16B copy + >16 wildcopy.
                    if (literal_len <= 16) Hooks.observeShortLiteral();
                    Hooks.observeRawWildcopy();
                    copy16(op, lit_ptr);
                    if (literal_len > 16) {
                        @branchHint(.unlikely);
                        wildcopy16(op + 16, lit_ptr + 16, literal_len - 16);
                    }
                    lit_ptr = lit_next;

                    // Step 7: Validate offset against frame history.
                    const available = @intFromPtr(o_lit_end) - @intFromPtr(frame_start);
                    if (match_offset -% 1 >= available) {
                        @branchHint(.unlikely);
                        out_cursor = @intFromPtr(o_lit_end) - @intFromPtr(output.ptr);
                        lit_offset = @intFromPtr(lit_ptr) - @intFromPtr(literals_ptr);
                        reader.remaining_bits = (@intFromPtr(ptr) - @intFromPtr(bytes_base)) * 8 + bits_left;
                        return error.InvalidMatch;
                    }

                    // Step 8: Match copy — unconditional 16B + >16 wildcopy for offset >= 16,
                    // inline cold overlapCopy8 + wildcopy8 for short offsets (< 16).
                    if (match_offset < 16) {
                        @branchHint(.unlikely);
                        copyShortOffsetWildcopy(o_lit_end, match_offset, match_len);
                    } else {
                        const match_ptr: [*]const u8 = o_lit_end - match_offset;
                        copy16(o_lit_end, match_ptr);
                        if (match_len > 16) {
                            @branchHint(.unlikely);
                            wildcopy16(o_lit_end + 16, match_ptr + 16, match_len - 16);
                        }
                    }
                    op = o_match_end;
                }

                out_cursor = @intFromPtr(op) - @intFromPtr(output.ptr);
                lit_offset = @intFromPtr(lit_ptr) - @intFromPtr(literals_ptr);
                reader.remaining_bits = (@intFromPtr(ptr) - @intFromPtr(bytes_base)) * 8 + bits_left;
            }
        }
    }

    // Exact-bounds tail loop (final ~3-5 sequences, unsized output, or near-end).
    while (rem > 0) {
        const ll_entry = ll_entries[ll_state];
        const of_entry = of_entries[of_state];
        const ml_entry = ml_entries[ml_state];
        rem -= 1;

        const of_ab = of_entry.additional_bits;
        const ml_ab = ml_entry.additional_bits;
        const ll_ab = ll_entry.additional_bits;
        const of_extra = try reader.readSequenceField(of_ab);
        const ml_extra = try reader.readSequenceField(ml_ab);
        const ll_extra = try reader.readSequenceField(ll_ab);
        if (rem != 0) {
            const ll_delta = try reader.readSequenceField(ll_entry.state_bits);
            const ml_delta = try reader.readSequenceField(ml_entry.state_bits);
            const of_delta = try reader.readSequenceField(of_entry.state_bits);
            ll_state = @as(usize, ll_entry.next_state) + ll_delta;
            ml_state = @as(usize, ml_entry.next_state) + ml_delta;
            of_state = @as(usize, of_entry.next_state) + of_delta;
        } else {
            try reader.expectEnd();
        }

        const literal_len = @as(usize, ll_entry.base) + ll_extra;
        const match_len = @as(usize, ml_entry.base) + ml_extra;
        const match_offset = try resolveOffset(
            @as(usize, of_entry.base),
            of_ab,
            of_extra,
            literal_len,
            &rep,
        );
        try executeExactSequence(
            literals_ptr,
            regenerated_size,
            output,
            &out_cursor,
            frame_output_start,
            std.math.maxInt(usize),
            &.{},
            0,
            &lit_offset,
            literal_len,
            match_offset,
            match_len,
        );
    }

    if (regenerated_size < lit_offset) return error.CorruptFrame;
    const last_literals = regenerated_size - lit_offset;
    if (output.len - out_cursor < last_literals) return error.OutputTooSmall;
    if (last_literals != 0) {
        @memcpy(output[out_cursor..][0..last_literals], literals_ptr[lit_offset..][0..last_literals]);
        out_cursor += last_literals;
    }
}

test "Zstd fast executor short-offset wildcopy and bounded window contracts" {
    // 256-byte bitstream with sentinel 0x01 at top bit -> 2040 zero bits.
    var bit_bytes = [_]u8{0} ** 256;
    bit_bytes[255] = 0x01;

    var lit_buf: [128]u8 = undefined;
    for (&lit_buf, 0..) |*b, i| b.* = @intCast((i * 17 + 5) & 0xff);

    // Exercise every short offset 1..16 (and 24) through `runFastLoopSeparate`
    // with match_len = 40 so both overlapCopy8 and wildcopy8/wildcopy16 run.
    for ([_]usize{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 12, 15, 16, 24 }) |off| {
        const ll_tbl = [_]Symbol{.{ .base = 0, .additional_bits = 0, .next_state = 0, .state_bits = 0 }};
        const ml_tbl = [_]Symbol{.{ .base = 40, .additional_bits = 0, .next_state = 0, .state_bits = 0 }};
        // of_ab = 2, of_base = off -> direct offset = off + 0 (2 zero extra bits).
        const of_tbl = [_]Symbol{.{ .base = @intCast(off), .additional_bits = 2, .next_state = 0, .state_bits = 0 }};

        var out: [512]u8 = @splat(0xaa);
        var expected: [512]u8 = @splat(0xaa);
        const seed: usize = 32;
        @memcpy(out[0..seed], lit_buf[0..seed]);
        @memcpy(expected[0..seed], lit_buf[0..seed]);

        // 4 sequences x 40 bytes = 160 bytes (first 3 hit fast wildcopy loop, last hits tail).
        const seqs: usize = 4;
        var exp_pos: usize = seed;
        for (0..seqs) |_| {
            for (0..40) |_| {
                expected[exp_pos] = expected[exp_pos - off];
                exp_pos += 1;
            }
        }

        // Exact padding needed for 4 sequences x 2 extra bits + 1 sentinel bit = 9 bits;
        // use 64 bytes with 2-bit-per-seq bitstream so `end_byte >= 22` triggers fast loop.
        var stream = [_]u8{0} ** 32;
        stream[31] = 0x01; // 248 zero bits; consume 4 * 2 = 8 bits -> leave 240 zero bits?
        // Instead use exact bit count: 16 sequences x 12 bits = 192 bits = 24 bytes -> 25 bytes with sentinel 0x01.
        var exact_stream = [_]u8{0} ** 25;
        exact_stream[24] = 0x01;
        const exact_of = [_]Symbol{.{ .base = @intCast(off), .additional_bits = 12, .next_state = 0, .state_bits = 0 }};
        var out2: [1024]u8 = @splat(0xbb);
        var exp2: [1024]u8 = @splat(0xbb);
        @memcpy(out2[0..seed], lit_buf[0..seed]);
        @memcpy(exp2[0..seed], lit_buf[0..seed]);
        var exp2_pos: usize = seed;
        for (0..16) |_| {
            for (0..40) |_| {
                exp2[exp2_pos] = exp2[exp2_pos - off];
                exp2_pos += 1;
            }
        }
        var ctx: ExecContext = .{
            .literals_ptr = &lit_buf,
            .regenerated_size = 0,
            .lit_wildcopy_limit_len = 0,
            .has_lit_wildcopy_padding = true,
            .output = &out2,
            .written = seed,
            .frame_output_start = 0,
            .reader = try bit_reader.Reader.init(&exact_stream),
            .remaining = 16,
            .ll_state = 0,
            .ml_state = 0,
            .of_state = 0,
            .repeated_offsets = .{ 1, 4, 8 },
        };
        try executeSeparate(true, &ll_tbl, &exact_of, &ml_tbl, &ctx);
        try std.testing.expectEqual(exp2_pos, ctx.written);
        try std.testing.expectEqualSlices(u8, exp2[0..exp2_pos], out2[0..ctx.written]);
        _ = .{ &bit_bytes, &of_tbl, &out, &stream, exp_pos };
    }

    // Verify bounded_window rejects offset > window_limit even when local_avail > offset.
    var exact_stream = [_]u8{0} ** 25;
    exact_stream[24] = 0x01;
    const ll_tbl = [_]Symbol{.{ .base = 0, .additional_bits = 0, .next_state = 0, .state_bits = 0 }};
    const ml_tbl = [_]Symbol{.{ .base = 8, .additional_bits = 0, .next_state = 0, .state_bits = 0 }};
    const of_tbl = [_]Symbol{.{ .base = 25, .additional_bits = 12, .next_state = 0, .state_bits = 0 }};
    var out_win: [512]u8 = @splat(0x33);
    var ctx_ok: ExecContext = .{
        .literals_ptr = &lit_buf,
        .regenerated_size = 0,
        .lit_wildcopy_limit_len = 0,
        .has_lit_wildcopy_padding = true,
        .output = &out_win,
        .written = 64,
        .frame_output_start = 0,
        .window_limit = 25,
        .reader = try bit_reader.Reader.init(&exact_stream),
        .remaining = 16,
        .ll_state = 0,
        .ml_state = 0,
        .of_state = 0,
        .repeated_offsets = .{ 1, 4, 8 },
    };
    try executeSeparate(true, &ll_tbl, &of_tbl, &ml_tbl, &ctx_ok);
    try std.testing.expectEqual(@as(usize, 64 + 16 * 8), ctx_ok.written);

    var ctx_bad = ctx_ok;
    ctx_bad.written = 64;
    ctx_bad.window_limit = 24;
    ctx_bad.reader = try bit_reader.Reader.init(&exact_stream);
    ctx_bad.remaining = 16;
    try std.testing.expectError(error.InvalidMatch, executeSeparate(true, &ll_tbl, &of_tbl, &ml_tbl, &ctx_bad));
}

test "Zstd fast executor ring history handles contiguous, wrapped, and overlapping matches" {
    var ring: [128]u8 = undefined;
    for (&ring, 0..) |*b, i| b.* = @intCast((i * 31 + 7) & 0xff);
    // Logical history order when ring_oldest = 100:
    // ring[100..128] (28 oldest bytes) followed by ring[0..100] (100 newest bytes).
    const oldest: usize = 100;
    var linear_hist: [128]u8 = undefined;
    @memcpy(linear_hist[0..28], ring[100..128]);
    @memcpy(linear_hist[28..128], ring[0..100]);

    var lit_buf = [_]u8{0} ** 64;
    // Test:
    // 1. off = 40, ml = 20 (contiguous in ring[60..80], contig_avail = 68 >= 52 -> fast path)
    // 2. off = 110, ml = 24 (wraps ring[118..128] + ring[0..14] -> cold wrap path)
    // 3. off = 6, ml = 36 (first sequence starts at local_avail=0, seed_len=6 from ring, rem=30 overlapping into block!)
    for ([_]struct { off: usize, ml: usize }{
        .{ .off = 40, .ml = 20 },
        .{ .off = 110, .ml = 24 },
        .{ .off = 6, .ml = 36 },
        .{ .off = 18, .ml = 40 },
    }) |tc| {
        var exact_stream = [_]u8{0} ** 25;
        exact_stream[24] = 0x01; // 16 * 12 = 192 bits
        const ll_tbl = [_]Symbol{.{ .base = 0, .additional_bits = 0, .next_state = 0, .state_bits = 0 }};
        const ml_tbl = [_]Symbol{.{ .base = @intCast(tc.ml), .additional_bits = 0, .next_state = 0, .state_bits = 0 }};
        const of_tbl = [_]Symbol{.{ .base = @intCast(tc.off), .additional_bits = 12, .next_state = 0, .state_bits = 0 }};

        var out: [1024]u8 = @splat(0xcc);
        var ctx: ExecContext = .{
            .literals_ptr = &lit_buf,
            .regenerated_size = 0,
            .lit_wildcopy_limit_len = 0,
            .has_lit_wildcopy_padding = true,
            .output = &out,
            .written = 0,
            .frame_output_start = 0,
            .ring_history = &ring,
            .ring_oldest = oldest,
            .reader = try bit_reader.Reader.init(&exact_stream),
            .remaining = 16,
            .ll_state = 0,
            .ml_state = 0,
            .of_state = 0,
            .repeated_offsets = .{ 1, 4, 8 },
        };
        try executeSeparate(true, &ll_tbl, &of_tbl, &ml_tbl, &ctx);

        // Build reference output against linear_hist ++ expected_out.
        var ref_all: [128 + 1024]u8 = undefined;
        @memcpy(ref_all[0..128], &linear_hist);
        var ref_pos: usize = 128;
        for (0..16) |_| {
            for (0..tc.ml) |_| {
                ref_all[ref_pos] = ref_all[ref_pos - tc.off];
                ref_pos += 1;
            }
        }
        const total = 16 * tc.ml;
        try std.testing.expectEqual(total, ctx.written);
        try std.testing.expectEqualSlices(u8, ref_all[128 .. 128 + total], out[0..total]);
    }

    // Offset exceeding ring_history.len at local_avail = 0 must return InvalidMatch.
    var exact_stream = [_]u8{0} ** 25;
    exact_stream[24] = 0x01;
    const ll_tbl = [_]Symbol{.{ .base = 0, .additional_bits = 0, .next_state = 0, .state_bits = 0 }};
    const ml_tbl = [_]Symbol{.{ .base = 8, .additional_bits = 0, .next_state = 0, .state_bits = 0 }};
    const of_tbl = [_]Symbol{.{ .base = 129, .additional_bits = 12, .next_state = 0, .state_bits = 0 }};
    var out_bad: [512]u8 = @splat(0xdd);
    var ctx_bad: ExecContext = .{
        .literals_ptr = &lit_buf,
        .regenerated_size = 0,
        .lit_wildcopy_limit_len = 0,
        .has_lit_wildcopy_padding = true,
        .output = &out_bad,
        .written = 0,
        .frame_output_start = 0,
        .ring_history = &ring,
        .ring_oldest = oldest,
        .reader = try bit_reader.Reader.init(&exact_stream),
        .remaining = 16,
        .ll_state = 0,
        .ml_state = 0,
        .of_state = 0,
        .repeated_offsets = .{ 1, 4, 8 },
    };
    try std.testing.expectError(error.InvalidMatch, executeSeparate(true, &ll_tbl, &of_tbl, &ml_tbl, &ctx_bad));
}

test "Zstd fast executor handles lowered fast-loop boundary and short single-register tail" {
    // 1. Test `end_byte` in 16..22 (exercises the lowered `bytes_base + 8` fast-loop entry
    //    and handoff into `finishExactTail` single-register `<= 64`-bit loop).
    var lit_buf: [256]u8 = undefined;
    for (&lit_buf, 0..) |*b, i| b.* = @truncate(i *% 29 +% 3);

    for ([_]usize{ 16, 17, 18, 20, 21, 22 }) |stream_bytes| {
        var stream: [32]u8 = @splat(0);
        // Put 1-bit sentinel at bit 0 of the last byte -> (stream_bytes - 1) * 8 bits available.
        stream[stream_bytes - 1] = 0x01;
        const total_bits = (stream_bytes - 1) * 8;
        // Each sequence consumes 8 additional offset bits (of_ab = 8, ll_ab = 0, ml_ab = 0, state_bits = 0).
        const seq_count = total_bits / 8;
        const ll_tbl = [_]Symbol{.{ .base = 1, .additional_bits = 0, .next_state = 0, .state_bits = 0 }};
        const ml_tbl = [_]Symbol{.{ .base = 3, .additional_bits = 0, .next_state = 0, .state_bits = 0 }};
        const of_tbl = [_]Symbol{.{ .base = 4, .additional_bits = 8, .next_state = 0, .state_bits = 0 }};

        var out: [512]u8 = @splat(0xee);
        @memcpy(out[0..8], "ABCDEFGH");
        var ctx: ExecContext = .{
            .literals_ptr = &lit_buf,
            .regenerated_size = seq_count,
            .lit_wildcopy_limit_len = seq_count,
            .has_lit_wildcopy_padding = false,
            .output = &out,
            .written = 8,
            .frame_output_start = 0,
            .reader = try bit_reader.Reader.init(stream[0..stream_bytes]),
            .remaining = seq_count,
            .ll_state = 0,
            .ml_state = 0,
            .of_state = 0,
            .repeated_offsets = .{ 1, 4, 8 },
        };
        try executeSeparate(true, &ll_tbl, &of_tbl, &ml_tbl, &ctx);
        try std.testing.expectEqual(@as(usize, 8 + seq_count * 4), ctx.written);

        var expected: [512]u8 = @splat(0xee);
        @memcpy(expected[0..8], "ABCDEFGH");
        var pos: usize = 8;
        for (0..seq_count) |s| {
            expected[pos] = lit_buf[s];
            pos += 1;
            for (0..3) |_| {
                expected[pos] = expected[pos - 4];
                pos += 1;
            }
        }
        try std.testing.expectEqualSlices(u8, expected[0..pos], out[0..pos]);
    }

    // 2. Test short streams strictly inside `finishExactTail` single-register `<= 64`-bit loop
    //    (1..8 sequences consuming 8 bits each = 8..64 bits), plus truncated/extra-bit errors.
    const ll_tbl = [_]Symbol{.{ .base = 1, .additional_bits = 0, .next_state = 0, .state_bits = 0 }};
    const ml_tbl = [_]Symbol{.{ .base = 3, .additional_bits = 0, .next_state = 0, .state_bits = 0 }};
    const of_tbl = [_]Symbol{.{ .base = 4, .additional_bits = 8, .next_state = 0, .state_bits = 0 }};
    for ([_]usize{ 1, 2, 4, 7, 8 }) |seq_count| {
        var stream: [10]u8 = @splat(0);
        stream[seq_count] = 0x01; // exact `seq_count * 8` bits
        var out: [128]u8 = @splat(0xdd);
        @memcpy(out[0..8], "12345678");
        var ctx: ExecContext = .{
            .literals_ptr = &lit_buf,
            .regenerated_size = seq_count,
            .lit_wildcopy_limit_len = seq_count,
            .has_lit_wildcopy_padding = false,
            .output = &out,
            .written = 8,
            .frame_output_start = 0,
            .reader = try bit_reader.Reader.init(stream[0 .. seq_count + 1]),
            .remaining = seq_count,
            .ll_state = 0,
            .ml_state = 0,
            .of_state = 0,
            .repeated_offsets = .{ 1, 4, 8 },
        };
        try executeSeparate(true, &ll_tbl, &of_tbl, &ml_tbl, &ctx);
        try std.testing.expectEqual(@as(usize, 8 + seq_count * 4), ctx.written);

        // Truncated (one extra sequence requested) -> TruncatedFrame.
        var ctx_trunc = ctx;
        ctx_trunc.written = 8;
        ctx_trunc.regenerated_size = seq_count + 1;
        ctx_trunc.lit_wildcopy_limit_len = seq_count + 1;
        ctx_trunc.reader = try bit_reader.Reader.init(stream[0 .. seq_count + 1]);
        ctx_trunc.remaining = seq_count + 1;
        try std.testing.expectError(error.TruncatedFrame, executeSeparate(true, &ll_tbl, &of_tbl, &ml_tbl, &ctx_trunc));

        // Leftover trailing bits (one fewer sequence requested) -> CorruptFrame.
        if (seq_count > 1) {
            var ctx_extra = ctx;
            ctx_extra.written = 8;
            ctx_extra.regenerated_size = seq_count - 1;
            ctx_extra.lit_wildcopy_limit_len = seq_count - 1;
            ctx_extra.reader = try bit_reader.Reader.init(stream[0 .. seq_count + 1]);
            ctx_extra.remaining = seq_count - 1;
            try std.testing.expectError(error.CorruptFrame, executeSeparate(true, &ll_tbl, &of_tbl, &ml_tbl, &ctx_extra));
        }
    }
}
