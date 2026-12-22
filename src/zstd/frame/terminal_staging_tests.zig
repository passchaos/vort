const std = @import("std");
const builtin = @import("builtin");
const zstd = @import("../../zstd.zig");
const staging = @import("terminal_staging.zig");
const t = std.testing;

// Frozen second member of the Silesia 4 KiB L3 no-content-size fixture.
// libzstd 1.6.0 decoded this frame and the 8,192/9,216-byte window variants
// to the same bytes. The sequence bitstream begins at wire byte 1,259.
const hex = std.mem.trim(u8, @embedFile("../testdata/libzstd-4k-terminal.frame.hex"), " \r\n\t");
const plain_digest = "5c5e01ba63f560e6385e38bea918caf3cc4dae1847bc19411dcef339a3c708a1";
const allocator = t.allocator;

fn expectDigest(plain: []const u8) !void {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(plain, &digest, .{});
    try t.expectEqualStrings(plain_digest, &std.fmt.bytesToHex(digest, .lower));
}

fn tryStage(comptime Codec: type, a: std.mem.Allocator, out: *std.ArrayList(u8), wire: []const u8) !bool {
    const header = try zstd.inspectNativeFrameHeader(wire);
    var offset = header.payload_offset;
    const appended = try staging.tryAppend(Codec, a, out, wire, &offset, header, false);
    try t.expectEqual(if (appended) wire.len else header.payload_offset, offset);
    return appended;
}

pub fn checkShortHeader(comptime classify: anytype) !void {
    // A three-byte four-stream header for 64 literals and 10 compressed bytes.
    // The probe reads no entropy data. The sequence count starts at byte 13.
    var payload: [17]u8 = @splat(0);
    std.mem.writeInt(u24, payload[0..3], 6 | (64 << 4) | (10 << 14), .little);
    const counts = [_][]const u8{ &.{64}, &.{ 129, 0 }, &.{ 255, 0, 0 } };
    for (counts) |count| {
        @memcpy(payload[13..][0..count.len], count);
        const mode = 13 + count.len;
        payload[mode] = 0xa8;
        const block = payload[0 .. mode + 1];
        try t.expect(classify(block, 64) == .dense);
        try t.expect(classify(block, 63) == .other);
        for (0..block.len) |end| try t.expect(classify(block[0..end], 64) == .other);
        payload[mode] = 0xa0; // ML uses a predefined table.
        try t.expect(classify(block, 64) == .mixed);
        payload[mode] = 0xa9; // Reserved low bit.
        try t.expect(classify(block, 64) == .other);
    }
    payload[13..15].* = .{ 63, 0xa8 };
    try t.expect(classify(payload[0..15], 64) == .other);
    payload[13..15].* = .{ 1, 0x44 }; // RLE, predefined, RLE.
    try t.expect(classify(payload[0..15], 64) == .mixed);
    payload[14] = 0x4c; // Match length repeats a missing table.
    try t.expect(classify(payload[0..15], 64) == .other);
    payload[13..15].* = .{ 64, 0xa8 };
    payload[0] &= ~@as(u8, 4); // Single-stream compressed literals.
    try t.expect(classify(payload[0..15], 64) == .other);
    payload[0] |= 5; // Four-stream treeless literals require a previous table.
    try t.expect(classify(payload[0..15], 64) == .other);
}

fn checkShortMember(comptime Codec: type) !void {
    // libzstd 1.6.0, first 16 KiB of Silesia nci, level 19, FCS disabled.
    // One 1,375-byte block with 918 Huffman literals and 468 all-FSE sequences.
    const encoded = comptime std.mem.trim(u8, @embedFile("../testdata/libzstd-short-nci-terminal.frame.hex"), " \r\n\t");
    var wire: [encoded.len / 2]u8 = undefined;
    _ = try std.fmt.hexToBytes(&wire, encoded);
    const plain = try zstd.decodeFrameAlloc(allocator, &wire);
    defer allocator.free(plain);
    try t.expectEqual(@as(usize, 16 * 1024), plain.len);
    try t.expectEqual(@as(u32, 0x6d46b4de), std.hash.Crc32.hash(plain));
    const ordinary = try zstd.decodeFrameAllocWithDictionary(allocator, &wire, zstd.NativeDictionary.initRawContent(""));
    defer allocator.free(ordinary);
    try t.expectEqualSlices(u8, ordinary, plain);
    if (builtin.cpu.arch != .x86_64) return;

    // At 16 KiB and at the next representable window (18 KiB), the direct
    // staging route must publish the entire output after any prior members.
    for ([_]u8{ 32, 33 }) |window| {
        wire[5] = window;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        try out.appendSlice(allocator, "old");
        try t.expect(try tryStage(Codec, allocator, &out, &wire));
        try t.expectEqualStrings("old", out.items[0..3]);
        try t.expectEqualSlices(u8, plain, out.items[3..]);
    }
    var failing = t.FailingAllocator.init(allocator, .{ .fail_index = 0 });
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    wire[5] = 24; // 8 KiB cannot hold this regenerated block.
    try t.expect(!try tryStage(Codec, failing.allocator(), &out, &wire));
    try t.expect(!failing.has_induced_failure);
    wire[5] = 32;
    try t.expectError(error.OutOfMemory, tryStage(Codec, failing.allocator(), &out, &wire));
    try t.expectEqual(@as(usize, 0), out.items.len);
}

fn checkCapacities(comptime Codec: type, wire: []u8, plain: []const u8) !void {
    const descriptor = wire[5];
    defer wire[5] = descriptor;
    for ([_]u8{ 16, 24, 25 }) |window| {
        wire[5] = window; // 4,096, 8,192 and 9,216 bytes.
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        try out.appendSlice(allocator, "prefix");
        try t.expect(try tryStage(Codec, allocator, &out, wire));
        try t.expectEqualStrings("prefix", out.items[0..6]);
        try t.expectEqualSlices(u8, plain, out.items[6..]);
    }

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    var failing = t.FailingAllocator.init(allocator, .{ .fail_index = 0 });
    wire[5] = 15; // The 3,840-byte output limit cuts off the last sequences.
    try t.expect(!try tryStage(Codec, failing.allocator(), &out, wire));
    try t.expectError(error.CorruptFrame, zstd.decodeFrameAlloc(failing.allocator(), wire));
    try t.expect(!failing.has_induced_failure);

    wire[5] = 49; // The 72 KiB window is outside both staging capacities.
    try t.expect(!try tryStage(Codec, failing.allocator(), &out, wire));
    wire[5] = descriptor;
    try t.expect(!try tryStage(Codec, failing.allocator(), &out, wire[0 .. wire.len - 1]));
    wire[6] ^= 1; // A non-terminal block always uses the member decoder.
    try t.expect(!try tryStage(Codec, failing.allocator(), &out, wire));
    wire[6] ^= 1;
    try t.expectEqual(@as(usize, 0), out.items.len);
    try t.expect(!failing.has_induced_failure);

    try out.ensureTotalCapacity(allocator, 4096);
    try t.expect(!try tryStage(Codec, failing.allocator(), &out, wire));
    try t.expectEqual(@as(usize, 0), out.items.len);
}

fn checkSmallOutput(comptime Codec: type, wire: []const u8, expected: []const u8) !void {
    const owned = try zstd.decodeFrameAlloc(allocator, wire);
    defer allocator.free(owned);
    try t.expectEqualSlices(u8, expected, owned);
    if (builtin.cpu.arch != .x86_64) return;

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    var denied = t.FailingAllocator.init(allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, tryStage(Codec, denied.allocator(), &out, wire));
    try t.expectEqual(@as(usize, 0), out.items.len);
    try out.appendSlice(allocator, "start");
    try t.expect(try tryStage(Codec, allocator, &out, wire));
    try t.expectEqualStrings("start", out.items[0..5]);
    try t.expectEqualSlices(u8, expected, out.items[5..]);
}

fn checkSmallMembers(comptime Codec: type) !void {
    // libzstd 1.6.0 L3, first 4 KiB of Silesia x-ray. Its four streams
    // produce 3,839 literals, with 32 predefined/FSE/predefined sequences.
    const encoded = comptime std.mem.trim(u8, @embedFile("../testdata/libzstd-xray-4k-terminal.frame.hex"), " \r\n\t");
    var wire: [encoded.len / 2]u8 = undefined;
    _ = try std.fmt.hexToBytes(&wire, encoded);
    const reference = try zstd.decodeFrameAllocWithDictionary(allocator, &wire, zstd.NativeDictionary.initRawContent(""));
    defer allocator.free(reference);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(reference, &digest, .{});
    try t.expectEqualStrings("6873e82888ca6fe7f1a60bd40f8cdbb087e0ce2f0bdfd48de8685604815c6901", &std.fmt.bytesToHex(digest, .lower));
    try checkSmallOutput(Codec, &wire, reference);

    // Canonical two-symbol Huffman tree, two literals in each of four streams,
    // one RLE/predefined/RLE sequence. libzstd 1.6.0 produces these 11 bytes.
    const header = "\x28\xb5\x2f\xfd\x00\x00";
    const literal_section = "\x86\x00\x03\x80\x10\x01\x00\x01\x00\x01\x00\x05\x06\x07\x04";
    const mixed = header ++ "\xa5\x00\x00" ++ literal_section ++ "\x01\x44\x01\x00\x20";
    try checkSmallOutput(Codec, mixed, &.{ 0, 0, 0, 0, 1, 1, 0, 1, 1, 0, 0 });

    // RLE literals with a single match go through the ordinary staged decoder.
    const rle = header ++ "\x45\x00\x00\x09a\x01\x50\x01\x00\x00\x2a";
    try checkSmallOutput(Codec, rle, "a" ** 132);

    // An empty FSE end marker causes both staged trials to decline before
    // the allocating decoder reports its framing error, even with no heap.
    var malformed = mixed.*;
    malformed[malformed.len - 1] = 0;
    var failing = t.FailingAllocator.init(allocator, .{ .fail_index = 0 });
    if (builtin.cpu.arch == .x86_64) {
        var out: std.ArrayList(u8) = .empty;
        try t.expect(!try tryStage(Codec, failing.allocator(), &out, &malformed));
        try t.expectEqual(@as(usize, 0), out.items.len);
    }
    try t.expectError(error.CorruptFrame, zstd.decodeFrameAlloc(failing.allocator(), &malformed));
    try t.expect(!failing.has_induced_failure);

    // One complete code per lane fits the Huffman kernel but four literals
    // are below the parser's minimum for a four-stream section. Keep its
    // error ahead of any speculative destination allocation.
    const too_few = header ++ "\xa5\x00\x00\x46\x00\x03\x80\x10\x01\x00\x01\x00\x01\x00\x02\x02\x02\x02\x01\x44\x01\x00\x20";
    try t.expectError(error.CorruptFrame, zstd.decodeFrameAlloc(failing.allocator(), too_few));
    try t.expect(!failing.has_induced_failure);
}

pub fn check(comptime Codec: type) !void {
    try checkShortMember(Codec);
    try checkSmallMembers(Codec);
    var wire: [hex.len / 2]u8 = undefined;
    _ = try std.fmt.hexToBytes(&wire, hex);
    try checkLiteralCapacity(Codec, &wire);
    const decoded = try zstd.decodeFrameAlloc(allocator, &wire);
    defer allocator.free(decoded);
    try expectDigest(decoded);
    const oracle = try zstd.decodeFrameAllocWithDictionary(allocator, &wire, zstd.NativeDictionary.initRawContent(""));
    defer allocator.free(oracle);
    try t.expectEqualSlices(u8, oracle, decoded);
    if (builtin.cpu.arch == .x86_64) try checkCapacities(Codec, &wire, oracle);

    var failing = t.FailingAllocator.init(allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, zstd.decodeFrameAlloc(failing.allocator(), &wire));
    try t.expect(failing.has_induced_failure);

    // Insert an extra low byte into the reverse FSE stream. It leaves the
    // initial states intact, but the final sequence must consume every bit.
    var extra: [wire.len + 1]u8 = undefined;
    @memcpy(extra[0..1259], wire[0..1259]);
    extra[1259] = 0;
    @memcpy(extra[1260..], wire[1259..]);
    std.mem.writeInt(u24, extra[6..9], std.mem.readInt(u24, wire[6..9], .little) + 8, .little);
    var untouched = t.FailingAllocator.init(allocator, .{ .fail_index = 0 });
    if (builtin.cpu.arch == .x86_64) {
        var out: std.ArrayList(u8) = .empty;
        try t.expect(!try tryStage(Codec, untouched.allocator(), &out, &extra));
        try t.expectEqual(@as(usize, 0), out.items.len);
    }
    try t.expectError(error.CorruptFrame, zstd.decodeFrameAlloc(untouched.allocator(), &extra));
    try t.expect(!untouched.has_induced_failure);

    // Allocation precedes footer validation after a block fully decodes.
    var checksummed: [wire.len + 4]u8 = undefined;
    @memcpy(checksummed[0..wire.len], &wire);
    checksummed[4] |= 4;
    std.mem.writeInt(u32, checksummed[wire.len..], @truncate(std.hash.XxHash64.hash(0, oracle)), .little);
    const full = try zstd.decodeFrameAlloc(allocator, &checksummed);
    defer allocator.free(full);
    try t.expectEqualSlices(u8, oracle, full);
    checksummed[wire.len] ^= 1;
    try t.expectError(error.ChecksumMismatch, zstd.decodeFrameAlloc(allocator, &checksummed));
    try t.expectError(error.TruncatedFrame, zstd.decodeFrameAlloc(allocator, checksummed[0 .. checksummed.len - 1]));
    var denied = t.FailingAllocator.init(allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, zstd.decodeFrameAlloc(denied.allocator(), &checksummed));
}

fn checkLiteralCapacity(comptime Codec: type, original: *const [hex.len / 2]u8) !void {
    var wire = original.*;
    const block = try zstd.inspectNativeFrameFirstBlock(&wire);
    const payload = wire[block.payload_offset..][0..block.payload_len];
    const header = try @import("../literals/header.zig").parse(payload);
    var previous: ?Codec.Tree = null;
    try t.expectError(error.OutputTooSmall, Codec.parseLiterals(payload, &previous, header.regenerated_size - 1));
    try t.expect(previous == null);
    const section = try Codec.parseLiterals(payload, &previous, header.regenerated_size);
    try t.expectEqual(header.regenerated_size, section.regenerated_size);
    try t.expect(previous != null);

    // Keep the complete terminal block envelope, but declare an oversized
    // literal count and a compressed literal section longer than its payload.
    // The speculative decoder declines. The ordinary parser reports truncation.
    wire[5] = 48; // 64 KiB window.
    const n: u40 = Codec.literal_capacity + 1;
    const compressed: u40 = @intCast(payload.len);
    std.mem.writeInt(u40, payload[0..5], 0x0e | (n << 4) | (compressed << 22), .little);
    var failing = t.FailingAllocator.init(allocator, .{ .fail_index = 0 });
    if (builtin.cpu.arch == .x86_64) {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        try t.expect(!try tryStage(Codec, failing.allocator(), &out, &wire));
        try t.expectEqual(@as(usize, 0), out.items.len);
    }
    try t.expectError(error.TruncatedFrame, zstd.decodeFrameAlloc(failing.allocator(), &wire));
    try t.expect(!failing.has_induced_failure);
}
