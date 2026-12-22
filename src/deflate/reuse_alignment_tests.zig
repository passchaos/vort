const std = @import("std");
const a = std.testing.allocator;
const Flavor = enum { raw, zlib, gzip };

fn inputBytes(input: []u8) void {
    for (input, 0..) |*byte, i| {
        const pixel = i / 4;
        const x = pixel % 640;
        const y = pixel / 640;
        byte.* = @truncate(x * 29 + y * 47 + (i % 4) * 61 + ((x * y) >> 4) + 7);
    }
    // Reject the original 1024-byte stored classifier. Shift one preserves
    // the non-byte-aligned primary that exposed the candidate replacement bug.
    for ([_]usize{ 129, 257, 385, 513 }) |offset|
        @memcpy(input[offset..][0..4], input[0..4]);
}

fn reference(comptime C: type, comptime flavor: Flavor, input: []const u8, options: C.CompressionOptions) ![]u8 {
    return switch (flavor) {
        .raw => C.encodeRawBestAlloc(a, input, options),
        .zlib => C.encodeZlibBestAlloc(a, input, options),
        .gzip => C.encodeGzipBestWithHeaderAlloc(a, input, options, .{}),
    };
}

fn Workspace(comptime L: type) type {
    return struct {
        tokens: std.ArrayList(L.Token) = .empty,
        hash: L.HashGreedyScratch = .{},
        lazy: L.LazyHashGreedyScratch = .{},

        fn deinit(self: *@This()) void {
            self.tokens.deinit(a);
            self.hash.deinit(a);
            self.lazy.deinit(a);
        }
    };
}

fn reuse(comptime C: type, comptime flavor: Flavor, workspace: anytype, input: []const u8, options: C.CompressionOptions) ![]u8 {
    return switch (flavor) {
        .raw => C.encodeRawBestWithOptionsScratchReuse(&workspace.tokens, &workspace.hash, &workspace.lazy, a, input, options),
        .zlib => C.encodeZlibBestWithOptionsScratchReuse(&workspace.tokens, &workspace.hash, &workspace.lazy, a, input, options),
        .gzip => C.encodeGzipBestWithHeaderScratchReuse(&workspace.tokens, &workspace.hash, &workspace.lazy, a, input, options, .{}),
    };
}

fn append(comptime C: type, comptime flavor: Flavor, workspace: anytype, out: *std.ArrayList(u8), input: []const u8, options: C.CompressionOptions) !usize {
    return switch (flavor) {
        .raw => C.encodeRawBestWithOptionsScratchReuseAppend(&workspace.tokens, &workspace.hash, &workspace.lazy, a, out, input, options),
        .zlib => C.encodeZlibBestWithOptionsScratchReuseAppend(&workspace.tokens, &workspace.hash, &workspace.lazy, a, out, input, options),
        .gzip => C.encodeGzipBestWithHeaderScratchReuseAppend(&workspace.tokens, &workspace.hash, &workspace.lazy, a, out, input, options, .{}),
    };
}

fn decode(comptime C: type, comptime flavor: Flavor, wire: []const u8) ![]u8 {
    return switch (flavor) {
        .raw => C.decodeRawAutoAlloc(a, wire),
        .zlib => C.decodeZlibAlloc(a, wire),
        .gzip => C.decodeGzipAlloc(a, wire),
    };
}

pub fn owned(comptime C: type, comptime L: type) !void {
    var input: [640 * 32 * 4]u8 = undefined;
    inputBytes(&input);
    for ([_]u4{ 6, 8, 9 }) |level| {
        const options = try C.optionsForZlibLevel(level);
        try std.testing.expect(!C.usesStoredFastPath(&input, options));
        inline for (.{ Flavor.raw, Flavor.zlib, Flavor.gzip }) |flavor| {
            var workspace: Workspace(L) = .{};
            defer workspace.deinit();
            const expected = try reference(C, flavor, &input, options);
            defer a.free(expected);
            const actual = try reuse(C, flavor, &workspace, &input, options);
            defer a.free(actual);
            try std.testing.expectEqualSlices(u8, expected, actual);
            const pixels = try decode(C, flavor, actual);
            defer a.free(pixels);
            try std.testing.expectEqualSlices(u8, &input, pixels);
        }
    }
}

pub fn prefixes(comptime C: type, comptime L: type) !void {
    var input: [640 * 32 * 4]u8 = undefined;
    inputBytes(&input);
    const prefix = [_]u8{ 0x91, 0x73, 0x00, 0x55, 0xa6 };
    for ([_]u4{ 6, 8, 9 }) |level| {
        const options = try C.optionsForZlibLevel(level);
        inline for (.{ Flavor.raw, Flavor.zlib, Flavor.gzip }) |flavor| {
            var workspace: Workspace(L) = .{};
            defer workspace.deinit();
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(a);
            const expected = try reference(C, flavor, &input, options);
            defer a.free(expected);
            try out.ensureTotalCapacity(a, prefix.len + 2 * expected.len);
            try out.appendSlice(a, &prefix);
            for (0..2) |frame| {
                const written = try append(C, flavor, &workspace, &out, &input, options);
                try std.testing.expectEqual(expected.len, written);
                try std.testing.expectEqual(prefix.len + (frame + 1) * expected.len, out.items.len);
                try std.testing.expectEqualSlices(u8, &prefix, out.items[0..prefix.len]);
                for (0..frame + 1) |previous| {
                    const start = prefix.len + previous * expected.len;
                    try std.testing.expectEqualSlices(u8, expected, out.items[start .. start + expected.len]);
                }
            }
        }
    }
}

pub fn dictionaries(comptime C: type, comptime L: type) !void {
    var input: [640 * 32 * 4]u8 = undefined;
    inputBytes(&input);
    const unrelated = "unrelated preset dictionary for alignment";
    const dictionaries_to_test = [_][]const u8{ "", unrelated, input[0..1024] };
    for ([_]u4{ 6, 8, 9 }) |level| {
        const options = try C.optionsForZlibLevel(level);
        for (dictionaries_to_test) |dictionary| {
            inline for (.{ Flavor.raw, Flavor.zlib }) |flavor| {
                var workspace: Workspace(L) = .{};
                defer workspace.deinit();
                var trimmed: std.ArrayList(L.Token) = .empty;
                defer trimmed.deinit(a);
                var dictionary_scratch: L.DictionaryGreedyScratch = .{};
                defer dictionary_scratch.deinit(a);
                const expected = switch (flavor) {
                    .raw => try C.encodeRawBestWithDictionaryAlloc(a, &input, dictionary, options),
                    .zlib => try C.encodeZlibBestWithDictionaryAlloc(a, &input, dictionary, options),
                    .gzip => unreachable,
                };
                defer a.free(expected);
                const actual = switch (flavor) {
                    .raw => try C.encodeRawBestWithDictionaryScratchReuse(&workspace.tokens, &trimmed, &dictionary_scratch, &workspace.hash, &workspace.lazy, a, &input, dictionary, options),
                    .zlib => try C.encodeZlibBestWithDictionaryScratchReuse(&workspace.tokens, &trimmed, &dictionary_scratch, &workspace.hash, &workspace.lazy, a, &input, dictionary, options),
                    .gzip => unreachable,
                };
                defer a.free(actual);
                try std.testing.expectEqualSlices(u8, expected, actual);
                const pixels = switch (flavor) {
                    .raw => try C.decodeRawAutoAllocWithDictionary(a, actual, dictionary),
                    .zlib => try C.decodeZlibAllocWithDictionary(a, actual, dictionary),
                    .gzip => unreachable,
                };
                defer a.free(pixels);
                try std.testing.expectEqualSlices(u8, &input, pixels);
            }
        }
    }
}
