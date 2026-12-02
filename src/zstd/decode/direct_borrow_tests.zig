//! Public direct-output admission and staged publication regressions.
const std = @import("std");

// Independent wire: dictionary history must produce EFGH, not an overlapping
// copy's EEEE. The ID=1 variant changes only the frame header's dictionary ID.
const dictionary_wire = [_]u8{ 0x28, 0xb5, 0x2f, 0xfd, 0, 0, 0x3d, 0, 0, 0, 1, 0x54, 0, 2, 1, 7 };
const catalog_wire = [_]u8{ 0x28, 0xb5, 0x2f, 0xfd, 1, 0, 1 } ++ dictionary_wire[6..].*;
const raw_plain = "abcdefghijklmnop";
const raw_wire = [_]u8{ 0x28, 0xb5, 0x2f, 0xfd, 0x20, 16, 0x81, 0, 0 } ++ raw_plain.*;
const empty_wire = [_]u8{ 0x28, 0xb5, 0x2f, 0xfd, 0x20, 0, 1, 0, 0 };
const tiny_wire = [_]u8{ 0x28, 0xb5, 0x2f, 0xfd, 0x20, 1, 9, 0, 0, 'Q' };
const Surface = enum { facade, direct, reusable };
const Limit = enum { ordinary, limited, exact };

const Coverage = struct {
    refusals: usize = 0,
    direct_controls: usize = 0,
    staged_controls: usize = 0,
    append_controls: usize = 0,
    publication_failures: usize = 0,
    allocation_free: usize = 0,
};

fn expectNoAllocation(failing: *const std.testing.FailingAllocator) !void {
    try std.testing.expectEqual(@as(usize, 0), failing.allocations);
    try std.testing.expect(!failing.has_induced_failure);
}

fn plainInto(comptime Codec: type, comptime surface: Surface, comptime limit: Limit, decoder: *Codec.NativeFrameDecoder, frame: []const u8, output: []u8, size: usize) !usize {
    return switch (surface) {
        .facade => switch (limit) {
            .ordinary => Codec.decodeFrameInto(frame, output),
            .limited => Codec.decodeFrameIntoLimited(frame, output, size),
            .exact => Codec.decodeFrameIntoExactSize(frame, output, size),
        },
        .direct => switch (limit) {
            .ordinary => Codec.decodeRawOrRleFrameInto(frame, output),
            .limited => Codec.decodeRawOrRleFrameIntoLimited(frame, output, size),
            .exact => Codec.decodeRawOrRleFrameIntoExactSize(frame, output, size),
        },
        .reusable => switch (limit) {
            .ordinary => decoder.decodeIntoSlice(frame, output),
            .limited => decoder.decodeIntoSliceLimited(frame, output, size),
            .exact => decoder.decodeIntoSliceExactSize(frame, output, size),
        },
    };
}

fn dictionaryInto(comptime Codec: type, comptime surface: Surface, comptime limit: Limit, decoder: *Codec.NativeFrameDecoder, frame: []const u8, output: []u8, dictionary: Codec.NativeDictionary) !usize {
    return switch (surface) {
        .facade => switch (limit) {
            .ordinary => Codec.decodeFrameIntoWithDictionary(frame, output, dictionary),
            .limited => Codec.decodeFrameIntoWithDictionaryLimited(frame, output, dictionary, 4),
            .exact => Codec.decodeFrameIntoWithDictionaryExactSize(frame, output, dictionary, 4),
        },
        .direct => switch (limit) {
            .ordinary => Codec.decodeRawOrRleFrameIntoWithDictionary(frame, output, dictionary),
            .limited => Codec.decodeRawOrRleFrameIntoWithDictionaryLimited(frame, output, dictionary, 4),
            .exact => Codec.decodeRawOrRleFrameIntoWithDictionaryExactSize(frame, output, dictionary, 4),
        },
        .reusable => switch (limit) {
            .ordinary => decoder.decodeIntoSliceWithDictionary(frame, output, dictionary),
            .limited => decoder.decodeIntoSliceWithDictionaryLimited(frame, output, dictionary, 4),
            .exact => decoder.decodeIntoSliceWithDictionaryExactSize(frame, output, dictionary, 4),
        },
    };
}

fn catalogInto(comptime Codec: type, comptime surface: Surface, comptime limit: Limit, decoder: *Codec.NativeFrameDecoder, frame: []const u8, output: []u8, catalog: Codec.NativeDictionarySet) !usize {
    return switch (surface) {
        .facade => switch (limit) {
            .ordinary => Codec.decodeFrameIntoWithDictionarySet(frame, output, catalog),
            .limited => Codec.decodeFrameIntoWithDictionarySetLimited(frame, output, catalog, 4),
            .exact => Codec.decodeFrameIntoWithDictionarySetExactSize(frame, output, catalog, 4),
        },
        .direct => switch (limit) {
            .ordinary => Codec.decodeRawOrRleFrameIntoWithDictionarySet(frame, output, catalog),
            .limited => Codec.decodeRawOrRleFrameIntoWithDictionarySetLimited(frame, output, catalog, 4),
            .exact => Codec.decodeRawOrRleFrameIntoWithDictionarySetExactSize(frame, output, catalog, 4),
        },
        .reusable => switch (limit) {
            .ordinary => decoder.decodeIntoSliceWithDictionarySet(frame, output, catalog),
            .limited => decoder.decodeIntoSliceWithDictionarySetLimited(frame, output, catalog, 4),
            .exact => decoder.decodeIntoSliceWithDictionarySetExactSize(frame, output, catalog, 4),
        },
    };
}

fn refuseDictionary(comptime Codec: type, frame: []const u8, output: []u8, dictionary: Codec.NativeDictionary, protected: []const u8, coverage: *Coverage) !void {
    const before = try std.testing.allocator.dupe(u8, protected);
    defer std.testing.allocator.free(before);
    inline for (.{ Surface.facade, Surface.direct, Surface.reusable }) |surface| {
        inline for (.{ Limit.ordinary, Limit.limited, Limit.exact }) |limit| {
            var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
            var decoder = Codec.NativeFrameDecoder.init(failing.allocator());
            defer decoder.deinit();
            try std.testing.expectError(error.InvalidBlockPlan, dictionaryInto(Codec, surface, limit, &decoder, frame, output, dictionary));
            try std.testing.expectEqualSlices(u8, before, protected);
            try expectNoAllocation(&failing);
            coverage.refusals += 1;
        }
    }
}

fn refuseCatalog(comptime Codec: type, frame: []const u8, output: []u8, catalog: Codec.NativeDictionarySet, protected: []const u8, required: anyerror, coverage: *Coverage) !void {
    const before = try std.testing.allocator.dupe(u8, protected);
    defer std.testing.allocator.free(before);
    inline for (.{ Surface.facade, Surface.direct, Surface.reusable }) |surface| {
        inline for (.{ Limit.ordinary, Limit.limited, Limit.exact }) |limit| {
            var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
            var decoder = Codec.NativeFrameDecoder.init(failing.allocator());
            defer decoder.deinit();
            try std.testing.expectError(required, catalogInto(Codec, surface, limit, &decoder, frame, output, catalog));
            try std.testing.expectEqualSlices(u8, before, protected);
            try expectNoAllocation(&failing);
            coverage.refusals += 1;
        }
    }
}

fn frameAdmission(comptime Codec: type, coverage: *Coverage) !void {
    inline for (.{ Surface.facade, Surface.direct, Surface.reusable }) |surface| {
        inline for (.{ Limit.ordinary, Limit.limited, Limit.exact }) |limit| {
            for ([_]usize{ 0, 18, 24 }) |output_offset| {
                for ([_]bool{ false, true }) |malformed| {
                    var backing: [96]u8 = @splat(0xd3);
                    @memcpy(backing[16..][0..raw_wire.len], &raw_wire);
                    if (malformed) backing[16] = 0;
                    const before = backing;
                    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
                    var decoder = Codec.NativeFrameDecoder.init(failing.allocator());
                    defer decoder.deinit();
                    try std.testing.expectError(error.InvalidBlockPlan, plainInto(Codec, surface, limit, &decoder, backing[16..][0..raw_wire.len], backing[16 + output_offset ..][0..16], 16));
                    // The full raw-frame fast path must admit before any write,
                    // including malformed frames and a one-byte suffix overlap.
                    try std.testing.expectEqualSlices(u8, &before, &backing);
                    try expectNoAllocation(&failing);
                    coverage.refusals += 1;
                }
            }
        }
    }
}

fn dictionaryAdmission(comptime Codec: type, coverage: *Coverage) !void {
    var backing: [64]u8 = @splat(0xd3);
    @memcpy(backing[16..][0..10], "ABCDEFGHxx");
    const dictionary = Codec.NativeDictionary.initRawContent(backing[16..24]);
    try refuseDictionary(Codec, &dictionary_wire, backing[21..25], dictionary, &backing, coverage);
    var malformed = dictionary_wire;
    malformed[0] = 0;
    try refuseDictionary(Codec, &malformed, backing[21..25], dictionary, &backing, coverage);
    // A borrow in unused output capacity is still inside the provided span;
    // limited/exact facades must check before narrowing to the four-byte result.
    try refuseDictionary(Codec, &dictionary_wire, backing[0..32], dictionary, &backing, coverage);
    const standard = Codec.NativeDictionary{ .id = 0, .content = "ABCDEFGH", .standard_bytes = backing[21..25] };
    try refuseDictionary(Codec, &dictionary_wire, backing[21..25], standard, &backing, coverage);
    var prepared = try Codec.PreparedDecodeDictionary.init(Codec.NativeDictionary.initRawContent("ABCDEFGH"));
    const original_ptr = prepared.state.content_ptr;
    const original_len = prepared.state.content_len;
    const original_reps = prepared.state.state.repeated_offsets;
    const id_bytes = std.mem.asBytes(&prepared.state.id);
    try refuseDictionary(Codec, &dictionary_wire, id_bytes, prepared.handle(), id_bytes, coverage);
    try std.testing.expect(prepared.state.content_ptr == original_ptr);
    try std.testing.expectEqual(original_len, prepared.state.content_len);
    try std.testing.expectEqual(original_reps, prepared.state.state.repeated_offsets);
}

fn catalogAdmission(comptime Codec: type, coverage: *Coverage) !void {
    var backing: [64]u8 = @splat(0xd3);
    @memcpy(backing[16..][0..10], "ABCDEFGHxx");
    const output = backing[21..25];
    const selected = [_]Codec.NativeDictionary{Codec.NativeDictionary.init(1, backing[16..24])};
    try refuseCatalog(Codec, &catalog_wire, output, Codec.NativeDictionarySet.init(&selected), &backing, error.InvalidBlockPlan, coverage);
    var entries = [_]Codec.NativeDictionary{
        Codec.NativeDictionary.init(1, "ABCDEFGH"),
        Codec.NativeDictionary.init(2, backing[16..24]),
    };
    try refuseCatalog(Codec, &catalog_wire, output, Codec.NativeDictionarySet.init(&entries), &backing, error.InvalidBlockPlan, coverage);
    entries[1] = .{ .id = 2, .content = "unused", .standard_bytes = output };
    try refuseCatalog(Codec, &catalog_wire, output, Codec.NativeDictionarySet.init(&entries), &backing, error.InvalidBlockPlan, coverage);
    entries[1] = Codec.NativeDictionary.init(2, "unused");
    const descriptors_before = entries;
    const descriptor_output = std.mem.asBytes(&entries[1].id);
    try refuseCatalog(Codec, &catalog_wire, descriptor_output, Codec.NativeDictionarySet.init(&entries), descriptor_output, error.InvalidBlockPlan, coverage);
    try std.testing.expectEqual(descriptors_before, entries);
    var prepared = try Codec.PreparedDecodeDictionary.init(Codec.NativeDictionary.init(2, "unused"));
    entries[1] = prepared.handle();
    const prepared_output = std.mem.asBytes(&prepared.state.id);
    try refuseCatalog(Codec, &catalog_wire, prepared_output, Codec.NativeDictionarySet.init(&entries), prepared_output, error.InvalidBlockPlan, coverage);
    var malformed = catalog_wire;
    malformed[0] = 0;
    try refuseCatalog(Codec, &malformed, prepared_output, Codec.NativeDictionarySet.init(&entries), prepared_output, error.InvalidBlockPlan, coverage);
    // This slice has no readable tail. Checked descriptor-byte multiplication
    // must fail before dereferencing or selecting any dictionary entry.
    const count = std.math.maxInt(usize) / @sizeOf(Codec.NativeDictionary) + 1;
    const ptr: [*]const Codec.NativeDictionary = @ptrCast(&entries[0]);
    const overflow_catalog = Codec.NativeDictionarySet.init(ptr[0..count]);
    try refuseCatalog(Codec, &catalog_wire, output, overflow_catalog, &backing, error.IntegerOverflow, coverage);
}

fn plainControl(comptime Codec: type, frame: []const u8, plain: []const u8, coverage: *Coverage) !void {
    inline for (.{ Surface.facade, Surface.direct, Surface.reusable }) |surface| {
        inline for (.{ Limit.ordinary, Limit.limited, Limit.exact }) |limit| {
            var backing: [64]u8 = @splat(0xd3);
            var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
            var decoder = Codec.NativeFrameDecoder.init(failing.allocator());
            defer decoder.deinit();
            const output = backing[16..][0..plain.len];
            try std.testing.expectEqual(plain.len, try plainInto(Codec, surface, limit, &decoder, frame, output, plain.len));
            try std.testing.expectEqualSlices(u8, plain, output);
            try std.testing.expect(std.mem.allEqual(u8, backing[0..16], 0xd3));
            try std.testing.expect(std.mem.allEqual(u8, backing[16 + plain.len ..], 0xd3));
            try expectNoAllocation(&failing);
            coverage.direct_controls += 1;
            coverage.allocation_free += 1;
        }
    }
}

fn dictionaryControls(comptime Codec: type, coverage: *Coverage) !void {
    inline for (.{ Surface.facade, Surface.direct, Surface.reusable }) |surface| {
        inline for (.{ Limit.ordinary, Limit.limited, Limit.exact }) |limit| {
            var backing: [64]u8 = @splat(0xd3);
            @memcpy(backing[16..24], "ABCDEFGH");
            var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
            var decoder = Codec.NativeFrameDecoder.init(failing.allocator());
            defer decoder.deinit();
            try std.testing.expectEqual(@as(usize, 4), try dictionaryInto(Codec, surface, limit, &decoder, &dictionary_wire, backing[24..28], Codec.NativeDictionary.initRawContent(backing[16..24])));
            try std.testing.expectEqualSlices(u8, "ABCDEFGHEFGH", backing[16..28]);
            try std.testing.expect(std.mem.allEqual(u8, backing[0..16], 0xd3));
            try std.testing.expect(std.mem.allEqual(u8, backing[28..], 0xd3));
            const catalog_entries = [_]Codec.NativeDictionary{Codec.NativeDictionary.init(1, "ABCDEFGH")};
            try std.testing.expectEqual(@as(usize, 4), try catalogInto(Codec, surface, limit, &decoder, &catalog_wire, backing[24..28], Codec.NativeDictionarySet.init(&catalog_entries)));
            try std.testing.expectEqualSlices(u8, "EFGH", backing[24..28]);
            try expectNoAllocation(&failing);
            coverage.direct_controls += 2;
            coverage.allocation_free += 2;
        }
    }
    var output: [16]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 16), try Codec.decodeFrameIntoWithDictionary(&raw_wire, &output, Codec.NativeDictionary.initRawContent(output[0..0])));
    try std.testing.expectEqualSlices(u8, raw_plain, &output);
    var empty_backing = empty_wire;
    const before = empty_backing;
    try std.testing.expectEqual(@as(usize, 0), try Codec.decodeFrameInto(&empty_backing, empty_backing[0..0]));
    try std.testing.expectEqualSlices(u8, &before, &empty_backing);
    coverage.direct_controls += 2;
}

fn stagedInto(comptime Codec: type, comptime reusable: bool, frame: []const u8, output: []u8, options: Codec.FrameDecodeOptions) !usize {
    if (!reusable) return Codec.decodeFrameIntoWithOptions(std.testing.allocator, frame, output, options);
    var decoder = Codec.NativeFrameDecoder.init(std.testing.allocator);
    defer decoder.deinit();
    return decoder.decodeIntoSliceWithOptions(frame, output, options);
}

fn stagingControls(comptime Codec: type, coverage: *Coverage) !void {
    inline for (.{ false, true }) |reusable| {
        var backing: [64]u8 = @splat(0xd3);
        @memcpy(backing[16..][0..10], "ABCDEFGHxx");
        try std.testing.expectEqual(@as(usize, 4), try stagedInto(Codec, reusable, &dictionary_wire, backing[21..25], .{ .dictionary = Codec.NativeDictionary.initRawContent(backing[16..24]) }));
        try std.testing.expectEqualSlices(u8, "ABCDEEFGHx", backing[16..26]);
        try std.testing.expect(std.mem.allEqual(u8, backing[0..16], 0xd3));
        try std.testing.expect(std.mem.allEqual(u8, backing[26..], 0xd3));
        coverage.staged_controls += 1;
        for ([_]usize{ 0, 18 }) |output_offset| {
            var frame_backing: [96]u8 = @splat(0xd3);
            @memcpy(frame_backing[16..][0..raw_wire.len], &raw_wire);
            const before = frame_backing;
            const output = frame_backing[16 + output_offset ..][0..16];
            try std.testing.expectEqual(@as(usize, 16), try stagedInto(Codec, reusable, frame_backing[16..][0..raw_wire.len], output, .{}));
            try std.testing.expectEqualSlices(u8, raw_plain, output);
            try std.testing.expect(std.mem.allEqual(u8, frame_backing[0..16], 0xd3));
            try std.testing.expect(std.mem.allEqual(u8, frame_backing[80..], 0xd3));
            try std.testing.expectEqualSlices(u8, before[0 .. 16 + output_offset], frame_backing[0 .. 16 + output_offset]);
            try std.testing.expectEqualSlices(u8, before[32 + output_offset ..], frame_backing[32 + output_offset ..]);
            coverage.staged_controls += 1;
        }
        var prepared = try Codec.PreparedDecodeDictionary.init(Codec.NativeDictionary.initRawContent("ABCDEFGH"));
        const content_ptr = prepared.state.content_ptr;
        const content_len = prepared.state.content_len;
        const prepared_output = std.mem.asBytes(&prepared.state.id);
        try std.testing.expectEqual(@as(usize, 4), try stagedInto(Codec, reusable, &dictionary_wire, prepared_output, .{ .dictionary = prepared.handle() }));
        try std.testing.expectEqualSlices(u8, "EFGH", prepared_output);
        try std.testing.expect(prepared.state.content_ptr == content_ptr);
        try std.testing.expectEqual(content_len, prepared.state.content_len);
        coverage.staged_controls += 1;
        var entries = [_]Codec.NativeDictionary{Codec.NativeDictionary.init(1, "ABCDEFGH")};
        const catalog_output = std.mem.asBytes(&entries[0].id);
        try std.testing.expectEqual(@as(usize, 4), try stagedInto(Codec, reusable, &catalog_wire, catalog_output, .{ .dictionary_set = Codec.NativeDictionarySet.init(&entries) }));
        try std.testing.expectEqualSlices(u8, "EFGH", catalog_output);
        try std.testing.expectEqualSlices(u8, "ABCDEFGH", entries[0].content);
        coverage.staged_controls += 1;
    }
}

fn standardDictionaryControls(comptime Codec: type, coverage: *Coverage) !void {
    var tokens = std.mem.tokenizeAny(u8, @embedFile("../testdata/libzstd-trained-repeat.dict.hex"), " \r\n\t");
    var length: usize = 0;
    while (tokens.next()) |token| {
        if (token.len & 1 != 0) return error.InvalidLength;
        length = try std.math.add(usize, length, token.len / 2);
    }
    // Exact header/entropy bytes are real borrowed dictionary storage. The
    // content suffix remains disjoint from this output, so content-only
    // admission would miss the conflict.
    const storage = try std.testing.allocator.alloc(u8, length + 32);
    defer std.testing.allocator.free(storage);
    @memset(storage, 0xd3);
    const bytes = storage[16..][0..length];
    tokens.reset();
    var offset: usize = 0;
    while (tokens.next()) |token| {
        _ = try std.fmt.hexToBytes(bytes[offset..][0 .. token.len / 2], token);
        offset += token.len / 2;
    }
    const original = try std.testing.allocator.dupe(u8, bytes);
    defer std.testing.allocator.free(original);
    const standard = (try Codec.NativeDictionary.initFromStandardDictionary(bytes)).dictionary;
    try refuseDictionary(Codec, &dictionary_wire, bytes[0..4], standard, storage, coverage);
    inline for (.{ false, true }) |reusable| {
        @memcpy(bytes, original);
        const dictionary = (try Codec.NativeDictionary.initFromStandardDictionary(bytes)).dictionary;
        try std.testing.expectEqual(@as(usize, 16), try stagedInto(Codec, reusable, &raw_wire, bytes[0..16], .{ .dictionary = dictionary }));
        try std.testing.expectEqualSlices(u8, raw_plain, bytes[0..16]);
        try std.testing.expectEqualSlices(u8, original[16..], bytes[16..]);
        try std.testing.expect(std.mem.allEqual(u8, storage[0..16], 0xd3));
        try std.testing.expect(std.mem.allEqual(u8, storage[16 + length ..], 0xd3));
        coverage.staged_controls += 1;
    }
}

const AppendAlias = enum { frame, dictionary, catalog_content, catalog_descriptor };
const Publication = enum { success, oom, budget, size_mismatch };

fn appendAliasCase(comptime Codec: type, comptime reusable: bool, comptime alias: AppendAlias, publication: Publication, coverage: *Coverage) !void {
    var backing: [512]u8 align(@alignOf(Codec.NativeDictionary)) = @splat(0xd3);
    var out = std.ArrayList(u8).initBuffer(backing[16..][0..256]);
    const body = out.items.ptr[0..out.capacity];
    var frame: []const u8 = &dictionary_wire;
    var options: Codec.FrameDecodeOptions = .{};
    var entries = [_]Codec.NativeDictionary{
        Codec.NativeDictionary.init(1, "ABCDEFGH"),
        Codec.NativeDictionary.init(2, "unused"),
    };
    var prefix: []const u8 = "ABCDE";
    var plain: []const u8 = "EFGH";
    switch (alias) {
        .frame => {
            prefix = "old";
            plain = raw_plain;
            @memcpy(body[0..prefix.len], prefix);
            @memcpy(body[prefix.len..][0..raw_wire.len], &raw_wire);
            frame = body[prefix.len..][0..raw_wire.len];
        },
        .dictionary => {
            @memcpy(body[0..10], "ABCDEFGHxx");
            options.dictionary = Codec.NativeDictionary.initRawContent(body[0..8]);
        },
        .catalog_content => {
            @memcpy(body[0..10], "ABCDEFGHxx");
            entries[1].content = body[0..8];
            frame = &catalog_wire;
            options.dictionary_set = Codec.NativeDictionarySet.init(&entries);
        },
        .catalog_descriptor => {
            @memcpy(body[0..prefix.len], prefix);
            const descriptor: *Codec.NativeDictionary = @ptrCast(@alignCast(&body[8]));
            descriptor.* = Codec.NativeDictionary.init(1, "ABCDEFGH");
            const ptr: [*]const Codec.NativeDictionary = @ptrCast(descriptor);
            frame = &catalog_wire;
            options.dictionary_set = Codec.NativeDictionarySet.init(ptr[0..1]);
        },
    }
    out.items.len = prefix.len;
    const suffix: ?[]u8 = if (alias != .catalog_descriptor) try std.testing.allocator.dupe(u8, body[prefix.len + plain.len ..]) else null;
    defer if (suffix) |bytes| std.testing.allocator.free(bytes);
    const original_ptr = out.items.ptr;
    const original_capacity = out.capacity;
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = if (publication == .oom) 0 else std.math.maxInt(usize) });
    switch (publication) {
        .budget => options.max_total_working_memory = 0,
        .size_mismatch => options.expected_output_len = plain.len - 1,
        else => {},
    }
    var decoder = Codec.NativeFrameDecoder.init(failing.allocator());
    defer decoder.deinit();
    const result = if (reusable) decoder.decodeAppendWithOptions(&out, frame, options) else Codec.decodeFrameAppendWithOptions(failing.allocator(), &out, frame, options);
    if (publication == .success) {
        try std.testing.expectEqual(plain.len, try result);
        try std.testing.expectEqual(prefix.len + plain.len, out.items.len);
        try std.testing.expectEqualSlices(u8, plain, out.items[prefix.len..]);
        // Every alias case must take the complete staging fallback, including
        // unselected catalog content and descriptor bytes in spare capacity.
        try std.testing.expect(failing.allocations != 0);
        if (suffix) |bytes| try std.testing.expectEqualSlices(u8, bytes, body[prefix.len + plain.len ..]);
        coverage.append_controls += 1;
    } else {
        const required: anyerror = switch (publication) {
            .oom => error.OutOfMemory,
            .budget => error.WorkingMemoryLimitExceeded,
            .size_mismatch => error.SizeMismatch,
            .success => unreachable,
        };
        try std.testing.expectError(required, result);
        try std.testing.expectEqual(prefix.len, out.items.len);
        if (publication == .oom) try std.testing.expect(failing.has_induced_failure);
        if (publication != .oom) try expectNoAllocation(&failing);
        coverage.publication_failures += 1;
    }
    try std.testing.expectEqualSlices(u8, prefix, out.items[0..prefix.len]);
    try std.testing.expect(out.items.ptr == original_ptr);
    try std.testing.expectEqual(original_capacity, out.capacity);
    try std.testing.expect(std.mem.allEqual(u8, backing[0..16], 0xd3));
    // Descriptor padding is outside the semantic oracle; guards beyond every
    // descriptor/frame borrow still catch any output overrun.
    try std.testing.expect(std.mem.allEqual(u8, body[128..], 0xd3));
    try std.testing.expect(std.mem.allEqual(u8, backing[272..], 0xd3));
}

fn appendControls(comptime Codec: type, coverage: *Coverage) !void {
    inline for (.{ false, true }) |reusable| {
        inline for (.{ AppendAlias.frame, AppendAlias.dictionary, AppendAlias.catalog_content, AppendAlias.catalog_descriptor }) |alias| {
            for ([_]Publication{ .success, .oom, .budget, .size_mismatch }) |publication| try appendAliasCase(Codec, reusable, alias, publication, coverage);
        }
    }
    var backing: [96]u8 = @splat(0xd3);
    var out = std.ArrayList(u8).initBuffer(backing[16..80]);
    out.appendSliceAssumeCapacity("old");
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
    try std.testing.expectEqual(@as(usize, 16), try Codec.decodeFrameAppendWithOptions(failing.allocator(), &out, &raw_wire, .{}));
    try std.testing.expectEqualSlices(u8, "oldabcdefghijklmnop", out.items);
    try std.testing.expect(std.mem.allEqual(u8, backing[0..16], 0xd3));
    try std.testing.expect(std.mem.allEqual(u8, backing[16 + out.items.len ..], 0xd3));
    try expectNoAllocation(&failing);
    coverage.append_controls += 1;
    coverage.allocation_free += 1;
    const bad_checksum = [_]u8{ 0x28, 0xb5, 0x2f, 0xfd, 0x24, 16, 0x81, 0, 0 } ++ raw_plain.* ++ [_]u8{ 0, 0, 0, 0 };
    var failed_backing: [96]u8 = @splat(0xd3);
    var failed_out = std.ArrayList(u8).initBuffer(failed_backing[16..80]);
    failed_out.appendSliceAssumeCapacity("old");
    try std.testing.expectError(error.ChecksumMismatch, Codec.decodeFrameAppendWithOptions(std.testing.allocator, &failed_out, &bad_checksum, .{}));
    // A codec error may have written spare bytes. Only the published prefix,
    // logical length and guards are promised, not immutable unused output.
    try std.testing.expectEqualSlices(u8, "old", failed_out.items);
    try std.testing.expect(std.mem.allEqual(u8, failed_backing[0..16], 0xd3));
    try std.testing.expect(std.mem.allEqual(u8, failed_backing[80..], 0xd3));
    coverage.publication_failures += 1;
}

fn preparedAppendControls(comptime Codec: type, coverage: *Coverage) !void {
    inline for (.{ false, true }) |reusable| {
        for ([_]Publication{ .success, .oom, .budget, .size_mismatch }) |publication| {
            var prepared = try Codec.PreparedDecodeDictionary.init(Codec.NativeDictionary.initRawContent("ABCDEFGH"));
            const original_ptr = prepared.state.content_ptr;
            const original_len = prepared.state.content_len;
            const original_reps = prepared.state.state.repeated_offsets;
            var out = std.ArrayList(u8).initBuffer(std.mem.asBytes(&prepared.state.id));
            var options: Codec.FrameDecodeOptions = .{ .dictionary = prepared.handle() };
            if (publication == .budget) options.max_total_working_memory = 0;
            if (publication == .size_mismatch) options.expected_output_len = 3;
            var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = if (publication == .oom) 0 else std.math.maxInt(usize) });
            var decoder = Codec.NativeFrameDecoder.init(failing.allocator());
            defer decoder.deinit();
            const result = if (reusable) decoder.decodeAppendWithOptions(&out, &dictionary_wire, options) else Codec.decodeFrameAppendWithOptions(failing.allocator(), &out, &dictionary_wire, options);
            if (publication == .success) {
                try std.testing.expectEqual(@as(usize, 4), try result);
                try std.testing.expectEqualSlices(u8, "EFGH", out.items);
                try std.testing.expect(failing.allocations != 0);
                coverage.append_controls += 1;
            } else {
                const required: anyerror = switch (publication) {
                    .oom => error.OutOfMemory,
                    .budget => error.WorkingMemoryLimitExceeded,
                    .size_mismatch => error.SizeMismatch,
                    .success => unreachable,
                };
                try std.testing.expectError(required, result);
                try std.testing.expectEqual(@as(usize, 0), out.items.len);
                try std.testing.expectEqual(@as(u32, 0), prepared.state.id);
                if (publication != .oom) try expectNoAllocation(&failing);
                coverage.publication_failures += 1;
            }
            try std.testing.expect(prepared.state.content_ptr == original_ptr);
            try std.testing.expectEqual(original_len, prepared.state.content_len);
            try std.testing.expectEqual(original_reps, prepared.state.state.repeated_offsets);
        }
    }
}

fn plainAppend(comptime Codec: type, comptime surface: Surface, comptime limit: Limit, decoder: *Codec.NativeFrameDecoder, allocator: std.mem.Allocator, out: *std.ArrayList(u8), frame: []const u8) !usize {
    return switch (surface) {
        .facade => switch (limit) {
            .ordinary => Codec.decodeFrameAppend(allocator, out, frame),
            .limited => Codec.decodeFrameAppendLimited(allocator, out, frame, 16),
            .exact => Codec.decodeFrameAppendExactSize(allocator, out, frame, 16),
        },
        .direct => switch (limit) {
            .ordinary => Codec.decodeRawOrRleFrameAppend(allocator, out, frame),
            .limited => Codec.decodeRawOrRleFrameAppendLimited(allocator, out, frame, 16),
            .exact => Codec.decodeRawOrRleFrameAppendExactSize(allocator, out, frame, 16),
        },
        .reusable => switch (limit) {
            .ordinary => decoder.decodeAppend(out, frame),
            .limited => decoder.decodeAppendLimited(out, frame, 16),
            .exact => decoder.decodeAppendExactSize(out, frame, 16),
        },
    };
}

fn dictionaryAppend(comptime Codec: type, comptime surface: Surface, comptime limit: Limit, decoder: *Codec.NativeFrameDecoder, allocator: std.mem.Allocator, out: *std.ArrayList(u8), frame: []const u8, dictionary: Codec.NativeDictionary) !usize {
    return switch (surface) {
        .facade => switch (limit) {
            .ordinary => Codec.decodeFrameAppendWithDictionary(allocator, out, frame, dictionary),
            .limited => Codec.decodeFrameAppendLimitedWithDictionary(allocator, out, frame, dictionary, 4),
            .exact => Codec.decodeFrameAppendExactSizeWithDictionary(allocator, out, frame, dictionary, 4),
        },
        .direct => switch (limit) {
            .ordinary => Codec.decodeRawOrRleFrameAppendWithDictionary(allocator, out, frame, dictionary),
            .limited => Codec.decodeRawOrRleFrameAppendLimitedWithDictionary(allocator, out, frame, 4, dictionary),
            .exact => Codec.decodeRawOrRleFrameAppendExactSizeWithDictionary(allocator, out, frame, dictionary, 4),
        },
        .reusable => switch (limit) {
            .ordinary => decoder.decodeAppendWithDictionary(out, frame, dictionary),
            .limited => decoder.decodeAppendLimitedWithDictionary(out, frame, 4, dictionary),
            .exact => decoder.decodeAppendExactSizeWithDictionary(out, frame, dictionary, 4),
        },
    };
}

fn catalogAppend(comptime Codec: type, comptime surface: Surface, comptime limit: Limit, decoder: *Codec.NativeFrameDecoder, allocator: std.mem.Allocator, out: *std.ArrayList(u8), frame: []const u8, catalog: Codec.NativeDictionarySet) !usize {
    return switch (surface) {
        .facade => switch (limit) {
            .ordinary => Codec.decodeFrameAppendWithDictionarySet(allocator, out, frame, catalog),
            .limited => Codec.decodeFrameAppendLimitedWithDictionarySet(allocator, out, frame, catalog, 4),
            .exact => Codec.decodeFrameAppendExactSizeWithDictionarySet(allocator, out, frame, catalog, 4),
        },
        .direct => switch (limit) {
            .ordinary => Codec.decodeRawOrRleFrameAppendWithDictionarySet(allocator, out, frame, catalog),
            .limited => Codec.decodeRawOrRleFrameAppendLimitedWithDictionarySet(allocator, out, frame, 4, catalog),
            .exact => Codec.decodeRawOrRleFrameAppendExactSizeWithDictionarySet(allocator, out, frame, catalog, 4),
        },
        .reusable => switch (limit) {
            .ordinary => decoder.decodeAppendWithDictionarySet(out, frame, catalog),
            .limited => decoder.decodeAppendLimitedWithDictionarySet(out, frame, 4, catalog),
            .exact => decoder.decodeAppendExactSizeWithDictionarySet(out, frame, catalog, 4),
        },
    };
}

fn defaultAppendControls(comptime Codec: type, coverage: *Coverage) !void {
    inline for (.{ Surface.facade, Surface.direct, Surface.reusable }) |surface| {
        inline for (.{ Limit.ordinary, Limit.limited, Limit.exact }) |limit| {
            inline for (.{ AppendAlias.frame, AppendAlias.dictionary, AppendAlias.catalog_content }) |alias| {
                for ([_]bool{ false, true }) |oom| {
                    var backing: [128]u8 = @splat(0xd3);
                    var out = std.ArrayList(u8).initBuffer(backing[16..112]);
                    const body = out.items.ptr[0..out.capacity];
                    const prefix: []const u8 = if (alias == .frame) "old" else "ABCDE";
                    const plain: []const u8 = if (alias == .frame) raw_plain else "EFGH";
                    @memcpy(body[0..prefix.len], prefix);
                    if (alias == .frame) @memcpy(body[prefix.len..][0..raw_wire.len], &raw_wire) else @memcpy(body[0..10], "ABCDEFGHxx");
                    out.items.len = prefix.len;
                    const before = backing;
                    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = if (oom) 0 else std.math.maxInt(usize) });
                    var decoder = Codec.NativeFrameDecoder.init(failing.allocator());
                    defer decoder.deinit();
                    const entries = [_]Codec.NativeDictionary{
                        Codec.NativeDictionary.init(1, "ABCDEFGH"),
                        Codec.NativeDictionary.init(2, body[0..8]),
                    };
                    const result = switch (alias) {
                        .frame => plainAppend(Codec, surface, limit, &decoder, failing.allocator(), &out, body[prefix.len..][0..raw_wire.len]),
                        .dictionary => dictionaryAppend(Codec, surface, limit, &decoder, failing.allocator(), &out, &dictionary_wire, Codec.NativeDictionary.initRawContent(body[0..8])),
                        .catalog_content => catalogAppend(Codec, surface, limit, &decoder, failing.allocator(), &out, &catalog_wire, Codec.NativeDictionarySet.init(&entries)),
                        .catalog_descriptor => unreachable,
                    };
                    if (oom) {
                        try std.testing.expectError(error.OutOfMemory, result);
                        try std.testing.expectEqual(prefix.len, out.items.len);
                        try std.testing.expect(failing.has_induced_failure);
                        coverage.publication_failures += 1;
                    } else {
                        try std.testing.expectEqual(plain.len, try result);
                        try std.testing.expectEqual(prefix.len + plain.len, out.items.len);
                        try std.testing.expectEqualSlices(u8, plain, out.items[prefix.len..]);
                        try std.testing.expect(failing.allocations != 0);
                        try std.testing.expectEqualSlices(u8, before[16 + prefix.len + plain.len ..], backing[16 + prefix.len + plain.len ..]);
                        coverage.append_controls += 1;
                    }
                    try std.testing.expectEqualSlices(u8, prefix, out.items[0..prefix.len]);
                    try std.testing.expect(std.mem.allEqual(u8, backing[0..16], 0xd3));
                    try std.testing.expect(std.mem.allEqual(u8, backing[80..], 0xd3));
                }
            }
            // Force allocation growth (not an in-place remap) while the input
            // frame lives in the published old prefix. Test both staging OOM
            // and the subsequent growth OOM without reading freed old storage.
            for ([_]?usize{ null, 0, 1 }) |failure| {
                var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .resize_fail_index = 0 });
                const allocator = failing.allocator();
                var out: std.ArrayList(u8) = .empty;
                defer out.deinit(allocator);
                try out.ensureTotalCapacityPrecise(allocator, 3 + raw_wire.len);
                out.appendSliceAssumeCapacity("old");
                out.appendSliceAssumeCapacity(&raw_wire);
                const before = try std.testing.allocator.dupe(u8, out.items);
                defer std.testing.allocator.free(before);
                const original_ptr = out.items.ptr;
                const original_capacity = out.capacity;
                if (failure) |index| failing.fail_index = failing.alloc_index + index;
                var decoder = Codec.NativeFrameDecoder.init(allocator);
                defer decoder.deinit();
                const result = plainAppend(Codec, surface, limit, &decoder, allocator, &out, out.items[3..]);
                if (failure != null) {
                    try std.testing.expectError(error.OutOfMemory, result);
                    try std.testing.expectEqual(before.len, out.items.len);
                    try std.testing.expect(out.items.ptr == original_ptr);
                    try std.testing.expectEqual(original_capacity, out.capacity);
                    try std.testing.expect(failing.has_induced_failure);
                    coverage.publication_failures += 1;
                } else {
                    try std.testing.expectEqual(@as(usize, 16), try result);
                    try std.testing.expectEqual(before.len + 16, out.items.len);
                    try std.testing.expect(out.items.ptr != original_ptr);
                    try std.testing.expectEqualSlices(u8, raw_plain, out.items[before.len..]);
                    coverage.append_controls += 1;
                }
                try std.testing.expectEqualSlices(u8, before, out.items[0..before.len]);
            }
            // Existing disjoint spare capacity needs neither temporary decode
            // storage nor destination growth, for all three public input forms.
            inline for (.{ AppendAlias.frame, AppendAlias.dictionary, AppendAlias.catalog_content }) |input| {
                var backing: [96]u8 = @splat(0xd3);
                var out = std.ArrayList(u8).initBuffer(backing[16..80]);
                out.appendSliceAssumeCapacity("old");
                var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
                var decoder = Codec.NativeFrameDecoder.init(failing.allocator());
                defer decoder.deinit();
                const entries = [_]Codec.NativeDictionary{Codec.NativeDictionary.init(1, "ABCDEFGH")};
                const plain: []const u8 = if (input == .frame) raw_plain else "EFGH";
                const result = switch (input) {
                    .frame => plainAppend(Codec, surface, limit, &decoder, failing.allocator(), &out, &raw_wire),
                    .dictionary => dictionaryAppend(Codec, surface, limit, &decoder, failing.allocator(), &out, &dictionary_wire, Codec.NativeDictionary.initRawContent("ABCDEFGH")),
                    .catalog_content => catalogAppend(Codec, surface, limit, &decoder, failing.allocator(), &out, &catalog_wire, Codec.NativeDictionarySet.init(&entries)),
                    .catalog_descriptor => unreachable,
                };
                try std.testing.expectEqual(plain.len, try result);
                try std.testing.expectEqualSlices(u8, "old", out.items[0..3]);
                try std.testing.expectEqualSlices(u8, plain, out.items[3..]);
                try std.testing.expect(std.mem.allEqual(u8, backing[0..16], 0xd3));
                try std.testing.expect(std.mem.allEqual(u8, backing[16 + out.items.len ..], 0xd3));
                try expectNoAllocation(&failing);
                coverage.append_controls += 1;
                coverage.allocation_free += 1;
            }
        }
    }
}

fn stagedFailures(comptime Codec: type, coverage: *Coverage) !void {
    inline for (.{ false, true }) |reusable| {
        for ([_]bool{ false, true }) |budget| {
            var backing: [64]u8 = @splat(0xd3);
            @memcpy(backing[16..][0..10], "ABCDEFGHxx");
            const before = backing;
            var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
            const options: Codec.FrameDecodeOptions = .{
                .dictionary = Codec.NativeDictionary.initRawContent(backing[16..24]),
                .max_total_working_memory = if (budget) 0 else null,
            };
            var decoder = Codec.NativeFrameDecoder.init(failing.allocator());
            defer decoder.deinit();
            const result = if (reusable)
                decoder.decodeIntoSliceWithOptions(&dictionary_wire, backing[21..25], options)
            else
                Codec.decodeFrameIntoWithOptions(failing.allocator(), &dictionary_wire, backing[21..25], options);
            try std.testing.expectError(if (budget) error.WorkingMemoryLimitExceeded else error.OutOfMemory, result);
            try std.testing.expectEqualSlices(u8, &before, &backing);
            if (!budget) try std.testing.expect(failing.has_induced_failure);
            if (budget) try expectNoAllocation(&failing);
            coverage.publication_failures += 1;
        }
    }
}

pub fn check(comptime Codec: type) !void {
    var coverage: Coverage = .{};
    try frameAdmission(Codec, &coverage);
    try dictionaryAdmission(Codec, &coverage);
    try catalogAdmission(Codec, &coverage);
    try plainControl(Codec, &raw_wire, raw_plain, &coverage);
    try plainControl(Codec, &tiny_wire, "Q", &coverage);
    try plainControl(Codec, &empty_wire, "", &coverage);
    try dictionaryControls(Codec, &coverage);
    try stagingControls(Codec, &coverage);
    try standardDictionaryControls(Codec, &coverage);
    try appendControls(Codec, &coverage);
    try preparedAppendControls(Codec, &coverage);
    try defaultAppendControls(Codec, &coverage);
    try stagedFailures(Codec, &coverage);
    try std.testing.expect(coverage.refusals != 0 and coverage.allocation_free != 0);
    std.debug.print("direct_borrows refusals={d} direct_controls={d} staged_controls={d} append_controls={d} publication_failures={d} allocation_free={d}\n", .{
        coverage.refusals, coverage.direct_controls, coverage.staged_controls, coverage.append_controls, coverage.publication_failures, coverage.allocation_free,
    });
}
