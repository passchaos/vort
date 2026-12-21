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

pub fn check(comptime Codec: type) !void {
    var wire: [hex.len / 2]u8 = undefined;
    _ = try std.fmt.hexToBytes(&wire, hex);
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
