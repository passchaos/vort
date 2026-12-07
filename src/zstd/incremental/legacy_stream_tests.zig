//! Frames of the earlier Zstd formats through the incremental decoder.
//!
//! The decoder retains at most one block of a legacy frame, decodes it into
//! a buffer of its own and takes the bytes before a match from the history
//! the caller's output leaves behind, as it does for the current format.
//! The reference library streams the frames of 0.4 and later only.

const std = @import("std");
const support = @import("../legacy/test_support.zig");
const v04_tests = @import("../legacy/v04_tests.zig");
const v05_tests = @import("../legacy/v05_tests.zig");
const v06_tests = @import("../legacy/v06_tests.zig");
const v07_tests = @import("../legacy/v07_tests.zig");
const v01_v03_tests = @import("../legacy/v01_v03_tests.zig");

const allocator = support.allocator;

const fixtures = v01_v03_tests.fixtures_v01 ++ v01_v03_tests.fixtures_v02 ++ v01_v03_tests.fixtures_v03 ++
    v04_tests.fixtures ++ v05_tests.fixtures ++ v06_tests.fixtures ++ v07_tests.fixtures;

/// Feed `wire` in pieces of random size to a decoder that may hand out
/// only a random number of bytes per call, and return what it decoded.
fn stream(comptime Z: type, wire: []const u8, output: []u8, options: Z.IncrementalFrameDecoder.Options, seed: u64) !usize {
    return streamWithDictionary(Z, wire, output, options, null, seed);
}

fn streamWithDictionary(comptime Z: type, wire: []const u8, output: []u8, options: Z.IncrementalFrameDecoder.Options, dictionary: ?Z.NativeDictionary, seed: u64) !usize {
    var decoder = if (dictionary) |value|
        Z.IncrementalFrameDecoder.initWithDictionaryAndOptions(allocator, value, options)
    else
        Z.IncrementalFrameDecoder.initWithOptions(allocator, options);
    defer decoder.deinit();
    var prng = std.Random.DefaultPrng.init(seed);
    const random = prng.random();
    var input: usize = 0;
    var written: usize = 0;
    var calls: usize = 0;
    while (true) {
        calls += 1;
        try std.testing.expect(calls < 20000);
        const in = @min(random.intRangeAtMost(usize, 1, 700), wire.len - input);
        const out = @min(random.intRangeAtMost(usize, 0, 400), output.len - written);
        const result = try decoder.step(wire[input..][0..in], output[written..][0..out]);
        input += result.progress.input_read;
        written += result.progress.output_written;
        const snapshot = decoder.snapshot();
        try std.testing.expectEqual(input, snapshot.input_received);
        try std.testing.expectEqual(written, snapshot.output_written);
        if (result.status == .done) break;
        if (input == wire.len and result.status == .need_input) break;
    }
    try decoder.finish();
    try std.testing.expectEqual(wire.len, input);
    return written;
}

pub fn check(comptime Z: type) !void {
    const output = try allocator.alloc(u8, 70000);
    defer allocator.free(output);

    inline for (fixtures, 0..) |fixture, index| {
        const wire = try support.decodeHex(fixture.name ++ ".frame.hex");
        defer allocator.free(wire);
        for (0..3) |round| {
            @memset(output, 0xa5);
            const written = try stream(Z, wire, output[0..fixture.output_len], .{}, fixture.output_len + index * 7 + round);
            try std.testing.expectEqual(fixture.output_len, written);
            try support.expectHash(fixture.output_hash, output[0..written]);
        }
    }

    // A frame of 0.7 that carries a checksum decodes, and a corrupt
    // checksum fails unless it is ignored.
    const checked = try support.decodeHex("legacy-v07-single-stream-checksum.frame.hex");
    defer allocator.free(checked);
    try std.testing.expectEqual(@as(usize, 100), try stream(Z, checked, output, .{}, 1));
    var corrupt = try allocator.dupe(u8, checked);
    defer allocator.free(corrupt);
    corrupt[corrupt.len - 1] ^= 1;
    {
        var decoder = Z.IncrementalFrameDecoder.init(allocator);
        defer decoder.deinit();
        try std.testing.expectError(error.ChecksumMismatch, decoder.step(corrupt, output));
        try std.testing.expectEqual(Z.IncrementalFrameDecoder.Phase.direct_output, decoder.snapshot().last_error_phase.?);
    }
    try std.testing.expectEqual(@as(usize, 100), try stream(Z, corrupt, output, .{ .ignore_content_checksum = true }, 2));

    // Frames of the earlier formats, of the current format and skippable
    // frames follow one another.
    const modern_input = "a frame in the current format";
    const modern = try Z.encodeFrameAlloc(allocator, modern_input);
    defer allocator.free(modern);
    const skippable = [_]u8{ 0x50, 0x2A, 0x4D, 0x18, 2, 0, 0, 0, 0xEE, 0xFF };
    const legacy7 = try support.decodeHex("legacy-v07-single-stream-checksum.frame.hex");
    defer allocator.free(legacy7);
    const legacy6 = try support.decodeHex("legacy-v06-single-stream.frame.hex");
    defer allocator.free(legacy6);
    const legacy5 = try support.decodeHex("legacy-v05-single-stream.frame.hex");
    defer allocator.free(legacy5);
    const legacy4 = try support.decodeHex("legacy-v04-single-stream.frame.hex");
    defer allocator.free(legacy4);
    const sequence = try std.mem.concat(allocator, u8, &.{ legacy7, &skippable, legacy6, legacy5, legacy4, modern, legacy7 });
    defer allocator.free(sequence);
    const total = 500 + modern_input.len;
    const written = try stream(Z, sequence, output[0..total], .{}, 3);
    try std.testing.expectEqual(total, written);
    try support.expectHash(v07_tests.fixtures[0].output_hash, output[0..100]);
    try support.expectHash(v06_tests.fixtures[0].output_hash, output[100..200]);
    try support.expectHash(v05_tests.fixtures[0].output_hash, output[200..300]);
    try support.expectHash(v04_tests.fixtures[0].output_hash, output[300..400]);
    try std.testing.expectEqualStrings(modern_input, output[400 .. 400 + modern_input.len]);
    try support.expectHash(v07_tests.fixtures[0].output_hash, output[400 + modern_input.len .. total]);

    // A frame of 0.2 that states no window uses the whole history
    // workspace of the caller.
    const legacy2 = try support.decodeHex("legacy-v02-tables.frame.hex");
    defer allocator.free(legacy2);
    {
        var decoder = Z.IncrementalFrameDecoder.initWithOptions(allocator, .{ .max_window_size = 1 << 16 });
        defer decoder.deinit();
        const history = try allocator.alloc(u8, 1 << 16);
        defer allocator.free(history);
        try decoder.bindHistoryWorkspace(history);
        var input: usize = 0;
        var produced: usize = 0;
        while (true) {
            const result = try decoder.step(legacy2[input..], output[produced..]);
            input += result.progress.input_read;
            produced += result.progress.output_written;
            if (result.status == .done or (input == legacy2.len and result.status == .need_input)) break;
        }
        try decoder.finish();
        try std.testing.expectEqual(v01_v03_tests.fixtures_v02[3].output_len, produced);
        try support.expectHash(v01_v03_tests.fixtures_v02[3].output_hash, output[0..produced]);
    }

    // A frame without its end is truncated.
    {
        var decoder = Z.IncrementalFrameDecoder.init(allocator);
        defer decoder.deinit();
        _ = try decoder.step(legacy7[0 .. legacy7.len - 1], output);
        try std.testing.expectError(error.TruncatedFrame, decoder.finish());
        try std.testing.expectEqual(Z.IncrementalFrameDecoder.Phase.direct_output, decoder.snapshot().last_error_phase.?);
    }

    // A corrupt block fails where it is decoded.
    {
        var decoder = Z.IncrementalFrameDecoder.init(allocator);
        defer decoder.deinit();
        var broken = try allocator.dupe(u8, legacy7);
        defer allocator.free(broken);
        @memset(broken[broken.len - 4 .. broken.len - 1], 0xff);
        if (decoder.step(broken, output)) |_| {
            return error.TestUnexpectedResult;
        } else |err| {
            try std.testing.expect(err == error.CorruptFrame or err == error.TruncatedFrame or err == error.ChecksumMismatch);
            try std.testing.expectEqual(Z.IncrementalFrameDecoder.Phase.direct_output, decoder.snapshot().last_error_phase.?);
        }
    }

    // A dictionary in the format of the frame lends a stream its tables
    // and its content as history.
    inline for (.{ "legacy-v05-dictionary", "legacy-v06-dictionary", "legacy-v07-dictionary" }) |name| {
        const dictionary_bytes = try support.decodeHex(name ++ ".zdict.hex");
        defer allocator.free(dictionary_bytes);
        const dictionary = try Z.NativeDictionary.initFromLegacyDictionary(dictionary_bytes);
        const wire = try support.decodeHex(name ++ "-frame.frame.hex");
        defer allocator.free(wire);
        const decoded_len = try streamWithDictionary(Z, wire, output[0..999], .{}, dictionary, 99);
        try std.testing.expectEqual(@as(usize, 999), decoded_len);
        try support.expectHash(0x248e8a4662c09d01, output[0..999]);
    }

    // A frame of 0.7 that names its dictionary needs it.
    const dictionary_frame = try support.decodeHex("legacy-v07-dictionary-frame.frame.hex");
    defer allocator.free(dictionary_frame);
    {
        var decoder = Z.IncrementalFrameDecoder.init(allocator);
        defer decoder.deinit();
        try std.testing.expectError(error.NeedDictionary, decoder.step(dictionary_frame, output));
        try std.testing.expectEqual(@as(?u32, 0x5B_D1_5C_4F), decoder.requiredDictionaryId());
    }

    // The window, block and output limits admit a legacy frame as they do
    // a frame of the current format.
    const many = try support.decodeHex("legacy-v07-many-blocks.frame.hex");
    defer allocator.free(many);
    try std.testing.expectError(error.OutputLimitExceeded, stream(Z, many, output, .{ .max_window_size = 1023 }, 4));
    try std.testing.expectError(error.OutputLimitExceeded, stream(Z, many, output, .{ .max_block_size = 1024 }, 5));
    try std.testing.expectError(error.OutputLimitExceeded, stream(Z, many, output, .{ .max_output_len = 1000 }, 6));
    try std.testing.expectError(error.SizeMismatch, stream(Z, many, output, .{ .expected_output_len = 1000 }, 7));
    try std.testing.expectError(error.OutputLimitExceeded, stream(Z, many, output, .{ .max_frames = 0 }, 8));

    // The driver of the stream and the buffers of a block count against
    // the working memory limit.
    {
        var decoder = Z.IncrementalFrameDecoder.initWithOptions(allocator, .{ .max_working_memory = 4096 });
        defer decoder.deinit();
        try std.testing.expectError(error.WorkingMemoryLimitExceeded, decoder.step(legacy7, output));
    }

    // A stream that stops after its first frame keeps the bytes that
    // follow a legacy frame for the caller.
    {
        var decoder = Z.IncrementalFrameDecoder.initWithOptions(allocator, .{ .stop_after_first_frame = true });
        defer decoder.deinit();
        const followed = try std.mem.concat(allocator, u8, &.{ legacy7, "trailing bytes" });
        defer allocator.free(followed);
        const result = try decoder.step(followed, output);
        try std.testing.expect(result.status == .done);
        try std.testing.expectEqual(@as(usize, 100), result.progress.output_written);
        try std.testing.expectEqualStrings("trailing bytes", decoder.trailingInput());
        try decoder.finish();
    }

    // The decoder owns no memory of the frame once it has ended.
    {
        var decoder = Z.IncrementalFrameDecoder.init(allocator);
        defer decoder.deinit();
        const before = decoder.workingMemoryBytes();
        _ = try decoder.step(legacy7, output);
        // The driver of the stream and the buffers of one block are gone
        // once the frame has ended.
        const buffers = 2 * 128 * 1024;
        try std.testing.expect(decoder.peakWorkingMemoryBytes() >= before + buffers);
        try decoder.finish();
        try std.testing.expect(decoder.workingMemoryBytes() <= decoder.peakWorkingMemoryBytes() - buffers);
    }

    // A caller's history workspace serves the same frames.
    {
        var decoder = Z.IncrementalFrameDecoder.initWithOptions(allocator, .{ .max_window_size = 1 << 20 });
        defer decoder.deinit();
        const history = try allocator.alloc(u8, try Z.IncrementalFrameDecoder.requiredHistoryWorkspaceLen(1 << 20, 0));
        defer allocator.free(history);
        try decoder.bindHistoryWorkspace(history);
        var input: usize = 0;
        var produced: usize = 0;
        while (true) {
            const result = try decoder.step(legacy7[input..], output[produced..]);
            input += result.progress.input_read;
            produced += result.progress.output_written;
            if (result.status == .done or (input == legacy7.len and result.status == .need_input)) break;
        }
        try decoder.finish();
        try std.testing.expectEqual(@as(usize, 100), produced);
        try support.expectHash(v07_tests.fixtures[0].output_hash, output[0..100]);
    }

    // The stable output buffer holds the history as well.
    {
        var decoder = Z.IncrementalFrameDecoder.init(allocator);
        defer decoder.deinit();
        const stable = try allocator.alloc(u8, 70000);
        defer allocator.free(stable);
        try decoder.bindStableOutput(stable);
        var input: usize = 0;
        while (true) {
            const result = try decoder.stepStable(legacy7[input..]);
            input += result.progress.input_read;
            if (result.status == .done or (input == legacy7.len and result.status == .need_input)) break;
        }
        try decoder.finish();
        try std.testing.expectEqual(@as(usize, 100), decoder.snapshot().output_written);
        try support.expectHash(v07_tests.fixtures[0].output_hash, stable[0..100]);
    }

    // The stable output buffer holds the history of a frame that states no
    // window as well.
    {
        var decoder = Z.IncrementalFrameDecoder.init(allocator);
        defer decoder.deinit();
        const stable = try allocator.alloc(u8, 8192);
        defer allocator.free(stable);
        try decoder.bindStableOutput(stable);
        var input: usize = 0;
        while (true) {
            const result = try decoder.stepStable(legacy2[input..]);
            input += result.progress.input_read;
            if (result.status == .done or (input == legacy2.len and result.status == .need_input)) break;
        }
        try decoder.finish();
        try std.testing.expectEqual(v01_v03_tests.fixtures_v02[3].output_len, decoder.snapshot().output_written);
        try support.expectHash(v01_v03_tests.fixtures_v02[3].output_hash, stable[0..v01_v03_tests.fixtures_v02[3].output_len]);
    }
}
