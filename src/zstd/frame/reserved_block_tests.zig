//! Public allocation-decoder contracts for compressed blocks in concatenated frames.
const std = @import("std");
const t = std.testing;
const a = t.allocator;

const magic = "\x28\xb5\x2f\xfd";
const first = magic ++ "\x20\x03\x19\x00\x00abc";
const skip = "\x58\x2a\x4d\x18\x03\x00\x00\x00pad";
const empty = magic ++ "\x20\x00\x01\x00\x00";
const sequence_payload = "\x09a\x01\x50\x01\x00\x00\x2a";
const sequence = "\x45\x00\x00" ++ sequence_payload; // One literal followed by a 131-byte match.
const known = magic ++ "\x20\x84" ++ sequence;
const unknown = magic ++ "\x00\x00" ++ sequence;
const mixed = first ++ skip ++ known ++ empty ++ unknown ++ first;
const mixed_plain = "abc" ++ "a" ** 264 ++ "abc";

// An explicit empty prefix takes the dictionary-aware allocation path with
// the same initial history, repeat offsets and entropy tables as a fresh frame.
fn decodeCompared(comptime Z: type, wire: []const u8) ![]u8 {
    const output = try Z.decodeFrameAlloc(a, wire);
    errdefer a.free(output);
    const reference = try Z.decodeFrameAllocWithDictionary(a, wire, Z.NativeDictionary.initRawContent(""));
    defer a.free(reference);
    try t.expectEqualSlices(u8, reference, output);
    return output;
}

fn expectErrorOnBoth(comptime Z: type, err: Z.Error, wire: []const u8) !void {
    try t.expectError(err, Z.decodeFrameAlloc(a, wire));
    try t.expectError(err, Z.decodeFrameAllocWithDictionary(a, wire, Z.NativeDictionary.initRawContent("")));
}

fn continuation(comptime Z: type) !void {
    const output = try decodeCompared(Z, mixed);
    defer a.free(output);
    try t.expectEqualStrings(mixed_plain, output);
    try t.expectError(error.OutputLimitExceeded, Z.decodeFrameAllocLimited(a, mixed, mixed_plain.len - 1));

    // The first compressed block promotes repeat distance four. After one
    // literal the next block uses that distance and repeats the LL/ML tables.
    const raw = "\x20\x00\x00abcd";
    const set_distance = "\x44\x00\x00\x09X\x01\x54\x01\x01\x00\x02";
    const use_distance = "\x35\x00\x00\x09Y\x01\xdc\x00\x01";
    const two_blocks = magic ++ "\x20\x0c" ++ raw ++ set_distance ++ use_distance;
    const repeated = try decodeCompared(Z, first ++ two_blocks);
    defer a.free(repeated);
    try t.expectEqualStrings("abcabcdXbcdYbcd", repeated);

    // Upstream decodecorpus seed 3157610632 also reuses a predefined LL
    // table and then a Huffman tree across three compressed blocks.
    const hex = comptime std.mem.trim(u8, @embedFile("../testdata/decodecorpus-predefined-repeat.frame.hex"), " \r\n\t");
    var wire: [first.len + hex.len / 2]u8 = undefined;
    @memcpy(wire[0..first.len], first);
    _ = try std.fmt.hexToBytes(wire[first.len..], hex);
    const upstream = try decodeCompared(Z, &wire);
    defer a.free(upstream);
    try t.expectEqual(3 + 3047, upstream.len);
    try t.expectEqualStrings("abc", upstream[0..3]);
    try t.expectEqual(@as(u32, 0xdf86_6e7a), std.hash.Crc32.hash(upstream[3..]));
}

fn boundaries(comptime Z: type) !void {
    // The match has valid raw history within its member. Its regenerated
    // size is exactly one 128 KiB block, followed here by the one-over case.
    const head = magic ++ "\x80\x38";
    const raw = "\x08\x00\x00R";
    const compressed = "\x4d\x00\x00\x00\x01\x54\x00\x02\x34";
    const exact = head ++ "\x01\x00\x02\x00" ++ raw ++ compressed ++ "\xfd\xff\x04";
    const oversized = head ++ "\x02\x00\x02\x00" ++ raw ++ compressed ++ "\xfe\xff\x04";
    const output = try decodeCompared(Z, first ++ exact);
    defer a.free(output);
    try t.expectEqual(3 + 1 + 128 * 1024, output.len);
    try t.expectEqualStrings("abc", output[0..3]);
    try t.expect(std.mem.allEqual(u8, output[3..], 'R'));
    try expectErrorOnBoth(Z, error.CorruptFrame, first ++ oversized);

    // A match in a fresh member may only use that member's dictionary.
    const match_only = "\x3d\x00\x00\x00\x01\x54\x00\x02\x00\x07";
    const header = magic ++ "\xc0\x38\x03\x00\x00\x00\x00\x00\x00\x00";
    try expectErrorOnBoth(Z, error.InvalidMatch, known ++ header ++ match_only);
    const with_dict = known ++ magic ++ "\xc1\x38\x2a\x03\x00\x00\x00\x00\x00\x00\x00" ++ match_only;
    try expectErrorOnBoth(Z, error.NeedDictionary, with_dict);
    const decoded = try Z.decodeFrameAllocWithDictionary(a, with_dict, Z.NativeDictionary.init(42, "abcd"));
    defer a.free(decoded);
    try t.expectEqualStrings("a" ** 132 ++ "abc", decoded);
}

fn errorPrecedence(comptime Z: type) !void {
    const too_small = magic ++ "\x20\x84\x08\x00\x00b"; // One raw byte before the 132-byte block.
    const unfinished = first ++ too_small ++ "\x44\x00\x00" ++ sequence_payload;
    const bad_checksum = magic ++ "\x24\x84" ++ sequence ++ "\x00\x00\x00\x00";
    const cases = [_]struct { wire: []const u8, err: Z.Error }{
        .{ .wire = first ++ known ++ "bad!", .err = error.InvalidMagic },
        .{ .wire = known ++ skip[0 .. skip.len - 1], .err = error.TruncatedFrame },
        .{ .wire = first ++ magic ++ "\x20\x85" ++ sequence, .err = error.SizeMismatch },
        .{ .wire = first ++ too_small ++ sequence, .err = error.SizeMismatch },
        // The size mismatch is checked at the end of the member. A missing
        // successor to a non-final block takes precedence.
        .{ .wire = unfinished, .err = error.TruncatedFrame },
        .{ .wire = first ++ bad_checksum ++ "bad!", .err = error.ChecksumMismatch },
        .{ .wire = first ++ bad_checksum[0 .. bad_checksum.len - 1], .err = error.TruncatedFrame },
        .{ .wire = first ++ magic ++ "\x20\x84\x07\x00\x00", .err = error.CorruptFrame },
    };
    for (cases) |case| try expectErrorOnBoth(Z, case.err, case.wire);

    // Disable in-place growth so the test can interrupt each allocation.
    // Once the final allocation succeeds, both paths reach the framing error.
    const no_history = Z.NativeDictionary.initRawContent("");
    var probe = t.FailingAllocator.init(a, .{ .resize_fail_index = 0 });
    try t.expectError(error.TruncatedFrame, Z.decodeFrameAllocWithDictionary(probe.allocator(), unfinished, no_history));
    try t.expect(probe.allocations > 0);
    try t.expectEqual(probe.allocated_bytes, probe.freed_bytes);
    for (0..probe.allocations + 1) |fail_index| {
        const expected: Z.Error = if (fail_index < probe.allocations) error.OutOfMemory else error.TruncatedFrame;
        inline for (.{ false, true }) |with_dictionary| {
            var failing = t.FailingAllocator.init(a, .{ .fail_index = fail_index, .resize_fail_index = 0 });
            const result = if (with_dictionary)
                Z.decodeFrameAllocWithDictionary(failing.allocator(), unfinished, no_history)
            else
                Z.decodeFrameAlloc(failing.allocator(), unfinished);
            try t.expectError(expected, result);
            try t.expectEqual(failing.allocated_bytes, failing.freed_bytes);
        }
    }
}

pub fn contracts(comptime Z: type) !void {
    try continuation(Z);
    try boundaries(Z);
    try errorPrecedence(Z);
    const Call = struct {
        fn run(allocator: std.mem.Allocator) !void {
            const output = try Z.decodeFrameAlloc(allocator, mixed);
            defer allocator.free(output);
            try t.expectEqualStrings(mixed_plain, output);
        }
    };
    try t.checkAllAllocationFailures(a, Call.run, .{});
}

pub fn sizedSoleBlock(comptime Z: type) !void {
    for ([_][]const u8{ unknown, first ++ skip ++ unknown }) |wire| {
        const output = try decodeCompared(Z, wire);
        defer a.free(output);
        const expected = if (wire.len == unknown.len) "a" ** 132 else "abc" ++ "a" ** 132;
        try t.expectEqualSlices(u8, expected, output);
    }

    // This first compressed block installs a Huffman tree while producing no
    // literals. Its treeless successor begins at the same output position.
    const unknown_header = magic ++ "\x00\x00";
    const tree_only = "\x3c\x00\x00\x02\xc0\x00\x80\x10\x01\x00";
    const treeless = "\x2d\x00\x00\x33\x40\x00\x0b\x00";
    const output = try decodeCompared(Z, unknown_header ++ tree_only ++ treeless);
    defer a.free(output);
    try t.expectEqualSlices(u8, &.{ 0, 1, 1 }, output);
    try expectErrorOnBoth(Z, error.CorruptFrame, unknown_header ++ treeless);

    // Preflight detects a history error before the output allocation. A valid
    // block requests its output before the trailing checksum is validated.
    const match_only = "\x3d\x00\x00\x00\x01\x54\x00\x02\x00\x07";
    const bad_checksum = magic ++ "\x04\x00" ++ sequence ++ "\x00\x00\x00\x00";
    var failing = t.FailingAllocator.init(a, .{ .fail_index = 0 });
    try t.expectError(error.InvalidMatch, Z.decodeFrameAlloc(failing.allocator(), unknown_header ++ match_only));
    try t.expectError(error.OutOfMemory, Z.decodeFrameAlloc(failing.allocator(), bad_checksum));
    try expectErrorOnBoth(Z, error.ChecksumMismatch, bad_checksum);
}
