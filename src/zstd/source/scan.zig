//! Dictionary-independent Zstd frame extents and size bounds from wire headers.
const std = @import("std");
const core = @import("../../core.zig");
const byte_source = @import("../../io/source.zig");
const block_limit = @import("../frame/block_limit.zig");
const window_limit = @import("../frame/window_limit.zig");
const frame_format = @import("../frame/format.zig");
const legacy = @import("../legacy/decoder.zig");
const frame = @import("frame.zig");
const Range = @import("input.zig").Range;
const Cursor = @import("stream_cursor.zig").Cursor;
const Count = core.StreamCount;
const count = core.stream_count;

pub const Error = core.Error || byte_source.Error;
pub const Options = struct {
    format: frame_format.FrameFormat = .standard,
    max_frames: Count = std.math.maxInt(Count),
    max_skippable_bytes: Count = std.math.maxInt(Count),
    max_window_size: Count = std.math.maxInt(Count),
    /// Applies to the size fields present in the block headers.
    max_block_size: usize = block_limit.maximum,
    /// Limits the returned upper bound, including any unknown-size blocks.
    max_decoded_bound: Count = std.math.maxInt(Count),

    fn limits(self: Options) frame.StreamLimits {
        return .{ .max_frames = self.max_frames, .max_skippable_bytes = self.max_skippable_bytes };
    }
};

pub const FrameScan = struct {
    pub const Kind = enum { data, legacy, skippable };

    kind: Kind,
    encoded_len: u64,
    /// An exact sum of Raw/RLE sizes, or the content size declared on the wire.
    decoded_len: ?Count,
    decoded_bound: Count,
    dictionary_id: u32 = 0,
};

pub const StreamScan = struct {
    encoded_len: u64,
    decoded_len: ?Count,
    decoded_bound: Count,
    /// Includes data frames using earlier formats.
    data_frames: Count,
    skippable_frames: Count,
    skippable_bytes: Count,
};

/// Scan the first complete frame or skippable record in the supplied range.
/// The range can contain an unexamined suffix after that element.
pub fn scanSourceFrame(source: byte_source.Source, offset: u64, len: u64, options: Options) Error!FrameScan {
    try block_limit.validate(options.max_block_size);
    const range = try Range.init(source, offset, len);
    const element = try frame.parseStreamElementHeaderWithLimits(range, options.format, options.limits());
    const result = try scanElement(element, options);
    if (result.decoded_bound > options.max_decoded_bound) return error.OutputLimitExceeded;
    return result;
}

/// Scan a range containing a complete sequence of frames and skippable records.
pub fn scanSourceStream(source: byte_source.Source, offset: u64, len: u64, options: Options) Error!StreamScan {
    try block_limit.validate(options.max_block_size);
    var cursor = Cursor.initWithLimits(try Range.init(source, offset, len), options.format, options.limits());
    var decoded_bound: Count = 0;
    var exact = true;
    var data_frames: Count = 0;
    var skippable_frames: Count = 0;
    while (true) {
        const start = cursor.offset();
        const element = (try cursor.next()) orelse break;
        if (element == .skippable) {
            skippable_frames += 1;
            continue;
        }
        const result = try scanElement(element, options);
        decoded_bound = try count.add(decoded_bound, result.decoded_bound);
        if (decoded_bound > options.max_decoded_bound) return error.OutputLimitExceeded;
        exact = exact and result.decoded_len != null;
        data_frames += 1;
        try cursor.finishData(start + result.encoded_len);
    }
    return .{
        .encoded_len = len,
        .decoded_len = if (exact) decoded_bound else null,
        .decoded_bound = decoded_bound,
        .data_frames = data_frames,
        .skippable_frames = skippable_frames,
        .skippable_bytes = cursor.skippable_bytes,
    };
}

pub fn scanFrame(input: []const u8, options: Options) core.Error!FrameScan {
    var slice: byte_source.SliceSource = .{ .bytes = input };
    return scanSourceFrame(slice.source(), 0, input.len, options) catch |err| return sliceError(err);
}

pub fn scanStream(input: []const u8, options: Options) core.Error!StreamScan {
    var slice: byte_source.SliceSource = .{ .bytes = input };
    return scanSourceStream(slice.source(), 0, input.len, options) catch |err| return sliceError(err);
}

fn sliceError(err: Error) core.Error {
    return switch (err) {
        error.SourceReadFailed => error.InvalidStreamState,
        else => |wire_error| wire_error,
    };
}

fn scanElement(element: frame.StreamElement, options: Options) Error!FrameScan {
    switch (element) {
        .skippable => |skip| return .{
            .kind = .skippable,
            .encoded_len = skip.frame_range.len,
            .decoded_len = 0,
            .decoded_bound = 0,
        },
        .data => |data| {
            try window_limit.validate(data.header.window_size, options.max_window_size);
            const blocks = try frame.scanDataBlocks(data, options.max_block_size);
            const decoded_len = try blocks.decodedSize(data.header.content_size);
            const end = try frame.endAfterChecksum(data, blocks.end_offset);
            return .{
                .kind = .data,
                .encoded_len = end - data.available.offset,
                .decoded_len = decoded_len,
                .decoded_bound = decoded_len orelse try unknownBound(blocks, data.header.block_size_max),
                .dictionary_id = data.header.dictionary_id,
            };
        },
        .legacy => |old| {
            if (old.header.window_size) |window| try window_limit.validate(window, options.max_window_size);
            const blocks = try frame.findLegacyFrameEndWithLimit(old, options.max_block_size);
            const decoded_len = try blocks.decodedSize(if (old.version == .v07) old.header.content_size else null);
            return .{
                .kind = .legacy,
                .encoded_len = blocks.end_offset - old.available.offset,
                .decoded_len = decoded_len,
                .decoded_bound = decoded_len orelse try unknownBound(blocks, legacy.block_size_max),
                .dictionary_id = old.header.dictionary_id,
            };
        },
    }
}

fn unknownBound(blocks: frame.BlockSummary, max_block_size: usize) Error!Count {
    const compressed_bound = std.math.mul(Count, blocks.compressed_blocks, count.fromLocal(max_block_size)) catch return error.IntegerOverflow;
    return count.add(blocks.uncompressed_decoded, compressed_bound);
}
