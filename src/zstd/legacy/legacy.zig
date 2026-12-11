//! Earlier Zstd frame formats.
//!
//! `decoder.zig` decodes the frames of zstd 0.1 to 0.7 and `entropy.zig`
//! holds the entropy coding they share. This module is the entry the
//! public decode functions use: it recognizes the magic numbers and keeps
//! the large decoder workspace on the stack of a function that runs only
//! while a legacy frame is decoded.

const std = @import("std");
const frames = @import("decoder.zig");

pub const Error = frames.Error;
pub const Result = frames.Result;

/// Magic numbers of the frames of zstd 0.1.x to 0.7.x, as a little-endian
/// read of the first four bytes of a frame sees them. The tool of 0.1
/// wrote its magic number with the most significant byte first.
pub const magic_v01: u32 = frames.Version.v01.magic();
pub const magic_v02: u32 = frames.Version.v02.magic();
pub const magic_v03: u32 = frames.Version.v03.magic();
pub const magic_v04: u32 = frames.Version.v04.magic();
pub const magic_v05: u32 = frames.Version.v05.magic();
pub const magic_v06: u32 = frames.Version.v06.magic();
pub const magic_v07: u32 = frames.Version.v07.magic();

/// Whether `value` is the magic number of a frame this module decodes.
pub fn isMagic(value: u32) bool {
    return value == magic_v01 or (value >= magic_v02 and value <= magic_v07);
}

/// The format of the legacy frame at the start of `frame`, or null when
/// its magic number is not one of the earlier formats.
pub fn versionOfPrefix(frame: []const u8) ?frames.Version {
    if (frame.len < 4) return null;
    const magic = std.mem.readInt(u32, frame[0..4], .little);
    for ([_]frames.Version{ .v01, .v02, .v03, .v04, .v05, .v06, .v07 }) |version| {
        if (magic == version.magic()) return version;
    }
    return null;
}

pub const frameHeaderSize = frames.frameHeaderSize;
pub const block_size_max = frames.block_size_max;

/// A dictionary in the format of zstd 0.5, 0.6 or 0.7: the format it
/// belongs to, the ID a dictionary of 0.7 carries and its content, which
/// follows the entropy tables.
pub const LegacyDictionaryInfo = struct {
    version: frames.Version,
    id: u32,
    content: []const u8,
};

/// Inspect a dictionary in the format of an earlier zstd release. The
/// workspace of the decoder is large, so each format has its own function.
pub fn inspectLegacyDictionary(bytes: []const u8) Error!LegacyDictionaryInfo {
    if (bytes.len < 8) return error.CorruptFrame;
    return switch (std.mem.readInt(u32, bytes[0..4], .little)) {
        0xEC30A435 => inspectDictionaryOf(.v05, bytes),
        0xEC30A436 => inspectDictionaryOf(.v06, bytes),
        0xEC30A437 => inspectDictionaryOf(.v07, bytes),
        else => error.CorruptFrame,
    };
}

noinline fn inspectDictionaryOf(comptime version: frames.Version, bytes: []const u8) Error!LegacyDictionaryInfo {
    var decoder: frames.DecoderOf(version) = .{};
    try decoder.loadDictionary(bytes);
    return .{ .version = version, .id = decoder.dictionary_id, .content = decoder.dictionary };
}
pub const frameHeaderOf = frames.frameHeaderOf;
pub const FrameHeader = frames.FrameHeader;

/// The format and parsed header of the legacy frame at the start of
/// `frame`, or null when its magic number is not one of the earlier
/// formats. Only header bytes are read.
pub const FramePrefixInfo = struct {
    version: frames.Version,
    header: frames.FrameHeader,
};

pub fn framePrefixInfo(frame: []const u8) Error!?FramePrefixInfo {
    const version = versionOfPrefix(frame) orelse return null;
    const size = try frameHeaderSize(version, frame);
    if (frame.len < size) return error.TruncatedFrame;
    return .{ .version = version, .header = try frameHeaderOf(version, frame[0..size]) };
}

fn versionOf(frame: []const u8) frames.Version {
    const magic = std.mem.readInt(u32, frame[0..4], .little);
    return if (magic == magic_v07) .v07 else if (magic == magic_v06) .v06 else if (magic == magic_v05) .v05 else if (magic == magic_v04) .v04 else if (magic == magic_v03) .v03 else if (magic == magic_v02) .v02 else .v01;
}

/// Decode the legacy frame at the start of `frame` into `output`.
/// `history` is plain content that precedes the frame.
pub fn decode(frame: []const u8, output: []u8, history: []const u8, ignore_checksum: bool) Error!Result {
    return switch (versionOf(frame)) {
        .v01 => decodeOf(frames.Decoder01, frame, output, history, ignore_checksum),
        .v02 => decodeOf(frames.Decoder02, frame, output, history, ignore_checksum),
        .v03 => decodeOf(frames.Decoder03, frame, output, history, ignore_checksum),
        .v04 => decodeOf(frames.Decoder04, frame, output, history, ignore_checksum),
        .v05 => decodeOf(frames.Decoder05, frame, output, history, ignore_checksum),
        .v06 => decodeOf(frames.Decoder06, frame, output, history, ignore_checksum),
        .v07 => decodeOf(frames.Decoder, frame, output, history, ignore_checksum),
    };
}

/// Validate the legacy frame at the start of `frame` and measure its
/// output without writing it. A frame whose output would exceed `limit`
/// bytes reports `OutputTooSmall`. `history` is plain content that
/// precedes the frame.
pub fn decodedSize(frame: []const u8, history: []const u8, limit: usize) Error!Result {
    return decodedSizeWithBlockLimit(frame, history, limit, frames.block_size_max);
}

pub fn decodedSizeWithBlockLimit(frame: []const u8, history: []const u8, limit: usize, max_block_size: usize) Error!Result {
    return switch (versionOf(frame)) {
        .v01 => sizeOf(frames.Decoder01, frame, history, limit, max_block_size),
        .v02 => sizeOf(frames.Decoder02, frame, history, limit, max_block_size),
        .v03 => sizeOf(frames.Decoder03, frame, history, limit, max_block_size),
        .v04 => sizeOf(frames.Decoder04, frame, history, limit, max_block_size),
        .v05 => sizeOf(frames.Decoder05, frame, history, limit, max_block_size),
        .v06 => sizeOf(frames.Decoder06, frame, history, limit, max_block_size),
        .v07 => sizeOf(frames.Decoder, frame, history, limit, max_block_size),
    };
}

/// The workspace of a decoder is large, so it lives on the stack of a
/// function that runs only while a legacy frame is decoded.
noinline fn decodeOf(comptime Decoder: type, frame: []const u8, output: []u8, history: []const u8, ignore_checksum: bool) Error!Result {
    var decoder: Decoder = .{};
    try decoder.loadDictionary(history);
    decoder.ignore_checksum = ignore_checksum;
    return decoder.decode(frame, output);
}

noinline fn sizeOf(comptime Decoder: type, frame: []const u8, history: []const u8, limit: usize, max_block_size: usize) Error!Result {
    var decoder: Decoder = .{};
    try decoder.loadDictionary(history);
    return decoder.decodedSizeWithBlockLimit(frame, limit, max_block_size);
}
