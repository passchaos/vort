const std = @import("std");
const builtin = @import("builtin");
const bit_reader = @import("../sequence/bit_reader.zig");
const reservoir = @import("huffman_reservoir.zig");
const abi = @import("huffman_x2_abi.zig");

const default_text_section = switch (builtin.object_format) {
    .elf => ".text",
    .macho => "__TEXT,__text",
    .coff => ".text",
    else => ".text",
};

pub const wide_text_section = switch (builtin.object_format) {
    .elf => ".vort_zstd_huffman_wide_x2",
    .macho => "__TEXT,__vort_zstd_hwx2",
    .coff => ".text$vort_zstd_huffman_wide_x2",
    else => ".text",
};

pub const Entry = packed struct(u32) {
    bit_count: u8,
    symbol_count: u8,
    sequence: u16,
};

pub fn Table(comptime target_bits: u4) type {
    return struct {
        pub const bit_width = target_bits;
        pub const len = @as(usize, 1) << target_bits;
        const text_section = if (target_bits == 14) wide_text_section else default_text_section;
        entries: [len]Entry,

        pub noinline fn buildComplete(self: *@This(), tree: anytype) linksection(text_section) bool {
            const table_log: u4 = tree.max_bit_count;
            if (table_log == 0 or table_log > target_bits) return false;
            const baseline: u5 = @as(u5, table_log) + 1;
            const nodes = tree.nodes[0 .. @as(usize, tree.symbol_count_minus_one) + 1];
            var counts: [16]usize = @splat(0);
            var max_weight: u4 = 0;
            for (nodes) |node| {
                if (node.weight == 0 or node.weight > table_log) return false;
                counts[node.weight] += 1;
                max_weight = @max(max_weight, node.weight);
            }
            if (max_weight == 0) return false;

            var rank_start: [18]usize = @splat(0);
            var symbol_count: usize = 0;
            for (1..@as(usize, max_weight) + 1) |weight| {
                rank_start[weight] = symbol_count;
                symbol_count += counts[weight];
            }
            rank_start[@as(usize, max_weight) + 1] = symbol_count;
            if (symbol_count != nodes.len) return false;

            var rank_values: [@as(usize, target_bits) + 1][16]usize = @splat(@splat(0));
            const rescale: i8 = @as(i8, target_bits) - @as(i8, table_log) - 1;
            var next_value: usize = 0;
            for (1..@as(usize, max_weight) + 1) |weight| {
                rank_values[0][weight] = next_value;
                const shift: u4 = @intCast(@as(i8, @intCast(weight)) + rescale);
                next_value += counts[weight] << shift;
            }
            if (next_value != len) return false;
            const min_bits: u4 = @intCast(baseline - max_weight);
            if (@as(u5, min_bits) * 2 > target_bits) return false;
            for (min_bits..@as(usize, target_bits - min_bits) + 1) |consumed| {
                for (1..@as(usize, max_weight) + 1) |weight|
                    rank_values[consumed][weight] = rank_values[0][weight] >> @intCast(consumed);
            }

            const scale_log: i8 = @as(i8, baseline) - @as(i8, target_bits);
            for (1..@as(usize, max_weight) + 1) |weight| {
                const begin = rank_start[weight];
                const end = rank_start[weight + 1];
                const first_bits: u4 = @intCast(baseline - @as(u5, @intCast(weight)));
                if (target_bits - first_bits >= min_bits) {
                    const subtable_len = @as(usize, 1) << (target_bits - first_bits);
                    var start = rank_values[0][weight];
                    var min_second_weight: i8 = @as(i8, first_bits) + scale_log;
                    if (min_second_weight < 1) min_second_weight = 1;
                    for (nodes[begin..end]) |first| {
                        if (start > len or subtable_len > len - start) return false;
                        fillLevel2(self.entries[start..][0..subtable_len], first_bits, @intCast(min_second_weight), max_weight, &rank_values[first_bits], &rank_start, nodes, baseline, first.symbol);
                        start += subtable_len;
                    }
                } else {
                    fillSymbols(self.entries[rank_values[0][weight]..], nodes[begin..end], first_bits, target_bits, 0, 1);
                }
            }
            return true;
        }

        inline fn lookup(self: *const @This(), bits: usize) Entry {
            return self.entries[bits];
        }

        fn fillLevel2(table: []Entry, first_bits: u4, min_weight: u4, max_weight: u4, rank_values: *const [16]usize, rank_start: *const [18]usize, nodes: anytype, baseline: u5, first_symbol: u8) linksection(text_section) void {
            if (min_weight > 1) {
                const one_symbol_len = rank_values[min_weight];
                fillEntries(table[0..one_symbol_len], .{ .sequence = first_symbol, .bit_count = first_bits, .symbol_count = 1 });
            }
            for (min_weight..@as(usize, max_weight) + 1) |weight| {
                const second_bits: u4 = @intCast(baseline - @as(u5, @intCast(weight)));
                fillSymbols(table[rank_values[weight]..], nodes[rank_start[weight]..rank_start[weight + 1]], first_bits + second_bits, target_bits, first_symbol, 2);
            }
        }

        fn fillSymbols(table: []Entry, nodes: anytype, bit_count: u4, table_bits: u4, first_symbol: u8, symbol_count: u8) linksection(text_section) void {
            const repeat = @as(usize, 1) << (table_bits - bit_count);
            var offset: usize = 0;
            for (nodes) |node| {
                fillEntries(table[offset..][0..repeat], .{
                    .sequence = if (symbol_count == 1) node.symbol else @as(u16, first_symbol) | (@as(u16, node.symbol) << 8),
                    .bit_count = bit_count,
                    .symbol_count = symbol_count,
                });
                offset += repeat;
            }
        }

        inline fn fillEntries(dest: []Entry, entry: Entry) void {
            var index: usize = 0;
            while (dest.len - index >= 8) : (index += 8) {
                const wide: *align(1) [8]Entry = @ptrCast(dest[index..].ptr);
                wide.* = @splat(entry);
            }
            while (index < dest.len) : (index += 1) dest[index] = entry;
        }
    };
}

pub const X2Table = Table(11);

pub fn decodeWithTable(tree: anytype, streams: [4][]const u8, lookup: *const Table(11), dest: []u8) !void {
    return decode(tree, streams, lookup, dest);
}

fn decode(tree: anytype, streams: [4][]const u8, lookup: *const Table(11), dest: []u8) !void {
    const segment_len = (dest.len + 3) / 4;
    var readers = [4]bit_reader.Reader{
        try bit_reader.Reader.init(streams[0]),
        try bit_reader.Reader.init(streams[1]),
        try bit_reader.Reader.init(streams[2]),
        try bit_reader.Reader.init(streams[3]),
    };
    var positions = [4]usize{ 0, segment_len, segment_len * 2, segment_len * 3 };
    const ends = [4]usize{ segment_len, segment_len * 2, segment_len * 3, dest.len };
    if (readers[0].available() > 56 and readers[1].available() > 56 and readers[2].available() > 56 and readers[3].available() > 56)
        ReservoirDecoder.run(&readers, &positions, ends, lookup, dest);

    for (0..4) |stream_index| {
        var cursor = readers[stream_index];
        var position = positions[stream_index];
        const end = ends[stream_index];
        while (end - position >= 2 and cursor.available() >= Table(11).bit_width) {
            const entry = lookup.lookup(cursor.peekBulkHuffman(Table(11).bit_width));
            std.mem.writeInt(u16, dest[position..][0..2], entry.sequence, .little);
            cursor.skipBulkHuffman(entry.bit_count);
            position += entry.symbol_count;
        }
        while (position < end) : (position += 1) dest[position] = try readCold(&cursor, tree);
        try cursor.expectEnd();
    }
}

fn decodeWide(tree: anytype, streams: [4][]const u8, lookup: *const Table(14), dest: []u8) linksection(wide_text_section) !void {
    const segment_len = (dest.len + 3) / 4;
    var readers = [4]bit_reader.Reader{
        try bit_reader.Reader.init(streams[0]),
        try bit_reader.Reader.init(streams[1]),
        try bit_reader.Reader.init(streams[2]),
        try bit_reader.Reader.init(streams[3]),
    };
    var positions = [4]usize{ 0, segment_len, segment_len * 2, segment_len * 3 };
    const ends = [4]usize{ segment_len, segment_len * 2, segment_len * 3, dest.len };
    if (readers[0].available() > 56 and readers[1].available() > 56 and readers[2].available() > 56 and readers[3].available() > 56)
        WideReservoirDecoder.run(&readers, &positions, ends, lookup, dest);

    for (0..4) |stream_index| {
        var cursor = readers[stream_index];
        var position = positions[stream_index];
        const end = ends[stream_index];
        while (end - position >= 2 and cursor.available() >= Table(14).bit_width) {
            const entry = lookup.lookup(cursor.peekBulkHuffman(Table(14).bit_width));
            std.debug.assert(entry.symbol_count == 2);
            std.mem.writeInt(u16, dest[position..][0..2], entry.sequence, .little);
            cursor.skipBulkHuffman(entry.bit_count);
            position += entry.symbol_count;
        }
        while (position < end) : (position += 1) dest[position] = try readCold(&cursor, tree);
        try cursor.expectEnd();
    }
}

const ReservoirDecoder = if (builtin.cpu.arch.isWasm()) struct {
    noinline fn run(readers: *[4]bit_reader.Reader, positions: *[4]usize, ends: [4]usize, lookup: *const Table(11), dest: []u8) void {
        decodeReservoirImpl(readers, positions, ends, lookup, dest);
    }
} else struct {
    noinline fn run(readers: *[4]bit_reader.Reader, positions: *[4]usize, ends: [4]usize, lookup: *const Table(11), dest: []u8) align(64) void {
        decodeReservoirImpl(readers, positions, ends, lookup, dest);
    }
};

const WideReservoirDecoder = if (builtin.cpu.arch.isWasm()) struct {
    noinline fn run(readers: *[4]bit_reader.Reader, positions: *[4]usize, ends: [4]usize, lookup: *const Table(14), dest: []u8) linksection(wide_text_section) void {
        decodeWideReservoirImpl(readers, positions, ends, lookup, dest);
    }
} else struct {
    noinline fn run(readers: *[4]bit_reader.Reader, positions: *[4]usize, ends: [4]usize, lookup: *const Table(14), dest: []u8) align(64) linksection(wide_text_section) void {
        decodeWideReservoirImpl(readers, positions, ends, lookup, dest);
    }
};

const use_x86_64_bmi2_asm = builtin.cpu.arch == .x86_64 and
    builtin.zig_backend == .stage2_llvm and
    std.Target.x86.featureSetHas(builtin.cpu.features, .bmi) and
    std.Target.x86.featureSetHas(builtin.cpu.features, .bmi2);

const Asm4X2LoopState = extern struct {
    ip: [4][*]const u8,
    op: [4][*]u8,
    bits: [4]u64,
    dtable: [*]const Entry,
    steps: usize,

    comptime {
        std.debug.assert(@offsetOf(@This(), "ip") == 0);
        std.debug.assert(@offsetOf(@This(), "op") == 32);
        std.debug.assert(@offsetOf(@This(), "bits") == 64);
        std.debug.assert(@offsetOf(@This(), "dtable") == 96);
        std.debug.assert(@offsetOf(@This(), "steps") == 104);
    }
};

fn decodeStep4X2Asm(comptime bits_reg: []const u8, comptime op_reg: []const u8) []const u8 {
    return "shrxq %%rcx, " ++ bits_reg ++ ", %%rax\n" ++
        "movzwl 0(%%rbx, %%rax, 4), %%edx\n" ++
        "movzwl 2(%%rbx, %%rax, 4), %%eax\n" ++
        "shlxq %%rdx, " ++ bits_reg ++ ", " ++ bits_reg ++ "\n" ++
        "movw %%ax, (" ++ op_reg ++ ")\n" ++
        "movzbl %%dh, %%edx\n" ++
        "addq %%rdx, " ++ op_reg ++ "\n";
}

fn reloadStepAsm(comptime ip_off: []const u8, comptime bits_reg: []const u8) []const u8 {
    return "tzcntq " ++ bits_reg ++ ", %%rax\n" ++
        "movq " ++ ip_off ++ "(%%rsi), %%rdx\n" ++
        "movq %%rax, " ++ bits_reg ++ "\n" ++
        "shrq $3, " ++ bits_reg ++ "\n" ++
        "subq " ++ bits_reg ++ ", %%rdx\n" ++
        "movq %%rdx, " ++ ip_off ++ "(%%rsi)\n" ++
        "movq (%%rdx), " ++ bits_reg ++ "\n" ++
        "orq $1, " ++ bits_reg ++ "\n" ++
        "andl $7, %%eax\n" ++
        "shlxq %%rax, " ++ bits_reg ++ ", " ++ bits_reg ++ "\n";
}

const asm_4x2_round =
    decodeStep4X2Asm("%%r8", "%%r12") ++
    decodeStep4X2Asm("%%r9", "%%r13") ++
    decodeStep4X2Asm("%%r10", "%%r14") ++
    decodeStep4X2Asm("%%r11", "%%r15");

const asm_4x2_body =
    "movq 32(%%rsi), %%r12\n" ++
    "movq 40(%%rsi), %%r13\n" ++
    "movq 48(%%rsi), %%r14\n" ++
    "movq 56(%%rsi), %%r15\n" ++
    "movq 64(%%rsi), %%r8\n" ++
    "movq 72(%%rsi), %%r9\n" ++
    "movq 80(%%rsi), %%r10\n" ++
    "movq 88(%%rsi), %%r11\n" ++
    "movq 96(%%rsi), %%rbx\n" ++
    "movq 104(%%rsi), %%rdi\n" ++
    "movl $53, %%ecx\n" ++
    ".p2align 5\n" ++
    "0:\n" ++
    asm_4x2_round ++
    asm_4x2_round ++
    asm_4x2_round ++
    asm_4x2_round ++
    asm_4x2_round ++
    reloadStepAsm("0", "%%r8") ++
    reloadStepAsm("8", "%%r9") ++
    reloadStepAsm("16", "%%r10") ++
    reloadStepAsm("24", "%%r11") ++
    "decq %%rdi\n" ++
    "jnz 0b\n" ++
    "movq %%r12, 32(%%rsi)\n" ++
    "movq %%r13, 40(%%rsi)\n" ++
    "movq %%r14, 48(%%rsi)\n" ++
    "movq %%r15, 56(%%rsi)\n" ++
    "movq %%r8, 64(%%rsi)\n" ++
    "movq %%r9, 72(%%rsi)\n" ++
    "movq %%r10, 80(%%rsi)\n" ++
    "movq %%r11, 88(%%rsi)\n";

inline fn reloadStreamPtr(ip: *[*]const u8, bits: *u64) void {
    std.debug.assert(bits.* != 0);
    const shifted: u7 = @intCast(@ctz(bits.*));
    ip.* -= shifted >> 3;
    const loaded = std.mem.readInt(u64, ip.*[0..@sizeOf(u64)], .little) | 1;
    bits.* = loaded << @intCast(shifted & 7);
}

inline fn decodeWideReservoirImpl(readers: *[4]bit_reader.Reader, positions: *[4]usize, ends: [4]usize, lookup: *const Table(14), dest: []u8) void {
    const dest_base = dest.ptr;
    const segment = positions[1] - positions[0];
    std.debug.assert(positions[2] - positions[1] == segment and positions[3] - positions[2] == segment);
    var op0 = dest_base + positions[0];
    var op2 = dest_base + positions[2];
    var remaining3 = ends[3] - positions[3];
    const r0 = reservoir.Reservoir.init(readers[0]) orelse unreachable;
    const r1 = reservoir.Reservoir.init(readers[1]) orelse unreachable;
    const r2 = reservoir.Reservoir.init(readers[2]) orelse unreachable;
    const r3 = reservoir.Reservoir.init(readers[3]) orelse unreachable;
    const base0 = r0.bytes;
    const base1 = r1.bytes;
    const base2 = r2.bytes;
    const base3 = r3.bytes;
    var ip0 = base0 + r0.byte_offset;
    var ip1 = base1 + r1.byte_offset;
    var ip2 = base2 + r2.byte_offset;
    var ip3 = base3 + r3.byte_offset;
    var b0 = r0.bits;
    var b1 = r1.bits;
    var b2 = r2.bits;
    var b3 = r3.bits;
    const entries: [*]const Entry = &lookup.entries;

    while (true) {
        const min_in = @min(
            @min(@intFromPtr(ip0) - @intFromPtr(base0), @intFromPtr(ip1) - @intFromPtr(base1)),
            @min(@intFromPtr(ip2) - @intFromPtr(base2), @intFromPtr(ip3) - @intFromPtr(base3)),
        );
        const batch_steps = @min(remaining3 / 8, min_in / 7);
        if (batch_steps == 0) break;
        var steps = batch_steps;
        while (steps != 0) : (steps -= 1) {
            inline for (0..4) |pair_index| {
                const raw0: u32 = @bitCast(entries[@intCast(b0 >> 50)]);
                b0 <<= @as(u6, @truncate(raw0));
                std.mem.writeInt(u16, (op0 + pair_index * 2)[0..2], @truncate(raw0 >> 16), .little);

                const raw1: u32 = @bitCast(entries[@intCast(b1 >> 50)]);
                b1 <<= @as(u6, @truncate(raw1));
                std.mem.writeInt(u16, (op0 + segment + pair_index * 2)[0..2], @truncate(raw1 >> 16), .little);

                const raw2: u32 = @bitCast(entries[@intCast(b2 >> 50)]);
                b2 <<= @as(u6, @truncate(raw2));
                std.mem.writeInt(u16, (op2 + pair_index * 2)[0..2], @truncate(raw2 >> 16), .little);

                const raw3: u32 = @bitCast(entries[@intCast(b3 >> 50)]);
                b3 <<= @as(u6, @truncate(raw3));
                std.mem.writeInt(u16, (op2 + segment + pair_index * 2)[0..2], @truncate(raw3 >> 16), .little);
            }
            reloadStreamPtr(&ip0, &b0);
            reloadStreamPtr(&ip1, &b1);
            reloadStreamPtr(&ip2, &b2);
            reloadStreamPtr(&ip3, &b3);
            op0 += 8;
            op2 += 8;
        }
        remaining3 -= batch_steps * 8;
    }

    const pos0 = @intFromPtr(op0) - @intFromPtr(dest_base);
    const pos2 = @intFromPtr(op2) - @intFromPtr(dest_base);
    positions.* = .{ pos0, pos0 + segment, pos2, pos2 + segment };
    readers[0].remaining_bits = ((@intFromPtr(ip0) - @intFromPtr(base0)) + @sizeOf(u64)) * 8 - @ctz(b0);
    readers[1].remaining_bits = ((@intFromPtr(ip1) - @intFromPtr(base1)) + @sizeOf(u64)) * 8 - @ctz(b1);
    readers[2].remaining_bits = ((@intFromPtr(ip2) - @intFromPtr(base2)) + @sizeOf(u64)) * 8 - @ctz(b2);
    readers[3].remaining_bits = ((@intFromPtr(ip3) - @intFromPtr(base3)) + @sizeOf(u64)) * 8 - @ctz(b3);
}

inline fn decodeReservoirImpl(readers: *[4]bit_reader.Reader, positions: *[4]usize, ends: [4]usize, lookup: *const Table(11), dest: []u8) void {
    const dest_base = dest.ptr;
    const end0 = dest_base + ends[0];
    const end1 = dest_base + ends[1];
    const end2 = dest_base + ends[2];
    const end3 = dest_base + ends[3];
    const r0 = reservoir.Reservoir.init(readers[0]) orelse unreachable;
    const r1 = reservoir.Reservoir.init(readers[1]) orelse unreachable;
    const r2 = reservoir.Reservoir.init(readers[2]) orelse unreachable;
    const r3 = reservoir.Reservoir.init(readers[3]) orelse unreachable;
    const base0 = r0.bytes;
    const base1 = r1.bytes;
    const base2 = r2.bytes;
    const base3 = r3.bytes;

    if (comptime use_x86_64_bmi2_asm) {
        var state: Asm4X2LoopState = .{
            .ip = .{
                base0 + r0.byte_offset,
                base1 + r1.byte_offset,
                base2 + r2.byte_offset,
                base3 + r3.byte_offset,
            },
            .op = .{
                dest_base + positions[0],
                dest_base + positions[1],
                dest_base + positions[2],
                dest_base + positions[3],
            },
            .bits = .{ r0.bits, r1.bits, r2.bits, r3.bits },
            .dtable = &lookup.entries,
            .steps = 0,
        };
        while (true) {
            const min_in = @min(
                @min(@intFromPtr(state.ip[0]) - @intFromPtr(base0), @intFromPtr(state.ip[1]) - @intFromPtr(base1)),
                @min(@intFromPtr(state.ip[2]) - @intFromPtr(base2), @intFromPtr(state.ip[3]) - @intFromPtr(base3)),
            );
            const min_out = @min(
                @min(@intFromPtr(end0) - @intFromPtr(state.op[0]), @intFromPtr(end1) - @intFromPtr(state.op[1])),
                @min(@intFromPtr(end2) - @intFromPtr(state.op[2]), @intFromPtr(end3) - @intFromPtr(state.op[3])),
            );
            const steps = @min(min_in / 7, min_out / 10);
            if (steps == 0) break;
            state.steps = steps;
            asm volatile (asm_4x2_body
                :
                : [ctx] "{rsi}" (&state),
                : .{
                  .memory = true,
                  .cc = true,
                  .rax = true,
                  .rbx = true,
                  .rcx = true,
                  .rdx = true,
                  .rdi = true,
                  .r8 = true,
                  .r9 = true,
                  .r10 = true,
                  .r11 = true,
                  .r12 = true,
                  .r13 = true,
                  .r14 = true,
                  .r15 = true,
                });
        }
        positions.* = .{
            @intFromPtr(state.op[0]) - @intFromPtr(dest_base),
            @intFromPtr(state.op[1]) - @intFromPtr(dest_base),
            @intFromPtr(state.op[2]) - @intFromPtr(dest_base),
            @intFromPtr(state.op[3]) - @intFromPtr(dest_base),
        };
        readers[0].remaining_bits = ((@intFromPtr(state.ip[0]) - @intFromPtr(base0)) + @sizeOf(u64)) * 8 - @ctz(state.bits[0]);
        readers[1].remaining_bits = ((@intFromPtr(state.ip[1]) - @intFromPtr(base1)) + @sizeOf(u64)) * 8 - @ctz(state.bits[1]);
        readers[2].remaining_bits = ((@intFromPtr(state.ip[2]) - @intFromPtr(base2)) + @sizeOf(u64)) * 8 - @ctz(state.bits[2]);
        readers[3].remaining_bits = ((@intFromPtr(state.ip[3]) - @intFromPtr(base3)) + @sizeOf(u64)) * 8 - @ctz(state.bits[3]);
        return;
    }

    var op0 = dest_base + positions[0];
    var op1 = dest_base + positions[1];
    var op2 = dest_base + positions[2];
    var op3 = dest_base + positions[3];
    var ip0 = base0 + r0.byte_offset;
    var ip1 = base1 + r1.byte_offset;
    var ip2 = base2 + r2.byte_offset;
    var ip3 = base3 + r3.byte_offset;
    var b0 = r0.bits;
    var b1 = r1.bits;
    var b2 = r2.bits;
    var b3 = r3.bits;
    const entries: [*]const Entry = &lookup.entries;

    while (true) {
        const min_in = @min(
            @min(@intFromPtr(ip0) - @intFromPtr(base0), @intFromPtr(ip1) - @intFromPtr(base1)),
            @min(@intFromPtr(ip2) - @intFromPtr(base2), @intFromPtr(ip3) - @intFromPtr(base3)),
        );
        const min_out = @min(
            @min(@intFromPtr(end0) - @intFromPtr(op0), @intFromPtr(end1) - @intFromPtr(op1)),
            @min(@intFromPtr(end2) - @intFromPtr(op2), @intFromPtr(end3) - @intFromPtr(op3)),
        );
        var steps = @min(min_in / 7, min_out / 10);
        if (steps == 0) break;
        while (steps != 0) : (steps -= 1) {
            inline for (0..5) |_| {
                const raw0: u32 = @bitCast(entries[@intCast(b0 >> 53)]);
                b0 <<= @as(u6, @truncate(raw0));
                std.mem.writeInt(u16, op0[0..2], @truncate(raw0 >> 16), .little);
                op0 += (raw0 >> 8) & 0xff;

                const raw1: u32 = @bitCast(entries[@intCast(b1 >> 53)]);
                b1 <<= @as(u6, @truncate(raw1));
                std.mem.writeInt(u16, op1[0..2], @truncate(raw1 >> 16), .little);
                op1 += (raw1 >> 8) & 0xff;

                const raw2: u32 = @bitCast(entries[@intCast(b2 >> 53)]);
                b2 <<= @as(u6, @truncate(raw2));
                std.mem.writeInt(u16, op2[0..2], @truncate(raw2 >> 16), .little);
                op2 += (raw2 >> 8) & 0xff;

                const raw3: u32 = @bitCast(entries[@intCast(b3 >> 53)]);
                b3 <<= @as(u6, @truncate(raw3));
                std.mem.writeInt(u16, op3[0..2], @truncate(raw3 >> 16), .little);
                op3 += (raw3 >> 8) & 0xff;
            }
            reloadStreamPtr(&ip0, &b0);
            reloadStreamPtr(&ip1, &b1);
            reloadStreamPtr(&ip2, &b2);
            reloadStreamPtr(&ip3, &b3);
        }
    }

    positions.* = .{
        @intFromPtr(op0) - @intFromPtr(dest_base),
        @intFromPtr(op1) - @intFromPtr(dest_base),
        @intFromPtr(op2) - @intFromPtr(dest_base),
        @intFromPtr(op3) - @intFromPtr(dest_base),
    };
    readers[0].remaining_bits = ((@intFromPtr(ip0) - @intFromPtr(base0)) + @sizeOf(u64)) * 8 - @ctz(b0);
    readers[1].remaining_bits = ((@intFromPtr(ip1) - @intFromPtr(base1)) + @sizeOf(u64)) * 8 - @ctz(b1);
    readers[2].remaining_bits = ((@intFromPtr(ip2) - @intFromPtr(base2)) + @sizeOf(u64)) * 8 - @ctz(b2);
    readers[3].remaining_bits = ((@intFromPtr(ip3) - @intFromPtr(base3)) + @sizeOf(u64)) * 8 - @ctz(b3);
}

fn readCold(reader: *bit_reader.Reader, tree: anytype) !u8 {
    const max_bit_count: u4 = tree.max_bit_count;
    var tree_index: usize = tree.symbol_count_minus_one;
    var bits_read: u4 = 0;
    var bit_count_to_read: u4 = max_bit_count + 1 - tree.nodes[tree_index].weight;
    var prefix: u16 = 0;
    while (true) {
        const bits = try reader.read(bit_count_to_read);
        prefix = (prefix << bit_count_to_read) | @as(u16, @intCast(bits));
        bits_read += bit_count_to_read;
        const weight = tree.nodes[tree_index].weight;
        var index = tree_index;
        while (tree.nodes[index].weight == weight) {
            if (tree.nodes[index].prefix == prefix) return tree.nodes[index].symbol;
            if (index == 0) return error.CorruptFrame;
            index -= 1;
        }
        tree_index = index;
        const next_bit_count: u4 = max_bit_count + 1 - tree.nodes[index].weight;
        if (next_bit_count <= bits_read) return error.CorruptFrame;
        bit_count_to_read = next_bit_count - bits_read;
    }
}

pub fn buildTable11Request(tree_ptr: *const anyopaque, table_ptr: *abi.Table11Storage) bool {
    const Tree = std.compress.zstd.Decompress.LiteralsSection.HuffmanTree;
    const tree: *const Tree = @ptrCast(@alignCast(tree_ptr));
    const table: *Table(11) = @ptrCast(table_ptr);
    return table.buildComplete(tree);
}

pub fn decodeOneStreamWithTable11Request(
    request: *const abi.OneStreamRequest,
    table_ptr: *const abi.Table11Storage,
) abi.Status {
    const Tree = std.compress.zstd.Decompress.LiteralsSection.HuffmanTree;
    const tree: *const Tree = @ptrCast(@alignCast(request.tree));
    const lookup: *const Table(11) = @ptrCast(table_ptr);
    decodeOneStream(
        tree,
        request.stream_ptr[0..request.stream_len],
        lookup,
        request.dest_ptr[0..request.dest_len],
        request.x1_table_ptr,
        request.x1_table_log,
    ) catch |err| return switch (err) {
        error.TruncatedFrame => .truncated,
        else => .corrupt,
    };
    return .success;
}

const Asm1X2LoopState = extern struct {
    ip: [*]const u8,
    op: [*]u8,
    bits: u64,
    dtable: [*]const Entry,
    steps: usize,

    comptime {
        std.debug.assert(@offsetOf(@This(), "ip") == 0);
        std.debug.assert(@offsetOf(@This(), "op") == 8);
        std.debug.assert(@offsetOf(@This(), "bits") == 16);
        std.debug.assert(@offsetOf(@This(), "dtable") == 24);
        std.debug.assert(@offsetOf(@This(), "steps") == 32);
    }
};

const asm_1x2_step =
    "shrxq %%rcx, %%r10, %%rax\n" ++
    "movzwl 0(%%rbx, %%rax, 4), %%edx\n" ++
    "movzwl 2(%%rbx, %%rax, 4), %%eax\n" ++
    "shlxq %%rdx, %%r10, %%r10\n" ++
    "movw %%ax, (%%r9)\n" ++
    "movzbl %%dh, %%edx\n" ++
    "addq %%rdx, %%r9\n";

const asm_1x2_body =
    "movq 0(%%rsi), %%r8\n" ++
    "movq 8(%%rsi), %%r9\n" ++
    "movq 16(%%rsi), %%r10\n" ++
    "movq 24(%%rsi), %%rbx\n" ++
    "movq 32(%%rsi), %%rdi\n" ++
    "movl $53, %%ecx\n" ++
    ".p2align 5\n" ++
    "0:\n" ++
    asm_1x2_step ++
    asm_1x2_step ++
    asm_1x2_step ++
    asm_1x2_step ++
    asm_1x2_step ++
    "tzcntq %%r10, %%rax\n" ++
    "movq %%rax, %%rdx\n" ++
    "shrq $3, %%rdx\n" ++
    "subq %%rdx, %%r8\n" ++
    "movq (%%r8), %%r10\n" ++
    "orq $1, %%r10\n" ++
    "andl $7, %%eax\n" ++
    "shlxq %%rax, %%r10, %%r10\n" ++
    "decq %%rdi\n" ++
    "jnz 0b\n" ++
    "movq %%r8, 0(%%rsi)\n" ++
    "movq %%r9, 8(%%rsi)\n" ++
    "movq %%r10, 16(%%rsi)\n";

fn decodeOneStream(
    tree: anytype,
    stream: []const u8,
    lookup: *const Table(11),
    dest: []u8,
    x1_table_ptr: ?[*]const u16,
    x1_table_log: u8,
) !void {
    var cursor = try bit_reader.Reader.init(stream);
    var position: usize = 0;
    const end = dest.len;
    if (cursor.available() > 56 and end >= 10) {
        const dest_base = dest.ptr;
        const end_ptr = dest_base + end;
        const r = reservoir.Reservoir.init(cursor) orelse unreachable;
        const base = r.bytes;
        var ip = base + r.byte_offset;
        var op = dest_base;
        var b = r.bits;
        const entries: [*]const Entry = &lookup.entries;
        if (comptime use_x86_64_bmi2_asm) {
            var state: Asm1X2LoopState = .{
                .ip = ip,
                .op = op,
                .bits = b,
                .dtable = entries,
                .steps = 0,
            };
            while (true) {
                const avail_in = @intFromPtr(state.ip) - @intFromPtr(base);
                const avail_out = @intFromPtr(end_ptr) - @intFromPtr(state.op);
                const steps = @min(avail_in / 7, avail_out / 10);
                if (steps == 0) break;
                state.steps = steps;
                asm volatile (asm_1x2_body
                    :
                    : [ctx] "{rsi}" (&state),
                    : .{
                      .memory = true,
                      .cc = true,
                      .rax = true,
                      .rbx = true,
                      .rcx = true,
                      .rdx = true,
                      .rdi = true,
                      .r8 = true,
                      .r9 = true,
                      .r10 = true,
                    });
            }
            ip = state.ip;
            op = state.op;
            b = state.bits;
        } else {
            while (true) {
                const avail_in = @intFromPtr(ip) - @intFromPtr(base);
                const avail_out = @intFromPtr(end_ptr) - @intFromPtr(op);
                var steps = @min(avail_in / 7, avail_out / 10);
                if (steps == 0) break;
                while (steps != 0) : (steps -= 1) {
                    inline for (0..5) |_| {
                        const entry = entries[@intCast(b >> 53)];
                        b <<= @as(u6, @truncate(entry.bit_count));
                        std.mem.writeInt(u16, op[0..2], entry.sequence, .little);
                        op += entry.symbol_count;
                    }
                    reloadStreamPtr(&ip, &b);
                }
            }
        }
        position = @intFromPtr(op) - @intFromPtr(dest_base);
        cursor.remaining_bits = ((@intFromPtr(ip) - @intFromPtr(base)) + @sizeOf(u64)) * 8 - @ctz(b);
    }
    while (end - position >= 2 and cursor.available() > 64) {
        const entry = lookup.lookup(cursor.peekBulkHuffman(Table(11).bit_width));
        std.mem.writeInt(u16, dest[position..][0..2], entry.sequence, .little);
        cursor.skipBulkHuffman(entry.bit_count);
        position += entry.symbol_count;
    }
    var avail = cursor.available();
    if (avail <= 64) {
        var rem_bits: u64 = 0;
        if (avail > 0) {
            var raw_u64: u64 = 0;
            if (cursor.bytes.len >= 8) {
                raw_u64 = std.mem.readInt(u64, cursor.bytes[0..8], .little);
            } else {
                const byte_count = (avail + 7) >> 3;
                for (0..byte_count) |i| {
                    raw_u64 |= @as(u64, cursor.bytes[i]) << @intCast(i * 8);
                }
            }
            rem_bits = raw_u64 << @intCast(64 - avail);
        }
        while (end - position >= 2 and avail > 0) {
            const entry = lookup.entries[@intCast(rem_bits >> 53)];
            if (entry.bit_count > avail) break;
            std.mem.writeInt(u16, dest[position..][0..2], entry.sequence, .little);
            rem_bits <<= @as(u6, @truncate(entry.bit_count));
            avail -= entry.bit_count;
            position += entry.symbol_count;
        }
        if (position < end) {
            if (x1_table_ptr) |x1_table| {
                if (x1_table_log >= 1 and x1_table_log <= 11) {
                    const x1_shift: u6 = @intCast(@as(u8, 64) - x1_table_log);
                    while (position < end) : (position += 1) {
                        if (avail == 0) return error.TruncatedFrame;
                        const packed_entry = x1_table[@intCast(rem_bits >> x1_shift)];
                        const bit_count: u8 = @truncate(packed_entry);
                        if (bit_count > avail) return error.CorruptFrame;
                        rem_bits <<= @as(u6, @truncate(bit_count));
                        avail -= bit_count;
                        dest[position] = @truncate(packed_entry >> 8);
                    }
                    if (avail != 0) return error.CorruptFrame;
                    return;
                }
            }
            cursor.remaining_bits = avail;
            while (position < end) : (position += 1) dest[position] = try readCold(&cursor, tree);
            try cursor.expectEnd();
            return;
        }
        if (avail != 0) return error.CorruptFrame;
        return;
    }
    while (position < end) : (position += 1) dest[position] = try readCold(&cursor, tree);
    try cursor.expectEnd();
}

pub fn decodeWithTable11Request(request: *const abi.Request, table_ptr: *const abi.Table11Storage) abi.Status {
    const Tree = std.compress.zstd.Decompress.LiteralsSection.HuffmanTree;
    const tree: *const Tree = @ptrCast(@alignCast(request.tree));
    const table: *const Table(11) = @ptrCast(table_ptr);
    const streams = [4][]const u8{
        request.stream_ptrs[0][0..request.stream_lens[0]],
        request.stream_ptrs[1][0..request.stream_lens[1]],
        request.stream_ptrs[2][0..request.stream_lens[2]],
        request.stream_ptrs[3][0..request.stream_lens[3]],
    };
    decode(tree, streams, table, request.dest_ptr[0..request.dest_len]) catch |err| return switch (err) {
        error.TruncatedFrame => .truncated,
        else => .corrupt,
    };
    return .success;
}

pub fn decodeRequest(request: *const abi.Request) abi.Status {
    const Tree = std.compress.zstd.Decompress.LiteralsSection.HuffmanTree;
    const tree: *const Tree = @ptrCast(@alignCast(request.tree));
    var table: Table(11) = undefined;
    if (!table.buildComplete(tree)) return .unsupported;
    const streams = [4][]const u8{
        request.stream_ptrs[0][0..request.stream_lens[0]],
        request.stream_ptrs[1][0..request.stream_lens[1]],
        request.stream_ptrs[2][0..request.stream_lens[2]],
        request.stream_ptrs[3][0..request.stream_lens[3]],
    };
    decode(tree, streams, &table, request.dest_ptr[0..request.dest_len]) catch |err| return switch (err) {
        error.TruncatedFrame => .truncated,
        else => .corrupt,
    };
    return .success;
}

pub fn decodeWideRequest(request: *const abi.Request) linksection(wide_text_section) abi.Status {
    const Tree = std.compress.zstd.Decompress.LiteralsSection.HuffmanTree;
    const tree: *const Tree = @ptrCast(@alignCast(request.tree));
    if (tree.max_bit_count != 7 or request.dest_len < 64 * 1024) return .unsupported;
    const streams = [4][]const u8{
        request.stream_ptrs[0][0..request.stream_lens[0]],
        request.stream_ptrs[1][0..request.stream_lens[1]],
        request.stream_ptrs[2][0..request.stream_lens[2]],
        request.stream_ptrs[3][0..request.stream_lens[3]],
    };
    var table: Table(14) = undefined;
    if (!table.buildComplete(tree)) return .unsupported;
    decodeWide(tree, streams, &table, request.dest_ptr[0..request.dest_len]) catch |err| return switch (err) {
        error.TruncatedFrame => .truncated,
        else => .corrupt,
    };
    return .success;
}

test "wide X2 table pairs every pair of seven-bit symbols" {
    const Node = struct {
        symbol: u8,
        prefix: u16,
        weight: u4,
    };
    const Tree = struct {
        max_bit_count: u4,
        symbol_count_minus_one: u8,
        nodes: [256]Node,
    };
    var tree: Tree = undefined;
    tree.max_bit_count = 7;
    tree.symbol_count_minus_one = 127;
    for (tree.nodes[0..128], 0..) |*node, symbol| {
        node.* = .{
            .symbol = @intCast(symbol),
            .prefix = @intCast(symbol),
            .weight = 1,
        };
    }
    var table: Table(14) = undefined;
    try std.testing.expect(table.buildComplete(&tree));
    for (table.entries, 0..) |entry, index| {
        try std.testing.expectEqual(@as(u8, 2), entry.symbol_count);
        try std.testing.expectEqual(@as(u8, 14), entry.bit_count);
        try std.testing.expectEqual(@as(u16, @intCast((index >> 7) | ((index & 0x7f) << 8))), entry.sequence);
    }
}

test "X2 Table(11) rejects balanced high-min-bit and invalid-weight trees safely" {
    const Node = struct { symbol: u8, prefix: u16, weight: u4 };
    const Tree = struct {
        max_bit_count: u4,
        symbol_count_minus_one: u8,
        nodes: [256]Node,
    };
    var balanced7: Tree = undefined;
    balanced7.max_bit_count = 7;
    balanced7.symbol_count_minus_one = 127;
    for (balanced7.nodes[0..128], 0..) |*node, symbol| {
        node.* = .{ .symbol = @intCast(symbol), .prefix = @intCast(symbol), .weight = 1 };
    }
    var table11: Table(11) = undefined;
    try std.testing.expect(!table11.buildComplete(&balanced7));

    var zero_weight = balanced7;
    zero_weight.max_bit_count = 2;
    zero_weight.symbol_count_minus_one = 1;
    zero_weight.nodes[0] = .{ .symbol = 'a', .prefix = 0, .weight = 0 };
    zero_weight.nodes[1] = .{ .symbol = 'b', .prefix = 1, .weight = 2 };
    try std.testing.expect(!table11.buildComplete(&zero_weight));

    var bad_weight = balanced7;
    bad_weight.max_bit_count = 2;
    bad_weight.symbol_count_minus_one = 0;
    bad_weight.nodes[0] = .{ .symbol = 'a', .prefix = 0, .weight = 5 };
    try std.testing.expect(!table11.buildComplete(&bad_weight));
}

test "X2 one-stream decode matches expected output across tail paths and errors" {
    // Canonical 4-symbol tree:
    //   'A': 1 bit  (prefix 0,   weight 3)
    //   'B': 2 bits (prefix 10,  weight 2)
    //   'C': 3 bits (prefix 110, weight 1)
    //   'D': 3 bits (prefix 111, weight 1)
    // Note: in Zstd HuffmanTree, nodes are ordered by ascending weight (longest codes first).
    const Tree = std.compress.zstd.Decompress.LiteralsSection.HuffmanTree;
    var tree: Tree = undefined;
    tree.max_bit_count = 3;
    tree.symbol_count_minus_one = 3;
    tree.nodes[0] = .{ .symbol = 'C', .prefix = 0b110, .weight = 1 };
    tree.nodes[1] = .{ .symbol = 'D', .prefix = 0b111, .weight = 1 };
    tree.nodes[2] = .{ .symbol = 'B', .prefix = 0b10, .weight = 2 };
    tree.nodes[3] = .{ .symbol = 'A', .prefix = 0b0, .weight = 3 };

    var table_storage: abi.Table11Storage = undefined;
    try std.testing.expect(buildTable11Request(&tree, &table_storage));

    // Build matching 3-bit packed x1 table (bit_count in low byte, symbol in high byte).
    var x1_table: [8]u16 = undefined;
    for (0..8) |prefix| {
        const pair: struct { sym: u8, bits: u8 } = if (prefix < 4)
            .{ .sym = 'A', .bits = 1 }
        else if (prefix < 6)
            .{ .sym = 'B', .bits = 2 }
        else if (prefix == 6)
            .{ .sym = 'C', .bits = 3 }
        else
            .{ .sym = 'D', .bits = 3 };
        x1_table[prefix] = @as(u16, pair.bits) | (@as(u16, pair.sym) << 8);
    }

    const alphabet = [_]u8{ 'A', 'B', 'C', 'D' };
    const lengths = [_]usize{ 1, 2, 3, 7, 8, 9, 10, 11, 15, 16, 17, 31, 32, 63, 64, 128, 256 };
    for (lengths) |len| {
        var expected: [256]u8 = undefined;
        for (expected[0..len], 0..) |*b, idx| {
            b.* = alphabet[(idx * 5 + 1) % alphabet.len];
        }
        // Encode backward Zstd Huffman bitstream: LSB-first bit packing from last symbol to first,
        // then a terminating 1-bit sentinel so MSB-first reverse reads emit symbols in forward order.
        var encoded_bits: [1024]u8 = @splat(0);
        var bit_pos: usize = 0;
        var idx: usize = len;
        while (idx > 0) {
            idx -= 1;
            const code: struct { bits: u16, count: u4 } = switch (expected[idx]) {
                'A' => .{ .bits = 0b0, .count = 1 },
                'B' => .{ .bits = 0b10, .count = 2 },
                'C' => .{ .bits = 0b110, .count = 3 },
                'D' => .{ .bits = 0b111, .count = 3 },
                else => unreachable,
            };
            // Push code bits from LSB to MSB so reverse reading sees MSB first.
            var shift: u4 = 0;
            while (shift < code.count) : (shift += 1) {
                const bit: u8 = @intCast((code.bits >> shift) & 1);
                encoded_bits[bit_pos >> 3] |= bit << @as(u3, @truncate(bit_pos));
                bit_pos += 1;
            }
        }
        // Terminating sentinel 1-bit.
        encoded_bits[bit_pos >> 3] |= @as(u8, 1) << @as(u3, @truncate(bit_pos));
        bit_pos += 1;
        const stream_len = (bit_pos + 7) >> 3;

        // Verify both with x1_table_ptr = null (cold fallback tail) and with x1_table_ptr set.
        inline for (.{ false, true }) |use_x1| {
            var actual: [256]u8 = @splat(0xa5);
            const req: abi.OneStreamRequest = .{
                .tree = &tree,
                .stream_ptr = &encoded_bits,
                .stream_len = stream_len,
                .dest_ptr = &actual,
                .dest_len = len,
                .x1_table_ptr = if (use_x1) &x1_table else null,
                .x1_table_log = if (use_x1) 3 else 0,
            };
            try std.testing.expectEqual(abi.Status.success, decodeOneStreamWithTable11Request(&req, &table_storage));
            try std.testing.expectEqualSlices(u8, expected[0..len], actual[0..len]);
            for (actual[len..]) |guard| try std.testing.expectEqual(@as(u8, 0xa5), guard);
        }

        // Asking for fewer symbols than encoded leaves unconsumed bits -> corrupt.
        if (len > 1) {
            var actual: [256]u8 = @splat(0);
            const req_extra: abi.OneStreamRequest = .{
                .tree = &tree,
                .stream_ptr = &encoded_bits,
                .stream_len = stream_len,
                .dest_ptr = &actual,
                .dest_len = len - 1,
                .x1_table_ptr = &x1_table,
                .x1_table_log = 3,
            };
            try std.testing.expectEqual(abi.Status.corrupt, decodeOneStreamWithTable11Request(&req_extra, &table_storage));
        }

        // Asking for more symbols than encoded exhausts bits -> truncated.
        if (len < 255) {
            var actual: [256]u8 = @splat(0);
            const req_short: abi.OneStreamRequest = .{
                .tree = &tree,
                .stream_ptr = &encoded_bits,
                .stream_len = stream_len,
                .dest_ptr = &actual,
                .dest_len = len + 1,
                .x1_table_ptr = &x1_table,
                .x1_table_log = 3,
            };
            try std.testing.expectEqual(abi.Status.truncated, decodeOneStreamWithTable11Request(&req_short, &table_storage));
        }
    }
}
