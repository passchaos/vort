//! Count decoded output without materializing its logical history or output.
const std = @import("std");
const core = @import("../../core.zig");
const Count = core.StreamCount;
const count = core.stream_count;
const format = @import("format.zig");
const count_limit = @import("count_limit.zig");
const block_limit = @import("block_limit.zig");
const window_limit = @import("window_limit.zig");
const skippable = @import("skippable.zig");
const in_place = @import("in_place.zig");
const legacy = @import("../legacy/legacy.zig");

pub fn addWithinLimit(current: Count, additional: Count, limit: Count) error{ IntegerOverflow, OutputLimitExceeded }!Count {
    const next = try count.add(current, additional);
    if (next > limit) return error.OutputLimitExceeded;
    return next;
}

/// Only the visible suffix can satisfy a match. Bound logical frame history
/// by the window before reducing it to the local offset address space. This
/// avoids overflowing produced + dictionary length near the counter maximum.
pub fn visibleHistory(produced: Count, dictionary_len: usize, window: u64) usize {
    const window_count: Count = @intCast(window);
    if (produced >= window_count) return count.bounded(window_count, std.math.maxInt(usize));
    // External dictionaries can satisfy offsets larger than a small frame's
    // window before its output fills that window. Afterward only frame history
    // remains visible. Clamp to the local offset range without adding a wide
    // frame position to a physical dictionary length.
    const frame_history = count.bounded(produced, std.math.maxInt(usize));
    return frame_history + @min(dictionary_len, std.math.maxInt(usize) - frame_history);
}

pub fn decodedSize(comptime Codec: type, frame: []const u8, options: Codec.Options) Codec.Error!Count {
    return measure(Codec, false, frame, options);
}

pub fn inPlaceLayout(comptime Codec: type, frame: []const u8, options: Codec.Options) Codec.Error!in_place.Layout {
    return measure(Codec, true, frame, options);
}

fn measure(
    comptime Codec: type,
    comptime track_layout: bool,
    frame: []const u8,
    options: Codec.Options,
) Codec.Error!(if (track_layout) in_place.Layout else Count) {
    var offset: usize = 0;
    var total: Count = 0;
    var remaining_frames = options.max_frames;
    var remaining_skippable_bytes = options.max_skippable_bytes;
    var geometry: in_place.Geometry = .{};
    while (offset < frame.len) {
        const prefix = try format.consumePrefix(frame, &offset, options.format);
        if (prefix == .legacy) {
            if (track_layout) return error.UnsupportedZstdFeature;
            const frame_start = offset - format.magicLen(options.format);
            const prefix_info = try legacy.framePrefixInfo(frame[frame_start..]) orelse return error.InvalidMagic;
            try count_limit.requireSlot(remaining_frames);
            if (prefix_info.header.window_size) |window| try window_limit.validate(window, options.max_window_size);
            const dictionary = try Codec.resolveLegacyDictionary(prefix_info.header.dictionary_id, options);
            const history = if (dictionary) |value| value.legacy_bytes orelse value.content else "";
            const limit = count.bounded(options.max_output_len - total, std.math.maxInt(usize));
            const info = legacy.decodedSizeWithBlockLimit(frame[frame_start..], history, limit, options.max_block_size) catch |err| switch (err) {
                // The legacy decoder reports its limit as a small output.
                error.OutputTooSmall => return error.OutputLimitExceeded,
                else => return err,
            };
            total = try addWithinLimit(total, count.fromLocal(info.output_written), options.max_output_len);
            offset = frame_start + info.input_read;
            count_limit.consume(&remaining_frames);
            continue;
        }
        if (prefix == .data) {
            const header = try Codec.parseHeader(frame, &offset, true);
            try count_limit.requireSlot(remaining_frames);
            try window_limit.validate(header.window_size, options.max_window_size);
            const dictionary = try Codec.resolveDictionary(header, options);
            const history = try Codec.validateDictionary(header, dictionary);
            const frame_start = total;
            var state = try Codec.initialState(dictionary);
            while (true) {
                const block = try block_limit.parseHeader(frame[offset..], header.block_size_max, options.max_block_size);
                offset += 3;
                if (frame.len - offset < block.wire_len) return error.TruncatedFrame;
                const payload_start = offset;
                const decoded_len = switch (block.kind) {
                    .raw, .rle => block.declared_len,
                    .compressed => decoded: {
                        const frame_output = total - frame_start;
                        const initial_history = visibleHistory(frame_output, history.len, header.window_size);
                        const payload = frame[offset..][0..block.wire_len];
                        const decoded = try Codec.compressedBlockSize(payload, header.block_size_max, initial_history, &state, header.window_size, frame_output);
                        try block_limit.admit(decoded, options.max_block_size);
                        break :decoded decoded;
                    },
                };
                offset += block.wire_len;
                total = try addWithinLimit(total, count.fromLocal(decoded_len), options.max_output_len);
                if (track_layout) geometry.record(total, in_place.protectedOffset(block.kind, payload_start, offset));
                if (block.last) break;
            }
            if (header.content_size) |expected| {
                if (total - frame_start != expected) return error.SizeMismatch;
            }
            if (header.has_checksum) {
                if (frame.len - offset < 4) return error.TruncatedFrame;
                offset += 4;
            }
        } else {
            if (frame.len - offset < 4) return error.TruncatedFrame;
            const skip_len = std.mem.readInt(u32, frame[offset..][0..4], .little);
            offset += 4;
            try count_limit.requireSlot(remaining_frames);
            try skippable.requirePayload(remaining_skippable_bytes, skip_len);
            if (frame.len - offset < skip_len) return error.TruncatedFrame;
            offset += skip_len;
            remaining_skippable_bytes -= skip_len;
        }
        count_limit.consume(&remaining_frames);
    }
    if (track_layout) {
        if (options.expected_output_len) |expected| if (total != expected) return error.SizeMismatch;
        return geometry.layout(frame.len, total);
    }
    return total;
}

test "Zstd decoded counts overflow and window bounds precede local narrowing" {
    const boundary: Count = @as(Count, 1) << 32;
    try std.testing.expectEqual(boundary + 3, try addWithinLimit(boundary - 1, 4, boundary + 3));
    try std.testing.expectError(error.OutputLimitExceeded, addWithinLimit(boundary - 1, 4, boundary + 2));
    try std.testing.expectError(error.IntegerOverflow, addWithinLimit(std.math.maxInt(Count), 1, std.math.maxInt(Count)));
    try std.testing.expectEqual(@as(usize, 1024), visibleHistory(boundary + 3, 17, 1024));
    try std.testing.expectEqual(@as(usize, 20), visibleHistory(3, 17, 1024));
    try std.testing.expectEqual(@as(usize, 4), visibleHistory(0, 4, 3));
    try std.testing.expectEqual(@as(usize, 0), visibleHistory(std.math.maxInt(Count), 17, 0));
    try std.testing.expectEqual(std.math.maxInt(usize), visibleHistory(std.math.maxInt(Count), std.math.maxInt(usize), std.math.maxInt(u64)));
}
