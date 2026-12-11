const std = @import("std");
const br = @import("../../br.zig");
const t = std.testing;
const Owned = br.IncrementalStreamDecoder;

// libbrotli 1.2.0, quality 5. Process 53 As, emit metadata, then finish 53 Bs.
const wire = "\x40\x03\x00\x80\x44\x50\x38\x13\x88\x5b\x08\x00\x6f\x62\x73\x65\x72\x76\x65\xff\x41\x03\x00\x40\x42\x28\x9c\x08\xc0\x01";
const metadata = "\x00observe\xff";
const half = 53;
const plain = "A" ** half ++ "B" ** half;
const tail = "\xde\xad\x00\xfftail";
const joined = wire ++ tail;

const Observer = struct {
    published: usize = 0,
    start_after: ?usize = null,
    bytes: usize = 0,
    invalid: bool = false,

    fn observe(context: ?*anyopaque, event: Owned.MetadataEvent) void {
        const self: *Observer = @ptrCast(@alignCast(context.?));
        switch (event) {
            .start => |item| {
                self.invalid = self.invalid or self.start_after != null or item.block_index != 0 or item.len != metadata.len or item.final;
                self.start_after = self.published;
            },
            .chunk => |chunk| {
                if (self.start_after == null or chunk.block_index != 0 or chunk.offset != self.bytes or
                    chunk.bytes.len > metadata.len - self.bytes)
                {
                    self.invalid = true;
                    return;
                }
                self.invalid = self.invalid or !std.mem.eql(u8, metadata[self.bytes..][0..chunk.bytes.len], chunk.bytes);
                self.bytes += chunk.bytes.len;
            },
        }
    }
};

noinline fn handoff(comptime borrowed: bool, pledged: bool, stride: usize) !void {
    var observer: Observer = .{};
    var decoder = Owned.initWithOptions(t.allocator, .{
        .expected_compressed_len = if (pledged) wire.len else null,
        .max_compressed_len = if (pledged) std.math.maxInt(br.Counter) else wire.len,
        .allow_trailing_data = true,
        .max_metadata_bytes = metadata.len,
        .max_metadata_blocks = 1,
        .metadata_observer = .{ .context = &observer, .on_event = Observer.observe },
    });
    defer decoder.deinit();
    var output: [plain.len]u8 = undefined;
    var read: usize = 0;
    var written: usize = 0;
    var held_after_last_input = false;
    for (0..joined.len + plain.len + 1) |_| {
        const input = joined[read..][0..@min(stride, joined.len - read)];
        const destination = output[written..][0..@min(1, output.len - written)];
        const progress, const status = if (borrowed) blk: {
            const piece = try decoder.stepBorrowed(input, destination.len);
            @memcpy(destination[0..piece.output.len], piece.output);
            break :blk .{ piece.progress, piece.status };
        } else blk: {
            const step = try decoder.step(input, destination);
            break :blk .{ step.progress, step.status };
        };
        read += progress.input_read;
        written += progress.output_written;
        observer.published = written;
        try t.expect(read <= wire.len);
        if (observer.start_after != null) try t.expect(written >= half);
        if (status == .done) break;
        held_after_last_input = held_after_last_input or (read == wire.len and status == .need_output);
        try t.expect(progress.input_read != 0 or progress.output_written != 0);
    }
    try decoder.finish();
    try t.expectEqual(wire.len, read);
    try t.expectEqual(plain.len, written);
    try t.expectEqualStrings(plain, &output);
    try t.expectEqualStrings(tail, joined[read..]);
    try t.expectEqual(@as(usize, 0), decoder.trailingInput().len);
    try t.expectEqual(@as(br.Counter, wire.len), decoder.snapshot().compressed_bytes);
    try t.expect(held_after_last_input);
    try t.expect(!observer.invalid);
    try t.expectEqual(metadata.len, observer.bytes);
    if (borrowed) try t.expectEqual(@as(?usize, half), observer.start_after);
}

test "Brotli stream contracts bounded prefix input hands off the tail under output and metadata backpressure" {
    inline for (.{ false, true }) |borrowed| {
        for ([_]bool{ false, true }) |pledged| {
            for ([_]usize{ 1, joined.len }) |stride| try handoff(borrowed, pledged, stride);
        }
    }
}

test "Brotli stream contracts prefix input distinguishes cap exhaustion from exact-size truncation" {
    for ([_]bool{ false, true }) |pledged| {
        var decoder = Owned.initWithOptions(t.allocator, .{
            .allow_trailing_data = true,
            .expected_compressed_len = if (pledged) wire.len - 1 else null,
            .max_compressed_len = if (pledged) std.math.maxInt(br.Counter) else wire.len - 1,
        });
        defer decoder.deinit();
        var output: [plain.len + 1]u8 = undefined;
        const expected = if (pledged) error.TruncatedFrame else error.OutputLimitExceeded;
        try t.expectError(expected, decoder.step(joined, &output));
        try t.expectEqual(@as(br.Counter, wire.len - 1), decoder.snapshot().compressed_bytes);
        try t.expectError(expected, decoder.finish());
    }
}

test "Brotli stream contracts exact compressed input ends cleanly with an incomplete window" {
    // An empty declaration and the first byte of a Large Window header can
    // both exhaust an exact-size pledge before the inner decoder exists.
    for ([_][]const u8{ "", "\x11" }) |header| {
        var decoder = Owned.initExactCompressedSize(t.allocator, .{ .decode = .{ .allow_large_window = true } }, header.len);
        defer decoder.deinit();
        try t.expectError(error.TruncatedFrame, decoder.step(header, &.{}));
        try t.expectEqual(@as(br.Counter, header.len), decoder.snapshot().compressed_bytes);
        try t.expectError(error.TruncatedFrame, decoder.finish());
    }
}

test "Brotli stream contracts an accepted lookahead byte cannot satisfy an oversized prefix pledge" {
    // Brotli quality 5 on the first 251 bytes of a repeated four-byte pattern.
    // With one-byte output slices the final symbol reads ahead one tail byte.
    const frame = "\x1b\xfa\x00\x00\x8c\xd4\x48\x4d\x73\xbb\xd6\xf1\x4a\x8c\x17\x00\x31\x5a\x00\xb1\x64";
    const input = frame ++ "\x17\x17\x17";
    const data = ("\x89\x5e\x3a\xf1" ** 63)[0..251];
    var decoder = Owned.initExactCompressedSize(t.allocator, .{ .allow_trailing_data = true }, frame.len + 1);
    defer decoder.deinit();
    var read: usize = 0;
    var written: usize = 0;
    var output: [data.len]u8 = undefined;
    while (true) {
        const step = decoder.step(input[read..], output[written..][0..@min(1, output.len - written)]) catch |err| {
            try t.expectEqual(error.SizeMismatch, err);
            break;
        };
        try t.expect(step.status != .done and (step.progress.input_read != 0 or step.progress.output_written != 0));
        read += step.progress.input_read;
        written += step.progress.output_written;
    }
    try t.expectEqual(@as(br.Counter, frame.len + 1), decoder.snapshot().compressed_bytes);
    try t.expectEqual(@as(br.Counter, data.len), decoder.snapshot().output_written);
    try t.expectEqualStrings("\x17", decoder.trailingInput());
    try t.expectEqualSlices(u8, data, &output);
}
