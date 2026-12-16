const std = @import("std");
const builtin = @import("builtin");

pub const table_pool_bytes = 48 * 1024;
pub const description_pool_bytes = 1024;
pub const slot_count = 8;
pub const length_mask: u64 = 0x0f1f01ff0001ffff;
pub const offset_mask: u64 = 0x0f1f00ffffffffff;
const bmi2 = builtin.cpu.arch == .x86_64 and std.Target.x86.featureSetHas(builtin.cpu.features, .bmi2);

/// A numeric word assembled from semantic fields; never reads struct padding.
pub inline fn symbolWord(symbol: anytype) u64 {
    return @as(u64, symbol.base) | (@as(u64, symbol.next_state) << 32) |
        (@as(u64, symbol.additional_bits) << 48) | (@as(u64, symbol.state_bits) << 56);
}

pub inline fn fits(comptime offset: bool, symbol: anytype) bool {
    return symbolWord(symbol) & ~(if (offset) offset_mask else length_mask) == 0;
}

pub inline fn packScalar(comptime offset: bool, symbol: anytype) u64 {
    const base_bits = if (offset) 32 else 17;
    const next_bits = if (offset) 8 else 9;
    return @as(u64, symbol.base) | (@as(u64, symbol.next_state) << base_bits) |
        (@as(u64, symbol.additional_bits) << (base_bits + next_bits)) |
        (@as(u64, symbol.state_bits) << (base_bits + next_bits + 5));
}

pub inline fn restoreScalar(comptime Symbol: type, comptime offset: bool, codeword: u64) Symbol {
    const base_bits = if (offset) 32 else 17;
    const next_bits = if (offset) 8 else 9;
    return .{
        .base = @intCast(codeword & ((@as(u64, 1) << base_bits) - 1)),
        .next_state = @intCast((codeword >> base_bits) & ((@as(u64, 1) << next_bits) - 1)),
        .additional_bits = @intCast((codeword >> (base_bits + next_bits)) & 31),
        .state_bits = @intCast((codeword >> (base_bits + next_bits + 5)) & 15),
    };
}

pub inline fn pack(comptime offset: bool, symbol: anytype) u64 {
    if (comptime bmi2) return asm ("pextq %[mask], %[word], %[result]"
        : [result] "=r" (-> u64),
        : [word] "r" (symbolWord(symbol)),
          [mask] "r" (if (offset) offset_mask else length_mask),
    );
    return packScalar(offset, symbol);
}

pub inline fn restore(comptime Symbol: type, comptime offset: bool, codeword: u64) Symbol {
    if (comptime bmi2) {
        const word = asm ("pdepq %[mask], %[codeword], %[result]"
            : [result] "=r" (-> u64),
            : [codeword] "r" (codeword),
              [mask] "r" (if (offset) offset_mask else length_mask),
        );
        return .{ .base = @truncate(word), .next_state = @truncate(word >> 32), .additional_bits = @truncate(word >> 48), .state_bits = @truncate(word >> 56) };
    }
    return restoreScalar(Symbol, offset, codeword);
}

fn writeSymbol(comptime offset: bool, bytes: []u8, symbol: anytype) void {
    const codeword = pack(offset, symbol);
    inline for (0..if (offset) 7 else 5) |i| bytes[i] = @truncate(codeword >> (8 * i));
}

fn readSymbol(comptime Symbol: type, comptime offset: bool, bytes: []const u8) Symbol {
    var codeword: u64 = 0;
    inline for (0..if (offset) 7 else 5) |i| codeword |= @as(u64, bytes[i]) << (8 * i);
    return restore(Symbol, offset, codeword);
}

pub fn Cache(comptime Spec: type) type {
    return struct {
        const Self = @This();
        // Entries remain in FIFO order. Store alone evicts and compacts pools.
        const Entry = struct {
            sequence_count: usize,
            table_start: u16,
            table_len: u16,
            description_start: u16,
            description_len: u16,
            ll_log: u8,
            of_log: u8,
            ml_log: u8,
        };

        tables: [table_pool_bytes]u8 = undefined,
        descriptions: [description_pool_bytes]u8 = undefined,
        entries: [slot_count]Entry = undefined,
        entry_count: usize = 0,
        table_used: usize = 0,
        description_used: usize = 0,
        hit_count: usize = 0,

        pub fn findInto(self: *Self, out: *Spec, block: []const u8, description_start: usize, sequence_count: usize) ?usize {
            if (sequence_count == 0 or description_start >= block.len or block[description_start] != 0xa8) return null;
            for (self.entries[0..self.entry_count]) |entry| {
                const len: usize = entry.description_len;
                if (entry.sequence_count != sequence_count or len > block.len - description_start) continue;
                if (!std.mem.eql(u8, self.descriptions[entry.description_start..][0..len], block[description_start..][0..len])) continue;
                out.ll_mode = .compressed;
                out.of_mode = .compressed;
                out.ml_mode = .compressed;
                out.literal_rle = null;
                out.offset_rle = null;
                out.match_rle = null;
                out.bitstream_offset = description_start + len;
                var cursor: usize = entry.table_start;
                restoreTable(false, &out.literal_fse, entry.ll_log, &self.tables, &cursor);
                restoreTable(true, &out.offset_fse, entry.of_log, &self.tables, &cursor);
                restoreTable(false, &out.match_fse, entry.ml_log, &self.tables, &cursor);
                self.hit_count += 1;
                return len;
            }
            return null;
        }

        fn tableEligible(comptime offset: bool, table: anytype) bool {
            if (table.accuracy_log < 5 or table.accuracy_log > (if (offset) @as(u8, 8) else @as(u8, 9))) return false;
            if (table.len != @as(usize, 1) << @intCast(table.accuracy_log)) return false;
            for (table.entries[0..table.len]) |symbol| if (!fits(offset, symbol)) return false;
            return true;
        }

        pub fn store(self: *Self, block: []const u8, description_start: usize, sequence_count: usize, spec: *const Spec) void {
            if (sequence_count == 0 or description_start >= block.len or block[description_start] != 0xa8) return;
            if (spec.ll_mode != .compressed or spec.of_mode != .compressed or spec.ml_mode != .compressed) return;
            if (spec.bitstream_offset <= description_start or spec.bitstream_offset >= block.len) return;
            const description_len = spec.bitstream_offset - description_start;
            if (description_len > 256) return;
            if (!tableEligible(false, &spec.literal_fse) or !tableEligible(true, &spec.offset_fse) or !tableEligible(false, &spec.match_fse)) return;
            const table_len = 5 * (spec.literal_fse.len + spec.match_fse.len) + 7 * spec.offset_fse.len;
            if (table_len > table_pool_bytes or description_len > description_pool_bytes) return;
            while (self.entry_count == slot_count or self.table_used + table_len > table_pool_bytes or self.description_used + description_len > description_pool_bytes) self.evictOldest();
            const entry: Entry = .{
                .sequence_count = sequence_count,
                .table_start = @intCast(self.table_used),
                .table_len = @intCast(table_len),
                .description_start = @intCast(self.description_used),
                .description_len = @intCast(description_len),
                .ll_log = spec.literal_fse.accuracy_log,
                .of_log = spec.offset_fse.accuracy_log,
                .ml_log = spec.match_fse.accuracy_log,
            };
            @memcpy(self.descriptions[self.description_used..][0..description_len], block[description_start..][0..description_len]);
            var cursor = self.table_used;
            storeTable(false, &spec.literal_fse, &self.tables, &cursor);
            storeTable(true, &spec.offset_fse, &self.tables, &cursor);
            storeTable(false, &spec.match_fse, &self.tables, &cursor);
            self.entries[self.entry_count] = entry;
            self.entry_count += 1;
            self.table_used += table_len;
            self.description_used += description_len;
        }

        fn evictOldest(self: *Self) void {
            const removed = self.entries[0];
            self.table_used -= removed.table_len;
            self.description_used -= removed.description_len;
            std.mem.copyForwards(u8, self.tables[0..self.table_used], self.tables[removed.table_len..][0..self.table_used]);
            std.mem.copyForwards(u8, self.descriptions[0..self.description_used], self.descriptions[removed.description_len..][0..self.description_used]);
            self.entry_count -= 1;
            for (0..self.entry_count) |i| {
                self.entries[i] = self.entries[i + 1];
                self.entries[i].table_start -= removed.table_len;
                self.entries[i].description_start -= removed.description_len;
            }
        }

        fn storeTable(comptime offset: bool, table: anytype, bytes: []u8, cursor: *usize) void {
            for (table.entries[0..table.len]) |symbol| {
                writeSymbol(offset, bytes[cursor.*..], symbol);
                cursor.* += if (offset) 7 else 5;
            }
        }

        fn restoreTable(comptime offset: bool, table: anytype, log: u8, bytes: []const u8, cursor: *usize) void {
            table.accuracy_log = log;
            table.len = @as(usize, 1) << @intCast(log);
            for (table.entries[0..table.len]) |*symbol| {
                symbol.* = readSymbol(@TypeOf(symbol.*), offset, bytes[cursor.*..]);
                cursor.* += if (offset) 7 else 5;
            }
        }
    };
}
