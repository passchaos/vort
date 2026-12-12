//! Source-backed Zstandard frame and block wire layout.
//!
//! These parsers retain only scalar metadata and checked absolute ranges. They
//! do not materialize block or skippable payloads, decode entropy streams, or
//! apply dictionary policy.
const std = @import("std");
const core = @import("../../core.zig");
const frame_block = @import("../frame/block.zig");
const block_limit = @import("../frame/block_limit.zig");
const frame_count_limit = @import("../frame/count_limit.zig");
const frame_format = @import("../frame/format.zig");
const legacy_decoder = @import("../legacy/decoder.zig");
const legacy_frames = @import("../legacy/legacy.zig");
const frame_header = @import("../frame/header.zig");
const frame_skippable = @import("../frame/skippable.zig");
const source_input = @import("input.zig");

pub const Error = core.Error || source_input.Error;
pub const FrameFormat = frame_format.FrameFormat;
const Count = core.StreamCount;
const count = core.stream_count;

pub const DataFrameLayout = struct {
    format: FrameFormat,
    /// Caller-provided bytes beginning at this frame. The range may include a
    /// concatenated suffix; block parsing remains bounded by it.
    available: source_input.Range,
    header: frame_header.WireHeader,
    prefix_range: source_input.Range,
    wire_header_range: source_input.Range,
    header_range: source_input.Range,
    blocks: source_input.Range,
    first_block_offset: u64,
};

pub const SkippableFrameLayout = struct {
    magic: u32,
    skippable_id: u4,
    frame_range: source_input.Range,
    header_range: source_input.Range,
    payload: source_input.Range,
    next_element_offset: u64,
};

/// A frame of one of the earlier formats, which keeps its blocks behind
/// a header of its own.
pub const LegacyFrameLayout = struct {
    version: legacy_decoder.Version,
    header: legacy_decoder.FrameHeader,
    /// Caller-provided bytes beginning at this frame.
    available: source_input.Range,
    prefix_range: source_input.Range,
    header_range: source_input.Range,
    blocks: source_input.Range,
    first_block_offset: u64,
};

pub const LegacyBlockLayout = struct {
    header: legacy_decoder.BlockHeader,
    header_range: source_input.Range,
    payload: source_input.Range,
    next_header_offset: u64,
};

/// What a frame's block headers establish without decoding their payloads.
pub const BlockSummary = struct {
    /// End of the blocks, including the end mark in earlier formats.
    end_offset: u64,
    /// Output of the raw blocks and of the blocks of one repeated byte.
    uncompressed_decoded: Count,
    compressed_blocks: Count,

    pub fn decodedSize(self: BlockSummary, declared: ?Count) Error!?Count {
        const all_uncompressed = self.compressed_blocks == 0;
        if (declared) |expected| {
            if (self.uncompressed_decoded > expected or (all_uncompressed and self.uncompressed_decoded != expected))
                return error.SizeMismatch;
        }
        return if (all_uncompressed) self.uncompressed_decoded else declared;
    }
};

pub const StreamElement = union(enum) {
    data: DataFrameLayout,
    skippable: SkippableFrameLayout,
    legacy: LegacyFrameLayout,
};

pub const SkippableHeader = struct {
    available: source_input.Range,
    header: frame_skippable.Header,
};

/// Retains the checked wire header before any stream quota is committed.
pub const StreamElementHeader = union(enum) {
    data: DataFrameLayout,
    skippable: SkippableHeader,
    legacy: LegacyFrameLayout,
};

pub const DataHeader = union(enum) {
    data: DataFrameLayout,
    legacy: LegacyFrameLayout,
};

pub const BlockLayout = struct {
    header: frame_block.Header,
    header_range: source_input.Range,
    payload: source_input.Range,
    next_header_offset: u64,
};

const Prefix = struct {
    kind: frame_format.Prefix,
    range: source_input.Range,
    /// The magic number the prefix parser read, or zero for magicless input.
    magic: u32 = 0,
};

fn parsePrefix(available: source_input.Range, format: FrameFormat) Error!Prefix {
    if (format == .magicless) return .{
        .kind = .data,
        .range = try available.subrange(0, 0),
    };

    var bytes: [4]u8 = undefined;
    try available.readExact(0, &bytes);
    const magic = std.mem.readInt(u32, &bytes, .little);
    const kind = try frame_format.classifyMagic(magic);
    return .{ .kind = kind, .range = try available.subrange(0, bytes.len), .magic = magic };
}

fn parseDataAfterPrefix(
    available: source_input.Range,
    format: FrameFormat,
    prefix_range: source_input.Range,
) Error!DataFrameLayout {
    const descriptor_offset = prefix_range.len;
    const descriptor = try available.byte(descriptor_offset);
    const encoded_len = try frame_header.encodedLen(descriptor);
    const encoded_len_u64: u64 = @intCast(encoded_len);
    const wire_header_range = try available.subrange(descriptor_offset, encoded_len_u64);

    var bytes: [frame_header.max_encoded_len]u8 = undefined;
    bytes[0] = descriptor;
    if (encoded_len > 1)
        try wire_header_range.readExact(1, bytes[1..encoded_len]);
    const header = try frame_header.parse(bytes[0..encoded_len]);

    const header_len = std.math.add(u64, descriptor_offset, encoded_len_u64) catch
        return error.IntegerOverflow;
    const header_range = try available.subrange(0, header_len);
    const blocks = try available.subrange(header_len, available.len - header_len);
    return .{
        .format = format,
        .available = available,
        .header = header,
        .prefix_range = prefix_range,
        .wire_header_range = wire_header_range,
        .header_range = header_range,
        .blocks = blocks,
        .first_block_offset = try header_range.end(),
    };
}

/// Parse one data-frame header. Standard skippable prefixes are deliberately
/// rejected as `InvalidMagic`, matching the existing slice frame inspector.
pub fn parseDataFrameHeader(
    available: source_input.Range,
    format: FrameFormat,
) Error!DataFrameLayout {
    const prefix = try parsePrefix(available, format);
    if (prefix.kind != .data) return error.InvalidMagic;
    return parseDataAfterPrefix(available, format, prefix.range);
}

/// Parse a single data frame of any supported version. Reject a skippable
/// magic before reading its length or checking its payload.
pub fn parseSingleFrameHeader(available: source_input.Range, format: FrameFormat) Error!DataHeader {
    const prefix = try parsePrefix(available, format);
    return switch (prefix.kind) {
        .data => .{ .data = try parseDataAfterPrefix(available, format, prefix.range) },
        .legacy => .{ .legacy = try parseLegacyAfterPrefix(available, prefix) },
        .skippable => error.InvalidMagic,
    };
}

fn readSkippableHeader(available: source_input.Range, magic: u32) Error!SkippableHeader {
    var length_bytes: [4]u8 = undefined;
    try available.readExact(4, &length_bytes);
    var bytes: [frame_skippable.encoded_len]u8 = undefined;
    std.mem.writeInt(u32, bytes[0..4], magic, .little);
    @memcpy(bytes[4..], &length_bytes);
    return .{ .available = available, .header = try frame_skippable.parse(&bytes) };
}

fn skippableLayout(skippable: SkippableHeader) Error!SkippableFrameLayout {
    const available = skippable.available;
    const payload_len: u64 = skippable.header.payload_len;
    const header_range = try available.subrange(0, frame_skippable.encoded_len);
    const payload = try available.subrange(8, payload_len);
    const frame_len = std.math.add(u64, 8, payload_len) catch
        return error.IntegerOverflow;
    const frame_range = try available.subrange(0, frame_len);
    return .{
        .magic = skippable.header.magic,
        .skippable_id = skippable.header.id,
        .frame_range = frame_range,
        .header_range = header_range,
        .payload = payload,
        .next_element_offset = try frame_range.end(),
    };
}

/// Parse the next standard data/skippable header, or one magicless data
/// header. Skippable payloads are range-checked without being read.
pub fn parseStreamElementHeader(
    available: source_input.Range,
    format: FrameFormat,
) Error!StreamElement {
    return parseStreamElementHeaderWithLimits(available, format, .{});
}

pub const StreamLimits = struct {
    max_frames: Count = frame_count_limit.unlimited,
    max_skippable_bytes: Count = std.math.maxInt(Count),
};

pub const StreamQuota = enum { frames, skippable_bytes };

pub fn refusedQuota(header: StreamElementHeader, limits: StreamLimits) ?StreamQuota {
    frame_count_limit.requireSlot(limits.max_frames) catch return .frames;
    if (header == .skippable)
        frame_skippable.requirePayload(limits.max_skippable_bytes, header.skippable.header.payload_len) catch return .skippable_bytes;
    return null;
}

/// Validate the next wire header before enforcing the remaining stream
/// limits. Admission precedes block parsing and skippable payload bounds.
pub fn parseStreamElementHeaderWithLimits(
    available: source_input.Range,
    format: FrameFormat,
    limits: StreamLimits,
) Error!StreamElement {
    return admitStreamElementHeader(try readStreamElementHeader(available, format), limits);
}

pub fn readStreamElementHeader(available: source_input.Range, format: FrameFormat) Error!StreamElementHeader {
    const prefix = try parsePrefix(available, format);
    return switch (prefix.kind) {
        .data => .{ .data = try parseDataAfterPrefix(available, format, prefix.range) },
        .skippable => |magic| .{ .skippable = try readSkippableHeader(available, magic) },
        .legacy => .{ .legacy = try parseLegacyAfterPrefix(available, prefix) },
    };
}

pub fn admitStreamElementHeader(header: StreamElementHeader, limits: StreamLimits) Error!StreamElement {
    if (refusedQuota(header, limits) != null) return error.OutputLimitExceeded;
    return switch (header) {
        .data => |frame| .{ .data = frame },
        .legacy => |frame| .{ .legacy = frame },
        .skippable => |skippable| .{ .skippable = try skippableLayout(skippable) },
    };
}

fn parseLegacyAfterPrefix(
    available: source_input.Range,
    prefix: Prefix,
) Error!LegacyFrameLayout {
    // The prefix parser already read the magic number. Continue with the
    // descriptor and the rest of the header so a forward-only source adapter
    // never re-reads bytes it has consumed.
    var bytes: [legacy_decoder.frame_header_max]u8 = undefined;
    std.mem.writeInt(u32, bytes[0..4], prefix.magic, .little);
    const version = legacy_frames.versionOfPrefix(bytes[0..4]) orelse return error.InvalidMagic;
    const header_size = if (version == .v01 or version == .v02 or version == .v03)
        4
    else blk: {
        try available.readExact(4, bytes[4..5]);
        const size = try legacy_frames.frameHeaderSize(version, bytes[0..5]);
        if (size > 5) try available.readExact(5, bytes[5..size]);
        break :blk size;
    };
    const header = try legacy_frames.frameHeaderOf(version, bytes[0..header_size]);

    const header_range = try available.subrange(0, header_size);
    const blocks = try available.subrange(header_size, available.len - header_size);
    return .{
        .version = version,
        .header = header,
        .available = available,
        .prefix_range = prefix.range,
        .header_range = header_range,
        .blocks = blocks,
        .first_block_offset = try header_range.end(),
    };
}

/// Parse a block header of a frame of an earlier format at an absolute
/// source offset and derive its wire payload range. The payload is never
/// read: a block of one repeated byte reduces to its byte and an end mark
/// to nothing.
pub fn parseLegacyBlock(
    frame: LegacyFrameLayout,
    header_offset: u64,
) Error!LegacyBlockLayout {
    return parseLegacyBlockWithLimit(frame, header_offset, block_limit.maximum);
}

pub fn parseLegacyBlockWithLimit(
    frame: LegacyFrameLayout,
    header_offset: u64,
    max_block_size: usize,
) Error!LegacyBlockLayout {
    if (header_offset < frame.first_block_offset) return error.CorruptFrame;
    const available_end = try frame.available.end();
    if (header_offset > available_end) return error.TruncatedFrame;
    const relative_offset = header_offset - frame.available.offset;

    var bytes: [3]u8 = undefined;
    try frame.available.readExact(relative_offset, &bytes);
    const header = try legacy_decoder.parseBlockHeader(frame.version, &bytes);
    // An end mark's size field can carry a checksum.
    if (header.kind != .end) try block_limit.admit(header.size, max_block_size);
    const wire_len: u64 = switch (header.kind) {
        .compressed, .raw => header.size,
        .repeated => 1,
        .end => 0,
    };
    const header_range = try frame.available.subrange(relative_offset, bytes.len);
    const payload = try frame.available.subrange(relative_offset + bytes.len, wire_len);
    return .{
        .header = header,
        .header_range = header_range,
        .payload = payload,
        .next_header_offset = try payload.end(),
    };
}

/// Walk the block headers of a frame of an earlier format to its end mark.
pub fn findLegacyFrameEnd(frame: LegacyFrameLayout) Error!BlockSummary {
    return findLegacyFrameEndWithLimit(frame, block_limit.maximum);
}

pub fn findLegacyFrameEndWithLimit(frame: LegacyFrameLayout, max_block_size: usize) Error!BlockSummary {
    var offset = frame.first_block_offset;
    var uncompressed: Count = 0;
    var compressed_blocks: Count = 0;
    while (true) {
        const block = try parseLegacyBlockWithLimit(frame, offset, max_block_size);
        offset = block.next_header_offset;
        if (block.header.kind == .end) break;
        if (block.header.kind == .compressed) {
            compressed_blocks += 1; // Each block consumed a three-byte header.
        } else {
            uncompressed = try count.addLocal(uncompressed, block.header.size);
        }
    }
    return .{
        .end_offset = offset,
        .uncompressed_decoded = uncompressed,
        .compressed_blocks = compressed_blocks,
    };
}

pub fn scanDataBlocks(frame: DataFrameLayout, max_block_size: usize) Error!BlockSummary {
    var offset = frame.first_block_offset;
    var uncompressed: Count = 0;
    var compressed_blocks: Count = 0;
    while (true) {
        const block = try parseBlockWithLimit(frame, offset, max_block_size);
        if (block.header.kind == .compressed) {
            compressed_blocks += 1; // Each block consumed a three-byte header.
        } else {
            uncompressed = try count.addLocal(uncompressed, block.header.declared_len);
        }
        offset = block.next_header_offset;
        if (block.header.last) break;
    }
    return .{ .end_offset = offset, .uncompressed_decoded = uncompressed, .compressed_blocks = compressed_blocks };
}

pub fn endAfterChecksum(frame: DataFrameLayout, end_offset: u64) Error!u64 {
    if (!frame.header.has_checksum) return end_offset;
    const end = try frame.available.end();
    if (end_offset > end or end - end_offset < 4) return error.TruncatedFrame;
    return end_offset + 4;
}

/// Parse a block header at an absolute source offset and derive its wire
/// payload range. The payload itself is never read. RLE blocks therefore carry
/// a declared regenerated length but exactly one source byte in `payload`.
pub fn parseBlock(
    frame: DataFrameLayout,
    header_offset: u64,
) Error!BlockLayout {
    return parseBlockWithLimit(frame, header_offset, block_limit.maximum);
}

pub fn parseBlockWithLimit(
    frame: DataFrameLayout,
    header_offset: u64,
    max_block_size: usize,
) Error!BlockLayout {
    if (header_offset < frame.first_block_offset) return error.CorruptFrame;
    const available_end = try frame.available.end();
    if (header_offset > available_end) return error.TruncatedFrame;
    const relative_offset = header_offset - frame.available.offset;

    var bytes: [3]u8 = undefined;
    try frame.available.readExact(relative_offset, &bytes);
    const header = try block_limit.parseHeader(&bytes, frame.header.block_size_max, max_block_size);

    const payload_offset = std.math.add(u64, relative_offset, bytes.len) catch
        return error.IntegerOverflow;
    const wire_len = std.math.cast(u64, header.wire_len) orelse
        return error.IntegerOverflow;
    const header_range = try frame.available.subrange(relative_offset, bytes.len);
    const payload = try frame.available.subrange(payload_offset, wire_len);
    return .{
        .header = header,
        .header_range = header_range,
        .payload = payload,
        .next_header_offset = try payload.end(),
    };
}

pub fn parseFirstBlock(frame: DataFrameLayout) Error!BlockLayout {
    return parseBlock(frame, frame.first_block_offset);
}
