const std = @import("std");
const t = std.testing;
const a = t.allocator;
const minimum_history = 2 * 32768;

// Python zlib, Z_FIXED, with Z_SYNC_FLUSH between the two grayscale rows.
// The flush puts an empty stored block between two fixed blocks.
const tiny = "\x78\x01\x62\x48\x4c\x4a\x4e\x01\x00\x00\x00\xff\xff" ++
    "\x63\x62\x64\x62\x66\x01\x00\x0b\xae\x01\x97";
const tiny_pixels = "abcdbdfh";

fn expectPixels(
    comptime D: type,
    info: D.PngImageInfo,
    wire: []const u8,
    chunks: []const []const u8,
    options: D.ZlibDecodeOptions,
    pixels: []const u8,
    consumed: usize,
) !void {
    var history: [minimum_history]u8 = undefined;
    const output = try a.alloc(u8, pixels.len + 1);
    defer a.free(output);
    const reference = try D.decodePngWindowedZlibImageWithOptions(wire, &history, info, options, output);
    try t.expectEqualSlices(u8, pixels, output[0..pixels.len]);
    @memset(output, 0xb6);
    @memset(&history, 0xa5);
    const result = try D.decodePngWindowedZlibImageFromChunksWithOptions(chunks, &history, info, options, output);
    try t.expectEqualDeep(reference, result);
    try t.expectEqual(info.height, result.rows);
    try t.expectEqual(pixels.len, result.output_written);
    try t.expectEqual(consumed, result.zlib_input_read);
    try t.expectEqualSlices(u8, pixels, output[0..pixels.len]);
    try t.expectEqual(@as(u8, 0xb6), output[pixels.len]);
}

// The header and footer are always fragmented into single bytes. Put a
// poison byte between neighboring slices, including payload parts.
fn fragmented(comptime D: type, info: D.PngImageInfo, wire: []const u8, pixels: []const u8, part_len: usize) !void {
    const capacity = wire.len / part_len + 12;
    const chunks = try a.alloc([]const u8, capacity);
    defer a.free(chunks);
    const backing = try a.alloc(u8, wire.len + capacity);
    defer a.free(backing);
    @memset(backing, 0xdd);
    chunks[0] = "";
    var count: usize = 1;
    var pos: usize = 0;
    while (pos < wire.len) {
        if (pos == 2) {
            chunks[count] = "";
            count += 1;
        }
        const n = if (pos < 2 or pos >= wire.len - 4) 1 else @min(part_len, wire.len - 4 - pos);
        const part = backing[pos + count ..][0..n];
        @memcpy(part, wire[pos..][0..n]);
        chunks[count] = part;
        pos += n;
        count += 1;
    }
    chunks[count] = "";
    try expectPixels(D, info, wire, chunks[0 .. count + 1], .{}, pixels, wire.len);
}

fn largerImages(comptime D: type) !void {
    const Kind = enum { fixed, dynamic, stored };
    const Case = struct { kind: Kind, width: usize, height: usize, part_len: usize };
    for ([_]Case{
        .{ .kind = .fixed, .width = 127, .height = 67, .part_len = 7 },
        .{ .kind = .dynamic, .width = 259, .height = 513, .part_len = 31 },
        .{ .kind = .stored, .width = 521, .height = 257, .part_len = 499 },
    }) |case| {
        const info = try D.pngImageInfo(case.width, case.height, 8, .grayscale);
        const pixels = try a.alloc(u8, case.width * case.height);
        defer a.free(pixels);
        const filtered = try a.alloc(u8, info.zlib_payload_len);
        defer a.free(filtered);
        for (0..case.height) |y| {
            const row = filtered[y * (case.width + 1) ..][0 .. case.width + 1];
            row[0] = @intCast(y % 3); // None, Sub, Up.
            for (row[1..], 0..) |*byte, x| {
                const i = y * case.width + x;
                pixels[i] = @truncate(x * 13 + y * 17 + (x ^ y) % 13);
                const predictor: u8 = switch (row[0]) {
                    1 => if (x == 0) 0 else pixels[i - 1],
                    2 => pixels[i - case.width],
                    else => 0,
                };
                byte.* = pixels[i] -% predictor;
            }
        }
        const wire = switch (case.kind) {
            .fixed => try D.encodeZlibFixedAlloc(a, filtered),
            .dynamic => try D.encodeZlibDynamicSplitAlloc(a, filtered, 70003, .{}),
            .stored => try D.encodeZlibStoredAlloc(a, filtered),
        };
        defer a.free(wire);
        try fragmented(D, info, wire, pixels, case.part_len);
        if (case.kind != .fixed) try fragmented(D, info, wire, pixels, 65533);
    }
}

fn framing(comptime D: type, info: D.PngImageInfo) !void {
    var history: [minimum_history]u8 = undefined;
    var output: [tiny_pixels.len]u8 = undefined;
    const decode = D.decodePngWindowedZlibImageFromChunksWithOptions;
    for (0..tiny.len) |len| {
        const split = len / 2;
        const chunks = [_][]const u8{ "", tiny[0..split], "", tiny[split..len], "" };
        const oracle = D.decodePngWindowedZlibImageWithOptions(tiny[0..len], &history, info, .{}, &output);
        const expected = if (oracle) |_| return error.TestUnexpectedResult else |err| err;
        try t.expectError(expected, decode(&chunks, &history, info, .{}, &output));
    }
    try t.expectError(error.TruncatedFrame, decode(&.{}, &history, info, .{}, &output));

    var suffixed = (tiny ++ "\xab\xcd").*;
    const chunks = [_][]const u8{ suffixed[0..1], "", suffixed[1 .. tiny.len - 2], suffixed[tiny.len - 2 .. tiny.len + 1], suffixed[tiny.len + 1 ..] };
    try t.expectError(error.TrailingData, decode(&chunks, &history, info, .{}, &output));
    try expectPixels(D, info, &suffixed, &chunks, .{ .allow_trailing_data = true }, tiny_pixels, tiny.len);
    suffixed[tiny.len - 1] ^= 1;
    try t.expectError(error.ChecksumMismatch, decode(&chunks, &history, info, .{ .allow_trailing_data = true }, &output));
    try expectPixels(D, info, &suffixed, &chunks, .{ .allow_trailing_data = true, .ignore_adler = true }, tiny_pixels, tiny.len);
    try t.expectError(error.TruncatedFrame, decode(&.{ tiny[0..1], tiny[1 .. tiny.len - 1] }, &history, info, .{ .ignore_adler = true }, &output));
}

fn storage(comptime D: type, info: D.PngImageInfo) !void {
    var history: [minimum_history]u8 = @splat(0xa5);
    var output: [tiny_pixels.len]u8 = @splat(0xb6);
    var wire = tiny.*;
    var chunks = [_][]const u8{ wire[0..1], "", wire[1..], "" };
    const decode = D.decodePngWindowedZlibImageFromChunksWithOptions;
    try t.expectError(error.OutputTooSmall, decode(&chunks, history[1..], info, .{}, &output));
    try t.expectError(error.OutputTooSmall, decode(&chunks, &history, info, .{}, output[1..]));
    try t.expectError(error.OutputLimitExceeded, decode(&chunks, &history, info, .{ .max_window_bits = 8 }, &output));
    try t.expectError(error.UnsupportedDeflateFeature, decode(&chunks, &history, info, .{}, history[1..][0..output.len]));

    // The source and descriptor table remain borrowed until decode returns.
    const descriptor_before = chunks;
    for ([_][]u8{ wire[wire.len - output.len ..], std.mem.asBytes(&chunks)[3 * @sizeOf([]const u8) ..][0..output.len] }) |overlap| {
        try expectBorrowError(decode(&chunks, &history, info, .{}, overlap));
    }
    try t.expectEqualSlices(u8, tiny, &wire);
    try t.expectEqualSlices(u8, std.mem.asBytes(&descriptor_before), std.mem.asBytes(&chunks));
    try t.expect(std.mem.allEqual(u8, &history, 0xa5));
    @memcpy(history[history.len - 4 ..], tiny[tiny.len - 4 ..]);
    const before = history;
    try expectBorrowError(decode(&.{ tiny[0 .. tiny.len - 4], history[history.len - 4 ..] }, &history, info, .{}, &output));
    try t.expectEqualSlices(u8, &before, &history);
    try t.expect(std.mem.allEqual(u8, &output, 0xb6));
}

fn expectBorrowError(result: anytype) !void {
    if (result) |_| return error.TestUnexpectedResult else |err| {
        if (err != error.UnsupportedDeflateFeature and err != error.InvalidBlockPlan) return err;
    }
}

pub fn contracts(comptime D: type) !void {
    const info = try D.pngImageInfo(4, 2, 8, .grayscale);
    try fragmented(D, info, tiny, tiny_pixels, 1);
    try expectPixels(D, info, tiny, &.{ "", tiny, "" }, .{}, tiny_pixels, tiny.len);
    try largerImages(D);
    try framing(D, info);
    try storage(D, info);
}

pub fn rowKernel(comptime D: type) !void {
    const Probe = struct {
        var starts: [16]u8 = undefined;
        var count: usize = 0;

        fn reconstruct(filtered: []const u8, previous: []const u8, output: []u8) void {
            const len = previous.len;
            const stride = len + 1;
            std.debug.assert(filtered.len == 4 * stride and output.len == 4 * len);
            starts[count] = filtered[1];
            count += 1;
            var prev = previous;
            for (0..4) |r| {
                const row = output[r * len ..][0..len];
                const encoded = filtered[r * stride ..][0..stride];
                std.debug.assert(encoded[0] == 4);
                _ = D.reconstructPngScanline(4, encoded[1..], prev, 3, row) catch unreachable;
                prev = row;
            }
        }
    };
    const kernel: D.PngWindowedRowKernel = .{ .filter = 4, .bytes_per_pixel = 3, .rows = 4, .reconstruct = Probe.reconstruct };
    const info = try D.pngImageInfo(2730, 16, 8, .truecolor);
    const stride = info.row_len + 1;
    const filtered = try a.alloc(u8, info.zlib_payload_len);
    defer a.free(filtered);
    for (0..info.height) |r| {
        const encoded = filtered[r * stride ..][0..stride];
        encoded[0] = if (r == 10) 2 else 4;
        for (encoded[1..], 0..) |*b, x| b.* = @truncate(r + x * 17);
    }
    const wire = try D.encodeZlibStoredAlloc(a, filtered);
    defer a.free(wire);
    const chunks = [_][]const u8{ wire[0..1], "", wire[1..65535], wire[65535 .. wire.len - 2], "", wire[wire.len - 2 ..] };
    var history: [D.png_windowed_history_scratch_len]u8 = undefined;
    const expected = try a.alloc(u8, info.row_len * info.height);
    defer a.free(expected);
    const actual = try a.alloc(u8, expected.len);
    defer a.free(actual);
    const reference = try D.decodePngWindowedZlibImageWithOptions(wire, &history, info, .{}, expected);

    // The first stored block leaves exactly four releasable rows, including
    // the first row. At final EOB, row 10 splits the remaining Paeth runs.
    inline for (.{ false, true }) |chunked| {
        Probe.count = 0;
        @memset(actual, 0xab);
        const result = if (chunked)
            try D.decodePngWindowedZlibImageFromChunksWithRowKernel(kernel, &chunks, &history, info, .{}, actual)
        else
            try D.decodePngWindowedZlibImageWithRowKernel(kernel, wire, &history, info, .{}, actual);
        try t.expectEqualDeep(reference, result);
        try t.expectEqualSlices(u8, expected, actual);
        try t.expectEqualSlices(u8, &.{ 4, 11 }, Probe.starts[0..Probe.count]);
    }

    const wide_rows: D.PngWindowedRowKernel = .{ .filter = 4, .bytes_per_pixel = 3, .rows = 4, .min_row_len = 8192, .reconstruct = Probe.reconstruct };
    Probe.count = 0;
    _ = try D.decodePngWindowedZlibImageFromChunksWithRowKernel(wide_rows, &chunks, &history, info, .{}, actual);
    try t.expectEqual(0, Probe.count);
    try t.expectEqualSlices(u8, expected, actual);

    Probe.count = 0;
    wire[wire.len - 1] ^= 1;
    try t.expectError(error.ChecksumMismatch, D.decodePngWindowedZlibImageFromChunksWithRowKernel(kernel, &chunks, &history, info, .{}, actual));
    _ = try D.decodePngWindowedZlibImageFromChunksWithRowKernel(kernel, &chunks, &history, info, .{ .ignore_adler = true }, actual);
    try t.expectEqualSlices(u8, expected, actual);

    // A bad marker inside a candidate batch must fail on its own row, even
    // with a bad footer. Compare all writes up to and beyond that marker.
    wire[2 + 5 + 6 * stride] = 5;
    Probe.count = 0;
    @memset(actual, 0xbd);
    @memset(expected, 0xbd);
    try t.expectError(error.CorruptFrame, D.decodePngWindowedZlibImageFromChunksWithOptions(&chunks, &history, info, .{}, expected));
    try t.expectError(error.CorruptFrame, D.decodePngWindowedZlibImageFromChunksWithRowKernel(kernel, &chunks, &history, info, .{}, actual));
    try t.expectEqual(0, Probe.count);
    try t.expectEqualSlices(u8, expected, actual);
}
