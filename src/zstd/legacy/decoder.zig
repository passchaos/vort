//! Decoders for the Zstd 0.1 to 0.7 frame formats.
//!
//! Frames written by zstd 0.1.x to 0.7.x keep the block structure of the
//! current format but number the block, literal and table types
//! differently, describe Huffman tables with a direct weight form and code
//! repeat offsets by their own rules. This is a portable reference decoder
//! for the seven formats: one call decodes one frame into one output
//! buffer, which also serves as the match window.
//!
//! The formats differ in the frame header, which only 0.7 extends with a
//! dictionary ID, single-segment frames and a 22-bit checksum in the end
//! mark, and in the state a block leaves to the next one: 0.7 carries its
//! Huffman table, sequence tables and repeat offsets over, while 0.5 and
//! 0.6 start every block with the initial repeat offsets and let only the
//! first block of a frame reuse the tables of its dictionary. The sequence
//! sections of 0.1 to 0.5 have their own coding, with a separate table for
//! long lengths and matches of at least four bytes, and each of the formats
//! before 0.5 repeats offsets by its own rule. The literals section of 0.2
//! to 0.4 places its type and the sizes of its streams elsewhere. The
//! frames of 0.1 to 0.3 have no more header than their magic number, which
//! the tool of 0.1 wrote with its most significant byte first, and no
//! dictionary. The literals section of 0.1 starts with a block header of
//! its own, and its Huffman streams take turns at every fourth symbol.
//!
//! The reference libzstd decodes 0.7 frames without checking the checksum,
//! and rejects a block that reuses a Huffman table which its single-symbol
//! decoder loaded. This decoder verifies the checksum and reuses any
//! loaded table.

const std = @import("std");
const count = @import("../../io/stream_count.zig");
const block_limit = @import("../frame/block_limit.zig");
pub const Count = count.Counter;
const entropy = @import("entropy.zig");
pub const Version = entropy.Version;
const BitReader = entropy.BitReader;
const FseTable = entropy.FseTable;
const readNormalizedCounts = entropy.readNormalizedCounts;
const HuffmanTable = entropy.HuffmanTable;
const readHuffman = entropy.readHuffman;
const decodeHuffmanStream = entropy.decodeHuffmanStream;
const decodeHuffmanStreams = entropy.decodeHuffmanStreams;
const decodeHuffmanStreams01 = entropy.decodeHuffmanStreams01;

/// Magic number of the frames of the newest format this file decodes.
pub const magic: u32 = Version.v07.magic();

/// Largest block the format allows.
pub const block_size_max = 128 * 1024;
const window_log_max = 27;

pub const Error = error{
    IntegerOverflow,
    OutputTooSmall,
    OutputLimitExceeded,
    TruncatedFrame,
    CorruptFrame,
    ChecksumMismatch,
    SizeMismatch,
    NeedDictionary,
    DictionaryMismatch,
};

fn dictionaryMagic(version: Version) u32 {
    return switch (version) {
        // The formats before 0.5 have no dictionary format.
        .v01, .v02, .v03, .v04 => 0,
        .v05 => 0xEC30A435,
        .v06 => 0xEC30A436,
        .v07 => 0xEC30A437,
    };
}

pub const Result = struct {
    input_read: usize,
    output_written: usize,
};

const content_size_sizes_v06 = [4]usize{ 0, 1, 2, 8 };
const dictionary_id_sizes = [4]usize{ 0, 1, 2, 4 };
const content_size_sizes = [4]usize{ 0, 2, 4, 8 };

pub const FrameHeader = struct {
    /// Size the frame header declares. The command line tool of 0.6 writes
    /// a wrong one for frames above 64 KiB, so only a 0.7 frame must
    /// decode to it.
    content_size: ?u64,
    dictionary_id: u32,
    checksum: bool,
    single_segment: bool = false,
    /// Bytes from the magic number up to the first block header.
    size: usize,
    /// Most bytes a match may reach back. The formats before 0.4 state
    /// none, and a single-segment frame of 0.7 uses its content size.
    window_size: ?u64,
};

/// Largest legacy header: magic/descriptor, window, dictionary ID and size.
pub const frame_header_max = 5 + 1 + 4 + 8;

/// The bytes before the block a decoder is decoding, for a decoder whose
/// output buffer holds one block at a time. `copy` appends a match of
/// `length` bytes that lies `distance` bytes before the end of the output
/// written so far to `output` at `written`, which starts at `block_start`
/// and is at position `position` in the frame. `history` is the content
/// that precedes the frame.
pub const MatchSource = struct {
    context: *const anyopaque,
    copy: *const fn (context: *const anyopaque, history: []const u8, output: []u8, written: *usize, block_start: usize, position: Count, distance: usize, length: usize) Error!void,
};

/// The size of the frame header once its first five bytes are present,
/// which the streaming decoder needs to know how many more to gather.
pub fn frameHeaderSize(version: Version, prefix: []const u8) Error!usize {
    if (version == .v01 or version == .v02 or version == .v03) {
        if (prefix.len < 4) return error.TruncatedFrame;
        return 4;
    }
    if (prefix.len < 5) return error.TruncatedFrame;
    const descriptor = prefix[4];
    if (version == .v04 or version == .v05) return 5;
    if (version == .v06) return 5 + content_size_sizes_v06[descriptor >> 6];
    const dictionary_id_size = dictionary_id_sizes[descriptor & 3];
    const single_segment = descriptor & 0x20 != 0;
    var content_size_size = content_size_sizes[descriptor >> 6];
    if (single_segment and content_size_size == 0) content_size_size = 1;
    return 5 + @as(usize, @intFromBool(!single_segment)) + dictionary_id_size + content_size_size;
}

/// The header of one block of a legacy frame.
pub const BlockHeader = struct {
    kind: enum { compressed, raw, repeated, end },
    /// The bytes that follow the header, which a block of one repeated
    /// byte reduces to one and an end mark to none. For those two, and for
    /// a raw block, this is also the size of the block's output.
    size: usize,
};

/// Parse the three-byte header of a block. A raw or compressed block of
/// size zero ends a frame before 0.7.
pub fn parseBlockHeader(version: Version, bytes: []const u8) Error!BlockHeader {
    const first = bytes[0];
    const size = @as(usize, bytes[2]) | (@as(usize, bytes[1]) << 8) | (@as(usize, first & 0x3F) << 16);
    const kind: @TypeOf(@as(BlockHeader, undefined).kind) = @enumFromInt(first >> 6);
    // Only the end mark uses the full width of the size field, for its
    // checksum. Every block fits in 128 KiB.
    if (kind != .end and size > block_size_max) return error.CorruptFrame;
    if (kind == .end or (version != .v07 and size == 0 and kind != .repeated)) {
        return .{ .kind = .end, .size = size };
    }
    return .{ .kind = kind, .size = size };
}

/// Parse the frame header of a 0.7 frame. A frame shorter than its header
/// is truncated.
pub fn frameHeader(frame: []const u8) Error!FrameHeader {
    return frameHeaderOf(.v07, frame);
}

pub fn frameHeaderOf(version: Version, frame: []const u8) Error!FrameHeader {
    if (version == .v01 or version == .v02 or version == .v03) {
        // A magic number and nothing else.
        if (frame.len < 4) return error.TruncatedFrame;
        return .{ .content_size = null, .dictionary_id = 0, .checksum = false, .size = 4, .window_size = null };
    }
    if (frame.len < 5) return error.TruncatedFrame;
    const descriptor = frame[4];
    if (version == .v04 or version == .v05) {
        // Four bits of window logarithm and four reserved bits.
        if (descriptor >> 4 != 0) return error.CorruptFrame;
        const window_log = @as(u32, descriptor & 0xF) + 11;
        if (window_log > window_log_max) return error.CorruptFrame;
        return .{
            .content_size = null,
            .dictionary_id = 0,
            .checksum = false,
            .size = 5,
            .window_size = @as(usize, 1) << @intCast(window_log),
        };
    }
    if (version == .v06) {
        // Four bits of window logarithm, one reserved bit and the size of
        // the content size field.
        if (descriptor & 0x20 != 0) return error.CorruptFrame;
        const window_log = @as(u32, descriptor & 0xF) + 12;
        if (window_log > window_log_max) return error.CorruptFrame;
        const content_size_size = content_size_sizes_v06[descriptor >> 6];
        const size = @as(usize, 5) + content_size_size;
        if (frame.len < size) return error.TruncatedFrame;
        const content_size: ?u64 = switch (content_size_size) {
            0 => null,
            1 => frame[5],
            2 => @as(u64, std.mem.readInt(u16, frame[5..7], .little)) + 256,
            8 => std.mem.readInt(u64, frame[5..13], .little),
            else => unreachable,
        };
        return .{
            .content_size = content_size,
            .dictionary_id = 0,
            .checksum = false,
            .size = size,
            .window_size = @as(usize, 1) << @intCast(window_log),
        };
    }
    // The reserved bit must be zero.
    if (descriptor & 0x08 != 0) return error.CorruptFrame;
    const dictionary_id_size = dictionary_id_sizes[descriptor & 3];
    const single_segment = descriptor & 0x20 != 0;
    var content_size_size = content_size_sizes[descriptor >> 6];
    // A single segment without a size field carries one byte of it.
    if (single_segment and content_size_size == 0) content_size_size = 1;
    const size = @as(usize, 5) + @intFromBool(!single_segment) + dictionary_id_size + content_size_size;
    if (frame.len < size) return error.TruncatedFrame;

    var pos: usize = 5;
    var window_size: usize = 0;
    if (!single_segment) {
        const window_log = @as(u32, frame[pos] >> 3) + 10;
        if (window_log > window_log_max) return error.CorruptFrame;
        // A tenth of a percent of the base per unit of the mantissa.
        const base = @as(usize, 1) << @intCast(window_log);
        window_size = base + (base >> 3) * (frame[pos] & 7);
        pos += 1;
    }
    const dictionary_id: u32 = switch (dictionary_id_size) {
        0 => 0,
        1 => frame[pos],
        2 => std.mem.readInt(u16, frame[pos..][0..2], .little),
        4 => std.mem.readInt(u32, frame[pos..][0..4], .little),
        else => unreachable,
    };
    pos += dictionary_id_size;
    const content_size: ?u64 = switch (content_size_size) {
        0 => null,
        1 => frame[pos],
        2 => @as(u64, std.mem.readInt(u16, frame[pos..][0..2], .little)) + 256,
        4 => std.mem.readInt(u32, frame[pos..][0..4], .little),
        8 => std.mem.readInt(u64, frame[pos..][0..8], .little),
        else => unreachable,
    };
    return .{
        .content_size = content_size,
        .dictionary_id = dictionary_id,
        .checksum = descriptor & 0x04 != 0,
        .single_segment = single_segment,
        .size = size,
        .window_size = if (single_segment) content_size.? else window_size,
    };
}

pub fn isFormattedDictionary(version: Version, dictionary: []const u8) bool {
    if (dictionary.len < 8) return false;
    return std.mem.readInt(u32, dictionary[0..4], .little) == dictionaryMagic(version);
}

/// Backward bit reader for entropy streams. The highest set bit of the
/// last byte is an end mark; the stream starts below it and is read
/// towards the first byte, most significant bit first.
const ll_bits = [36]u6{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 3, 3, 4, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16 };
const ll_base = [36]u32{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 18, 20, 22, 24, 28, 32, 40, 48, 64, 0x80, 0x100, 0x200, 0x400, 0x800, 0x1000, 0x2000, 0x4000, 0x8000, 0x10000 };
const ll_default = [36]i16{ 4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1, -1, -1, -1, -1 };

const ml_bits = [53]u6{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16 };
const ml_base = [53]u32{ 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 37, 39, 41, 43, 47, 51, 59, 67, 83, 99, 0x83, 0x103, 0x203, 0x403, 0x803, 0x1003, 0x2003, 0x4003, 0x8003, 0x10003 };
const ml_default = [53]i16{ 1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1, -1, -1 };

/// Smallest match of a 0.5 frame.
const match_min_05: usize = 4;
/// Base offset of each offset code of a 0.5 frame. Codes above 26 are not
/// produced by an encoder and take 26 bits.
const of_base05 = [32]u32{ 1, 1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536, 131072, 262144, 524288, 1048576, 2097152, 4194304, 8388608, 16777216, 33554432, 1, 1, 1, 1, 1 };
/// Symbol counts of the sequence tables of a 0.5 frame. A literal length
/// and a match length equal to the last symbol continue in the table of
/// long lengths.
const ll_symbols_05: usize = 64;
const ml_symbols_05: usize = 128;

/// Translate the code of a sequence table of a 0.4 frame into the code of
/// the table reader.
fn tableKind04(code: u8) u2 {
    return if (code == 1) 0 else if (code == 2) 1 else 3;
}

/// Read a long length of a 0.4 frame: three bytes, least significant
/// first.
fn longLength04(dumps: []const u8, pos: *usize) Error!usize {
    if (dumps.len - pos.* < 3) return error.CorruptFrame;
    const value: usize = @as(usize, dumps[pos.*]) | (@as(usize, dumps[pos.* + 1]) << 8) | (@as(usize, dumps[pos.* + 2]) << 16);
    pos.* += 3;
    return value;
}

/// Read a long length of a 0.5 frame from the table of long lengths.
fn longLength(dumps: []const u8, pos: *usize) Error!usize {
    {
        if (dumps.len - pos.* < 2) return error.CorruptFrame;
        var value: usize = @as(usize, dumps[pos.*]) | (@as(usize, dumps[pos.* + 1]) << 8);
        pos.* += 2;
        if (value & 1 != 0) {
            {
                if (dumps.len - pos.* < 1) return error.CorruptFrame;
                value += @as(usize, dumps[pos.*]) << 16;
                pos.* += 1;
            }
        }
        return value >> 1;
    }
}

const of_base = [29]u32{ 0, 1, 1, 5, 0xD, 0x1D, 0x3D, 0x7D, 0xFD, 0x1FD, 0x3FD, 0x7FD, 0xFFD, 0x1FFD, 0x3FFD, 0x7FFD, 0xFFFD, 0x1FFFD, 0x3FFFD, 0x7FFFD, 0xFFFFD, 0x1FFFFD, 0x3FFFFD, 0x7FFFFD, 0xFFFFFD, 0x1FFFFFD, 0x3FFFFFD, 0x7FFFFFD, 0xFFFFFFD };
const of_default = [29]i16{ 1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1 };

/// Most bits of state in a sequence table. The tables of 0.5 have ten.
const sequence_table_log: u5 = 10;

/// Workspace and entropy state of one frame of format `version`. Its size
/// comes from the literal buffer and the tables, so allocate it rather
/// than placing it on the stack. Start from `.{}` or from `loadDictionary`.
pub fn DecoderOf(comptime version: Version) type {
    return struct {
        const Self = @This();

        literals: [block_size_max]u8 = undefined,
        literal_len: usize = 0,
        huffman: HuffmanTable = undefined,
        /// Whether `huffman` holds the table of an earlier block.
        huffman_loaded: bool = false,
        /// Whether the sequence tables hold those of an earlier block.
        sequences_loaded: bool = false,
        ll: FseTable(sequence_table_log) = undefined,
        ml: FseTable(sequence_table_log) = undefined,
        of: FseTable(sequence_table_log) = undefined,
        weights: FseTable(12) = undefined,
        rep: [3]usize = .{ 1, 4, 8 },
        /// Content that precedes the frame as match history.
        dictionary: []const u8 = &.{},
        dictionary_loaded: bool = false,
        /// Whether the dictionary is in the 0.7 format and carries tables.
        dictionary_tables: bool = false,
        dictionary_id: u32 = 0,
        /// Set by `decodedSize`: decode to validate the frame and measure its
        /// output without writing it.
        count_only: bool = false,
        /// Set by the streaming decoder, which decodes one block at a time
        /// into a buffer that holds no history and takes the bytes of a
        /// match from this source instead.
        match_source: ?MatchSource = null,
        /// Position of the current block in the output of the whole frame.
        committed: Count = 0,
        block_start: usize = 0,
        /// The checksum flag, the declared size and the maximum back-reference
        /// distance of the frame being decoded. The formats before 0.4 state
        /// no window.
        frame_checksum: bool = false,
        frame_content_size: ?u64 = null,
        frame_window: ?u64 = null,
        /// Skip the comparison of the checksum, which is still parsed.
        ignore_checksum: bool = false,
        /// Room the output may take, in bytes.
        capacity: usize = 0,

        /// Use `dictionary` as the history of the frames decoded next. A
        /// dictionary in the 0.7 format also provides entropy tables and
        /// repeat offsets; any other byte sequence is plain history.
        pub fn loadDictionary(self: *Self, dictionary: []const u8) Error!void {
            var loaded: Self = .{};
            // The formats before 0.4 have no dictionary and ignore one.
            if (version == .v01 or version == .v02 or version == .v03) {
                self.* = loaded;
                return;
            }
            // Without a dictionary a frame that names one reports `NeedDictionary`.
            if (dictionary.len == 0) {
                self.* = loaded;
                return;
            }
            if (isFormattedDictionary(version, dictionary)) {
                // The 0.7 format stores its dictionary ID after the magic and
                // its repeat offsets after the tables.
                var pos: usize = if (version == .v07) 8 else 4;
                var used: usize = 0;
                try readHuffman(version, &loaded.huffman, &loaded.weights, dictionary[pos..], &used);
                pos += used;
                if (version == .v05) {
                    pos += try loaded.readSequenceTable05(&loaded.of, 3, 5, of_base05.len - 1, 9, dictionary[pos..]);
                    pos += try loaded.readSequenceTable05(&loaded.ml, 3, 7, ml_symbols_05 - 1, 10, dictionary[pos..]);
                    pos += try loaded.readSequenceTable05(&loaded.ll, 3, 6, ll_symbols_05 - 1, 10, dictionary[pos..]);
                } else {
                    pos += try loaded.readSequenceTable(&loaded.of, 3, &of_default, 5, of_base.len - 1, 8, dictionary[pos..]);
                    pos += try loaded.readSequenceTable(&loaded.ml, 3, &ml_default, 6, ml_base.len - 1, 9, dictionary[pos..]);
                    pos += try loaded.readSequenceTable(&loaded.ll, 3, &ll_default, 6, ll_base.len - 1, 9, dictionary[pos..]);
                }
                if (version == .v07) {
                    if (dictionary.len - pos < 12) return error.CorruptFrame;
                    for (&loaded.rep, 0..) |*offset, index| {
                        offset.* = std.mem.readInt(u32, dictionary[pos + 4 * index ..][0..4], .little);
                        if (offset.* == 0 or offset.* >= dictionary.len - 8) return error.CorruptFrame;
                    }
                    pos += 12;
                    loaded.dictionary_id = std.mem.readInt(u32, dictionary[4..8], .little);
                }
                loaded.huffman_loaded = true;
                loaded.sequences_loaded = true;
                loaded.dictionary_tables = true;
                loaded.dictionary = dictionary[pos..];
            } else {
                loaded.dictionary = dictionary;
            }
            loaded.dictionary_loaded = true;
            self.* = loaded;
        }

        /// Decode the frame at the start of `frame`. A frame that names a
        /// dictionary needs the dictionary of that ID loaded first.
        pub fn decode(self: *Self, frame: []const u8, output: []u8) Error!Result {
            self.capacity = output.len;
            return self.decodeFrame(frame, output, block_size_max);
        }

        /// Validate the frame at the start of `frame` and measure its output
        /// without writing it. A frame whose output would exceed `limit` bytes
        /// reports `OutputTooSmall`.
        pub fn decodedSize(self: *Self, frame: []const u8, limit: usize) Error!Result {
            return self.decodedSizeWithBlockLimit(frame, limit, block_size_max);
        }

        pub fn decodedSizeWithBlockLimit(self: *Self, frame: []const u8, limit: usize, max_block_size: usize) Error!Result {
            self.count_only = true;
            self.capacity = limit;
            defer self.count_only = false;
            return self.decodeFrame(frame, &.{}, max_block_size);
        }

        /// Start the frame whose header is `header`: reset the state a frame
        /// starts with and check that it names the dictionary loaded, if
        /// any. `decode` and the streaming decoder call this before the
        /// first block.
        pub fn beginFrame(self: *Self, header: FrameHeader) Error!void {
            const dictionary = self.dictionary;
            const dictionary_id = self.dictionary_id;
            const count_only = self.count_only;
            const capacity = self.capacity;
            const ignore_checksum = self.ignore_checksum;
            const match_source = self.match_source;
            var loaded: Self = .{
                .dictionary = dictionary,
                .dictionary_loaded = self.dictionary_loaded,
                .dictionary_tables = self.dictionary_tables,
                .dictionary_id = dictionary_id,
                .count_only = count_only,
                .capacity = capacity,
                .ignore_checksum = ignore_checksum,
                .match_source = match_source,
                .frame_checksum = header.checksum,
                .frame_content_size = header.content_size,
                .frame_window = header.window_size,
            };
            if (version == .v07 and self.dictionary_tables) {
                // The dictionary's tables and repeat offsets start each frame.
                loaded.huffman = self.huffman;
                loaded.huffman_loaded = true;
                loaded.ll = self.ll;
                loaded.ml = self.ml;
                loaded.of = self.of;
                loaded.sequences_loaded = true;
                loaded.rep = self.rep;
            }
            if (version != .v07 and self.dictionary_tables) {
                // A 0.5 or 0.6 dictionary lends its tables to the first block only.
                loaded.huffman = self.huffman;
                loaded.huffman_loaded = true;
                loaded.ll = self.ll;
                loaded.ml = self.ml;
                loaded.of = self.of;
                loaded.sequences_loaded = true;
            }
            self.* = loaded;
            if (header.dictionary_id != 0) {
                if (!self.dictionary_loaded) return error.NeedDictionary;
                if (dictionary_id != header.dictionary_id) return error.DictionaryMismatch;
            }
        }

        /// Check the end of a frame of `output_len` bytes. A frame of 0.7
        /// stores 22 bits of XXH64 of its output in its end mark: `actual`
        /// is the value hashed from the output, or null to skip the
        /// comparison, and `expected` the one read.
        pub fn endFrame(self: *Self, output_len: Count, actual: ?u32, expected: u32) Error!void {
            if (version == .v07 and self.frame_checksum and !self.ignore_checksum) {
                if (actual) |value| {
                    if (value != expected) return error.ChecksumMismatch;
                }
            }
            if (version == .v07) {
                if (self.frame_content_size) |size| {
                    if (output_len != size) return error.SizeMismatch;
                }
            }
        }

        fn decodeFrame(self: *Self, frame: []const u8, output: []u8, max_block_size: usize) Error!Result {
            const header = try frameHeaderOf(version, frame);
            try self.beginFrame(header);
            const content_size = header.content_size orelse 0;
            if (version == .v07 and content_size > self.capacity) return error.OutputTooSmall;
            var input_pos: usize = header.size;
            var output_pos: usize = 0;
            while (true) {
                if (frame.len - input_pos < 3) return error.TruncatedFrame;
                const block = try parseBlockHeader(version, frame[input_pos..][0..3]);
                input_pos += 3;
                if (block.kind == .end) {
                    // The end mark of a 0.7 frame carries the checksum in its low 22 bits.
                    var checksum: ?u32 = null;
                    if (version == .v07 and header.checksum and !self.count_only and !self.ignore_checksum) {
                        checksum = @intCast((std.hash.XxHash64.hash(0, output[0..output_pos]) >> 11) & 0x3F_FFFF);
                    }
                    try self.endFrame(output_pos, checksum, @intCast(block.size));
                    return .{ .input_read = input_pos, .output_written = output_pos };
                }
                try block_limit.admit(block.size, max_block_size);
                switch (block.kind) {
                    // Compressed block.
                    .compressed => {
                        if (block.size > frame.len - input_pos) return error.TruncatedFrame;
                        const before = output_pos;
                        output_pos += try self.decodeBlock(frame[input_pos..][0..block.size], output, output_pos);
                        // No block decodes to more than the block size limit,
                        // which keeps the block buffer of a stream bounded.
                        try block_limit.validateDecoded(output_pos - before, block_size_max, max_block_size);
                        input_pos += block.size;
                    },
                    // Raw block.
                    .raw => {
                        if (block.size > frame.len - input_pos) return error.TruncatedFrame;
                        if (block.size > self.capacity - output_pos) return error.OutputTooSmall;
                        if (!self.count_only) @memcpy(output[output_pos..][0..block.size], frame[input_pos..][0..block.size]);
                        output_pos += block.size;
                        input_pos += block.size;
                    },
                    // Block of one repeated byte. Frames before 0.7 do not use it.
                    .repeated => {
                        if (version != .v07) return error.CorruptFrame;
                        if (frame.len - input_pos < 1) return error.TruncatedFrame;
                        if (block.size > self.capacity - output_pos) return error.OutputTooSmall;
                        if (!self.count_only) @memset(output[output_pos..][0..block.size], frame[input_pos]);
                        output_pos += block.size;
                        input_pos += 1;
                    },
                    .end => unreachable,
                }
            }
        }

        /// Decode one compressed block of a frame started with `beginFrame`
        /// into `output` from `start`, and return the size of the block.
        pub fn decodeBlockInto(self: *Self, src: []const u8, output: []u8, start: usize) Error!usize {
            self.block_start = start;
            return self.decodeBlock(src, output, start);
        }

        /// Decode one compressed block into `output` from `start`, which is
        /// also the position the whole frame has reached. Returns the size of
        /// the block.
        fn decodeBlock(self: *Self, src: []const u8, output: []u8, start: usize) Error!usize {
            const literals_size = switch (version) {
                .v01 => try self.decodeLiterals01(src),
                .v02, .v03, .v04 => try self.decodeLiterals04(src),
                else => try self.decodeLiterals(src),
            };
            return self.decodeSequences(src[literals_size..], output, start);
        }

        /// Decode the literals at the start of a compressed block into
        /// `literals` and return the bytes they take.
        fn decodeLiterals(self: *Self, src: []const u8) Error!usize {
            if (src.len < 3) return error.CorruptFrame;
            const size_id = (src[0] >> 4) & 3;
            switch (src[0] >> 6) {
                // Huffman compressed.
                0 => {
                    if (src.len < 5) return error.CorruptFrame;
                    var header_size: usize = 3;
                    var single_stream = false;
                    var lit_size: usize = 0;
                    var lit_csize: usize = 0;
                    switch (size_id) {
                        0, 1 => {
                            single_stream = src[0] & 0x10 != 0;
                            lit_size = (@as(usize, src[0] & 15) << 6) | (src[1] >> 2);
                            lit_csize = (@as(usize, src[1] & 3) << 8) | src[2];
                        },
                        2 => {
                            header_size = 4;
                            lit_size = (@as(usize, src[0] & 15) << 10) | (@as(usize, src[1]) << 2) | (src[2] >> 6);
                            lit_csize = (@as(usize, src[2] & 63) << 8) | src[3];
                        },
                        else => {
                            header_size = 5;
                            lit_size = (@as(usize, src[0] & 15) << 14) | (@as(usize, src[1]) << 6) | (src[2] >> 2);
                            lit_csize = (@as(usize, src[2] & 3) << 16) | (@as(usize, src[3]) << 8) | src[4];
                        },
                    }
                    if (lit_size > block_size_max) return error.CorruptFrame;
                    if (lit_csize + header_size > src.len) return error.CorruptFrame;
                    const stream = src[header_size..][0..lit_csize];
                    const literals = self.literals[0..lit_size];
                    var table_size: usize = 0;
                    try readHuffman(version, &self.huffman, &self.weights, stream, &table_size);
                    if (single_stream) {
                        if (table_size >= stream.len) return error.TruncatedFrame;
                        try decodeHuffmanStream(&self.huffman, stream[table_size..], literals);
                    } else {
                        // Four streams never carry a literal count they cannot
                        // split, nor more bytes than the literals.
                        if (lit_size == 0 or lit_csize >= lit_size) return error.CorruptFrame;
                        try decodeHuffmanStreams(&self.huffman, stream[table_size..], literals);
                    }
                    self.huffman_loaded = true;
                    self.literal_len = lit_size;
                    return lit_csize + header_size;
                },
                // Literals compressed with the table of an earlier block.
                1 => {
                    if (size_id != 1) return error.CorruptFrame;
                    if (!self.huffman_loaded) return error.CorruptFrame;
                    const lit_size = (@as(usize, src[0] & 15) << 6) | (src[1] >> 2);
                    const lit_csize = (@as(usize, src[1] & 3) << 8) | src[2];
                    if (lit_csize + 3 > src.len) return error.CorruptFrame;
                    try decodeHuffmanStream(&self.huffman, src[3..][0..lit_csize], self.literals[0..lit_size]);
                    self.literal_len = lit_size;
                    return lit_csize + 3;
                },
                // Raw literals.
                2 => {
                    var header_size: usize = 1;
                    var lit_size: usize = src[0] & 31;
                    switch (size_id) {
                        2 => {
                            header_size = 2;
                            lit_size = (@as(usize, src[0] & 15) << 8) | src[1];
                        },
                        3 => {
                            header_size = 3;
                            lit_size = (@as(usize, src[0] & 15) << 16) | (@as(usize, src[1]) << 8) | src[2];
                        },
                        else => {},
                    }
                    if (lit_size + header_size > src.len) return error.CorruptFrame;
                    @memcpy(self.literals[0..lit_size], src[header_size..][0..lit_size]);
                    self.literal_len = lit_size;
                    return lit_size + header_size;
                },
                // One repeated literal.
                else => {
                    var header_size: usize = 1;
                    var lit_size: usize = src[0] & 31;
                    switch (size_id) {
                        2 => {
                            header_size = 2;
                            lit_size = (@as(usize, src[0] & 15) << 8) | src[1];
                        },
                        3 => {
                            if (src.len < 4) return error.CorruptFrame;
                            header_size = 3;
                            lit_size = (@as(usize, src[0] & 15) << 16) | (@as(usize, src[1]) << 8) | src[2];
                        },
                        else => {},
                    }
                    if (lit_size > block_size_max) return error.CorruptFrame;
                    @memset(self.literals[0..lit_size], src[header_size]);
                    self.literal_len = lit_size;
                    return header_size + 1;
                },
            }
        }

        /// Read one sequence table. `kind` selects the predefined, repeated,
        /// reused or compressed form.
        fn readSequenceTable(self: *Self, table: *FseTable(sequence_table_log), kind: u2, default: []const i16, default_log: u5, max_symbol: usize, max_log: u5, src: []const u8) Error!usize {
            switch (kind) {
                0 => {
                    table.* = try FseTable(sequence_table_log).build(default, default_log);
                    return 0;
                },
                1 => {
                    if (src.len == 0) return error.TruncatedFrame;
                    if (src[0] > max_symbol) return error.CorruptFrame;
                    table.* = FseTable(sequence_table_log).repeated(src[0]);
                    return 1;
                },
                2 => {
                    if (!self.sequences_loaded) return error.CorruptFrame;
                    return 0;
                },
                else => {
                    var norm: [53]i16 = undefined;
                    var used: usize = 0;
                    const counts = try readNormalizedCounts(src, &norm, max_symbol, &used);
                    if (counts.log > max_log) return error.CorruptFrame;
                    table.* = try FseTable(sequence_table_log).build(norm[0 .. counts.max_symbol + 1], counts.log);
                    return used;
                },
            }
        }

        /// Decode the literals at the start of a compressed block of a 0.2,
        /// 0.3 or 0.4 frame into `literals` and return the bytes they take.
        /// The type of the section is in the low two bits of its first byte.
        fn decodeLiterals04(self: *Self, src: []const u8) Error!usize {
            if (src.len < 3) return error.CorruptFrame;
            // The three-byte header of the raw and repeated forms, which
            // the compressed form extends by two bytes.
            const header: u32 = @as(u32, src[0]) | @as(u32, src[1]) << 8 | @as(u32, src[2]) << 16;
            switch (header & 3) {
                // Huffman literals: a five-byte header holds the sizes of
                // the literals and of the stream, 19 bits each.
                0 => {
                    if (src.len < 5) return error.CorruptFrame;
                    const lit_size = (header & 0x1F_FFFF) >> 2;
                    const lit_csize: usize = @as(usize, std.mem.readInt(u24, src[2..5], .little)) >> 5;
                    if (lit_size > block_size_max) return error.CorruptFrame;
                    if (lit_csize + 5 > src.len) return error.CorruptFrame;
                    const stream = src[5..][0..lit_csize];
                    const literals = self.literals[0..lit_size];
                    if (lit_size == 0) return error.CorruptFrame;
                    // A stream as long as the literals holds them unchanged
                    // and a stream of one byte repeats that byte.
                    if (lit_csize == lit_size) {
                        @memcpy(literals, stream);
                    } else if (lit_csize == 1) {
                        @memset(literals, stream[0]);
                    } else {
                        if (lit_csize > lit_size) return error.CorruptFrame;
                        var table_size: usize = 0;
                        try readHuffman(version, &self.huffman, &self.weights, stream, &table_size);
                        try decodeHuffmanStreams(&self.huffman, stream[table_size..], literals);
                    }
                    self.literal_len = lit_size;
                    return lit_csize + 5;
                },
                // Raw literals: a three-byte header holds a 22-bit size.
                1 => {
                    const lit_size = (header & 0xFF_FFFF) >> 2;
                    if (lit_size + 3 > src.len) return error.CorruptFrame;
                    @memcpy(self.literals[0..lit_size], src[3..][0..lit_size]);
                    self.literal_len = lit_size;
                    return lit_size + 3;
                },
                // One repeated literal: a three-byte header and the byte.
                2 => {
                    const lit_size = (header & 0xFF_FFFF) >> 2;
                    if (src.len < 4) return error.CorruptFrame;
                    if (lit_size > block_size_max) return error.CorruptFrame;
                    @memset(self.literals[0..lit_size], src[3]);
                    self.literal_len = lit_size;
                    return 4;
                },
                else => return error.CorruptFrame,
            }
        }

        /// Decode the literals at the start of a compressed block of a 0.1
        /// frame into `literals` and return the bytes they take. The
        /// section starts with a block header of its own.
        fn decodeLiterals01(self: *Self, src: []const u8) Error!usize {
            if (src.len < 3) return error.CorruptFrame;
            const first = src[0];
            const size = @as(usize, src[2]) | @as(usize, src[1]) << 8 | @as(usize, first & 7) << 16;
            // A block of one repeated byte holds that byte alone, and its
            // header counts the literals it produces.
            const body_size = if (first >> 6 == 2) 1 else size;
            if (body_size > src.len - 3) return error.CorruptFrame;
            const body = src[3..][0..body_size];
            switch (first >> 6) {
                // Huffman literals: a two-byte size, three more bits of it
                // in the block header, and four streams that take turns at
                // every fourth symbol.
                0 => {
                    if (size <= 3) return error.CorruptFrame;
                    const lit_size = @as(usize, body[1]) | @as(usize, body[0]) << 8 | @as(usize, (first >> 3) & 7) << 16;
                    if (lit_size > block_size_max) return error.CorruptFrame;
                    const stream = body[2..];
                    const literals = self.literals[0..lit_size];
                    var table_size: usize = 0;
                    try readHuffman(version, &self.huffman, &self.weights, stream, &table_size);
                    try decodeHuffmanStreams01(&self.huffman, stream[table_size..], literals);
                    self.literal_len = lit_size;
                    return size + 3;
                },
                // Raw literals.
                1 => {
                    if (size > block_size_max) return error.CorruptFrame;
                    @memcpy(self.literals[0..size], body);
                    self.literal_len = size;
                    return size + 3;
                },
                // One repeated literal.
                2 => {
                    if (size > block_size_max) return error.CorruptFrame;
                    @memset(self.literals[0..size], body[0]);
                    self.literal_len = size;
                    return body_size + 3;
                },
                else => return error.CorruptFrame,
            }
        }

        /// Decode the sequences of a compressed block of a 0.1 to 0.4 frame,
        /// which follow its literals, into `output` from `start`. Returns
        /// the size of the block.
        fn decodeSequences04(self: *Self, src: []const u8, output: []u8, start: usize) Error!usize {
            if (src.len < 2) return error.TruncatedFrame;
            var pos: usize = 0;
            var sequence_count: usize = std.mem.readInt(u16, src[0..2], .little);
            pos += 2;
            if (sequence_count == 0) {
                if (self.literal_len > self.capacity - start) return error.OutputTooSmall;
                if (!self.count_only) @memcpy(output[start..][0..self.literal_len], self.literals[0..self.literal_len]);
                return self.literal_len;
            }
            // The descriptor selects the tables and the size of the table of
            // long lengths, which follows it.
            if (src.len - pos < 2) return error.TruncatedFrame;
            const descriptor = src[pos];
            var dumps_len: usize = src[pos + 1];
            if (descriptor & 2 != 0) {
                if (src.len - pos < 3) return error.TruncatedFrame;
                dumps_len = @as(usize, src[pos + 1]) << 8 | src[pos + 2];
                pos += 3;
            } else {
                dumps_len |= @as(usize, descriptor & 1) << 8;
                pos += 2;
            }
            if (dumps_len > src.len - pos) return error.TruncatedFrame;
            const dumps = src[pos..][0..dumps_len];
            pos += dumps_len;
            // At least three bytes of stream follow the tables.
            if (src.len - pos < 3) return error.TruncatedFrame;
            // The tables of 0.4 use the block type codes: 1 is a flat
            // table, 2 one repeated symbol and anything else normalized
            // counts.
            pos += try self.readSequenceTable05(&self.ll, tableKind04(descriptor >> 6), 6, ll_symbols_05 - 1, 10, src[pos..]);
            pos += try self.readSequenceTable05(&self.of, tableKind04((descriptor >> 4) & 3), 5, of_base05.len - 1, 9, src[pos..]);
            pos += try self.readSequenceTable05(&self.ml, tableKind04((descriptor >> 2) & 3), 7, ml_symbols_05 - 1, 10, src[pos..]);

            var bits = try BitReader.init(src[pos..]);
            var state_ll: u16 = @intCast(try bits.read(self.ll.log));
            var state_of: u16 = @intCast(try bits.read(self.of.log));
            var state_ml: u16 = @intCast(try bits.read(self.ml.log));
            var dump_pos: usize = 0;
            // The offset of the previous sequence and the one to repeat.
            // The formats before 0.4 start with the offsets 1 and 0, except
            // for 0.3, and 0.4 starts with 4 for both.
            var sequence_offset: usize = if (version == .v03 or version == .v04) 4 else 0;
            var repeat_offset: usize = if (version == .v03 or version == .v04) 4 else 1;
            var out: usize = start;
            var lit: usize = 0;
            while (sequence_count > 0) {
                sequence_count -= 1;

                // Every symbol of 0.4 is followed at once by the bits of its
                // state update, those of the last sequence included. A
                // length of 63 or 127 continues in the table of long
                // lengths: one byte below 255, or three bytes.
                var lit_length: usize = self.ll.entries[state_ll].symbol;
                const repeat = if (lit_length != 0) sequence_offset else repeat_offset;
                try self.ll.update(&state_ll, &bits);
                if (lit_length == ll_symbols_05 - 1) {
                    if (dump_pos >= dumps.len) return error.CorruptFrame;
                    const add = dumps[dump_pos];
                    dump_pos += 1;
                    if (add < 255) {
                        lit_length += add;
                    } else {
                        lit_length = try longLength04(dumps, &dump_pos);
                    }
                }

                // Offset code 0 repeats an offset. Any other code adds its
                // bits to a power of two.
                const of_code = self.of.entries[state_of].symbol;
                try self.of.update(&state_of, &bits);
                const offset_base: usize = if (version == .v01)
                    @as(usize, 1) << @intCast(of_code -| 1)
                else
                    of_base05[of_code];
                var offset: usize = offset_base + try bits.read(@intCast(of_code -| 1));
                if (of_code == 0) offset = repeat;
                // 0.4 keeps the offset to repeat when a sequence with
                // literals takes a new offset; the earlier formats always
                // make the offset of the sequence the one to repeat.
                if (version != .v04 or of_code != 0 or lit_length == 0) repeat_offset = sequence_offset;

                var match_length: usize = self.ml.entries[state_ml].symbol;
                try self.ml.update(&state_ml, &bits);
                if (match_length == ml_symbols_05 - 1) {
                    if (dump_pos >= dumps.len) return error.CorruptFrame;
                    const add = dumps[dump_pos];
                    dump_pos += 1;
                    if (add < 255) {
                        match_length += add;
                    } else {
                        match_length = try longLength04(dumps, &dump_pos);
                    }
                }
                match_length += match_min_05;

                sequence_offset = offset;
                try self.executeSequence(output, &out, &lit, lit_length, match_length, offset);
            }
            // The stream of 0.4 ends with the state updates of its last
            // sequence and must be consumed exactly.
            if (bits.remaining != 0) return error.CorruptFrame;
            // The tables of a block of a 0.4 frame do not carry over.
            self.huffman_loaded = false;
            self.sequences_loaded = false;

            const last = self.literal_len - lit;
            if (last > self.capacity - out) return error.OutputTooSmall;
            if (!self.count_only) @memcpy(output[out..][0..last], self.literals[lit..][0..last]);
            return out + last - start;
        }

        /// Copy the literals and the match of one sequence to `output` at
        /// `out`, taking the literals from `lit`. A match may start in the
        /// dictionary and continue at the start of the frame, but cannot reach
        /// before the dictionary.
        fn executeSequence(self: *Self, output: []u8, out: *usize, lit: *usize, lit_length: usize, match_length: usize, offset: usize) Error!void {
            if (lit_length > self.literal_len - lit.*) return error.CorruptFrame;
            // A frame of 0.1 or 0.2 can repeat the offset the block starts
            // with before any sequence sets it. The reference copies such a
            // match from its own position and returns whatever the output
            // buffer held.
            if (offset == 0) return error.CorruptFrame;
            // A declared window bounds the frame's own history once its
            // output reaches the window. Before that, a dictionary's content
            // is additional history and may be farther away; the dictionary
            // bound below already covers that case. The streaming decoder
            // enforces the same window through its history source.
            if (self.match_source == null) {
                if (self.frame_window) |window| {
                    const position = out.* + lit_length;
                    if (position >= window and @as(u64, offset) > window) return error.CorruptFrame;
                }
            }
            if (lit_length + match_length > self.capacity - out.*) return error.OutputTooSmall;
            if (!self.count_only) @memcpy(output[out.*..][0..lit_length], self.literals[lit.*..][0..lit_length]);
            out.* += lit_length;
            lit.* += lit_length;
            if (self.match_source) |source| {
                // The output holds one block, so the match comes from the
                // history the source keeps.
                var written = out.*;
                try source.copy(source.context, self.dictionary, output, &written, self.block_start, self.committed, offset, match_length);
                out.* = written;
                return;
            }
            const from_dictionary = offset -| out.*;
            if (from_dictionary > self.dictionary.len) return error.CorruptFrame;
            const in_dictionary = @min(from_dictionary, match_length);
            if (in_dictionary > 0 and !self.count_only) {
                const dictionary_start = self.dictionary.len - from_dictionary;
                @memcpy(output[out.*..][0..in_dictionary], self.dictionary[dictionary_start..][0..in_dictionary]);
            }
            if (in_dictionary < match_length and !self.count_only) {
                const match = out.* + in_dictionary - offset;
                for (in_dictionary..match_length) |i| output[out.* + i] = output[match + i];
            }
            out.* += match_length;
        }

        /// Read one sequence table of a 0.5 block. `kind` selects the flat
        /// table of `bits` bits, one repeated symbol, the tables of the
        /// dictionary, or normalized counts.
        fn readSequenceTable05(self: *Self, table: *FseTable(sequence_table_log), kind: u2, bits: u5, max_symbol: usize, max_log: u5, src: []const u8) Error!usize {
            switch (kind) {
                0 => {
                    table.* = FseTable(sequence_table_log).flat(bits);
                    return 0;
                },
                1 => {
                    if (src.len == 0) return error.TruncatedFrame;
                    if (src[0] > max_symbol) return error.CorruptFrame;
                    table.* = FseTable(sequence_table_log).repeated(src[0]);
                    return 1;
                },
                2 => {
                    if (!self.sequences_loaded) return error.CorruptFrame;
                    return 0;
                },
                else => {
                    var norm: [128]i16 = undefined;
                    var used: usize = 0;
                    const counts = try readNormalizedCounts(src, &norm, max_symbol, &used);
                    if (counts.log > max_log) return error.CorruptFrame;
                    table.* = try FseTable(sequence_table_log).build(norm[0 .. counts.max_symbol + 1], counts.log);
                    return used;
                },
            }
        }

        /// Decode the sequences of a compressed block of a 0.5 frame, which
        /// follow its literals, into `output` from `start`. Returns the size of
        /// the block.
        fn decodeSequences05(self: *Self, src: []const u8, output: []u8, start: usize) Error!usize {
            if (src.len == 0) return error.TruncatedFrame;
            var pos: usize = 0;
            var sequence_count: usize = src[pos];
            pos += 1;
            if (sequence_count == 0) {
                if (self.literal_len > self.capacity - start) return error.OutputTooSmall;
                if (!self.count_only) @memcpy(output[start..][0..self.literal_len], self.literals[0..self.literal_len]);
                return self.literal_len;
            }
            if (sequence_count >= 128) {
                if (src.len - pos < 1) return error.TruncatedFrame;
                sequence_count = ((sequence_count - 128) << 8) + src[pos];
                pos += 1;
            }
            // The descriptor selects the tables and the size of the table of long
            // lengths, which follows it.
            if (src.len - pos < 2) return error.TruncatedFrame;
            const descriptor = src[pos];
            var dumps_len: usize = src[pos + 1];
            if (descriptor & 2 != 0) {
                if (src.len - pos < 3) return error.TruncatedFrame;
                // The two bytes store the length most significant first.
                dumps_len = @as(usize, src[pos + 1]) << 8 | src[pos + 2];
                pos += 3;
            } else {
                dumps_len |= @as(usize, descriptor & 1) << 8;
                pos += 2;
            }
            if (dumps_len > src.len - pos) return error.TruncatedFrame;
            const dumps = src[pos..][0..dumps_len];
            pos += dumps_len;
            // At least three bytes of stream follow the tables.
            if (src.len - pos < 3) return error.TruncatedFrame;
            pos += try self.readSequenceTable05(&self.ll, @intCast(descriptor >> 6), 6, ll_symbols_05 - 1, 10, src[pos..]);
            pos += try self.readSequenceTable05(&self.of, @intCast((descriptor >> 4) & 3), 5, of_base05.len - 1, 9, src[pos..]);
            pos += try self.readSequenceTable05(&self.ml, @intCast((descriptor >> 2) & 3), 7, ml_symbols_05 - 1, 10, src[pos..]);

            var bits = try BitReader.init(src[pos..]);
            var state_ll: u16 = @intCast(try bits.read(self.ll.log));
            var state_of: u16 = @intCast(try bits.read(self.of.log));
            var state_ml: u16 = @intCast(try bits.read(self.ml.log));
            var dump_pos: usize = 0;
            // The offset of the previous sequence and the one to repeat.
            var sequence_offset: usize = 1;
            var repeat_offset: usize = 1;
            var out: usize = start;
            var lit: usize = 0;
            while (sequence_count > 0) {
                sequence_count -= 1;
                // The encoder does not write the bits of the state updates after
                // the last sequence, which no later sequence reads.
                const last = sequence_count == 0;

                // A length of 63 or 127 continues in the table of long lengths:
                // one byte below 255, or 255 and a two- or three-byte value whose
                // low bit tells whether the third byte is present.
                var lit_length: usize = self.ll.entries[state_ll].symbol;
                const repeat = if (lit_length != 0) sequence_offset else repeat_offset;
                if (lit_length == ll_symbols_05 - 1) {
                    if (dump_pos >= dumps.len) return error.CorruptFrame;
                    const add = dumps[dump_pos];
                    dump_pos += 1;
                    if (add < 255) {
                        lit_length += add;
                    } else {
                        lit_length = try longLength(dumps, &dump_pos);
                    }
                }

                // Offset code 0 repeats an offset. Any other code adds its bits
                // to a power of two.
                const of_code = self.of.entries[state_of].symbol;
                var offset: usize = of_base05[of_code] + try bits.read(@intCast(of_code -| 1));
                if (of_code == 0) offset = repeat;
                if (of_code != 0 or lit_length == 0) repeat_offset = sequence_offset;

                if (last) {
                    _ = self.of.updatePastEnd(&state_of, &bits);
                    _ = self.ll.updatePastEnd(&state_ll, &bits);
                } else {
                    try self.of.update(&state_of, &bits);
                    try self.ll.update(&state_ll, &bits);
                }
                var match_length: usize = self.ml.entries[state_ml].symbol;
                if (last) {
                    _ = self.ml.updatePastEnd(&state_ml, &bits);
                } else {
                    try self.ml.update(&state_ml, &bits);
                }
                if (match_length == ml_symbols_05 - 1) {
                    if (dump_pos >= dumps.len) return error.CorruptFrame;
                    const add = dumps[dump_pos];
                    dump_pos += 1;
                    if (add < 255) {
                        match_length += add;
                    } else {
                        match_length = try longLength(dumps, &dump_pos);
                    }
                }
                match_length += match_min_05;

                sequence_offset = offset;
                try self.executeSequence(output, &out, &lit, lit_length, match_length, offset);
            }
            // The tables of a block of a 0.5 frame do not carry over.
            self.huffman_loaded = false;
            self.sequences_loaded = false;

            const last = self.literal_len - lit;
            if (last > self.capacity - out) return error.OutputTooSmall;
            if (!self.count_only) @memcpy(output[out..][0..last], self.literals[lit..][0..last]);
            return out + last - start;
        }

        /// Decode the sequences of a compressed block, which follow its
        /// literals, into `output` from `start`. Matches may reach back into
        /// the earlier blocks of the frame. Returns the size of the block.
        fn decodeSequences(self: *Self, src: []const u8, output: []u8, start: usize) Error!usize {
            if (src.len == 0) return error.TruncatedFrame;
            if (version == .v01 or version == .v02 or version == .v03 or version == .v04) {
                return self.decodeSequences04(src, output, start);
            }
            if (version == .v05) return self.decodeSequences05(src, output, start);
            var pos: usize = 0;
            var sequence_count: usize = src[pos];
            pos += 1;
            if (sequence_count == 0) {
                if (self.literal_len > self.capacity - start) return error.OutputTooSmall;
                if (!self.count_only) @memcpy(output[start..][0..self.literal_len], self.literals[0..self.literal_len]);
                return self.literal_len;
            }
            if (sequence_count > 0x7F) {
                if (sequence_count == 0xFF) {
                    if (src.len - pos < 2) return error.TruncatedFrame;
                    sequence_count = @as(usize, std.mem.readInt(u16, src[pos..][0..2], .little)) + 0x7F00;
                    pos += 2;
                } else {
                    if (src.len - pos < 1) return error.TruncatedFrame;
                    sequence_count = ((sequence_count - 0x80) << 8) + src[pos];
                    pos += 1;
                }
            }
            // The descriptor and at least three bytes of stream follow.
            if (src.len - pos < 4) return error.TruncatedFrame;
            const descriptor = src[pos];
            pos += 1;
            pos += try self.readSequenceTable(&self.ll, @intCast(descriptor >> 6), &ll_default, 6, ll_base.len - 1, 9, src[pos..]);
            pos += try self.readSequenceTable(&self.of, @intCast((descriptor >> 4) & 3), &of_default, 5, of_base.len - 1, 8, src[pos..]);
            pos += try self.readSequenceTable(&self.ml, @intCast((descriptor >> 2) & 3), &ml_default, 6, ml_base.len - 1, 9, src[pos..]);

            var bits = try BitReader.init(src[pos..]);
            var state_ll: u16 = @intCast(try bits.read(self.ll.log));
            var state_of: u16 = @intCast(try bits.read(self.of.log));
            var state_ml: u16 = @intCast(try bits.read(self.ml.log));
            self.sequences_loaded = true;

            // Every block of a 0.6 frame starts with the initial repeat offsets.
            var rep: [3]usize = if (version == .v07) self.rep else .{ 1, 1, 1 };
            var out: usize = start;
            var lit: usize = 0;
            while (sequence_count > 0) {
                sequence_count -= 1;
                const ll_code = self.ll.entries[state_ll].symbol;
                const ml_code = self.ml.entries[state_ml].symbol;
                const of_code = self.of.entries[state_of].symbol;

                // Offset codes 0 and 1 select a repeat offset. A literal length
                // of zero swaps the first two of them.
                var offset: usize = 0;
                if (of_code != 0) offset = of_base[of_code] + try bits.read(@intCast(of_code));
                if (of_code <= 1) {
                    if (ll_code == 0 and offset <= 1) offset = 1 - offset;
                    if (offset != 0) {
                        const repeat = rep[offset];
                        if (offset != 1) rep[2] = rep[1];
                        rep[1] = rep[0];
                        rep[0] = repeat;
                        offset = repeat;
                    } else {
                        offset = rep[0];
                    }
                } else {
                    rep[2] = rep[1];
                    rep[1] = rep[0];
                    rep[0] = offset;
                }
                const match_length: usize = @as(usize, ml_base[ml_code]) + (if (ml_code > 31) try bits.read(ml_bits[ml_code]) else 0);
                const lit_length: usize = @as(usize, ll_base[ll_code]) + (if (ll_code > 15) try bits.read(ll_bits[ll_code]) else 0);
                // The encoder does not write the bits of the state updates
                // after the last sequence, which no later sequence reads.
                if (sequence_count == 0) {
                    _ = self.ll.updatePastEnd(&state_ll, &bits);
                    _ = self.ml.updatePastEnd(&state_ml, &bits);
                    _ = self.of.updatePastEnd(&state_of, &bits);
                } else {
                    try self.ll.update(&state_ll, &bits);
                    try self.ml.update(&state_ml, &bits);
                    try self.of.update(&state_of, &bits);
                }

                try self.executeSequence(output, &out, &lit, lit_length, match_length, offset);
            }
            if (version == .v07) {
                self.rep = rep;
            } else {
                // The tables of a block of a 0.5 or 0.6 frame do not carry over.
                self.huffman_loaded = false;
                self.sequences_loaded = false;
            }

            const last = self.literal_len - lit;
            if (last > self.capacity - out) return error.OutputTooSmall;
            if (!self.count_only) @memcpy(output[out..][0..last], self.literals[lit..][0..last]);
            return out + last - start;
        }
    };
}

pub const Decoder = DecoderOf(.v07);
pub const Decoder06 = DecoderOf(.v06);
pub const Decoder05 = DecoderOf(.v05);
pub const Decoder04 = DecoderOf(.v04);
pub const Decoder03 = DecoderOf(.v03);
pub const Decoder02 = DecoderOf(.v02);
pub const Decoder01 = DecoderOf(.v01);

test "Zstd 0.7 frame header sizes" {
    // Single segment with a one-byte content size and a checksum.
    const single = [_]u8{ 0x27, 0xB5, 0x2F, 0xFD, 0x24, 0x39 };
    const header = try frameHeader(&single);
    try std.testing.expectEqual(@as(usize, 6), header.size);
    try std.testing.expectEqual(@as(?u64, 57), header.content_size);
    try std.testing.expect(header.checksum);
    try std.testing.expectEqual(@as(u32, 0), header.dictionary_id);

    // Window descriptor, two-byte dictionary ID and a four-byte content size.
    const windowed = [_]u8{ 0x27, 0xB5, 0x2F, 0xFD, 0x92, 0x00, 0x07, 0x00, 0x39, 0x30, 0x00, 0x00, 0x00 };
    const windowed_header = try frameHeader(&windowed);
    try std.testing.expectEqual(@as(usize, 12), windowed_header.size);
    try std.testing.expectEqual(@as(?u64, 0x30_39), windowed_header.content_size);
    try std.testing.expectEqual(@as(u32, 7), windowed_header.dictionary_id);
    try std.testing.expect(!windowed_header.checksum);

    try std.testing.expectError(error.TruncatedFrame, frameHeader(single[0..5]));
    try std.testing.expectError(error.TruncatedFrame, frameHeader(single[0..4]));
    // The reserved bit must be zero.
    try std.testing.expectError(error.CorruptFrame, frameHeader(&.{ 0x27, 0xB5, 0x2F, 0xFD, 0x2C }));
}

test "Zstd 0.7 raw, repeated and empty frames" {
    var decoder: Decoder = .{};
    var output: [64]u8 = undefined;

    // A raw block, then the end mark.
    const raw = [_]u8{ 0x27, 0xB5, 0x2F, 0xFD, 0x20, 0x03, 0x40, 0x00, 0x03, 'a', 'b', 'c', 0xC0, 0x00, 0x00 };
    const raw_result = try decoder.decode(&raw, &output);
    try std.testing.expectEqual(Result{ .input_read = raw.len, .output_written = 3 }, raw_result);
    try std.testing.expectEqualSlices(u8, "abc", output[0..3]);

    // A block of one repeated byte.
    const repeated = [_]u8{ 0x27, 0xB5, 0x2F, 0xFD, 0x20, 0x05, 0x80, 0x00, 0x05, 'x', 0xC0, 0x00, 0x00 };
    const repeated_result = try decoder.decode(&repeated, &output);
    try std.testing.expectEqual(@as(usize, 5), repeated_result.output_written);
    try std.testing.expectEqualSlices(u8, "xxxxx", output[0..5]);

    // Only the end mark.
    const empty = [_]u8{ 0x27, 0xB5, 0x2F, 0xFD, 0x20, 0x00, 0xC0, 0x00, 0x00 };
    try std.testing.expectEqual(@as(usize, 0), (try decoder.decode(&empty, &output)).output_written);

    try std.testing.expectError(error.OutputTooSmall, decoder.decode(&raw, output[0..2]));
    try std.testing.expectError(error.TruncatedFrame, decoder.decode(raw[0 .. raw.len - 1], &output));
    try std.testing.expectError(error.TruncatedFrame, decoder.decode(&.{ 0x27, 0xB5, 0x2F, 0xFD, 0x20, 0x00 }, &output));
}

test "Zstd 0.7 end mark carries a 22-bit checksum" {
    var decoder: Decoder = .{};
    var output: [64]u8 = undefined;
    // The frame the zstd 0.7.5 command writes for 57 bytes of text with
    // `--check`: the end mark holds the checksum.
    const checked = [_]u8{ 0x27, 0xB5, 0x2F, 0xFD, 0x24, 0x39, 0x40, 0x00, 0x39 } ++ "The quick brown fox jumps over the lazy dog. 0123456789.\n".* ++ [_]u8{ 0xD6, 0x36, 0x23 };
    const result = try decoder.decode(&checked, &output);
    try std.testing.expectEqual(@as(usize, 57), result.output_written);
    try std.testing.expectEqualSlices(u8, "The quick brown fox jumps over the lazy dog. 0123456789.\n", output[0..57]);

    var corrupt = checked;
    corrupt[corrupt.len - 1] ^= 1;
    try std.testing.expectError(error.ChecksumMismatch, decoder.decode(&corrupt, &output));
}

test "Zstd 0.7 frames need their dictionary" {
    var decoder: Decoder = .{};
    var output: [64]u8 = undefined;
    const dictionary = [_]u8{ 0x27, 0xB5, 0x2F, 0xFD, 0x21, 0x07, 0x00, 0xC0, 0x00, 0x00 };
    try std.testing.expectError(error.NeedDictionary, decoder.decode(&dictionary, &output));
}
