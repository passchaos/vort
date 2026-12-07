//! Entropy coding shared by the decoders of the earlier Zstd formats.
//!
//! A backward bit reader, FSE decoding tables, normalized counts and
//! Huffman tables with their streams. The formats differ only in how a
//! stream of Huffman weights ends, which `readHuffman` takes from the
//! version.

const std = @import("std");

pub const Error = error{ TruncatedFrame, CorruptFrame };

pub const Version = enum {
    v01,
    v02,
    v03,
    v04,
    v05,
    v06,
    v07,

    /// The magic number of a frame as a little-endian read of its first
    /// four bytes sees it. The tool of 0.1 wrote its magic number the
    /// other way round, so the value differs from the documented one.
    pub fn magic(self: Version) u32 {
        return switch (self) {
            .v01 => 0x1EB52FFD,
            .v02 => 0xFD2FB522,
            .v03 => 0xFD2FB523,
            .v04 => 0xFD2FB524,
            .v05 => 0xFD2FB525,
            .v06 => 0xFD2FB526,
            .v07 => 0xFD2FB527,
        };
    }
};

fn highbit8(value: u8) u3 {
    std.debug.assert(value != 0);
    return @intCast(7 - @clz(value));
}

fn highbit16(value: u16) u4 {
    std.debug.assert(value != 0);
    return @intCast(15 - @clz(value));
}

fn highbit32(value: u32) u5 {
    std.debug.assert(value != 0);
    return @intCast(31 - @clz(value));
}

/// Whether `dictionary` starts with the magic of the dictionary format of
/// `version`, which adds entropy tables to its content.
pub const BitReader = struct {
    bytes: []const u8,
    /// Bits not read yet, counted from the start of the stream.
    remaining: usize,

    pub fn init(bytes: []const u8) Error!BitReader {
        if (bytes.len == 0) return error.CorruptFrame;
        const last = bytes[bytes.len - 1];
        if (last == 0) return error.CorruptFrame;
        return .{ .bytes = bytes, .remaining = (bytes.len - 1) * 8 + highbit8(last) };
    }

    /// The next `count` bits. Bits below the start of the stream read as
    /// zero.
    pub fn peek(self: BitReader, count: u6) u32 {
        const available = @min(@as(usize, count), self.remaining);
        const low = self.remaining - available;
        const first = low / 8;
        var window: u64 = 0;
        for (0..@min(@as(usize, 8), self.bytes.len - first)) |i| {
            window |= @as(u64, self.bytes[first + i]) << @intCast(8 * i);
        }
        const value = (window >> @intCast(low % 8)) & ((@as(u64, 1) << @intCast(available)) - 1);
        return @intCast(value << @intCast(count - available));
    }

    pub fn skip(self: *BitReader, count: u6) Error!void {
        if (count > self.remaining) return error.TruncatedFrame;
        self.remaining -= count;
    }

    pub fn read(self: *BitReader, count: u6) Error!u32 {
        const value = self.peek(count);
        try self.skip(count);
        return value;
    }

    /// Consume the bits of a state update whose result is never read. The
    /// return value tells whether the stream had fewer bits.
    pub fn consumePastEnd(self: *BitReader, count: u6) bool {
        if (count > self.remaining) {
            self.remaining = 0;
            return true;
        }
        self.remaining -= count;
        return false;
    }
};

/// Decoding table of one FSE distribution with at most `max_log` bits of
/// state.
pub fn FseTable(comptime max_log: u5) type {
    return struct {
        const Self = @This();
        const Entry = struct { symbol: u8, bits: u5, base: u16 };

        log: u5,
        entries: [1 << max_log]Entry = undefined,

        /// Build the table of a normalized distribution whose absolute
        /// counts add up to `1 << log`. A count of -1 marks a symbol that
        /// takes one slot at the top of the table.
        pub fn build(norm: []const i16, log: u5) Error!Self {
            const size = @as(usize, 1) << log;
            var table = Self{ .log = log };
            var next: [256]u16 = @splat(0);
            var symbols: [1 << max_log]u8 = undefined;
            var top: isize = @intCast(size - 1);
            for (norm, 0..) |count, symbol| {
                if (count == -1) {
                    symbols[@intCast(top)] = @intCast(symbol);
                    top -= 1;
                    next[symbol] = 1;
                } else if (count > 0) {
                    next[symbol] = @intCast(count);
                }
            }
            const step = (size >> 1) + (size >> 3) + 3;
            const mask = size - 1;
            var position: usize = 0;
            for (norm, 0..) |count, symbol| {
                var i: i16 = 0;
                while (i < count) : (i += 1) {
                    symbols[position] = @intCast(symbol);
                    position = (position + step) & mask;
                    while (@as(isize, @intCast(position)) > top) position = (position + step) & mask;
                }
            }
            if (position != 0) return error.CorruptFrame;
            for (0..size) |slot| {
                const symbol = symbols[slot];
                const state = next[symbol];
                next[symbol] += 1;
                const bits: u5 = @intCast(log - highbit16(state));
                table.entries[slot] = .{
                    .symbol = symbol,
                    .bits = bits,
                    .base = @intCast((@as(usize, state) << bits) - size),
                };
            }
            return table;
        }

        /// The table of a stream that repeats one symbol.
        pub fn repeated(symbol: u8) Self {
            var table = Self{ .log = 0 };
            table.entries[0] = .{ .symbol = symbol, .bits = 0, .base = 0 };
            return table;
        }

        /// The table of a stream whose symbols all take `log` bits, so
        /// that the state is the symbol.
        pub fn flat(log: u5) Self {
            var table = Self{ .log = log };
            for (table.entries[0 .. @as(usize, 1) << log], 0..) |*entry, symbol| {
                entry.* = .{ .symbol = @intCast(symbol), .bits = log, .base = 0 };
            }
            return table;
        }

        pub fn update(self: *const Self, state: *u16, bits: *BitReader) Error!void {
            const entry = self.entries[state.*];
            state.* = entry.base + @as(u16, @intCast(try bits.read(entry.bits)));
        }

        /// Update a state whose result is never read, as at the end of a
        /// stream of unknown length. The return value tells whether the
        /// stream had fewer bits.
        pub fn updatePastEnd(self: *const Self, state: *u16, bits: *BitReader) bool {
            const entry = self.entries[state.*];
            state.* = entry.base + @as(u16, @intCast(bits.peek(entry.bits)));
            return bits.consumePastEnd(entry.bits);
        }
    };
}

/// Thirty-two bits of `src` at bit position `position`. Bits past the end
/// of `src` read as zero.
fn load(src: []const u8, position: usize) u32 {
    const first = position / 8;
    if (first >= src.len) return 0;
    var window: u64 = 0;
    for (0..@min(@as(usize, 8), src.len - first)) |i| {
        window |= @as(u64, src[first + i]) << @intCast(8 * i);
    }
    return @truncate(window >> @intCast(position % 8));
}

/// Read a normalized distribution. `norm` receives one count per symbol
/// up to the last one the header describes, and no more than `max_symbol`
/// plus one. `consumed` receives the bytes of the header.
pub fn readNormalizedCounts(src: []const u8, norm: []i16, max_symbol: usize, consumed: *usize) Error!struct { log: u5, max_symbol: usize } {
    if (src.len < 4) return error.TruncatedFrame;
    var position: usize = 0;
    const log: u5 = @intCast((load(src, position) & 0xF) + 5);
    // The reference builds no table above twelve bits of state, and a
    // larger one would not leave room for its counts.
    if (log > 12) return error.CorruptFrame;
    position += 4;
    var remaining: i32 = (@as(i32, 1) << log) + 1;
    var threshold: i32 = @as(i32, 1) << log;
    var width: u5 = log + 1;
    var count: usize = 0;
    var previous_zero = false;
    while (remaining > 1 and count <= max_symbol) {
        if (previous_zero) {
            var zeros = count;
            while (load(src, position) & 0xFFFF == 0xFFFF) {
                zeros += 24;
                position += 16;
            }
            while (load(src, position) & 3 == 3) {
                zeros += 3;
                position += 2;
            }
            zeros += load(src, position) & 3;
            position += 2;
            if (zeros > max_symbol) return error.CorruptFrame;
            while (count < zeros) : (count += 1) norm[count] = 0;
        }
        const bits = load(src, position);
        const max = (2 * threshold - 1) - remaining;
        var value: i32 = undefined;
        if (@as(i32, @intCast(bits & @as(u32, @intCast(threshold - 1)))) < max) {
            value = @intCast(bits & @as(u32, @intCast(threshold - 1)));
            position += width - 1;
        } else {
            value = @intCast(bits & @as(u32, @intCast(2 * threshold - 1)));
            if (value >= threshold) value -= max;
            position += width;
        }
        value -= 1;
        remaining -= @intCast(@abs(value));
        norm[count] = @intCast(value);
        count += 1;
        previous_zero = value == 0;
        while (remaining < threshold) {
            width -= 1;
            threshold >>= 1;
        }
    }
    if (remaining != 1) return error.CorruptFrame;
    const used = (position + 7) / 8;
    if (used > src.len) return error.TruncatedFrame;
    consumed.* = used;
    return .{ .log = log, .max_symbol = count - 1 };
}

const huffman_log_max = 13;

pub const HuffmanTable = struct {
    const Entry = struct { symbol: u8, bits: u4 };

    log: u5,
    entries: [1 << huffman_log_max]Entry = undefined,
};

/// Decode FSE-compressed Huffman weights into `weights`, at most 255 of
/// them, and return their count.
fn decodeWeights(src: []const u8, table: *FseTable(12), weights: *[256]u8) Error!usize {
    var norm: [256]i16 = undefined;
    var header: usize = 0;
    const counts = try readNormalizedCounts(src, &norm, 255, &header);
    if (header >= src.len) return error.TruncatedFrame;
    table.* = try FseTable(12).build(norm[0 .. counts.max_symbol + 1], counts.log);
    var bits = try BitReader.init(src[header..]);
    var first: u16 = @intCast(try bits.read(counts.log));
    var second: u16 = @intCast(try bits.read(counts.log));
    var count: usize = 0;
    while (true) {
        if (count > 253) return error.CorruptFrame;
        weights[count] = table.entries[first].symbol;
        count += 1;
        if (table.updatePastEnd(&first, &bits)) {
            weights[count] = table.entries[second].symbol;
            count += 1;
            break;
        }
        if (count > 253) return error.CorruptFrame;
        weights[count] = table.entries[second].symbol;
        count += 1;
        if (table.updatePastEnd(&second, &bits)) {
            weights[count] = table.entries[first].symbol;
            count += 1;
            break;
        }
    }
    return count;
}

/// Decode FSE-compressed Huffman weights of a 0.5 frame into `weights`,
/// at most 255 of them, and return their count. The stream of 0.5 ends
/// once it is consumed exactly and the state of the next symbol is zero,
/// or when a state update reads past its end, and both states must then be
/// zero.
fn decodeWeights05(src: []const u8, table: *FseTable(12), weights: *[256]u8) Error!usize {
    var norm: [256]i16 = undefined;
    var header: usize = 0;
    const counts = try readNormalizedCounts(src, &norm, 255, &header);
    if (header >= src.len) return error.TruncatedFrame;
    const distribution = norm[0 .. counts.max_symbol + 1];
    table.* = try FseTable(12).build(distribution, counts.log);
    // A symbol that takes half the table or more leaves no bits to its
    // state updates, and the reference decoder then stops on the consumed
    // stream alone.
    const fast = blk: {
        const large: i16 = @intCast(@as(usize, 1) << @intCast(counts.log - 1));
        for (distribution) |count| {
            if (count >= large) break :blk false;
        }
        break :blk true;
    };
    var bits = try BitReader.init(src[header..]);
    var first: u16 = @intCast(try bits.read(counts.log));
    var second: u16 = @intCast(try bits.read(counts.log));
    var count: usize = 0;
    var overflowed = false;
    while (true) {
        if (overflowed or count == weights.len - 1 or (bits.remaining == 0 and (fast or first == 0))) break;
        weights[count] = table.entries[first].symbol;
        count += 1;
        overflowed = table.updatePastEnd(&first, &bits);
        if (overflowed or count == weights.len - 1 or (bits.remaining == 0 and (fast or second == 0))) break;
        weights[count] = table.entries[second].symbol;
        count += 1;
        overflowed = table.updatePastEnd(&second, &bits);
    }
    if (overflowed or first != 0 or second != 0) return error.CorruptFrame;
    return count;
}

/// Read a Huffman table description into `table`. `consumed` receives the
/// bytes of the description.
pub fn readHuffman(version: Version, table: *HuffmanTable, weights_table: *FseTable(12), src: []const u8, consumed: *usize) Error!void {
    if (src.len == 0) return error.TruncatedFrame;
    var weights: [256]u8 = undefined;
    var count: usize = 0;
    var size: usize = 0;
    const header = src[0];
    if (header >= 242) {
        // One repeated weight.
        const lengths = [14]usize{ 1, 2, 3, 4, 7, 8, 15, 16, 31, 32, 63, 64, 127, 128 };
        count = lengths[header - 242];
        @memset(weights[0..count], 1);
    } else if (header >= 128) {
        // Two four-bit weights per byte.
        count = header - 127;
        size = (count + 1) / 2;
        if (size + 1 > src.len) return error.TruncatedFrame;
        for (weights[0..count], 0..) |*weight, index| {
            const byte = src[1 + index / 2];
            weight.* = if (index % 2 == 0) byte >> 4 else byte & 15;
        }
    } else {
        // Weights compressed with FSE. The last one is implied.
        size = header;
        if (size + 1 > src.len) return error.TruncatedFrame;
        count = if (version == .v04 or version == .v05 or version == .v03 or version == .v02 or version == .v01)
            try decodeWeights05(src[1..][0..size], weights_table, &weights)
        else
            try decodeWeights(src[1..][0..size], weights_table, &weights);
    }

    var ranks: [16]u32 = @splat(0);
    var total: u32 = 0;
    for (weights[0..count]) |weight| {
        if (weight >= 16) return error.CorruptFrame;
        ranks[weight] += 1;
        total += (@as(u32, 1) << @intCast(weight)) >> 1;
    }
    if (total == 0) return error.CorruptFrame;
    const log = highbit32(total) + 1;
    if (log > huffman_log_max) return error.CorruptFrame;
    // The implied last weight completes the table to a power of two.
    const rest = (@as(u32, 1) << @intCast(log)) - total;
    if (!std.math.isPowerOfTwo(rest)) return error.CorruptFrame;
    weights[count] = highbit32(rest) + 1;
    ranks[weights[count]] += 1;
    count += 1;
    // A complete tree pairs its shortest codewords.
    if (ranks[1] < 2 or ranks[1] % 2 != 0) return error.CorruptFrame;

    // The codewords of a weight fill a range of the lookup index, the
    // longest codewords first.
    var start: [16]u32 = @splat(0);
    var next: u32 = 0;
    for (1..@as(usize, log) + 1) |weight| {
        start[weight] = next;
        next += ranks[weight] << @intCast(weight - 1);
    }
    for (weights[0..count], 0..) |weight, symbol| {
        // A weight of zero keeps the symbol out of the tree.
        const length = (@as(u32, 1) << @intCast(weight)) >> 1;
        for (start[weight]..start[weight] + length) |index| {
            table.entries[index] = .{ .symbol = @intCast(symbol), .bits = @intCast(log + 1 - weight) };
        }
        start[weight] += length;
    }
    table.log = log;
    consumed.* = size + 1;
}

/// Decode `dst.len` symbols from one Huffman stream, which must be
/// consumed exactly.
/// Decode `dst.len` symbols from `bits`.
fn decodeSymbols(table: *const HuffmanTable, bits: *BitReader, dst: []u8) Error!void {
    for (dst) |*byte| {
        const entry = table.entries[bits.peek(table.log)];
        try bits.skip(entry.bits);
        byte.* = entry.symbol;
    }
}

/// Decode `dst.len` symbols from one Huffman stream, which must be
/// consumed exactly.
pub fn decodeHuffmanStream(table: *const HuffmanTable, src: []const u8, dst: []u8) Error!void {
    var bits = try BitReader.init(src);
    try decodeSymbols(table, &bits, dst);
    if (bits.remaining != 0) return error.CorruptFrame;
}

/// Decode `dst` from four Huffman streams behind a six-byte jump table.
pub fn decodeHuffmanStreams(table: *const HuffmanTable, src: []const u8, dst: []u8) Error!void {
    if (src.len < 10) return error.CorruptFrame;
    const first: usize = std.mem.readInt(u16, src[0..2], .little);
    const second: usize = std.mem.readInt(u16, src[2..4], .little);
    const third: usize = std.mem.readInt(u16, src[4..6], .little);
    if (first + second + third + 6 > src.len) return error.CorruptFrame;
    const segment = (dst.len + 3) / 4;
    if (segment * 3 > dst.len) return error.CorruptFrame;
    try decodeHuffmanStream(table, src[6..][0..first], dst[0..segment]);
    try decodeHuffmanStream(table, src[6 + first ..][0..second], dst[segment..][0..segment]);
    try decodeHuffmanStream(table, src[6 + first + second ..][0..third], dst[2 * segment ..][0..segment]);
    try decodeHuffmanStream(table, src[6 + first + second + third ..], dst[3 * segment ..]);
}

/// Decode `dst` from the four Huffman streams of a 0.1 frame, which lie
/// behind a six-byte jump table and take turns at every fourth symbol. The
/// symbols that do not fill a round of sixteen follow in the first stream.
/// Every stream must be consumed exactly.
pub fn decodeHuffmanStreams01(table: *const HuffmanTable, src: []const u8, dst: []u8) Error!void {
    if (src.len < 10) return error.CorruptFrame;
    const first: usize = std.mem.readInt(u16, src[0..2], .little);
    const second: usize = std.mem.readInt(u16, src[2..4], .little);
    const third: usize = std.mem.readInt(u16, src[4..6], .little);
    // The fourth stream must hold at least one byte.
    if (first + second + third + 6 >= src.len) return error.CorruptFrame;
    const lengths = [4]usize{ first, second, third, src.len - 6 - first - second - third };
    var streams: [4]BitReader = undefined;
    var start: usize = 6;
    for (lengths, &streams) |length, *stream| {
        stream.* = try BitReader.init(src[start..][0..length]);
        start += length;
    }
    const rounds = dst.len / 16;
    var symbols: [4]u8 = undefined;
    for (0..rounds) |round| {
        for (&streams, 0..) |*stream, index| {
            try decodeSymbols(table, stream, &symbols);
            for (symbols, 0..) |symbol, j| dst[16 * round + 4 * j + index] = symbol;
        }
    }
    try decodeSymbols(table, &streams[0], dst[16 * rounds ..]);
    for (streams) |stream| {
        if (stream.remaining != 0) return error.CorruptFrame;
    }
}
