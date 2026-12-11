//! A per-call convenience limit composes with the configured decoder policy.
const std = @import("std");
const core = @import("../../core.zig");
const t = std.testing;
const a = t.allocator;
const sentinel: u8 = 0xa5;
const prefix = "\x28\xb5\x2f\xfd\x20\x01\x09\x00\x00a";
const skip = "\x53\x2a\x4d\x18\x04\x00\x00\x00meta";
const suffix = "\x28\xb5\x2f\xfd\x21\x07\x02\x11\x00\x00bc";
const wire = prefix ++ skip ++ suffix;
const chunks = [_][]const u8{ prefix, skip[0..5], "", skip[5..], suffix[0..7], suffix[7..] };
const refuse = error.OutputLimitExceeded;

fn limits(
    comptime Z: type,
    configured: core.StreamCount,
    requested: usize,
) !void {
    const dictionary = Z.NativeDictionary.init(7, "history");
    const entries = [_]Z.NativeDictionary{dictionary};
    const catalog = Z.NativeDictionarySet.init(&entries);
    var heap = t.FailingAllocator.init(a, .{});
    var decoder = Z.NativeFrameDecoder.initWithOptions(heap.allocator(), .{
        .dictionary = dictionary,
        .max_output_len = configured,
        .max_skippable_bytes = 4,
    });
    defer decoder.deinit();
    const previous = try decoder.decodeScratch(prefix);
    heap.fail_index = heap.alloc_index;
    heap.resize_fail_index = heap.resize_index;

    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(a);
    try list.ensureTotalCapacityPrecise(a, 8);
    list.appendSliceAssumeCapacity("old");
    @memset(list.unusedCapacitySlice(), sentinel);
    const original_ptr = list.items.ptr;
    const original_capacity = list.capacity;
    var out: [4]u8 = @splat(sentinel);
    var scratch: [wire.len]u8 = undefined;

    try t.expectError(refuse, decoder.decodeAllocLimited(wire, requested));
    try t.expectError(refuse, decoder.decodeAllocLimitedWithDictionary(wire, requested, dictionary));
    try t.expectError(refuse, decoder.decodeAllocLimitedWithDictionarySet(wire, requested, catalog));
    try t.expectError(refuse, decoder.decodeScratchLimited(wire, requested));
    try t.expectError(refuse, decoder.decodeScratchLimitedWithDictionary(wire, requested, dictionary));
    try t.expectError(refuse, decoder.decodeScratchLimitedWithDictionarySet(wire, requested, catalog));
    try t.expectError(refuse, decoder.decodeAppendLimited(&list, wire, requested));
    try t.expectError(refuse, decoder.decodeAppendLimitedWithDictionary(&list, wire, requested, dictionary));
    try t.expectError(refuse, decoder.decodeAppendLimitedWithDictionarySet(&list, wire, requested, catalog));
    try t.expectError(refuse, decoder.decodeIntoSliceLimited(wire, &out, requested));
    try t.expectError(refuse, decoder.decodeIntoSliceWithDictionaryLimited(wire, &out, dictionary, requested));
    try t.expectError(refuse, decoder.decodeIntoSliceWithDictionarySetLimited(wire, &out, catalog, requested));
    try t.expectError(refuse, decoder.decodedSizeLimited(wire, requested));
    try t.expectError(refuse, decoder.decodedSizeLimitedWithDictionary(wire, requested, dictionary));
    try t.expectError(refuse, decoder.decodedSizeLimitedWithDictionarySet(wire, requested, catalog));

    try t.expectError(refuse, decoder.decodeChunksAllocLimited(&chunks, &scratch, requested));
    try t.expectError(refuse, decoder.decodeChunksAllocLimitedWithDictionary(&chunks, &scratch, requested, dictionary));
    try t.expectError(refuse, decoder.decodeChunksAllocLimitedWithDictionarySet(&chunks, &scratch, requested, catalog));
    try t.expectError(refuse, decoder.decodeChunksScratchLimited(&chunks, &scratch, requested));
    try t.expectError(refuse, decoder.decodeChunksScratchLimitedWithDictionary(&chunks, &scratch, requested, dictionary));
    try t.expectError(refuse, decoder.decodeChunksScratchLimitedWithDictionarySet(&chunks, &scratch, requested, catalog));
    try t.expectError(refuse, decoder.decodeChunksAppendLimited(&list, &chunks, &scratch, requested));
    try t.expectError(refuse, decoder.decodeChunksAppendLimitedWithDictionary(&list, &chunks, &scratch, requested, dictionary));
    try t.expectError(refuse, decoder.decodeChunksAppendLimitedWithDictionarySet(&list, &chunks, &scratch, requested, catalog));
    try t.expectError(refuse, decoder.decodeChunksIntoSliceLimited(&chunks, &scratch, &out, requested));
    try t.expectError(refuse, decoder.decodeChunksIntoSliceWithDictionaryLimited(&chunks, &scratch, &out, dictionary, requested));
    try t.expectError(refuse, decoder.decodeChunksIntoSliceWithDictionarySetLimited(&chunks, &scratch, &out, catalog, requested));
    try t.expectError(refuse, decoder.decodedChunksSizeLimited(&chunks, &scratch, requested));
    try t.expectError(refuse, decoder.decodedChunksSizeLimitedWithDictionary(&chunks, &scratch, requested, dictionary));
    try t.expectError(refuse, decoder.decodedChunksSizeLimitedWithDictionarySet(&chunks, &scratch, requested, catalog));

    try t.expectError(refuse, decoder.decodeConcatenatedChunksAppendLimitedWithDictionarySet(&list, &chunks, &scratch, requested, catalog));
    try t.expectError(refuse, decoder.decodedConcatenatedSizeLimited(wire, requested));
    try t.expectEqual(configured, decoder.options.max_output_len);
    try t.expectEqualStrings("a", previous);
    try t.expectEqualStrings("old", list.items);
    try t.expectEqual(original_ptr, list.items.ptr);
    try t.expectEqual(original_capacity, list.capacity);
    try t.expect(std.mem.allEqual(u8, list.unusedCapacitySlice(), sentinel));
    try t.expect(std.mem.allEqual(u8, &out, sentinel));
    try t.expect(!heap.has_induced_failure);
    heap.fail_index = std.math.maxInt(usize);
    heap.resize_fail_index = std.math.maxInt(usize);

    const fits = prefix ++ prefix;
    try t.expectEqual(@as(core.StreamCount, 2), try decoder.decodedSizeLimited(fits, requested));
    try t.expectEqual(@as(usize, 2), try decoder.decodeIntoSliceLimited(fits, &out, requested));
    try t.expectEqualStrings("aa", out[0..2]);
    try t.expectEqualSlices(u8, &.{ sentinel, sentinel }, out[2..]);
}

pub fn contracts(comptime Z: type) !void {
    try limits(Z, 2, 4);
    try limits(Z, 4, 2);

    // libzstd 1.6.0, final compressed block with a checksum and no declared
    // content size. The actual regenerated 2 KiB must count against the cap.
    const compressed = "\x28\xb5\x2f\xfd\x04\x08\x9d\x00\x00\x60\x61\x62\x72\x61\x63\x61\x64\x61\x62\x72\x61\x21\x01\x00\xf1\xff\x2f\x49\x60\x33\x89\xd1";
    var reusable = Z.NativeFrameDecoder.initWithOptions(a, .{ .max_output_len = 2047 });
    defer reusable.deinit();
    try t.expectError(refuse, reusable.decodeScratchLimited(compressed, 2048));
    try t.expectError(refuse, reusable.decodedSizeLimited(compressed, std.math.maxInt(core.StreamCount)));
    // Passing a complete options value selects policy explicitly for this call.
    const decoded = try reusable.decodeScratchWithOptions(compressed, .{ .max_output_len = 2048 });
    try t.expectEqualSlices(u8, ("abracadabra!" ** 171)[0..2048], decoded);
    try t.expectError(refuse, reusable.decodedSizeLimited(compressed, 2048));
    try t.expectEqual(@as(core.StreamCount, 2047), reusable.options.max_output_len);

    // The default concatenated alias still supports the unconfigured path.
    var default = Z.NativeFrameDecoder.init(a);
    defer default.deinit();
    const dictionary = Z.NativeDictionary.init(7, "history");
    const entries = [_]Z.NativeDictionary{dictionary};
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(a);
    var scratch: [wire.len]u8 = undefined;
    try t.expectEqual(@as(usize, 3), try default.decodeConcatenatedChunksAppendLimitedWithDictionarySet(&list, &chunks, &scratch, 3, Z.NativeDictionarySet.init(&entries)));
    try t.expectEqualStrings("abc", list.items);
}
