const std = @import("std");
const core = @import("../../../core.zig");
const deflate = @import("../../../deflate.zig");
const deflate64 = @import("../../../deflate64.zig");
const resource_budget = @import("../encoder/resource_budget.zig");

const t = std.testing;
const allocator = t.allocator;
const Stored = deflate.RawDeflateIncrementalStoredEncoder;
const Fixed = deflate.RawDeflateIncrementalFixedEncoder;
const Best = deflate.RawDeflateIncrementalBestEncoder;
const Deflate64 = deflate64.IncrementalEncoder;
const Deflate64Stored = deflate64.IncrementalStoredEncoder;
const encoders = .{ Stored, Fixed, Best, Deflate64, Deflate64Stored };
const Wire = std.ArrayList(u8);

const Prefix = struct {
    word: u80,
    bit_count: u7,

    fn fixed(literal_count: usize) Prefix {
        // Non-final fixed header (010), zero to seven copies of literal 144
        // (canonical 110010000), then the seven zero bits for end-of-block.
        var word: u80 = 0b010;
        for (0..literal_count) |i| word |= @as(u80, 0x13) << @intCast(3 + 9 * i);
        return .{ .word = word, .bit_count = @intCast(10 + 9 * literal_count) };
    }

    fn append(self: Prefix, encoder: anytype, from: u7, to: u7) !void {
        var offset = from;
        while (offset < to) {
            const width: u5 = @intCast(@min(16, to - offset));
            const mask: u16 = @truncate((@as(u32, 1) << width) - 1);
            const low_bits: u16 = @truncate(self.word >> offset);
            try encoder.primeBits(width, low_bits | ~mask);
            offset += width;
        }
    }
};

fn expectQueued(encoder: anytype, bit_count: usize) !void {
    const snapshot = encoder.snapshot();
    try t.expectEqual(0, snapshot.input_read);
    try t.expectEqual(0, snapshot.output_written);
    try t.expectEqual(bit_count / 8, snapshot.pending_output);
    try t.expectEqual(@as(u3, @truncate(bit_count)), snapshot.pending_bits);
}

fn finish(encoder: anytype, plain: []const u8, wire: *Wire) !void {
    var one: [1]u8 = undefined;
    var offset: usize = 0;
    while (offset < plain.len) {
        const result = try encoder.step(plain[offset..], &one);
        const progress = result.progress;
        try t.expect(progress.input_read != 0 or progress.output_written != 0);
        try wire.appendSlice(allocator, one[0..progress.output_written]);
        offset += progress.input_read;
    }
    encoder.finish();
    for (0..256) |_| {
        const result = try encoder.step("", &one);
        try t.expectEqual(0, result.progress.input_read);
        try wire.appendSlice(allocator, one[0..result.progress.output_written]);
        if (result.status == .done) {
            const snapshot = encoder.snapshot();
            try t.expectEqual(core.stream_count.fromLocal(plain.len), snapshot.input_read);
            try t.expectEqual(core.stream_count.fromLocal(wire.items.len), snapshot.output_written);
            try t.expectEqual(0, snapshot.pending_output);
            try t.expectEqual(0, snapshot.pending_bits);
            return;
        }
        try t.expectEqual(.need_output, result.status);
        try t.expectEqual(1, result.progress.output_written);
    }
    return error.TestUnexpectedResult;
}

fn expectDecoded(comptime E: type, wire: []const u8, literals: usize, plain: []const u8) !void {
    const decoded = if (E == Deflate64 or E == Deflate64Stored)
        try deflate64.decodeAlloc(allocator, wire)
    else
        try deflate.decodeRawAutoAlloc(allocator, wire);
    defer allocator.free(decoded);
    try t.expectEqual(literals + plain.len, decoded.len);
    try t.expectEqualSlices(u8, ("\x90" ** 7)[0..literals], decoded[0..literals]);
    try t.expectEqualSlices(u8, plain, decoded[literals..]);
}

fn drainPrefix(encoder: anytype, prefix: Prefix, wire: *Wire) !void {
    const paused = try encoder.step("", &.{});
    try t.expectEqual(.need_output, paused.status);
    try t.expectEqualDeep(core.Progress{}, paused.progress);
    try expectQueued(encoder, prefix.bit_count);

    var expected: [10]u8 = undefined;
    std.mem.writeInt(u80, &expected, prefix.word, .little);
    var one: [1]u8 = undefined;
    const whole_bytes = prefix.bit_count / 8;
    for (expected[0..whole_bytes], 0..) |byte, i| {
        const result = try encoder.step("", &one);
        try t.expectEqual(0, result.progress.input_read);
        try t.expectEqual(1, result.progress.output_written);
        try t.expectEqual(byte, one[0]);
        try wire.append(allocator, one[0]);
        const snapshot = encoder.snapshot();
        try t.expectEqual(whole_bytes - i - 1, snapshot.pending_output);
        try t.expectEqual(core.stream_count.fromLocal(i + 1), snapshot.output_written);
        try t.expectEqual(@as(u3, @truncate(prefix.bit_count)), snapshot.pending_bits);
    }
    const drained = try encoder.step("", &one);
    try t.expectEqual(.need_input, drained.status);
    try t.expectEqualDeep(core.Progress{}, drained.progress);
}

fn alignmentCases(comptime E: type, options: E.Options, final: enum { stored, fixed, any }) !void {
    var encoder = E.initWithOptions(allocator, options);
    defer encoder.deinit();
    var wire: Wire = .empty;
    defer wire.deinit(allocator);
    for (0..8) |literal_count| {
        encoder.reset();
        wire.clearRetainingCapacity();
        const idle = try encoder.step("", &.{});
        try t.expectEqual(.need_input, idle.status);
        try t.expectEqualDeep(core.Progress{}, idle.progress);

        const prefix = Prefix.fixed(literal_count);
        try prefix.append(&encoder, 0, 1);
        try encoder.primeBits(0, 0xffff);
        try expectQueued(&encoder, 1);

        var one: [1]u8 = undefined;
        const tail_only = try encoder.step("", &one);
        try t.expectEqual(.need_input, tail_only.status);
        try t.expectEqualDeep(core.Progress{}, tail_only.progress);
        try prefix.append(&encoder, 1, 9);
        const blocked = try encoder.step("abc", &.{});
        try t.expectEqual(.need_output, blocked.status);
        try t.expectEqualDeep(core.Progress{}, blocked.progress);
        try prefix.append(&encoder, 9, prefix.bit_count);
        try expectQueued(&encoder, prefix.bit_count);
        try t.expectError(error.InvalidBlockPlan, encoder.primeBits(17, 0xffff));
        try t.expectError(error.InvalidBlockPlan, encoder.primeBits(31, 0xffff));
        try drainPrefix(&encoder, prefix, &wire);
        try finish(&encoder, "abc", &wire);
        try expectDecoded(E, wire.items, literal_count, "abc");

        const bits: usize = prefix.bit_count;
        switch (final) {
            .stored => {
                // A final stored header (001), padding, LEN, NLEN and payload.
                var expected: [17]u8 = undefined;
                std.mem.writeInt(u80, expected[0..10], prefix.word | (@as(u80, 1) << prefix.bit_count), .little);
                const aligned = (bits + 3 + 7) / 8;
                const body = "\x03\x00\xfc\xffabc";
                @memcpy(expected[aligned..][0..body.len], body);
                try t.expectEqualSlices(u8, expected[0 .. aligned + body.len], wire.items);
            },
            .fixed => {
                // Independently encoded 34-bit final fixed block for "abc".
                var expected: [14]u8 = undefined;
                const word = @as(u112, prefix.word) | (@as(u112, 0x064a4c4b) << prefix.bit_count);
                std.mem.writeInt(u112, &expected, word, .little);
                try t.expectEqualSlices(u8, expected[0 .. (bits + 34 + 7) / 8], wire.items);
            },
            .any => {},
        }
    }
}

test "Deflate output bit priming splices fixed blocks at every alignment and drains whole bytes" {
    try alignmentCases(Stored, .{ .block_len = 32 }, .stored);
    try alignmentCases(Fixed, .{ .block_len = 32 }, .fixed);
    try alignmentCases(Best, .{ .block_len = 32 }, .fixed);
    try alignmentCases(Deflate64Stored, .{ .block_len = 32 }, .stored);
    try alignmentCases(Deflate64, .{ .block_len = 32, .compression = .stored }, .stored);
    try alignmentCases(Deflate64, .{ .block_len = 32, .compression = .fixed }, .fixed);
    try alignmentCases(Deflate64, .{ .block_len = 32 }, .fixed);
    try alignmentCases(Deflate64, .{ .block_len = 32, .compression = .dynamic }, .any);
}

fn expectRejected(encoder: anytype) !void {
    const before = encoder.snapshot();
    try t.expectError(error.InvalidStreamState, encoder.primeBits(0, 0xffff));
    try t.expectError(error.InvalidStreamState, encoder.primeBits(1, 1));
    try t.expectEqualDeep(before, encoder.snapshot());
}

fn invalidStates(comptime E: type) !void {
    var encoder = E.initWithOptions(allocator, .{ .block_len = 32 });
    defer encoder.deinit();

    const accepted = try encoder.step("a", &.{});
    try t.expectEqual(1, accepted.progress.input_read);
    try t.expectEqual(0, accepted.progress.output_written);
    try expectRejected(&encoder);

    encoder.reset();
    try encoder.primeBits(16, 2);
    var one: [1]u8 = undefined;
    const delivered = try encoder.step("", &one);
    try t.expectEqual(0, delivered.progress.input_read);
    try t.expectEqual(1, delivered.progress.output_written);
    try t.expectEqual(1, encoder.snapshot().pending_output);
    try expectRejected(&encoder);

    inline for (.{ "blockFlush", "partialFlush", "flush", "fullFlush", "finish" }) |request| {
        encoder.reset();
        @field(E, request)(&encoder);
        try expectRejected(&encoder);
    }

    encoder.reset();
    encoder.blockFlush();
    const empty_block = try encoder.step("", &one);
    try t.expectEqual(.need_input, empty_block.status);
    try t.expectEqualDeep(core.Progress{}, empty_block.progress);
    try expectRejected(&encoder);
}

test "Deflate output bit priming rejects plaintext output and flush or finish requests" {
    inline for (encoders) |E| try invalidStates(E);
}

fn lifecycle(comptime E: type) !void {
    var encoder = E.initWithOptions(allocator, .{ .block_len = 32 });
    defer encoder.deinit();
    var wire: Wire = .empty;
    defer wire.deinit(allocator);

    const two = Prefix.fixed(2);
    try two.append(&encoder, 0, 15);
    if (@hasDecl(E, "clone")) {
        var cloned = try encoder.clone(allocator);
        defer cloned.deinit();
        encoder.reset();
        try expectQueued(&cloned, 15);
        try two.append(&cloned, 15, two.bit_count);
        try finish(&cloned, "", &wire);
        try expectDecoded(E, wire.items, 2, "");
    } else encoder.reset();

    wire.clearRetainingCapacity();
    try expectQueued(&encoder, 0);
    try finish(&encoder, "abc", &wire);
    try expectDecoded(E, wire.items, 0, "abc");
    try expectRejected(&encoder);

    if (@hasDecl(E, "resetKeepHistory")) encoder.resetKeepHistory() else encoder.reset();
    wire.clearRetainingCapacity();
    try expectQueued(&encoder, 0);
    try two.append(&encoder, 0, two.bit_count);
    try finish(&encoder, "", &wire);
    try expectDecoded(E, wire.items, 2, "");
}

test "Deflate output bit priming survives clone and resets discard the previous prefix" {
    inline for (encoders) |E| try lifecycle(E);
}

fn allocatorRetry(comptime E: type) !void {
    var heap = t.FailingAllocator.init(allocator, .{ .fail_index = 0 });
    var encoder = E.initWithOptions(heap.allocator(), .{ .block_len = 32 });
    defer encoder.deinit();
    var wire: Wire = .empty;
    defer wire.deinit(allocator);

    const prefix = Prefix.fixed(1);
    try encoder.primeBits(0, 0xffff);
    // These first five bits contain nonzero data but need no queued byte.
    try prefix.append(&encoder, 0, 5);
    try t.expectError(error.OutOfMemory, prefix.append(&encoder, 5, prefix.bit_count));
    try t.expect(heap.has_induced_failure);
    try expectQueued(&encoder, 5);
    heap.fail_index = std.math.maxInt(usize);
    try prefix.append(&encoder, 5, prefix.bit_count);
    try finish(&encoder, "abc", &wire);
    try expectDecoded(E, wire.items, 1, "abc");
}

test "Deflate output bit priming preserves partial bits across allocator failure" {
    inline for (encoders) |E| try allocatorRetry(E);
}

test "Deflate output bit priming honors the cumulative Deflate64 queued output limit" {
    var encoder = Deflate64.initWithOptions(allocator, .{ .block_len = 32, .max_pending_output_len = 0 });
    defer encoder.deinit();
    var wire: Wire = .empty;
    defer wire.deinit(allocator);

    const prefix = Prefix.fixed(2);
    try prefix.append(&encoder, 0, 7);
    try t.expectError(error.OutputLimitExceeded, prefix.append(&encoder, 7, 15));
    try expectQueued(&encoder, 7);
    encoder.options.max_pending_output_len = 1;
    try prefix.append(&encoder, 7, 15);
    try t.expectError(error.OutputLimitExceeded, prefix.append(&encoder, 15, prefix.bit_count));
    try expectQueued(&encoder, 15);
    encoder.options.max_pending_output_len = 3;
    try prefix.append(&encoder, 15, prefix.bit_count);
    try drainPrefix(&encoder, prefix, &wire);
    encoder.options.max_pending_output_len = 32;
    try finish(&encoder, "abc", &wire);
    try expectDecoded(Deflate64, wire.items, 2, "abc");
}

fn workingMemoryRetry(comptime E: type) !void {
    var profile: deflate.EncodeMemoryProfile = .{};
    const limit = resource_budget.control_bytes;
    {
        var encoder = E.initWithOptions(allocator, .{
            .block_len = 32,
            .compression = .{ .max_total_working_memory = limit, .memory_profile = &profile },
        });
        defer encoder.deinit();
        var wire: Wire = .empty;
        defer wire.deinit(allocator);

        const prefix = Prefix.fixed(1);
        try prefix.append(&encoder, 0, 5);
        try t.expectError(error.WorkingMemoryLimitExceeded, prefix.append(&encoder, 5, prefix.bit_count));
        try expectQueued(&encoder, 5);
        try t.expect(profile.peak_requested_bytes <= limit);
        encoder.options.compression.max_total_working_memory = null;
        try prefix.append(&encoder, 5, prefix.bit_count);
        try t.expect(profile.live_requested_bytes > limit);
        try finish(&encoder, "abc", &wire);
        try expectDecoded(E, wire.items, 1, "abc");
    }
    try t.expectEqual(0, profile.live_requested_bytes);
}

test "Deflate output bit priming honors Fixed and Best working memory quota and retries" {
    try workingMemoryRetry(Fixed);
    try workingMemoryRetry(Best);
}
