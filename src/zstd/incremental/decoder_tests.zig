const std = @import("std");
const zstd = @import("../../zstd.zig");
const core = @import("../../core.zig");

fn drain(decoder: *zstd.NativeIncrementalFrameDecoder, input: []const u8, expected: []const u8, input_chunk: usize, output_chunk: usize) !void {
    const output = try std.testing.allocator.alloc(u8, expected.len);
    defer std.testing.allocator.free(output);
    var read: usize = 0;
    var written: usize = 0;
    while (true) {
        const result = try decoder.step(input[read..@min(input.len, read + input_chunk)], output[written..@min(output.len, written + output_chunk)]);
        read += result.progress.input_read;
        written += result.progress.output_written;
        try std.testing.expectEqual(@as(usize, 0), decoder.decodedBufferedBytes());
        try std.testing.expectEqual(@as(usize, 0), decoder.decodedBufferCapacity());
        try std.testing.expect(decoder.compressedBufferCapacity() <= std.compress.zstd.block_size_max);
        if (result.status == .done and read == input.len) break;
        try std.testing.expect(result.progress.input_read != 0 or result.progress.output_written != 0);
        if (result.status == .need_input) try std.testing.expect(read < input.len);
        if (result.status == .need_output) try std.testing.expect(written < output.len);
    }
    try decoder.finish();
    try std.testing.expectEqual(input.len, read);
    try std.testing.expectEqualSlices(u8, expected, output);
}

fn hexBytes(comptime path: []const u8) ![]u8 {
    var encoded: std.ArrayList(u8) = .empty;
    defer encoded.deinit(std.testing.allocator);
    for (@embedFile(path)) |byte| {
        if (!std.ascii.isWhitespace(byte)) try encoded.append(std.testing.allocator, byte);
    }
    const bytes = try std.testing.allocator.alloc(u8, encoded.items.len / 2);
    errdefer std.testing.allocator.free(bytes);
    _ = try std.fmt.hexToBytes(bytes, encoded.items);
    return bytes;
}

test "zstd default block stream accepts only header under raw output backpressure" {
    const payload = "default raw streaming" ** 8192;
    const encoded = try zstd.encodeNativeFrameWithOptionsAlloc(std.testing.allocator, payload, .{
        .selection = .raw_or_rle,
        .block_size_max = 1024,
        .window_log = 10,
        .content_checksum = true,
    });
    defer std.testing.allocator.free(encoded.frame);
    const header = try zstd.inspectNativeFrameHeader(encoded.frame);
    var decoder = zstd.NativeIncrementalFrameDecoder.init(std.testing.allocator);
    defer decoder.deinit();
    const blocked = try decoder.step(encoded.frame, &.{});
    try std.testing.expectEqual(core.StepResult.Status.need_output, blocked.status);
    try std.testing.expectEqual(header.payload_offset + 3, blocked.progress.input_read);
    try std.testing.expect(decoder.isBlockStreaming());
    try std.testing.expect(decoder.compressedBufferedBytes() <= 3);
    try std.testing.expectError(error.TruncatedFrame, decoder.finish());
    // No raw payload was accepted while no caller output was available.
    try drain(&decoder, encoded.frame[blocked.progress.input_read..], payload, 11, 1);
    try std.testing.expectEqual(@as(usize, 0), decoder.decodedBufferCapacity());
    try std.testing.expect(decoder.direct_history.capacity <= 2 * 1024);
}

test "zstd default block stream emits compressed blocks before frame completion" {
    const payload = "zstd bounded compressed sequence output " ** 512;
    const encoded = try zstd.encodeNativeFrameWithOptionsAlloc(std.testing.allocator, payload, .{
        .selection = .literal_only,
        .block_size_max = 1024,
        .window_log = 10,
        .content_checksum = true,
        .include_content_size = false,
    });
    defer std.testing.allocator.free(encoded.frame);
    const first_block = try zstd.inspectNativeFrameFirstBlock(encoded.frame);
    try std.testing.expectEqual(zstd.NativeBlockType.compressed, first_block.block_type);
    try std.testing.expect(!first_block.last);
    var decoder = zstd.NativeIncrementalFrameDecoder.init(std.testing.allocator);
    defer decoder.deinit();
    var first_output: [1024]u8 = undefined;
    const first = try decoder.step(encoded.frame[0..first_block.next_header_offset], &first_output);
    try std.testing.expectEqual(core.StepResult.Status.need_input, first.status);
    try std.testing.expectEqual(first_block.next_header_offset, first.progress.input_read);
    try std.testing.expectEqual(@as(usize, 1024), first.progress.output_written);
    try std.testing.expectEqualSlices(u8, payload[0..1024], &first_output);
    try std.testing.expect(decoder.isBlockStreaming());
    try std.testing.expectEqual(@as(?core.StreamCount, null), decoder.snapshot().decoded_len);
    try std.testing.expect(decoder.streamedSequenceBlockCount() > 0);
    const input_capacity = decoder.compressedBufferCapacity();
    try drain(&decoder, encoded.frame[first.progress.input_read..], payload[first.progress.output_written..], encoded.frame.len, 17);
    try std.testing.expect(decoder.compressedBufferCapacity() <= @max(input_capacity, 2 * first_block.payload_len));
    try std.testing.expect(decoder.direct_history.capacity <= 2 * 1024);
}

test "zstd default block stream retains one maximum block independently of frame length" {
    const block_len = std.compress.zstd.block_size_max;
    const payload = try std.testing.allocator.alloc(u8, block_len * 5 + 17);
    defer std.testing.allocator.free(payload);
    var random = std.Random.DefaultPrng.init(0x157a_790b);
    random.random().bytes(payload);
    const encoded = try zstd.encodeNativeFrameWithOptionsAlloc(std.testing.allocator, payload, .{
        .selection = .raw_or_rle,
        .window_log = 17,
        .content_checksum = true,
    });
    defer std.testing.allocator.free(encoded.frame);
    var decoder = zstd.NativeIncrementalFrameDecoder.init(std.testing.allocator);
    defer decoder.deinit();
    const output = try std.testing.allocator.alloc(u8, payload.len);
    defer std.testing.allocator.free(output);
    var read: usize = 0;
    var written: usize = 0;
    var full_block_capacity: usize = 0;
    while (true) {
        const result = try decoder.step(encoded.frame[read..], output[written..@min(output.len, written + block_len)]);
        read += result.progress.input_read;
        written += result.progress.output_written;
        try std.testing.expect(decoder.compressedBufferedBytes() <= block_len);
        try std.testing.expect(decoder.compressedBufferCapacity() <= block_len);
        try std.testing.expectEqual(@as(usize, 0), decoder.decodedBufferCapacity());
        try std.testing.expect(decoder.direct_history.items.len <= block_len);
        if (full_block_capacity == 0) full_block_capacity = decoder.compressedBufferCapacity();
        try std.testing.expectEqual(full_block_capacity, decoder.compressedBufferCapacity());
        if (result.status == .done) break;
        try std.testing.expect(read < encoded.frame.len);
        try std.testing.expect(written < output.len);
    }
    try decoder.finish();
    try std.testing.expectEqual(encoded.frame.len, read);
    try std.testing.expectEqualSlices(u8, payload, output);
}

test "zstd default block stream supports maximum compressed payload with tiny output" {
    const block_len = std.compress.zstd.block_size_max;
    const literal_len = block_len - 4;
    const payload = try std.testing.allocator.alloc(u8, literal_len * 3);
    defer std.testing.allocator.free(payload);
    var random = std.Random.DefaultPrng.init(0x2a4b_5c7d);
    random.random().bytes(payload);
    var frame: std.ArrayList(u8) = .empty;
    defer frame.deinit(std.testing.allocator);
    // No-size frame with a standard 128 KiB window. Each compressed block has
    // a three-byte raw literal header, 131068 literals, and zero sequences.
    try frame.appendSlice(std.testing.allocator, &.{ 0x28, 0xb5, 0x2f, 0xfd, 0, 0x38 });
    for (0..3) |index| {
        var block_header: [3]u8 = undefined;
        std.mem.writeInt(u24, &block_header, @intCast((block_len << 3) | 4 | @as(usize, @intFromBool(index == 2))), .little);
        try frame.appendSlice(std.testing.allocator, &block_header);
        var literal_header: [3]u8 = undefined;
        std.mem.writeInt(u24, &literal_header, @intCast((literal_len << 4) | 12), .little);
        try frame.appendSlice(std.testing.allocator, &literal_header);
        try frame.appendSlice(std.testing.allocator, payload[index * literal_len ..][0..literal_len]);
        try frame.append(std.testing.allocator, 0);
    }
    var decoder = zstd.NativeIncrementalFrameDecoder.init(std.testing.allocator);
    defer decoder.deinit();
    const blocked = try decoder.step(frame.items, &.{});
    try std.testing.expectEqual(core.StepResult.Status.need_output, blocked.status);
    try std.testing.expectEqual(@as(usize, 9 + block_len), blocked.progress.input_read);
    try std.testing.expectEqual(block_len, decoder.compressedBufferCapacity());
    try drain(&decoder, frame.items[blocked.progress.input_read..], payload, frame.items.len, 1023);
    try std.testing.expectEqual(@as(usize, 3), decoder.streamedLiteralBlockCount());
    try std.testing.expectEqual(block_len, decoder.compressedBufferCapacity());
}

test "zstd default block stream supports standard dictionary entropy and dictionary sets" {
    const dictionary_bytes = try hexBytes("../testdata/libzstd-trained-repeat.dict.hex");
    defer std.testing.allocator.free(dictionary_bytes);
    const frame = try hexBytes("../testdata/libzstd-trained-repeat.frame.hex");
    defer std.testing.allocator.free(frame);
    const standard = try zstd.NativeDictionary.initFromStandardDictionary(dictionary_bytes);
    const expected = try zstd.decodeNativeFrameAllocWithDictionary(std.testing.allocator, frame, standard.dictionary);
    defer std.testing.allocator.free(expected);
    var decoder = zstd.NativeIncrementalFrameDecoder.initWithDictionary(std.testing.allocator, standard.dictionary);
    defer decoder.deinit();
    try drain(&decoder, frame, expected, 1, 1);
    try std.testing.expect(decoder.streamedSequenceBlockCount() > 0);

    const preset = zstd.NativeDictionary.init(0x5566, "abcdefghijklmnop");
    const preset_payload = "pfx-abcdefghijklmnop-tail" ** 17;
    const encoded = try zstd.encodeNativeFrameWithDictionaryAlloc(std.testing.allocator, preset_payload, .{
        .selection = .literal_only,
        .content_checksum = true,
        .include_content_size = false,
        .block_size_max = 128,
    }, preset);
    defer std.testing.allocator.free(encoded.frame);
    const skip = try zstd.encodeSkippableFrameAlloc(std.testing.allocator, 5, "metadata");
    defer std.testing.allocator.free(skip);
    const stream = try std.mem.concat(std.testing.allocator, u8, &.{ frame, skip, encoded.frame });
    defer std.testing.allocator.free(stream);
    const concatenated = try std.mem.concat(std.testing.allocator, u8, &.{ expected, preset_payload });
    defer std.testing.allocator.free(concatenated);
    const dictionaries = [_]zstd.NativeDictionary{ standard.dictionary, preset };
    var captured: [8]u8 = undefined;
    var events: [1]zstd.NativeIncrementalFrameDecoder.SkippableEvent = undefined;
    var set_decoder = zstd.NativeIncrementalFrameDecoder.initWithDictionarySetAndOptions(std.testing.allocator, zstd.NativeDictionarySet.init(&dictionaries), .{
        .expected_output_len = concatenated.len,
        .skippable_output = &captured,
        .skippable_events = &events,
    });
    defer set_decoder.deinit();
    try drain(&set_decoder, stream, concatenated, stream.len, 3);
    try std.testing.expectEqualSlices(u8, "metadata", &captured);
    try std.testing.expectEqual(@as(core.StreamCount, 2), set_decoder.snapshot().data_frame_count);
    try std.testing.expectEqual(@as(u4, 5), events[0].id);

    var single_capture: [8]u8 = undefined;
    var single_events: [1]zstd.NativeIncrementalFrameDecoder.SkippableEvent = undefined;
    var single = zstd.NativeIncrementalFrameDecoder.initWithDictionaryAndOptions(std.testing.allocator, preset, .{
        .skippable_output = &single_capture,
        .skippable_events = &single_events,
    });
    defer single.deinit();
    const skip_and_frame = try std.mem.concat(std.testing.allocator, u8, &.{ skip, encoded.frame });
    defer std.testing.allocator.free(skip_and_frame);
    try drain(&single, skip_and_frame, preset_payload, 1, 1);
    try std.testing.expectEqualSlices(u8, "metadata", &single_capture);
    try std.testing.expectEqual(@as(u4, 5), single_events[0].id);
}

test "zstd default block stream matches full entropy reference corpus under backpressure" {
    const fixtures = .{
        "../testdata/libzstd-large-json-128k.frame.hex",
        "../testdata/libzstd-all-fse-raw.frame.hex",
        "../testdata/libzstd-dense-sparse-literals.frame.hex",
        "../testdata/libzstd-numbered-json.frame.hex",
        "../testdata/decodecorpus-predefined-repeat.frame.hex",
    };
    inline for (fixtures) |path| {
        const frame = try hexBytes(path);
        defer std.testing.allocator.free(frame);
        const expected = try zstd.decodeNativeFrameAlloc(std.testing.allocator, frame);
        defer std.testing.allocator.free(expected);
        var decoder = zstd.NativeIncrementalFrameDecoder.init(std.testing.allocator);
        defer decoder.deinit();
        try drain(&decoder, frame, expected, 13, 31);
        try std.testing.expect(decoder.streamedSequenceBlockCount() > 0);
    }
}

test "zstd default block stream rejects regenerated block limits before output and resets entropy" {
    const frame = try hexBytes("../testdata/libzstd-large-json-128k.frame.hex");
    defer std.testing.allocator.free(frame);
    const expected = try zstd.decodeNativeFrameAlloc(std.testing.allocator, frame);
    defer std.testing.allocator.free(expected);
    const first_block = try zstd.inspectNativeFrameFirstBlock(frame);
    try std.testing.expectEqual(zstd.NativeBlockType.compressed, first_block.block_type);
    try std.testing.expect(first_block.payload_len < expected.len);

    // The wire block fits the policy, but its regenerated sequences do not.
    // Preflight must reject without publishing any literals or match bytes.
    var limited = zstd.NativeIncrementalFrameDecoder.initWithOptions(std.testing.allocator, .{
        .max_block_size = first_block.payload_len,
    });
    defer limited.deinit();
    const header = try zstd.inspectNativeFrameHeader(frame);
    const started = try limited.step(frame[0..header.payload_offset], &.{});
    try std.testing.expectEqual(core.StepResult.Status.need_input, started.status);
    try std.testing.expectEqual(header.payload_offset, started.progress.input_read);
    try std.testing.expect(limited.isBlockStreaming());
    var guarded: [4096]u8 = @splat(0xa5);
    try std.testing.expectError(error.OutputLimitExceeded, limited.step(frame[header.payload_offset..], &guarded));
    try std.testing.expectEqual(@as(core.StreamCount, 0), limited.snapshot().output_written);
    // Public diagnostics intentionally map the internal block stream to direct_output.
    try std.testing.expectEqualSlices(u8, "direct_output", limited.diagnostics().last_error_phase_name);
    for (guarded) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);

    var decoder = zstd.NativeIncrementalFrameDecoder.init(std.testing.allocator);
    defer decoder.deinit();
    for ([_]usize{ 17, 4096, 31 }) |chunk| {
        decoder.reset();
        try drain(&decoder, frame, expected, chunk, chunk);
        try std.testing.expect(decoder.streamedSequenceBlockCount() > 0);
    }
}

test "zstd default block stream preserves id-less preset history" {
    const dictionary = zstd.NativeDictionary.initRawContent("wxyz");
    // One RLE-mode sequence references the four-byte raw dictionary without a
    // Dictionary_ID field or output literals.
    const frame = [_]u8{ 0x28, 0xb5, 0x2f, 0xfd, 0x00, 0, 0x3d, 0, 0, 0, 1, 0x54, 0, 2, 1, 7 };
    var decoder = zstd.NativeIncrementalFrameDecoder.initWithDictionary(std.testing.allocator, dictionary);
    defer decoder.deinit();
    try drain(&decoder, &frame, "wxyz", 1, 1);
    var missing = zstd.NativeIncrementalFrameDecoder.init(std.testing.allocator);
    defer missing.deinit();
    var output: [4]u8 = undefined;
    try std.testing.expectError(error.InvalidMatch, missing.step(&frame, &output));
}

test "zstd default block stream checks late corruption footer and opaque suffix accounting" {
    const payload = "bounded stream validation" ** 512;
    const encoded = try zstd.encodeNativeFrameWithOptionsAlloc(std.testing.allocator, payload, .{
        .selection = .raw_or_rle,
        .content_checksum = true,
        .block_size_max = 1024,
        .window_log = 10,
    });
    defer std.testing.allocator.free(encoded.frame);
    const first_block = try zstd.inspectNativeFrameFirstBlock(encoded.frame);
    var corrupt = try std.testing.allocator.dupe(u8, encoded.frame);
    defer std.testing.allocator.free(corrupt);
    corrupt[first_block.next_header_offset] |= 6; // Reserved block type.
    var decoder = zstd.NativeIncrementalFrameDecoder.init(std.testing.allocator);
    defer decoder.deinit();
    var first: [1024]u8 = undefined;
    const early = try decoder.step(corrupt[0..first_block.next_header_offset], &first);
    try std.testing.expectEqual(@as(usize, 1024), early.progress.output_written);
    try std.testing.expectEqualSlices(u8, payload[0..1024], &first);
    try std.testing.expectError(error.CorruptFrame, decoder.step(corrupt[early.progress.input_read..], &first));
    try std.testing.expectEqualSlices(u8, "CorruptFrame", decoder.diagnostics().last_error_name);

    @memcpy(corrupt, encoded.frame);
    corrupt[corrupt.len - 1] ^= 1;
    var checksum_decoder = zstd.NativeIncrementalFrameDecoder.init(std.testing.allocator);
    defer checksum_decoder.deinit();
    const output = try std.testing.allocator.alloc(u8, payload.len);
    defer std.testing.allocator.free(output);
    const before_footer = try checksum_decoder.step(corrupt[0 .. corrupt.len - 4], output);
    try std.testing.expectEqual(core.StepResult.Status.need_input, before_footer.status);
    try std.testing.expectEqual(payload.len, before_footer.progress.output_written);
    try std.testing.expectError(error.TruncatedFrame, checksum_decoder.finish());
    try std.testing.expectError(error.ChecksumMismatch, checksum_decoder.step(corrupt[corrupt.len - 4 ..], &.{}));
    try std.testing.expectEqualSlices(u8, payload, output);

    const suffix = "opaque ZIP footer";
    const wrapped = try std.mem.concat(std.testing.allocator, u8, &.{ encoded.frame, suffix });
    defer std.testing.allocator.free(wrapped);
    var stopped = zstd.NativeIncrementalFrameDecoder.initWithOptions(std.testing.allocator, .{ .stop_after_first_frame = true });
    defer stopped.deinit();
    const stop = try stopped.step(wrapped, output);
    try std.testing.expectEqual(core.StepResult.Status.done, stop.status);
    try std.testing.expectEqual(encoded.frame.len, stop.progress.input_read);
    try std.testing.expectEqual(@as(usize, 0), stopped.trailingInput().len);
    try std.testing.expectEqualSlices(u8, suffix, wrapped[stop.progress.input_read..]);
    try stopped.finish();
}

test "zstd default block stream enforces exact and per-frame output limits" {
    const payload = "default limits" ** 3;
    inline for (.{ true, false }) |include_content_size| {
        const encoded = try zstd.encodeNativeFrameWithOptionsAlloc(std.testing.allocator, payload, .{
            .selection = .raw_or_rle,
            .block_size_max = 8,
            .content_checksum = true,
            .include_content_size = include_content_size,
        });
        defer std.testing.allocator.free(encoded.frame);
        var output: [payload.len]u8 = undefined;
        var small = zstd.NativeIncrementalFrameDecoder.initWithOptions(std.testing.allocator, .{ .expected_output_len = payload.len - 1 });
        defer small.deinit();
        try std.testing.expectError(error.SizeMismatch, small.step(encoded.frame, &output));
        try std.testing.expect(small.snapshot().output_written < payload.len);

        var large = zstd.NativeIncrementalFrameDecoder.initWithOptions(std.testing.allocator, .{ .expected_output_len = payload.len + 1 });
        defer large.deinit();
        const short = try large.step(encoded.frame, &output);
        try std.testing.expectEqual(core.StepResult.Status.need_input, short.status);
        try std.testing.expectEqual(payload.len, short.progress.output_written);
        try std.testing.expectError(error.SizeMismatch, large.finish());

        var capped = zstd.NativeIncrementalFrameDecoder.initWithOptions(std.testing.allocator, .{ .max_decoded_buffer_len = payload.len - 1 });
        defer capped.deinit();
        try std.testing.expectError(error.OutputLimitExceeded, capped.step(encoded.frame, &output));
        try std.testing.expect(capped.snapshot().output_written < payload.len);
        try std.testing.expectEqual(@as(usize, 0), capped.decodedBufferCapacity());

        const stream = try std.mem.concat(std.testing.allocator, u8, &.{ encoded.frame, encoded.frame });
        defer std.testing.allocator.free(stream);
        var concatenated = zstd.NativeIncrementalFrameDecoder.initWithOptions(std.testing.allocator, .{
            .expected_output_len = 2 * payload.len,
            .max_decoded_buffer_len = payload.len,
        });
        defer concatenated.deinit();
        // The decoded-buffer cap remains per frame; exact output accounting
        // spans the complete logical concatenated stream.
        try drain(&concatenated, stream, payload ++ payload, 3, 1);
        try std.testing.expectEqual(@as(core.StreamCount, 2), concatenated.snapshot().data_frame_count);
    }
}

test "zstd explicit prevalidated frame policy retains complete-frame validation" {
    const payload = "prevalidated frame behavior" ** 200;
    const encoded = try zstd.encodeNativeFrameWithOptionsAlloc(std.testing.allocator, payload, .{ .selection = .raw_or_rle, .content_checksum = true });
    defer std.testing.allocator.free(encoded.frame);
    var decoder = zstd.NativeIncrementalFrameDecoder.initWithOptions(std.testing.allocator, .{ .input_policy = .prevalidated_frame });
    defer decoder.deinit();
    var output: [payload.len]u8 = undefined;
    const first = try decoder.step(encoded.frame[0 .. encoded.frame.len - 1], &output);
    try std.testing.expectEqual(core.StepResult.Status.need_input, first.status);
    try std.testing.expectEqual(@as(usize, 0), first.progress.output_written);
    try std.testing.expectEqual(encoded.frame.len - 1, decoder.compressedBufferedBytes());
    const done = try decoder.step(encoded.frame[encoded.frame.len - 1 ..], &output);
    try std.testing.expectEqual(core.StepResult.Status.done, done.status);
    try std.testing.expectEqualSlices(u8, payload, &output);
    var corrupt = try std.testing.allocator.dupe(u8, encoded.frame);
    defer std.testing.allocator.free(corrupt);
    corrupt[corrupt.len - 1] ^= 1;
    decoder.reset();
    @memset(&output, 0xa5);
    try std.testing.expectError(error.ChecksumMismatch, decoder.step(corrupt, &output));
    try std.testing.expectEqual(@as(core.StreamCount, 0), decoder.snapshot().output_written);
    for (output) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);

    // The explicit policy keeps the historical fallback when a caller's
    // compressed-input cap cannot retain a complete frame.
    var capped = zstd.NativeIncrementalFrameDecoder.initWithOptions(std.testing.allocator, .{
        .input_policy = .prevalidated_frame,
        .max_compressed_buffer_len = 32,
    });
    defer capped.deinit();
    try drain(&capped, encoded.frame, payload, 17, 7);

    const suffix = "preserved outer footer";
    const wrapped = try std.mem.concat(std.testing.allocator, u8, &.{ encoded.frame, suffix });
    defer std.testing.allocator.free(wrapped);
    var stopped = zstd.NativeIncrementalFrameDecoder.initWithOptions(std.testing.allocator, .{
        .input_policy = .prevalidated_frame,
        .stop_after_first_frame = true,
    });
    defer stopped.deinit();
    const result = try stopped.step(wrapped, &output);
    try std.testing.expectEqual(core.StepResult.Status.done, result.status);
    try std.testing.expectEqual(wrapped.len, result.progress.input_read);
    try std.testing.expectEqualSlices(u8, suffix, stopped.trailingInput());
    try stopped.finish();
}

test "zstd native incremental decoder enforces exact output size" {
    const payload = "exact incremental zstd payload " ** 3;
    const encoded = try zstd.encodeNativeFrameWithOptionsAlloc(std.testing.allocator, payload, .{
        .selection = .literal_only,
        .content_checksum = false,
    });
    defer std.testing.allocator.free(encoded.frame);

    var exact = zstd.NativeIncrementalFrameDecoder.initWithOptions(std.testing.allocator, .{
        .input_policy = .prevalidated_frame,
        .expected_output_len = payload.len,
    });
    defer exact.deinit();
    var output: [payload.len]u8 = undefined;
    var written: usize = 0;
    var result = try exact.step(encoded.frame[0 .. encoded.frame.len / 2], output[0..0]);
    try std.testing.expectEqual(core.StepResult.Status.need_input, result.status);
    result = try exact.step(encoded.frame[encoded.frame.len / 2 ..], output[0..11]);
    written += result.progress.output_written;
    while (result.status != .done) {
        try std.testing.expectEqual(core.StepResult.Status.need_output, result.status);
        const end = @min(output.len, written + 11);
        result = try exact.step("", output[written..end]);
        written += result.progress.output_written;
    }
    try std.testing.expectEqual(payload.len, written);
    try std.testing.expectEqualSlices(u8, payload, &output);
    try exact.finish();

    var too_small = zstd.NativeIncrementalFrameDecoder.initWithOptions(std.testing.allocator, .{
        .input_policy = .prevalidated_frame,
        .expected_output_len = payload.len - 1,
    });
    defer too_small.deinit();
    @memset(&output, 0xa5);
    try std.testing.expectError(error.SizeMismatch, too_small.step(encoded.frame, &output));
    try std.testing.expectEqualSlices(u8, "SizeMismatch", too_small.diagnostics().last_error_name);
    try std.testing.expectEqualSlices(u8, "frame", too_small.diagnostics().last_error_phase_name);
    const header = try zstd.inspectNativeFrameHeader(encoded.frame);
    const failed = too_small.snapshot();
    try std.testing.expectEqual(core.Progress{ .input_read = header.payload_offset }, failed.last_step_progress);
    try std.testing.expectEqual(@as(core.StreamCount, 0), failed.output_written);
    for (output) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);

    var too_large = zstd.NativeIncrementalFrameDecoder.initWithOptions(std.testing.allocator, .{
        .input_policy = .prevalidated_frame,
        .expected_output_len = payload.len + 1,
    });
    defer too_large.deinit();
    _ = try too_large.step(encoded.frame, &output);
    const pending = try too_large.step("", output[0..0]);
    try std.testing.expectEqual(core.StepResult.Status.need_input, pending.status);
    try std.testing.expectError(error.SizeMismatch, too_large.finish());
    try std.testing.expectEqualSlices(u8, "SizeMismatch", too_large.diagnostics().last_error_name);
    try std.testing.expectEqualSlices(u8, "output", too_large.diagnostics().last_error_phase_name);
}

// Two sequence-bearing blocks. The first moves distance four to the front.
// The next repeats LL/ML tables and consumes that distance.
const repeated_table_wire = "\x28\xb5\x2f\xfd\x20\x0c" ++
    "\x20\x00\x00abcd" ++
    "\x44\x00\x00\x09X\x01\x54\x01\x01\x00\x02" ++
    "\x35\x00\x00\x09Y\x01\xdc\x00\x01";

test "Zstd incremental prepared sequence tables retain incoming repeat offsets until block completion" {
    const wire = repeated_table_wire;
    const expected = "abcdXbcdYbcd";
    var decoder = zstd.NativeIncrementalFrameDecoder.init(std.testing.allocator);
    defer decoder.deinit();
    var dest: [expected.len]u8 = undefined;
    var read: usize = 0;
    var written: usize = 0;
    var first_in_progress = false;
    var second_in_progress = false;
    while (true) {
        const source = wire[read..][0..@min(1, wire.len - read)];
        const output = dest[written..][0..@min(1, dest.len - written)];
        const step = try decoder.step(source, output);
        read += step.progress.input_read;
        written += step.progress.output_written;
        if (decoder.block_stream_sequence_state != null) {
            if (decoder.streamedSequenceBlockCount() == 1) {
                try std.testing.expectEqual([3]usize{ 1, 4, 8 }, decoder.direct_sequence_state.repeated_offsets);
                first_in_progress = true;
            } else {
                try std.testing.expectEqual(@as(usize, 4), decoder.direct_sequence_state.repeated_offsets[0]);
                second_in_progress = true;
            }
        }
        if (step.status == .done) break;
        try std.testing.expect(step.progress.input_read != 0 or step.progress.output_written != 0);
    }
    try decoder.finish();
    try std.testing.expect(first_in_progress and second_in_progress);
    try std.testing.expectEqual(wire.len, read);
    try std.testing.expectEqualStrings(expected, dest[0..written]);
}

test "Zstd block sequence loop resumes across caller slices and frame boundaries" {
    const frames = repeated_table_wire ** 2;
    const expected = "abcdXbcdYbcd" ** 2;
    for ([_]bool{ false, true }) |bound_history| {
        var decoder = zstd.NativeIncrementalFrameDecoder.initWithOptions(std.testing.allocator, .{ .max_window_size = 1024 });
        defer decoder.deinit();
        var history: [1024]u8 = undefined;
        if (bound_history) try decoder.bindHistoryWorkspace(&history);

        // Stop inside the final match after this same call has also emitted a
        // raw block and a complete compressed block.
        var first = [_]u8{0xa5} ** 12;
        const partial = try decoder.step(frames, first[1..11]);
        try std.testing.expectEqual(core.StepResult.Status.need_output, partial.status);
        try std.testing.expectEqual(@as(usize, 10), partial.progress.output_written);
        try std.testing.expectEqualStrings(expected[0..10], first[1..11]);
        try std.testing.expectEqual(@as(u8, 0xa5), first[0]);
        try std.testing.expectEqual(@as(u8, 0xa5), first[11]);

        // Supply disjoint output storage for the rest of this match and the
        // entire next frame. Its first raw block precedes two sequence blocks.
        var second = [_]u8{0x5a} ** 16;
        const final = try decoder.step(frames[partial.progress.input_read..], second[1..15]);
        try std.testing.expectEqual(core.StepResult.Status.done, final.status);
        try std.testing.expectEqual(frames.len, final.progress.input_read + partial.progress.input_read);
        try std.testing.expectEqual(@as(usize, 14), final.progress.output_written);
        try std.testing.expectEqualStrings(expected[10..], second[1..15]);
        try std.testing.expectEqual(@as(u8, 0x5a), second[0]);
        try std.testing.expectEqual(@as(u8, 0x5a), second[15]);
        try decoder.finish();
    }
}

test "Zstd block sequence checksum covers the exact prefix on every caller return" {
    const plain = "abcdXbcdYbcd";
    var wire: [repeated_table_wire.len + 4]u8 = undefined;
    @memcpy(wire[0..repeated_table_wire.len], repeated_table_wire);
    wire[4] |= 4;
    std.mem.writeInt(u32, wire[repeated_table_wire.len..][0..4], @truncate(std.hash.XxHash64.hash(0, plain)), .little);

    for ([_]bool{ false, true }) |stable| {
        for ([_]bool{ false, true }) |bad_checksum| {
            var decoder = zstd.NativeIncrementalFrameDecoder.init(std.testing.allocator);
            defer decoder.deinit();
            var output: [plain.len]u8 = undefined;
            if (stable) try decoder.bindStableOutput(&output);
            var read: usize = 0;
            var written: usize = 0;
            while (written < plain.len) {
                // Withhold the trailer so the final prefix can be inspected
                // before frame completion resets the checksum state.
                var fragment = [_]u8{0xa5} ** 5;
                const input = wire[read..repeated_table_wire.len];
                const result = if (stable)
                    try decoder.stepStableLimited(input, 3)
                else
                    try decoder.step(input, fragment[1..4]);
                const n = result.progress.output_written;
                try std.testing.expect(n > 0 and n <= 3);
                read += result.progress.input_read;
                if (!stable) @memcpy(output[written..][0..n], fragment[1..][0..n]);
                written += n;
                try std.testing.expectEqualSlices(u8, plain[0..written], output[0..written]);
                try std.testing.expectEqual(@as(u8, 0xa5), fragment[0]);
                try std.testing.expectEqual(@as(u8, 0xa5), fragment[4]);
                var snapshot = decoder.block_stream_content_hasher;
                try std.testing.expectEqual(std.hash.XxHash64.hash(0, plain[0..written]), snapshot.final());
            }
            try std.testing.expectEqual(repeated_table_wire.len, read);
            var trailer = wire[repeated_table_wire.len..][0..4].*;
            if (bad_checksum) trailer[0] ^= 1;
            const completion = if (stable) decoder.stepStableLimited(&trailer, 0) else decoder.step(&trailer, output[0..0]);
            if (bad_checksum) {
                try std.testing.expectError(error.ChecksumMismatch, completion);
                try std.testing.expectError(error.ChecksumMismatch, decoder.finish());
            } else {
                try std.testing.expectEqual(core.StepResult.Status.done, (try completion).status);
                try decoder.finish();
            }
        }
    }
}

test {
    _ = @import("window_sequences_tests.zig");
}

test "Zstd window sequences drain and reuse a warmed owned ring after reset" {
    const wire = try hexBytes("../testdata/libzstd-window-tail.frame.hex");
    defer std.testing.allocator.free(wire);
    const plain = try hexBytes("../testdata/libzstd-window-tail.raw.hex");
    defer std.testing.allocator.free(plain);
    try @import("window_sequences_stream_tests.zig").exercise(wire, plain);
}

test "Zstd window sequences external suffix boundaries survive draining, moving and resetting" {
    const wire = try hexBytes("../testdata/libzstd-external-prefix.frame.hex");
    defer std.testing.allocator.free(wire);
    const plain = try hexBytes("../testdata/libzstd-external-prefix.raw.hex");
    defer std.testing.allocator.free(plain);
    try @import("external_prefix_stream_tests.zig").check(wire, plain);
}
