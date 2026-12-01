//! Raw direct spans retain prefix accounting and caller-buffer borrow contracts.
const std = @import("std");
const t = std.testing;
const allocator = t.allocator;
const guard_len = 16;
const sentinel = 0xa5;

const Fixture = struct { wire: []const u8, plain: []const u8, dictionary: ?[]const u8 = null };
const stored = Fixture{ .wire = &.{ 1, 4, 0, 0xfb, 0xff, 'a', 'b', 'c', 'd' }, .plain = "abcd" };
const fixed = Fixture{ .wire = &.{ 0x4b, 0x4c, 0x4a, 0x4e, 0x49, 0x4d, 3, 0 }, .plain = "abcdef" };
const dynamic = Fixture{
    .wire = &.{ 0x3d, 0xc6, 0x39, 0x11, 0, 0, 0x0c, 2, 0x30, 0x2b, 0xb5, 0x52, 0x1e, 0xff, 0x96, 0x38, 0x16, 0x96, 0x5c, 0x1e, 0x94, 0xcb, 0x6d, 1 },
    .plain = "ABCDEABCD ABCDEABCD",
};
// Python zlib raw DEFLATE, dictionary="abcdefghijklmnop".
const dictionary_fixture = Fixture{ .wire = &.{ 0x8b, 0x48, 0x44, 0x13, 0, 0 }, .plain = "Xabcdefghijklmnop", .dictionary = "abcdefghijklmnop" };

pub fn contracts(comptime C: type) !void {
    for ([_]Fixture{ stored, fixed, dynamic, dictionary_fixture }) |fixture| {
        const chunks = try byteChunks(fixture.wire);
        defer allocator.free(chunks);
        try success(C, fixture, chunks, fixture.wire, fixture.wire.len);
        try physicalGaps(C, fixture);
        try truncationsAndCapacity(C, fixture);
    }
    // A valid empty stream is distinct from missing compressed bytes.
    const empty = Fixture{ .wire = &.{ 3, 0 }, .plain = "" };
    const empty_chunks = [_][]const u8{ "", empty.wire[0..1], "", empty.wire[1..], "" };
    try success(C, empty, &empty_chunks, empty.wire, empty.wire.len);
    const no_chunks = [_][]const u8{};
    const only_empty = [_][]const u8{ "", "", "" };
    var output: [8]u8 = @splat(sentinel);
    try t.expectError(error.TruncatedFrame, C.decodeRawChunksInto(&no_chunks, &output));
    try t.expectError(error.TruncatedFrame, C.decodeRawChunksIntoWithDictionary(&only_empty, &output, "dict"));
    try t.expect(std.mem.allEqual(u8, &output, sentinel));
    try crossBlockHistory(C);
    try trailingPrefix(C);
    try aliasAdmission(C);
}

fn direct(comptime C: type, chunks: []const []const u8, output: []u8, dictionary: ?[]const u8) C.Error!C.DecodeResult {
    return if (dictionary) |dict| C.decodeRawChunksIntoWithDictionary(chunks, output, dict) else C.decodeRawChunksInto(chunks, output);
}

fn success(comptime C: type, fixture: Fixture, chunks: []const []const u8, complete_input: []const u8, consumed: usize) !void {
    const oracle_storage = try allocator.alloc(u8, fixture.plain.len + 17 + 2 * guard_len);
    defer allocator.free(oracle_storage);
    const direct_storage = try allocator.alloc(u8, oracle_storage.len);
    defer allocator.free(direct_storage);
    const joined_storage = try allocator.alloc(u8, oracle_storage.len);
    defer allocator.free(joined_storage);
    const scratch = try allocator.alloc(u8, complete_input.len);
    defer allocator.free(scratch);
    for ([_]usize{ fixture.plain.len, fixture.plain.len + 17 }) |capacity| {
        const storage_len = capacity + 2 * guard_len;
        @memset(oracle_storage, sentinel);
        @memset(joined_storage, sentinel);
        const oracle = try C.decodeRawAutoWithDictionary(complete_input, fixture.dictionary orelse "", oracle_storage[guard_len..][0..capacity]);
        try t.expectEqual(consumed, oracle.input_read);
        try t.expectEqual(fixture.plain.len, oracle.output_written);
        const joined = try C.decodeRawChunksWithDictionary(chunks, scratch, joined_storage[guard_len..][0..capacity], fixture.dictionary orelse "");
        try t.expectEqualDeep(oracle, joined);
        try t.expectEqualSlices(u8, fixture.plain, joined_storage[guard_len..][0..fixture.plain.len]);
        try guards(joined_storage[0..storage_len], capacity);
        // Reuse the same input descriptors after each decode.
        for (0..2) |_| {
            @memset(direct_storage, sentinel);
            const result = try direct(C, chunks, direct_storage[guard_len..][0..capacity], fixture.dictionary);
            try t.expectEqualDeep(oracle, result);
            try t.expectEqualSlices(u8, fixture.plain, direct_storage[guard_len..][0..fixture.plain.len]);
            try guards(direct_storage[0..storage_len], capacity);
            if (capacity == fixture.plain.len) try t.expectEqualSlices(u8, oracle_storage[0..storage_len], direct_storage[0..storage_len]);
        }
        if (fixture.dictionary == null) {
            const result = try C.decodeRawChunksIntoWithDictionary(chunks, direct_storage[guard_len..][0..capacity], "");
            try t.expectEqualDeep(oracle, result);
            try t.expectEqualSlices(u8, fixture.plain, direct_storage[guard_len..][0..fixture.plain.len]);
            try guards(direct_storage[0..storage_len], capacity);
        }
    }
}

fn guards(storage: []const u8, capacity: usize) !void {
    try t.expect(std.mem.allEqual(u8, storage[0..guard_len], sentinel));
    try t.expect(std.mem.allEqual(u8, storage[guard_len + capacity ..], sentinel));
}

fn physicalGaps(comptime C: type, fixture: Fixture) !void {
    // Every borrowed byte has poison on both sides; consecutive nonempty spans
    // have different physical addresses with two bytes between them.
    const poison = 0xd7;
    const slots = try allocator.alloc(u8, fixture.wire.len * 3);
    defer allocator.free(slots);
    @memset(slots, poison);
    const chunks = try allocator.alloc([]const u8, fixture.wire.len * 2 + 2);
    defer allocator.free(chunks);
    chunks[0] = slots[0..0];
    for (fixture.wire, 0..) |byte, index| {
        const offset = index * 3 + 1;
        slots[offset] = byte;
        chunks[index * 2 + 1] = slots[offset .. offset + 1];
        chunks[index * 2 + 2] = slots[offset + 1 .. offset + 1];
        if (index != 0) {
            const previous = chunks[(index - 1) * 2 + 1];
            try t.expectEqual(@intFromPtr(previous.ptr) + 3, @intFromPtr(chunks[index * 2 + 1].ptr));
        }
    }
    chunks[chunks.len - 1] = slots[slots.len..];
    try success(C, fixture, chunks, fixture.wire, fixture.wire.len);
    for (fixture.wire, 0..) |byte, index| {
        try t.expectEqual(@as(u8, poison), slots[index * 3]);
        try t.expectEqual(byte, slots[index * 3 + 1]);
        try t.expectEqual(@as(u8, poison), slots[index * 3 + 2]);
    }
}

fn truncationsAndCapacity(comptime C: type, fixture: Fixture) !void {
    const storage = try allocator.alloc(u8, fixture.plain.len + 2 * guard_len);
    defer allocator.free(storage);
    const oracle = try allocator.alloc(u8, fixture.plain.len);
    defer allocator.free(oracle);
    for (0..fixture.wire.len) |cut| {
        const prefix = fixture.wire[0..cut];
        const chunks = try byteChunks(prefix);
        defer allocator.free(chunks);
        const expected = blk: {
            _ = C.decodeRawAutoWithDictionary(prefix, fixture.dictionary orelse "", oracle) catch |err| break :blk err;
            return error.ExpectedTruncation;
        };
        @memset(storage, sentinel);
        try t.expectError(expected, direct(C, chunks, storage[guard_len..][0..fixture.plain.len], fixture.dictionary));
        try guards(storage, fixture.plain.len);
    }
    const chunks = try byteChunks(fixture.wire);
    defer allocator.free(chunks);
    for ([_]usize{ 0, fixture.plain.len - 1 }) |capacity| {
        @memset(storage, sentinel);
        const caller_storage = storage[0 .. capacity + 2 * guard_len];
        try t.expectError(error.OutputTooSmall, direct(C, chunks, caller_storage[guard_len..][0..capacity], fixture.dictionary));
        try guards(caller_storage, capacity);
    }
}

fn crossBlockHistory(comptime C: type) !void {
    const plain = "0123456789abcdef" ** 4096;
    const fixed_wire = try C.encodeRawFixedSplitAlloc(allocator, plain, 8192, C.optionsForLevel(.default));
    defer allocator.free(fixed_wire);
    const dynamic_wire = try C.encodeRawDynamicSplitAlloc(allocator, plain, 8192, C.optionsForLevel(.default));
    defer allocator.free(dynamic_wire);
    for ([_][]const u8{ fixed_wire, dynamic_wire }) |wire| {
        const chunks = try byteChunks(wire);
        defer allocator.free(chunks);
        try success(C, .{ .wire = wire, .plain = plain }, chunks, wire, wire.len);
    }
    // A non-final Stored block followed by Fixed matches into its history.
    const mixed = [_]u8{ 0, 3, 0, 0xfc, 0xff, 'a', 'b', 'c', 0x03, 0x22, 0 };
    const mixed_chunks = try byteChunks(&mixed);
    defer allocator.free(mixed_chunks);
    try success(C, .{ .wire = &mixed, .plain = "abcabc" }, mixed_chunks, &mixed, mixed.len);
}

fn trailingPrefix(comptime C: type) !void {
    for ([_]Fixture{ stored, fixed, dynamic, dictionary_fixture }) |fixture| {
        const trailing = try allocator.alloc(u8, fixture.wire.len + fixed.wire.len + 3);
        defer allocator.free(trailing);
        @memcpy(trailing[0..fixture.wire.len], fixture.wire);
        @memcpy(trailing[fixture.wire.len..][0..fixed.wire.len], fixed.wire);
        @memcpy(trailing[fixture.wire.len + fixed.wire.len ..], "xyz");
        const chunks = try byteChunks(trailing);
        defer allocator.free(chunks);
        try success(C, fixture, chunks, trailing, fixture.wire.len);
        // Stream boundary falls inside a span, ahead of both another frame and junk.
        const spanning = [_][]const u8{ "", trailing[0..1], trailing[1 .. fixture.wire.len + 1], "", trailing[fixture.wire.len + 1 ..] };
        try success(C, fixture, &spanning, trailing, fixture.wire.len);
    }
}

fn aliasAdmission(comptime C: type) !void {
    inline for (.{ false, true }) |with_dictionary| {
        inline for (0..7) |site| {
            var backing: [192]u8 = @splat(sentinel);
            @memcpy(backing[64..][0..stored.wire.len], stored.wire);
            @memcpy(backing[64 + stored.wire.len ..][0..4], "TAIL");
            @memcpy(backing[128..144], "abcdefghijklmnop");
            var table = [_][]const u8{ backing[64..69], "", backing[69 .. 64 + stored.wire.len], "" };
            var output: []u8 = backing[69..73];
            const dict: ?[]const u8 = if (with_dictionary) backing[128..144] else null;
            switch (site) {
                0 => {}, // Later Stored payload cannot be overwritten before it is read.
                1 => output = backing[57..65], // Only unused output tail overlaps input.
                2 => output = std.mem.asBytes(&table)[@sizeOf([]const u8)..][0..4],
                3 => {
                    table[2] = backing[69 .. 64 + stored.wire.len + 4];
                    output = backing[64 + stored.wire.len ..][0..4];
                }, // Even trailing compressed spans remain borrowed.
                4 => output = backing[64 + stored.wire.len - 1 ..][0..4],
                5 => {
                    if (!with_dictionary) continue;
                    output = backing[128..145];
                },
                6 => {
                    if (!with_dictionary) continue;
                    output = backing[121..129];
                }, // Unused output tail overlaps dictionary.
                else => unreachable,
            }
            const before = backing;
            const table_before = table;
            try t.expectError(error.InvalidBlockPlan, direct(C, &table, output, dict));
            try t.expectEqualSlices(u8, &before, &backing);
            for (table_before, table) |old, current| {
                try t.expectEqual(old.ptr, current.ptr);
                try t.expectEqual(old.len, current.len);
            }
            var retry: [4]u8 = undefined;
            const result = try direct(C, &table, &retry, dict);
            try t.expectEqual(stored.wire.len, result.input_read);
            try t.expectEqualSlices(u8, stored.plain, &retry);
            try t.expectEqualSlices(u8, &before, &backing);
        }
    }
    // Read borrows may overlap each other; exact adjacency and empty slices are safe.
    var backing: [64]u8 = @splat(sentinel);
    @memcpy(backing[16..][0..stored.wire.len], stored.wire);
    const table = [_][]const u8{ backing[16..21], backing[21..25], backing[25..25] };
    const result = try C.decodeRawChunksIntoWithDictionary(&table, backing[25..29], backing[16..25]);
    try t.expectEqual(stored.wire.len, result.input_read);
    try t.expectEqualSlices(u8, stored.plain, backing[25..29]);
    try t.expectEqualSlices(u8, stored.wire, backing[16..25]);
}

fn byteChunks(bytes: []const u8) ![][]const u8 {
    const chunks = try allocator.alloc([]const u8, bytes.len * 2 + 2);
    chunks[0] = bytes[0..0];
    for (bytes, 0..) |_, index| {
        chunks[index * 2 + 1] = bytes[index .. index + 1];
        chunks[index * 2 + 2] = bytes[index + 1 .. index + 1];
    }
    chunks[chunks.len - 1] = bytes[bytes.len..];
    return chunks;
}
