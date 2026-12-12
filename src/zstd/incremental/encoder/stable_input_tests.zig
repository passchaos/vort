const std = @import("std");
const core = @import("../../../core.zig");
const t = std.testing;
const a = t.allocator;

pub fn contracts(comptime Z: type) !void {
    try wireAndHistory(Z);
    try prefixFrame(Z);
    try bindingLifecycle(Z);
    try retryAfterCommittedProgress(Z);
}

fn wireAndHistory(comptime Z: type) !void {
    const block_len = 768;
    const history_len = 1024;
    var plain: [4 * block_len]u8 = undefined;
    var rng = std.Random.DefaultPrng.init(0x313d_54b2_64c5_7759);
    rng.random().bytes(plain[0..block_len]);
    @memcpy(plain[block_len..][0..block_len], plain[0..block_len]);
    rng.random().bytes(plain[2 * block_len .. 3 * block_len]);
    @memcpy(plain[3 * block_len ..], plain[2 * block_len .. 3 * block_len]);

    const options: Z.NativeFrameOptions = .{
        .include_content_size = false,
        .content_checksum = true,
        .selection = .literal_only,
        .block_size_max = block_len,
        .window_log = 11,
        .max_match_history_len = history_len,
    };
    const Encoder = Z.NativeIncrementalFrameEncoder;
    var owned = try Encoder.init(a, options);
    defer owned.deinit();
    var borrowed = try Encoder.init(a, options);
    defer borrowed.deinit();

    var storage: [plain.len + 19]u8 = undefined;
    @memcpy(storage[0..block_len], plain[0..block_len]);
    try borrowed.bindStableInput(&storage);
    var pair: StepPair(Encoder) = .{ .owned = &owned, .borrowed = &borrowed, .storage = &storage };
    defer pair.frame.deinit(a);

    const partial = try pair.step(19, 32, .@"continue");
    try t.expectEqual(.need_input, partial.status);
    try t.expectEqual(@as(usize, 19), borrowed.snapshot().buffered_input);

    // Offering one more byte lets the full block emit. Output backpressure
    // leaves that extra byte unaccepted so it can be withdrawn and replaced.
    storage[block_len] = ~plain[block_len];
    const full = try pair.step(block_len + 1, 3, .@"continue");
    try t.expectEqual(.need_output, full.status);
    try t.expectEqual(@as(usize, block_len - 19), full.progress.input_read);
    try pair.takeOutput();
    try t.expectEqual(.need_input, (try pair.step(block_len, 7, .@"continue")).status);
    try t.expectEqual(@as(usize, 0), borrowed.snapshot().buffered_input);

    @memcpy(storage[block_len..plain.len], plain[block_len..]);
    try pair.drain(2 * block_len, .flush, .need_input);
    const window = borrowed.history.view();
    try t.expectEqual(@as(core.StreamCount, 2 * block_len - history_len), window.absolute_start);
    try t.expectEqualSlices(u8, plain[2 * block_len - history_len .. 2 * block_len], window.bytes);
    try t.expect(window.bytes.ptr == storage[2 * block_len - history_len ..].ptr);
    try t.expect(owned.block.capacity != 0);
    try t.expect(owned.history.bytes.capacity != 0);

    try pair.drain(plain.len, .end, .done);
    try t.expectEqual(@as(core.StreamCount, plain.len), borrowed.snapshot().frame_input);
    var blocks = try Z.iterateNativeFrameBlocks(pair.frame.items);
    try t.expect(blocks.header.has_checksum);
    _ = (try blocks.next()) orelse return error.MissingBlock;
    const history_match = (try blocks.next()) orelse return error.MissingBlock;
    try t.expectEqual(Z.NativeBlockType.compressed, history_match.block_type);
    const modes = try Z.inspectNativeFrameBlockSequenceModes(pair.frame.items, history_match);
    try t.expect(modes.sequence_count != 0);
    try expectDecoded(Z, pair.frame.items, &plain);
}

fn prefixFrame(comptime Z: type) !void {
    const prefix = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
    const plain = "prefix match: " ++ prefix ++ " and a suffix";
    const options: Z.NativeFrameOptions = .{ .include_content_size = false, .selection = .literal_only };
    const Encoder = Z.NativeIncrementalFrameEncoder;
    var owned = try Encoder.initWithPrefix(a, options, prefix);
    defer owned.deinit();
    var borrowed = try Encoder.initWithPrefix(a, options, prefix);
    defer borrowed.deinit();
    try borrowed.bindStableInput(plain);
    var pair: StepPair(Encoder) = .{ .owned = &owned, .borrowed = &borrowed, .storage = plain };
    defer pair.frame.deinit(a);

    try t.expectEqual(.need_output, (try pair.step(plain.len, 0, .end)).status);
    try t.expectEqual(.active, borrowed.prefixSnapshot().phase);
    try pair.takeOutput();
    try pair.drain(plain.len, .end, .done);
    try t.expectEqual(.none, borrowed.prefixSnapshot().phase);

    try t.expectError(error.InvalidMatch, Z.decodeFrameAlloc(a, pair.frame.items));
    const decoded = try Z.decodeFrameAllocWithPrefix(a, pair.frame.items, .{}, prefix);
    defer a.free(decoded);
    try t.expectEqualSlices(u8, plain, decoded);
}

fn bindingLifecycle(comptime Z: type) !void {
    const first_storage = "a different next frame";
    const plain = "pledged input";
    const options: Z.NativeFrameOptions = .{ .selection = .raw_or_rle };
    var storage: [64]u8 = @splat(0xa5);
    @memcpy(storage[0..plain.len], plain);
    var encoder = try Z.NativeIncrementalFrameEncoder.initExactSize(a, options, plain.len);
    defer encoder.deinit();

    try t.expectError(error.InvalidStreamState, encoder.stepStableInput(0, &.{}, .@"continue"));
    try encoder.bindStableInput(first_storage);
    try t.expectError(error.InvalidStreamState, encoder.step("", &.{}));
    try t.expectError(error.InvalidStreamState, encoder.stepWithDirective("", &.{}, .end));
    try encoder.clearStableInput();
    try t.expectError(error.InvalidStreamState, encoder.stepStableInput(0, &.{}, .@"continue"));
    try encoder.bindStableInput(&storage);

    var frame: [128]u8 = undefined;
    const fresh = encoder.snapshot();
    try expectFailure(error.InvalidBlockPlan, encoder.stepStableInputDetailed(storage.len + 1, &frame, .@"continue"));
    try expectFailure(error.InvalidBlockPlan, encoder.stepStableInputDetailed(0, storage[storage.len - 1 ..], .@"continue"));
    try t.expectEqual(@as(u8, 0xa5), storage[storage.len - 1]);
    try expectFailure(error.SizeMismatch, encoder.stepStableInputDetailed(plain.len + 1, &frame, .@"continue"));
    try expectFailure(error.SizeMismatch, encoder.stepStableInputDetailed(plain.len - 1, &frame, .end));
    try t.expectEqualDeep(fresh, encoder.snapshot());

    const partial = try encoder.stepStableInput(3, &frame, .@"continue");
    try t.expectEqual(.need_input, partial.status);
    try t.expectEqual(@as(usize, 3), partial.progress.input_read);
    try t.expectEqual(@as(usize, 3), encoder.snapshot().buffered_input);
    const active = encoder.snapshot();
    try expectFailure(error.InvalidBlockPlan, encoder.stepStableInputDetailed(2, &.{}, .@"continue"));
    try expectFailure(error.InvalidBlockPlan, encoder.stepStableInputDetailed(3, storage[0..1], .@"continue"));
    try t.expectEqualSlices(u8, plain, storage[0..plain.len]);
    try t.expectError(error.InvalidStreamState, encoder.clearStableInput());
    try t.expectError(error.InvalidStreamState, encoder.bindStableInput(first_storage));
    try t.expectEqualDeep(active, encoder.snapshot());

    const ending = try encoder.stepStableInput(plain.len, &.{}, .end);
    try t.expectEqual(.need_output, ending.status);
    try t.expectEqual(@as(usize, plain.len - 3), ending.progress.input_read);
    const pending = try encoder.takeOutput(0);
    try t.expect(pending.len != 0);
    @memcpy(frame[partial.progress.output_written..][0..pending.len], pending);
    const frame_len = partial.progress.output_written + pending.len;
    try t.expectError(error.InvalidStreamState, encoder.clearStableInput());
    try t.expectEqual(.done, (try encoder.stepStableInput(plain.len, &.{}, .end)).status);
    try t.expect(encoder.history.borrowed == null);
    try t.expectEqual(.done, (try encoder.step("", &.{})).status);
    try expectDecoded(Z, frame[0..frame_len], plain);

    try encoder.nextFrameExactSize(options, first_storage.len);
    try t.expectError(error.InvalidStreamState, encoder.stepStableInput(0, &.{}, .@"continue"));
    try encoder.bindStableInput(first_storage);
    const second = try encoder.stepStableInput(first_storage.len, &frame, .end);
    try t.expectEqual(.done, second.status);
    try t.expectEqual(first_storage.len, second.progress.input_read);
    try t.expectEqual(@as(core.StreamCount, 2), encoder.snapshot().frame_count);
    try expectDecoded(Z, frame[0..second.progress.output_written], first_storage);
}

fn retryAfterCommittedProgress(comptime Z: type) !void {
    var plain: [1024]u8 = undefined;
    for (&plain, 0..) |*byte, i| byte.* = @truncate(i);
    var backing = t.FailingAllocator.init(a, .{});
    var encoder = try Z.NativeIncrementalFrameEncoder.initExactSize(backing.allocator(), .{ .selection = .raw_or_rle }, plain.len);
    defer encoder.deinit();
    try encoder.bindStableInput(&plain);

    try t.expectEqual(.need_output, (try encoder.stepStableInput(0, &.{}, .@"continue")).status);
    const header_len = encoder.pendingOutputLen();
    try t.expect(header_len != 0);
    backing.fail_index = backing.alloc_index;
    backing.resize_fail_index = backing.resize_index;
    var wire: [plain.len + 64]u8 = undefined;
    switch (encoder.stepStableInputDetailed(plain.len, &wire, .end)) {
        .failure => |failure| {
            try t.expectEqual(error.OutOfMemory, failure.err);
            try t.expectEqual(core.Progress{ .input_read = plain.len, .output_written = header_len }, failure.progress);
        },
        .result => return error.TestUnexpectedResult,
    }
    try t.expectEqual(plain.len, encoder.snapshot().buffered_input);
    try t.expectEqual(@as(usize, 0), encoder.pendingOutputLen());

    backing.fail_index = std.math.maxInt(usize);
    backing.resize_fail_index = std.math.maxInt(usize);
    const retry = try encoder.stepStableInput(plain.len, wire[header_len..], .end);
    try t.expectEqual(.done, retry.status);
    try t.expectEqual(@as(usize, 0), retry.progress.input_read);
    try expectDecoded(Z, wire[0 .. header_len + retry.progress.output_written], &plain);
}

fn StepPair(comptime Encoder: type) type {
    return struct {
        owned: *Encoder,
        borrowed: *Encoder,
        storage: []const u8,
        frame: std.ArrayList(u8) = .empty,

        const Self = @This();

        fn step(self: *Self, available: usize, output_len: usize, directive: Encoder.Directive) !core.StepResult {
            var expected_bytes: [32]u8 = undefined;
            var actual_bytes: [32]u8 = undefined;
            const accepted: usize = @intCast(self.borrowed.snapshot().frame_input);
            const expected = try self.owned.stepWithDirective(self.storage[accepted..available], expected_bytes[0..output_len], directive);
            const actual = try self.borrowed.stepStableInput(available, actual_bytes[0..output_len], directive);
            try t.expectEqualDeep(expected, actual);
            const written = actual.progress.output_written;
            try t.expectEqualSlices(u8, expected_bytes[0..written], actual_bytes[0..written]);
            try self.frame.appendSlice(a, actual_bytes[0..written]);
            try self.expectState();
            return actual;
        }

        fn takeOutput(self: *Self) !void {
            const pending_len = self.borrowed.pendingOutputLen();
            try t.expect(pending_len != 0);
            const expected = try self.owned.takeOutput(0);
            const actual = try self.borrowed.takeOutput(0);
            try t.expectEqual(pending_len, actual.len);
            try t.expectEqualSlices(u8, expected, actual);
            try self.frame.appendSlice(a, actual);
            try self.expectState();
        }

        fn drain(self: *Self, available: usize, directive: Encoder.Directive, until: core.StepResult.Status) !void {
            while (true) {
                const result = try self.step(available, 7, directive);
                if (result.status == until) break;
                try t.expectEqual(.need_output, result.status);
                try t.expect(result.progress.input_read != 0 or result.progress.output_written != 0);
            }
        }

        fn expectState(self: *const Self) !void {
            try t.expectEqualDeep(self.owned.snapshot(), self.borrowed.snapshot());
            try t.expectEqual(@as(usize, 0), self.borrowed.block.capacity);
            try t.expectEqual(@as(usize, 0), self.borrowed.history.bytes.capacity);
        }
    };
}

fn expectFailure(expected: anyerror, outcome: anytype) !void {
    switch (outcome) {
        .failure => |failure| {
            try t.expectEqual(expected, failure.err);
            try t.expectEqual(core.Progress{}, failure.progress);
        },
        .result => return error.TestUnexpectedResult,
    }
}

fn expectDecoded(comptime Z: type, frame: []const u8, expected: []const u8) !void {
    const decoded = try Z.decodeFrameAlloc(a, frame);
    defer a.free(decoded);
    try t.expectEqualSlices(u8, expected, decoded);
}
