//! Frames of the earlier Zstd formats through the public one-shot decode
//! functions of the Zstd module.

const std = @import("std");
const v01_v03_tests = @import("v01_v03_tests.zig");
const v04_tests = @import("v04_tests.zig");
const v05_tests = @import("v05_tests.zig");
const v06_tests = @import("v06_tests.zig");
const v07_tests = @import("v07_tests.zig");
const support = @import("test_support.zig");
const legacy_frames = @import("legacy.zig");

const allocator = support.allocator;
const expectHash = support.expectHash;

/// `Zstd` is the module that exports the public decode functions.
pub fn contracts(zstd: anytype) !void {
    inline for (v07_tests.fixtures ++ v06_tests.fixtures ++ v05_tests.fixtures ++ v04_tests.fixtures ++
        v01_v03_tests.fixtures_v01 ++ v01_v03_tests.fixtures_v02 ++ v01_v03_tests.fixtures_v03) |fixture|
    {
        const wire = try support.decodeHex(fixture.name ++ ".frame.hex");
        defer allocator.free(wire);
        const output = try allocator.alloc(u8, fixture.output_len + 1);
        defer allocator.free(output);

        try std.testing.expectEqual(fixture.output_len, try zstd.decodedFrameSize(wire));
        try std.testing.expectEqual(fixture.output_len, try zstd.decodeFrameInto(wire, output));
        try expectHash(fixture.output_hash, output[0..fixture.output_len]);
        try std.testing.expectError(error.OutputTooSmall, zstd.decodeFrameInto(wire, output[0 .. fixture.output_len - 1]));

        try std.testing.expectEqual(fixture.output_len, try zstd.decodeFrameIntoLimited(wire, output, fixture.output_len));
        try std.testing.expectError(error.OutputLimitExceeded, zstd.decodeFrameIntoLimited(wire, output, fixture.output_len - 1));
        try std.testing.expectEqual(fixture.output_len, try zstd.decodeFrameIntoExactSize(wire, output[0..fixture.output_len], fixture.output_len));
        try std.testing.expectError(error.SizeMismatch, zstd.decodeFrameIntoExactSize(wire, output[0 .. fixture.output_len - 1], fixture.output_len - 1));

        const owned = try zstd.decodeFrameAlloc(allocator, wire);
        defer allocator.free(owned);
        try expectHash(fixture.output_hash, owned);
    }

    // Frames of the seven legacy formats, of the current format and
    // skippable frames follow one another.
    const legacy = try support.decodeHex("legacy-v07-single-stream-checksum.frame.hex");
    defer allocator.free(legacy);
    const modern_input = "a frame in the current format";
    const modern = try zstd.encodeFrameAlloc(allocator, modern_input);
    defer allocator.free(modern);
    const skippable = [_]u8{ 0x50, 0x2A, 0x4D, 0x18, 2, 0, 0, 0, 0xEE, 0xFF };
    const legacy6 = try support.decodeHex("legacy-v06-single-stream.frame.hex");
    defer allocator.free(legacy6);
    const legacy5 = try support.decodeHex("legacy-v05-single-stream.frame.hex");
    defer allocator.free(legacy5);
    const legacy4 = try support.decodeHex("legacy-v04-single-stream.frame.hex");
    defer allocator.free(legacy4);
    const legacy3 = try support.decodeHex("legacy-v03-raw-block.frame.hex");
    defer allocator.free(legacy3);
    const legacy2 = try support.decodeHex("legacy-v02-raw-block.frame.hex");
    defer allocator.free(legacy2);
    const legacy1 = try support.decodeHex("legacy-v01-raw-block.frame.hex");
    defer allocator.free(legacy1);
    const stream = try std.mem.concat(allocator, u8, &.{ legacy, &skippable, legacy6, legacy5, legacy4, legacy3, legacy2, legacy1, modern, legacy });
    defer allocator.free(stream);
    const output = try allocator.alloc(u8, 506 + modern_input.len);
    defer allocator.free(output);
    const written = try zstd.decodeFrameInto(stream, output);
    try std.testing.expectEqual(506 + modern_input.len, written);
    try expectHash(v07_tests.fixtures[0].output_hash, output[0..100]);
    try expectHash(v06_tests.fixtures[0].output_hash, output[100..200]);
    try expectHash(v05_tests.fixtures[0].output_hash, output[200..300]);
    try expectHash(v04_tests.fixtures[0].output_hash, output[300..400]);
    try expectHash(v01_v03_tests.fixtures_v03[0].output_hash, output[400..402]);
    try expectHash(v01_v03_tests.fixtures_v02[0].output_hash, output[402..404]);
    try expectHash(v01_v03_tests.fixtures_v01[0].output_hash, output[404..406]);
    try std.testing.expectEqualStrings(modern_input, output[406 .. 406 + modern_input.len]);
    try expectHash(v07_tests.fixtures[0].output_hash, output[406 + modern_input.len .. written]);

    // The formats before 0.4 have no dictionary. A dictionary in the
    // current format lends them nothing, and a frame of 0.1 whose magic
    // number is written the other way round is not a frame.
    const legacy2_tables = try support.decodeHex("legacy-v02-tables.frame.hex");
    defer allocator.free(legacy2_tables);
    const tables_output = try allocator.alloc(u8, v01_v03_tests.fixtures_v02[3].output_len);
    defer allocator.free(tables_output);
    const with_dictionary = try zstd.decodeFrameIntoWithOptions(allocator, legacy2_tables, tables_output, .{
        .dictionary = zstd.NativeDictionary.initRawContent("content that precedes the frame"),
    });
    try std.testing.expectEqual(v01_v03_tests.fixtures_v02[3].output_len, with_dictionary);
    try expectHash(v01_v03_tests.fixtures_v02[3].output_hash, tables_output);
    const swapped = try allocator.dupe(u8, legacy1);
    defer allocator.free(swapped);
    @memcpy(swapped[0..4], &[_]u8{ 0x1E, 0xB5, 0x2F, 0xFD });
    try std.testing.expectError(error.InvalidMagic, zstd.decodeFrameInto(swapped, output));
    try std.testing.expectError(error.InvalidMagic, zstd.decodedFrameSize(swapped));

    // Frames of 0.5 and 0.6 that were compressed with a dictionary decode
    // only with it.
    const dictionary6 = try support.decodeHex("legacy-v06-dictionary-frame.frame.hex");
    defer allocator.free(dictionary6);
    try std.testing.expectError(error.CorruptFrame, zstd.decodeFrameInto(dictionary6, output));
    const dictionary5 = try support.decodeHex("legacy-v05-dictionary-frame.frame.hex");
    defer allocator.free(dictionary5);
    try std.testing.expectError(error.CorruptFrame, zstd.decodeFrameInto(dictionary5, output));

    // A frame that names its dictionary needs it.
    const dictionary_frame = try support.decodeHex("legacy-v07-dictionary-frame.frame.hex");
    defer allocator.free(dictionary_frame);
    const dictionary_output = try allocator.alloc(u8, 999);
    defer allocator.free(dictionary_output);
    try std.testing.expectError(error.NeedDictionary, zstd.decodeFrameInto(dictionary_frame, dictionary_output));
    try std.testing.expectError(error.NeedDictionary, zstd.decodedFrameSize(dictionary_frame));

    // With a dictionary in the format of its frame, each decodes: the
    // dictionary lends its tables and its content as history.
    inline for (.{ "legacy-v05-dictionary", "legacy-v06-dictionary", "legacy-v07-dictionary" }) |name| {
        const dictionary_bytes = try support.decodeHex(name ++ ".zdict.hex");
        defer allocator.free(dictionary_bytes);
        const dictionary = try zstd.NativeDictionary.initFromLegacyDictionary(dictionary_bytes);
        const dictionary_wire = try support.decodeHex(name ++ "-frame.frame.hex");
        defer allocator.free(dictionary_wire);
        const decoded = try zstd.decodeFrameIntoWithOptions(allocator, dictionary_wire, dictionary_output, .{ .dictionary = dictionary });
        try std.testing.expectEqual(@as(usize, 999), decoded);
        try expectHash(0x248e8a4662c09d01, dictionary_output);
        try std.testing.expectEqual(@as(usize, 999), try zstd.decodedFrameSizeWithOptions(dictionary_wire, .{ .dictionary = dictionary }));
        const owned = try zstd.decodeFrameAllocWithOptions(allocator, dictionary_wire, .{ .dictionary = dictionary });
        defer allocator.free(owned);
        try expectHash(0x248e8a4662c09d01, owned);
    }

    // Plain content that carries the ID of the frame does not bring the
    // tables the frame needs, and bytes without a magic number of an earlier
    // format are no dictionary.
    const dictionary7_bytes = try support.decodeHex("legacy-v07-dictionary.zdict.hex");
    defer allocator.free(dictionary7_bytes);
    const dictionary7 = try zstd.NativeDictionary.initFromLegacyDictionary(dictionary7_bytes);
    try std.testing.expectEqual(@as(u32, 0x5B_D1_5C_4F), dictionary7.id);
    try std.testing.expectError(error.DictionaryMismatch, zstd.decodeFrameIntoWithOptions(allocator, dictionary_frame, dictionary_output, .{ .dictionary = .{ .id = dictionary7.id, .content = dictionary7.content } }));
    try std.testing.expectError(error.InvalidDictionaryMetadata, zstd.NativeDictionary.initFromLegacyDictionary("not a dictionary"));

    // A dictionary set resolves the dictionary a frame of 0.7 names, in the
    // options-based family and in the options-less dictionary-set APIs.
    const dictionary_set = zstd.NativeDictionarySet.init(&.{dictionary7});
    try std.testing.expectEqual(@as(usize, 999), try zstd.decodeFrameIntoWithOptions(allocator, dictionary_frame, dictionary_output, .{ .dictionary_set = dictionary_set }));
    try expectHash(0x248e8a4662c09d01, dictionary_output);
    try std.testing.expectEqual(@as(usize, 999), try zstd.decodedFrameSizeWithOptions(dictionary_frame, .{ .dictionary_set = dictionary_set }));
    const set_owned = try zstd.decodeFrameAllocWithOptions(allocator, dictionary_frame, .{ .dictionary_set = dictionary_set });
    defer allocator.free(set_owned);
    try expectHash(0x248e8a4662c09d01, set_owned);
    try std.testing.expectEqual(@as(usize, 999), try zstd.decodeFrameIntoWithDictionarySet(dictionary_frame, dictionary_output, dictionary_set));
    try std.testing.expectEqual(@as(usize, 999), try zstd.decodedFrameSizeWithDictionarySet(dictionary_frame, dictionary_set));
    const set_alloc = try zstd.decodeFrameAllocWithDictionarySet(allocator, dictionary_frame, dictionary_set);
    defer allocator.free(set_alloc);
    try expectHash(0x248e8a4662c09d01, set_alloc);

    // A set without that ID leaves the frame needing its dictionary.
    const empty_set = zstd.NativeDictionarySet.init(&.{});
    try std.testing.expectError(error.NeedDictionary, zstd.decodeFrameIntoWithOptions(allocator, dictionary_frame, dictionary_output, .{ .dictionary_set = empty_set }));
    try std.testing.expectError(error.NeedDictionary, zstd.decodedFrameSizeWithOptions(dictionary_frame, .{ .dictionary_set = empty_set }));

    // A header cut before its declared length is a wire truncation, not a
    // slice failure in the prefix parser.
    const version = legacy_frames.versionOfPrefix(legacy).?;
    const header_size = try legacy_frames.frameHeaderSize(version, legacy);
    var cut: usize = 5;
    while (cut < header_size) : (cut += 1) {
        try std.testing.expectError(error.TruncatedFrame, zstd.decodedFrameSizeWithOptions(legacy[0..cut], .{}));
        try std.testing.expectError(error.TruncatedFrame, zstd.decodeFrameIntoWithOptions(allocator, legacy[0..cut], dictionary_output, .{}));
    }

    // The checksum of a legacy frame can be ignored like the current one.
    const corrupt = try allocator.dupe(u8, legacy);
    defer allocator.free(corrupt);
    corrupt[corrupt.len - 1] ^= 1;
    const small = try allocator.alloc(u8, 100);
    defer allocator.free(small);
    try std.testing.expectError(error.ChecksumMismatch, zstd.decodeFrameInto(corrupt, small));
    try std.testing.expectEqual(@as(usize, 100), try zstd.decodeFrameIntoWithOptions(allocator, corrupt, small, .{ .ignore_content_checksum = true }));
}
