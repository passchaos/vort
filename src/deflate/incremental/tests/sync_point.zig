//! Aligned stored-block admission points and wrapper progress.
const std = @import("std");
const core = @import("../../../core.zig");
const h = @import("step_borrows/helpers.zig");
const t = std.testing;
const Count = core.StreamCount;

// zlib 1.2.11, raw level 6, Z_SYNC_FLUSH after prefix, then Z_FINISH.
const prefix = "prefix prefix prefix prefix prefix prefix";
const plain = prefix ++ "tail";
const wire = "\x2a\x28\x4a\x4d\xcb\xac\x50\x28\x20\x48\x01\x00\x00\x00\xff\xff\x2b\x49\xcc\xcc\x01\x00";
const length_offset = 12;

fn expectPoint(decoder: anytype, input_offset: Count, decoded_offset: Count) !void {
    try t.expect(decoder.atSyncPoint());
    const point = decoder.syncPointPosition().?;
    try t.expectEqual(input_offset, point.compressed_byte_offset);
    try t.expectEqual(@as(u3, 0), point.compressed_bit_offset);
    try t.expectEqual(decoded_offset, point.decoded_offset);
}

noinline fn stopAndResume(comptime D: type, original: []const u8, expected_offset: usize) !void {
    var history: [64 * 1024]u8 = undefined;
    var decoder = try h.init(D, &history);
    var output: [plain.len]u8 = undefined;
    var read: usize = 0;
    var written: usize = 0;
    try t.expect(!decoder.atSyncPoint());
    while (true) {
        const step = try decoder.stepToSyncPoint(original[read..], output[written..@min(written + 1, output.len)]);
        read += step.progress.input_read;
        written += step.progress.output_written;
        if (decoder.atSyncPoint()) {
            try t.expectEqual(.need_input, step.status);
            try t.expect(!step.block_boundary);
            break;
        }
        try t.expect(step.status != .done and (step.progress.input_read != 0 or step.progress.output_written != 0));
    }
    try t.expectEqual(expected_offset, read);
    try t.expectEqual(prefix.len, written);
    try t.expectEqualStrings(prefix, output[0..written]);
    try expectPoint(&decoder, expected_offset, prefix.len);
    const held = try decoder.stepToSyncPoint(original[read..], output[written..]);
    try t.expectEqual(core.Progress{}, held.progress);
    try expectPoint(&decoder, expected_offset, prefix.len);

    // Restore the omitted LEN/NLEN in two fragments before the final block.
    for ([_]usize{ 1, 3 }) |fragment| {
        const step = try decoder.step(original[read..][0..fragment], output[written..]);
        try t.expectEqual(core.Progress{ .input_read = fragment }, step.progress);
        read += fragment;
        try t.expect(!decoder.atSyncPoint());
        try t.expect(decoder.syncPointPosition() == null);
    }
    while (true) {
        const tail = try decoder.step(original[read..], output[written..]);
        read += tail.progress.input_read;
        written += tail.progress.output_written;
        if (tail.status == .done) break;
        try t.expect(tail.progress.input_read != 0 or tail.progress.output_written != 0);
    }
    try t.expectEqual(original.len, read);
    try t.expectEqual(plain.len, written);
    try t.expectEqualStrings(plain, &output);
    try t.expect(!decoder.atSyncPoint());
    try decoder.finish();
}

test "Deflate incremental sync point stops before LEN/NLEN with tiny output across formats" {
    try stopAndResume(h.Raw, wire, length_offset);
    try stopAndResume(h.Raw64, wire, length_offset);
    const zlib = h.wrap(h.Zlib, wire, plain);
    const gzip = h.wrap(h.Gzip, wire, plain);
    try stopAndResume(h.Zlib, zlib.slice(), zlib.prefix + length_offset);
    try stopAndResume(h.Gzip, gzip.slice(), gzip.prefix + length_offset);
    try stopAndResume(h.Auto, zlib.slice(), zlib.prefix + length_offset);
    try stopAndResume(h.Auto, gzip.slice(), gzip.prefix + length_offset);
}

noinline fn storedBlocks(comptime D: type) !void {
    var decoder = D.init();
    var output: [6]u8 = undefined;
    const first = try decoder.stepToSyncPoint(&h.stored, &output);
    try t.expectEqual(core.Progress{ .input_read = 1 }, first.progress);
    try expectPoint(&decoder, 1, 0);
    // The first LEN byte rules out the current point. The next active
    // point is at a final, nonempty stored block.
    const partial = try decoder.step(h.stored[1..2], &output);
    try t.expectEqual(core.Progress{ .input_read = 1 }, partial.progress);
    try t.expect(!decoder.atSyncPoint());
    const second = try decoder.stepToSyncPoint(h.stored[2..], &output);
    try t.expectEqual(core.Progress{ .input_read = 7, .output_written = 3 }, second.progress);
    try expectPoint(&decoder, 9, 3);
    try t.expectError(error.TruncatedFrame, decoder.finish());
    try t.expect(!decoder.atSyncPoint());
    decoder.reset();
    _ = try decoder.step(&h.stored, &output);
    try t.expectEqualStrings("abcdef", &output);
    try decoder.finish();
}

test "Deflate incremental sync point also identifies nonempty final stored blocks" {
    try storedBlocks(h.Raw);
    try storedBlocks(h.Stored);
}

test "Deflate incremental sync point accounts for length bytes already accepted during recovery" {
    const recovered = "\x1a\x03\x00\x00\xff\xff\x01\x02\x00\xfd\xffok";
    var decoder = h.Raw.init();
    var output: [2]u8 = undefined;
    try t.expectError(error.InvalidHuffmanCode, decoder.step(recovered, &output));
    const accepted = try core.stream_count.toLocal(decoder.total_input);
    try t.expectEqual(@as(usize, 8), accepted);
    try t.expect((try decoder.syncToFullFlush("")).found);
    const step = try decoder.stepToSyncPoint(recovered[accepted..], &output);
    try t.expectEqual(.done, step.status);
    try t.expect(!decoder.atSyncPoint());
    try t.expectEqual(recovered.len - accepted, step.progress.input_read);
    try t.expectEqualStrings("ok", &output);
}

noinline fn counterLimit(comptime D: type, header: []const u8) !void {
    var history: [32 * 1024]u8 = undefined;
    var decoder = try h.init(D, &history);
    _ = try decoder.step(header, &.{});
    const maximum = std.math.maxInt(Count);
    decoder.total_input = maximum - 1;
    const stored = "\x01\x00\x00\xff\xff";
    const stopped = try decoder.stepToSyncPoint(stored, &.{});
    try t.expectEqual(core.Progress{ .input_read = 1 }, stopped.progress);
    try expectPoint(&decoder, maximum, 0);
    try t.expectError(error.IntegerOverflow, decoder.step(stored[1..], &.{}));
    try t.expectEqual(maximum, decoder.total_input);
}

test "Deflate incremental sync point stops at the wide counter boundary before reporting overflow" {
    try counterLimit(h.Zlib, "\x78\x01");
    try counterLimit(h.Gzip, "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\x03");
}

const HeaderEvents = struct {
    finished: usize = 0,
    end_offset: Count = 0,

    fn observe(context: ?*anyopaque, event: h.Gzip.HeaderEvent) void {
        const self: *HeaderEvents = @ptrCast(@alignCast(context.?));
        if (event == .complete) {
            self.finished += 1;
            self.end_offset = event.complete.header_end_offset;
        }
    }
};

noinline fn withEvents(comptime D: type) !void {
    var history: [32 * 1024]u8 = undefined;
    var decoder = try h.init(D, &history);
    const gzip = h.wrap(h.Gzip, wire, plain);
    var output: [plain.len]u8 = undefined;
    var events: HeaderEvents = .{};
    const stopped = try decoder.stepToSyncPointWithHeaderEvents(gzip.slice(), &output, .{
        .context = &events,
        .on_event = HeaderEvents.observe,
    });
    try t.expectEqual(gzip.prefix + length_offset, stopped.progress.input_read);
    try t.expectEqual(@as(usize, 1), events.finished);
    try t.expectEqual(@as(Count, gzip.prefix), events.end_offset);
    try expectPoint(&decoder, gzip.prefix + length_offset, prefix.len);
}

test "Deflate incremental sync point composes with gzip header events after autodetection" {
    try withEvents(h.Gzip);
    try withEvents(h.Auto);
}

test "Deflate incremental sync point follows a semantic dynamic block without consuming LEN/NLEN" {
    var payload: [8192]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(0xcb31_12c5);
    for (&payload) |*value| value.* = ' ' + prng.random().int(u8) % 95;
    var encoder = h.deflate.RawDeflateIncrementalBestEncoder.initWithOptions(t.allocator, .{ .block_len = 16 * 1024 });
    defer encoder.deinit();
    var encoded: [16 * 1024]u8 = undefined;
    const buffered = try encoder.step(&payload, &encoded);
    try t.expectEqual(payload.len, buffered.progress.input_read);
    encoder.flush();
    const flushed = try encoder.step("", encoded[buffered.progress.output_written..]);
    try t.expectEqual(.need_input, flushed.status);
    const frame_end = buffered.progress.output_written + flushed.progress.output_written;
    try t.expectEqual(@as(u8, 2), (encoded[0] >> 1) & 3);
    try t.expectEqualSlices(u8, "\x00\x00\xff\xff", encoded[frame_end - 4 .. frame_end]);
    const last = "\x01\x00\x00\xff\xff";
    @memcpy(encoded[frame_end..][0..last.len], last);
    const input = encoded[0 .. frame_end + last.len];

    const history = try t.allocator.alloc(u8, h.Raw.recommended_history_len);
    defer t.allocator.free(history);
    const semantic = try t.allocator.create(h.Raw.SemanticWorkspace);
    defer t.allocator.destroy(semantic);
    var decoder = try h.Raw.initWithHistory(.{}, history);
    try decoder.attachSemanticWorkspace(semantic);
    var output: [payload.len + 1]u8 = undefined;
    var read: usize = 0;
    var written: usize = 0;
    while (!decoder.atSyncPoint()) {
        const next = try decoder.stepToSyncPoint(input[read..], output[written..]);
        read += next.progress.input_read;
        written += next.progress.output_written;
        try t.expect(next.status != .done);
        try t.expect(decoder.atSyncPoint() or next.progress.input_read != 0 or next.progress.output_written != 0);
    }
    try expectPoint(&decoder, frame_end - 4, payload.len);
    try t.expectEqual(frame_end - 4, read);
    try t.expectEqual(@as(Count, 1), decoder.semanticBlocksCompleted());
    try t.expectEqualSlices(u8, &payload, output[0..written]);
    const completed = try decoder.step(input[read..], output[written..]);
    try t.expectEqual(.done, completed.status);
    try t.expectEqual(core.Progress{ .input_read = 4 + last.len }, completed.progress);
    try decoder.finish();
}
