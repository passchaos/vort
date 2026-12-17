const std = @import("std");
const builtin = @import("builtin");

pub const Error = error{ CorruptFrame, TruncatedFrame };

pub const Result = struct {
    value_count: usize,
    table_len: usize,
    bytes_consumed: usize,
};

pub const Decoded = struct {
    value_count: usize,
    table_len: usize,
};

const text_section = switch (builtin.object_format) {
    .elf => ".vort_zstd_fse_counts",
    .macho => "__TEXT,__vort_zstd_fc",
    .coff => ".text$vort_zstd_fse_counts",
    else => ".text",
};

const ReservoirReader = struct {
    bytes: []const u8,
    reservoir: u64 = 0,
    available: u7 = 0,
    next_index: usize = 0,

    fn init(bytes: []const u8) ReservoirReader {
        if (bytes.len < @sizeOf(u64)) return .{ .bytes = bytes };
        return .{
            .bytes = bytes,
            .reservoir = std.mem.readInt(u64, bytes[0..@sizeOf(u64)], .little),
            .available = 64,
            .next_index = @sizeOf(u64),
        };
    }

    inline fn read(self: *ReservoirReader, count: u4) Error!u16 {
        std.debug.assert(count != 0 and count <= 9);
        while (self.available < count) {
            if (self.next_index >= self.bytes.len) return error.TruncatedFrame;
            self.reservoir |= @as(u64, self.bytes[self.next_index]) << @intCast(self.available);
            self.available += 8;
            self.next_index += 1;
        }
        const value: u16 = @intCast(self.reservoir & ((@as(u64, 1) << count) - 1));
        self.reservoir >>= count;
        self.available -= count;
        return value;
    }

    inline fn bytesConsumed(self: ReservoirReader) usize {
        return self.next_index - self.available / 8;
    }
};

/// Decode one byte-aligned Zstd FSE normalized-count description. Sequence
/// tables allow table logs through nine, so one count consumes at most nine
/// bits. A persistent little-endian reservoir avoids reconstructing adjacent
/// bytes for every field while exact consumed-bit accounting preserves the
/// caller's sequence-bitstream boundary.
pub noinline fn parse(
    bytes: []const u8,
    expected_symbol_count: usize,
    max_accuracy_log: u4,
    values: *[256]u16,
) linksection(text_section) Error!Result {
    return parseInto(256, bytes, expected_symbol_count, max_accuracy_log, values);
}

pub noinline fn parseSmall32(
    bytes: []const u8,
    values: *[32]u16,
) linksection(text_section) Error!Result {
    return parseInto(32, bytes, 32, 5, values);
}

inline fn parseInto(
    comptime capacity: usize,
    bytes: []const u8,
    expected_symbol_count: usize,
    max_accuracy_log: u4,
    values: *[capacity]u16,
) Error!Result {
    if (bytes.len >= 8)
        return parseIntoFast(capacity, bytes, expected_symbol_count, max_accuracy_log, values);
    var reader = ReservoirReader.init(bytes);
    const decoded = try parseCore(capacity, Error, &reader, expected_symbol_count, max_accuracy_log, values);
    return .{
        .value_count = decoded.value_count,
        .table_len = decoded.table_len,
        .bytes_consumed = reader.bytesConsumed(),
    };
}

/// Advance the 32-bit header window to the next unread byte boundary. The
/// caller has proved that at least one payload bit remains in `bytes`.
inline fn refillFast(bytes: []const u8, ip: *usize, bit_count: *u32, bit_stream: *u32) void {
    const len = bytes.len;
    if (ip.* <= len - 7 or ip.* + (bit_count.* >> 3) <= len - 4) {
        ip.* += bit_count.* >> 3;
        bit_count.* &= 7;
    } else {
        const delta: i32 = @as(i32, @intCast(len - 4)) - @as(i32, @intCast(ip.*));
        bit_count.* = bit_count.* -% @as(u32, @intCast(8 * delta));
        bit_count.* &= 31;
        ip.* = len - 4;
    }
    bit_stream.* = std.mem.readInt(u32, bytes[ip.*..][0..4], .little) >> @intCast(bit_count.*);
}

/// Parse normalized counts with a 32-bit little-endian bit window. The
/// remaining/threshold state machine matches the bit oracle while exact
/// consumed-bit checks preserve TruncatedFrame versus CorruptFrame contracts.
inline fn parseIntoFast(
    comptime capacity: usize,
    bytes: []const u8,
    expected_symbol_count: usize,
    max_accuracy_log: u4,
    values: *[capacity]u16,
) Error!Result {
    const len = bytes.len;
    const total_input_bits = len * 8;
    var bit_stream: u32 = std.mem.readInt(u32, bytes[0..4], .little);
    const accuracy_log_biased: u4 = @intCast(bit_stream & 0xF);
    if (accuracy_log_biased > max_accuracy_log -| 5) return error.CorruptFrame;
    const accuracy_log: u4 = @intCast(accuracy_log_biased + 5);
    bit_stream >>= 4;
    var bit_count: u32 = 4;
    var ip: usize = 0;
    var remaining: i32 = (@as(i32, 1) << accuracy_log) + 1;
    var threshold: i32 = @as(i32, 1) << accuracy_log;
    var nb_bits: u5 = @intCast(accuracy_log + 1);
    var value_count: usize = 0;
    var previous_zero = false;
    while (true) {
        if (previous_zero) {
            var repeats: u32 = @ctz((~bit_stream) | 0x8000_0000) >> 1;
            while (repeats >= 12) {
                if (ip * 8 + bit_count + 24 > total_input_bits) return error.TruncatedFrame;
                if (value_count + 36 > capacity) return error.CorruptFrame;
                @memset(values[value_count..][0..36], 1);
                value_count += 36;
                bit_stream >>= 24;
                bit_count += 24;
                if (ip * 8 + bit_count >= total_input_bits) return error.TruncatedFrame;
                refillFast(bytes, &ip, &bit_count, &bit_stream);
                repeats = @ctz((~bit_stream) | 0x8000_0000) >> 1;
            }
            const needed_bits: usize = @as(usize, repeats + 1) * 2;
            if (ip * 8 + bit_count + needed_bits > total_input_bits) return error.TruncatedFrame;
            const added: usize = @as(usize, repeats) * 3;
            if (value_count + added > capacity) return error.CorruptFrame;
            @memset(values[value_count..][0..added], 1);
            value_count += added;
            const final_repeats: u32 = (bit_stream >> @intCast(2 * repeats)) & 3;
            if (value_count + final_repeats > capacity) return error.CorruptFrame;
            @memset(values[value_count..][0..final_repeats], 1);
            value_count += final_repeats;
            bit_stream >>= @intCast(needed_bits);
            bit_count += @intCast(needed_bits);
            if (value_count == capacity) break;
            if (ip * 8 + bit_count >= total_input_bits) return error.TruncatedFrame;
            refillFast(bytes, &ip, &bit_count, &bit_stream);
        }

        const max: i32 = (2 * threshold - 1) - remaining;
        var count: i32 = undefined;
        var consumed: u5 = undefined;
        if (@as(u32, bit_stream & @as(u32, @intCast(threshold - 1))) < @as(u32, @intCast(max))) {
            count = @intCast(bit_stream & @as(u32, @intCast(threshold - 1)));
            consumed = nb_bits - 1;
        } else {
            count = @intCast(bit_stream & @as(u32, @intCast(2 * threshold - 1)));
            if (count >= threshold) count -= max;
            consumed = nb_bits;
        }
        bit_count += consumed;
        if (ip * 8 + bit_count > total_input_bits) return error.TruncatedFrame;
        bit_stream >>= @intCast(consumed);
        count -= 1;
        remaining -= if (count >= 0) count else 1;
        if (value_count >= capacity) return error.CorruptFrame;
        values[value_count] = @intCast(count + 1);
        value_count += 1;
        previous_zero = count == 0;

        if (remaining < threshold) {
            if (remaining <= 1) break;
            const r: u32 = @intCast(remaining);
            nb_bits = @intCast(32 - @clz(r));
            threshold = @as(i32, 1) << @intCast(nb_bits - 1);
        }
        if (value_count == capacity) break;
        if (ip * 8 + bit_count >= total_input_bits) return error.TruncatedFrame;
        refillFast(bytes, &ip, &bit_count, &bit_stream);
    }

    if (remaining != 1 or value_count < 2 or value_count > expected_symbol_count)
        return error.CorruptFrame;
    return .{
        .value_count = value_count,
        .table_len = @as(usize, 1) << accuracy_log,
        .bytes_consumed = ip + ((bit_count + 7) >> 3),
    };
}

pub fn parseReader(
    comptime ReaderError: type,
    reader: anytype,
    expected_symbol_count: usize,
    max_accuracy_log: u4,
    values: *[256]u16,
) (Error || ReaderError)!Decoded {
    return parseCore(256, ReaderError, reader, expected_symbol_count, max_accuracy_log, values);
}

inline fn parseCore(
    comptime capacity: usize,
    comptime ReaderError: type,
    reader: anytype,
    expected_symbol_count: usize,
    max_accuracy_log: u4,
    values: *[capacity]u16,
) (Error || ReaderError)!Decoded {
    const accuracy_log_biased = try reader.read(4);
    if (accuracy_log_biased > max_accuracy_log -| 5) return error.CorruptFrame;
    const accuracy_log: u4 = @intCast(accuracy_log_biased + 5);

    const total_probability: u16 = @as(u16, 1) << accuracy_log;
    var accumulated_probability: u16 = 0;
    var value_count: usize = 0;
    while (accumulated_probability < total_probability) {
        const max_bits: u4 = @intCast(std.math.log2_int(u16, total_probability - accumulated_probability + 1) + 1);
        const small = try reader.read(max_bits - 1);
        const cutoff = (@as(u16, 1) << max_bits) - 1 - (total_probability - accumulated_probability + 1);
        const value = if (small < cutoff)
            small
        else value: {
            const value_read = small + ((try reader.read(1)) << (max_bits - 1));
            break :value if (value_read < @as(u16, 1) << (max_bits - 1))
                value_read
            else
                value_read - cutoff;
        };

        accumulated_probability += if (value != 0) value - 1 else 1;
        values[value_count] = value;
        value_count += 1;

        if (value == 1) {
            while (true) {
                const repeat_flag = try reader.read(2);
                if (repeat_flag + value_count > values.len) return error.CorruptFrame;
                for (0..repeat_flag) |_| {
                    values[value_count] = 1;
                    value_count += 1;
                }
                if (repeat_flag < 3) break;
            }
        }
        if (value_count == values.len) break;
    }

    if (value_count < 2 or accumulated_probability != total_probability or value_count > expected_symbol_count)
        return error.CorruptFrame;
    return Decoded{
        .value_count = value_count,
        .table_len = @as(usize, 1) << accuracy_log,
    };
}

const ReferenceReader = struct {
    bytes: []const u8,
    bit_index: usize = 0,

    fn read(self: *ReferenceReader, count: u4) Error!u16 {
        if (self.bit_index + count > self.bytes.len * 8) return error.TruncatedFrame;
        var value: u16 = 0;
        for (0..count) |offset| {
            const index = self.bit_index + offset;
            value |= @as(u16, (self.bytes[index >> 3] >> @intCast(index & 7)) & 1) << @intCast(offset);
        }
        self.bit_index += count;
        return value;
    }
};

fn parseReference(
    bytes: []const u8,
    expected_symbol_count: usize,
    max_accuracy_log: u4,
    values: *[256]u16,
) Error!Result {
    var reader: ReferenceReader = .{ .bytes = bytes };
    const accuracy_log_biased = try reader.read(4);
    if (accuracy_log_biased > max_accuracy_log -| 5) return error.CorruptFrame;
    const accuracy_log: u4 = @intCast(accuracy_log_biased + 5);
    const total_probability: u16 = @as(u16, 1) << accuracy_log;
    var accumulated_probability: u16 = 0;
    var value_count: usize = 0;
    while (accumulated_probability < total_probability) {
        const max_bits: u4 = @intCast(std.math.log2_int(u16, total_probability - accumulated_probability + 1) + 1);
        const small = try reader.read(max_bits - 1);
        const cutoff = (@as(u16, 1) << max_bits) - 1 - (total_probability - accumulated_probability + 1);
        const value = if (small < cutoff)
            small
        else value: {
            const value_read = small + ((try reader.read(1)) << (max_bits - 1));
            break :value if (value_read < @as(u16, 1) << (max_bits - 1)) value_read else value_read - cutoff;
        };
        accumulated_probability += if (value != 0) value - 1 else 1;
        values[value_count] = value;
        value_count += 1;
        if (value == 1) {
            while (true) {
                const repeat_flag = try reader.read(2);
                if (repeat_flag + value_count > values.len) return error.CorruptFrame;
                for (0..repeat_flag) |_| {
                    values[value_count] = 1;
                    value_count += 1;
                }
                if (repeat_flag < 3) break;
            }
        }
        if (value_count == values.len) break;
    }
    if (value_count < 2 or accumulated_probability != total_probability or value_count > expected_symbol_count)
        return error.CorruptFrame;
    return .{
        .value_count = value_count,
        .table_len = @as(usize, 1) << accuracy_log,
        .bytes_consumed = (reader.bit_index + 7) / 8,
    };
}

test "sequence normalized-count reservoir matches bit oracle" {
    var random_state: u64 = 0x243f_6a88_85a3_08d3;
    var successes: usize = 0;
    for (1..65) |len| {
        for (0..512) |_| {
            var bytes: [64]u8 = undefined;
            for (bytes[0..len]) |*byte| {
                random_state = random_state *% 6_364_136_223_846_793_005 +% 1_442_695_040_888_963_407;
                byte.* = @truncate(random_state >> 32);
            }
            const limits_cases = [_]struct { usize, u4 }{
                .{ 32, 8 },
                .{ 36, 9 },
                .{ 53, 9 },
            };
            for (limits_cases) |limits| {
                var expected_values: [256]u16 = undefined;
                var actual_values: [256]u16 = undefined;
                const expected = parseReference(bytes[0..len], limits[0], limits[1], &expected_values) catch |expected_error| {
                    try std.testing.expectError(expected_error, parse(bytes[0..len], limits[0], limits[1], &actual_values));
                    continue;
                };
                const actual = try parse(bytes[0..len], limits[0], limits[1], &actual_values);
                try std.testing.expectEqual(expected, actual);
                try std.testing.expectEqualSlices(u16, expected_values[0..expected.value_count], actual_values[0..actual.value_count]);
                successes += 1;
            }
        }
    }
    try std.testing.expect(successes > 100);
}

pub fn expectMatchesGeneric(comptime parse_generic: anytype) !void {
    var random_state: u64 = 0x1319_8a2e_0370_7344;
    var accepted: usize = 0;
    for (1..65) |len| {
        for (0..256) |_| {
            var bytes: [64]u8 = undefined;
            for (bytes[0..len]) |*byte| {
                random_state = random_state *% 6_364_136_223_846_793_005 +% 1_442_695_040_888_963_407;
                byte.* = @truncate(random_state >> 32);
            }
            const limits_cases = [_]struct { usize, u4 }{
                .{ 32, 8 },
                .{ 36, 9 },
                .{ 53, 9 },
            };
            for (limits_cases) |limits| {
                var expected_values: [256]u16 = undefined;
                var actual_values: [256]u16 = undefined;
                const expected = parse_generic(bytes[0..len], limits[0], limits[1], &expected_values) catch |expected_error| {
                    try std.testing.expectError(expected_error, parse(bytes[0..len], limits[0], limits[1], &actual_values));
                    continue;
                };
                const actual = try parse(bytes[0..len], limits[0], limits[1], &actual_values);
                try std.testing.expectEqual(expected, actual);
                try std.testing.expectEqualSlices(u16, expected_values[0..expected.value_count], actual_values[0..actual.value_count]);
                accepted += 1;
            }
        }
    }
    try std.testing.expect(accepted > 100);
}
