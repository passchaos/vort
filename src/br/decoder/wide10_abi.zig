const std = @import("std");
const builtin = @import("builtin");
const types = @import("decode_types.zig");
const FastReader = @import("../fast_bit_reader.zig").Reader;
const LiteralLookup = @import("../../huffman.zig").PackedLookup(10);

/// The object boundary passes only C-compatible pointers and scalars. Reader,
/// header and lookup storage remain caller-owned and retain their Zig layouts;
/// callers must compare the exported Layout before invoking the object entry.
pub const Request = extern struct {
    reader: *anyopaque,
    header: *anyopaque,
    literal_lookups: *const anyopaque,
    literal_lookup_count: usize,
    output_ptr: [*]u8,
    output_len: usize,
    written: *usize,
    last_distances: *[4]usize,
    meta_block_end: usize,
    window_bits: u8,
};

pub fn makeRequest(
    reader: *FastReader,
    output: []u8,
    written: *usize,
    meta_block_end: usize,
    last_distances: *[4]usize,
    window_bits: u5,
    header: *types.MinimalCompressedHeader,
    literal_lookups: []const LiteralLookup,
) Request {
    return .{
        .reader = reader,
        .header = header,
        .literal_lookups = literal_lookups.ptr,
        .literal_lookup_count = literal_lookups.len,
        .output_ptr = output.ptr,
        .output_len = output.len,
        .written = written,
        .last_distances = last_distances,
        .meta_block_end = meta_block_end,
        .window_bits = window_bits,
    };
}

/// Stable status numbers must never depend on Zig's error-set integer values.
/// Map the complete shared Error set so helpers can add a reachable error
/// without silently collapsing it at the separately compiled object boundary.
pub const Status = enum(c_int) {
    ok = 0,
    output_too_small = 1,
    input_too_small = 2,
    invalid_magic = 3,
    unsupported_version = 4,
    truncated_frame = 5,
    corrupt_frame = 6,
    checksum_mismatch = 7,
    size_mismatch = 8,
    integer_overflow = 9,
    invalid_deflate_block_type = 10,
    stored_length_mismatch = 11,
    bad_zlib_header = 12,
    bad_gzip_header = 13,
    need_dictionary = 14,
    dictionary_mismatch = 15,
    invalid_stream_state = 16,
    invalid_huffman_code = 17,
    unsupported_deflate_feature = 18,
    unsupported_zstd_feature = 19,
    unsupported_brotli_feature = 20,
    unsupported_snappy_feature = 21,
    invalid_match = 22,
    invalid_dynamic_block_header = 23,
    invalid_block_plan = 24,
    invalid_dictionary_training = 25,
    range_out_of_bounds = 26,
    output_limit_exceeded = 27,
    search_limit_exceeded = 28,
    trailing_data = 29,
    duplicate_dictionary_id = 30,
    invalid_dictionary_metadata = 31,
    out_of_memory = 32,
    working_memory_limit_exceeded = 33,
    _,
};

pub fn fromError(err: types.Error) Status {
    return switch (err) {
        error.OutputTooSmall => .output_too_small,
        error.InputTooSmall => .input_too_small,
        error.InvalidMagic => .invalid_magic,
        error.UnsupportedVersion => .unsupported_version,
        error.TruncatedFrame => .truncated_frame,
        error.CorruptFrame => .corrupt_frame,
        error.ChecksumMismatch => .checksum_mismatch,
        error.SizeMismatch => .size_mismatch,
        error.IntegerOverflow => .integer_overflow,
        error.InvalidDeflateBlockType => .invalid_deflate_block_type,
        error.StoredLengthMismatch => .stored_length_mismatch,
        error.BadZlibHeader => .bad_zlib_header,
        error.BadGzipHeader => .bad_gzip_header,
        error.NeedDictionary => .need_dictionary,
        error.DictionaryMismatch => .dictionary_mismatch,
        error.InvalidStreamState => .invalid_stream_state,
        error.InvalidHuffmanCode => .invalid_huffman_code,
        error.UnsupportedDeflateFeature => .unsupported_deflate_feature,
        error.UnsupportedZstdFeature => .unsupported_zstd_feature,
        error.UnsupportedBrotliFeature => .unsupported_brotli_feature,
        error.UnsupportedSnappyFeature => .unsupported_snappy_feature,
        error.InvalidMatch => .invalid_match,
        error.InvalidDynamicBlockHeader => .invalid_dynamic_block_header,
        error.InvalidBlockPlan => .invalid_block_plan,
        error.InvalidDictionaryTraining => .invalid_dictionary_training,
        error.RangeOutOfBounds => .range_out_of_bounds,
        error.OutputLimitExceeded => .output_limit_exceeded,
        error.SearchLimitExceeded => .search_limit_exceeded,
        error.TrailingData => .trailing_data,
        error.DuplicateDictionaryId => .duplicate_dictionary_id,
        error.InvalidDictionaryMetadata => .invalid_dictionary_metadata,
        error.OutOfMemory => .out_of_memory,
        error.WorkingMemoryLimitExceeded => .working_memory_limit_exceeded,
    };
}

pub fn toError(status: Status) types.Error!void {
    return switch (status) {
        .ok => {},
        .output_too_small => error.OutputTooSmall,
        .input_too_small => error.InputTooSmall,
        .invalid_magic => error.InvalidMagic,
        .unsupported_version => error.UnsupportedVersion,
        .truncated_frame => error.TruncatedFrame,
        .corrupt_frame => error.CorruptFrame,
        .checksum_mismatch => error.ChecksumMismatch,
        .size_mismatch => error.SizeMismatch,
        .integer_overflow => error.IntegerOverflow,
        .invalid_deflate_block_type => error.InvalidDeflateBlockType,
        .stored_length_mismatch => error.StoredLengthMismatch,
        .bad_zlib_header => error.BadZlibHeader,
        .bad_gzip_header => error.BadGzipHeader,
        .need_dictionary => error.NeedDictionary,
        .dictionary_mismatch => error.DictionaryMismatch,
        .invalid_stream_state => error.InvalidStreamState,
        .invalid_huffman_code => error.InvalidHuffmanCode,
        .unsupported_deflate_feature => error.UnsupportedDeflateFeature,
        .unsupported_zstd_feature => error.UnsupportedZstdFeature,
        .unsupported_brotli_feature => error.UnsupportedBrotliFeature,
        .unsupported_snappy_feature => error.UnsupportedSnappyFeature,
        .invalid_match => error.InvalidMatch,
        .invalid_dynamic_block_header => error.InvalidDynamicBlockHeader,
        .invalid_block_plan => error.InvalidBlockPlan,
        .invalid_dictionary_training => error.InvalidDictionaryTraining,
        .range_out_of_bounds => error.RangeOutOfBounds,
        .output_limit_exceeded => error.OutputLimitExceeded,
        .search_limit_exceeded => error.SearchLimitExceeded,
        .trailing_data => error.TrailingData,
        .duplicate_dictionary_id => error.DuplicateDictionaryId,
        .invalid_dictionary_metadata => error.InvalidDictionaryMetadata,
        .out_of_memory => error.OutOfMemory,
        .working_memory_limit_exceeded => error.WorkingMemoryLimitExceeded,
        else => error.InvalidStreamState,
    };
}

pub const TypeLayout = extern struct {
    size: usize,
    alignment: usize,
    fingerprint: u64,
};

/// Include pointee layouts: opaque pointers alone do not establish compatibility.
/// Fingerprints cover nested field names, offsets, integer widths and array
/// lengths as well as storage sizes and alignments. Status values are included
/// so mismatched error mappings are rejected before the payload is consumed.
pub const Layout = extern struct {
    abi_version: u32,
    endian: u32,
    request: TypeLayout,
    reader: TypeLayout,
    header: TypeLayout,
    literal_lookup: TypeLayout,
    last_distances: TypeLayout,
    status: TypeLayout,
};

pub const local_layout: Layout = blk: {
    @setEvalBranchQuota(100_000);
    break :blk .{
        .abi_version = 1,
        .endian = @intFromEnum(builtin.target.cpu.arch.endian()),
        .request = typeLayout(Request),
        .reader = typeLayout(FastReader),
        .header = typeLayout(types.MinimalCompressedHeader),
        .literal_lookup = typeLayout(LiteralLookup),
        .last_distances = typeLayout([4]usize),
        .status = typeLayout(Status),
    };
};

pub fn localLayout() Layout {
    return local_layout;
}

pub fn layoutMatches(remote: *const Layout) bool {
    if (remote.abi_version != local_layout.abi_version or
        remote.endian != local_layout.endian) return false;
    inline for (.{ "request", "reader", "header", "literal_lookup", "last_distances", "status" }) |name| {
        if (!sameTypeLayout(@field(local_layout, name), @field(remote.*, name))) return false;
    }
    return true;
}

pub fn requireMatchingLayout(comptime expected: Layout) void {
    comptime {
        if (!layoutMatches(&expected)) @compileError("Brotli wide10 object layout mismatch");
    }
}

pub fn typeLayout(comptime T: type) TypeLayout {
    return .{
        .size = @sizeOf(T),
        .alignment = @alignOf(T),
        .fingerprint = typeFingerprint(T, 0xcbf29ce484222325),
    };
}

fn sameTypeLayout(left: TypeLayout, right: TypeLayout) bool {
    return left.size == right.size and left.alignment == right.alignment and
        left.fingerprint == right.fingerprint;
}

fn hashNumber(seed: u64, value: u64) u64 {
    var hash = seed;
    var remaining = value;
    for (0..8) |_| {
        hash = (hash ^ (remaining & 0xff)) *% 0x100000001b3;
        remaining >>= 8;
    }
    return hash;
}

fn hashString(seed: u64, value: []const u8) u64 {
    var hash = hashNumber(seed, value.len);
    for (value) |byte| hash = (hash ^ byte) *% 0x100000001b3;
    return hash;
}

fn typeFingerprint(comptime T: type, seed: u64) u64 {
    const info = @typeInfo(T);
    var hash = hashNumber(seed, @intFromEnum(std.meta.activeTag(info)));
    if (comptime info == .@"opaque") return hash;
    hash = hashNumber(hash, @sizeOf(T));
    hash = hashNumber(hash, @alignOf(T));
    hash = hashNumber(hash, @bitSizeOf(T));
    switch (info) {
        .int => |integer| {
            hash = hashNumber(hash, integer.bits);
            return hashNumber(hash, @intFromEnum(integer.signedness));
        },
        .bool => return hash,
        .array => |array| return typeFingerprint(array.child, hashNumber(hash, array.len)),
        .optional => |optional| return typeFingerprint(optional.child, hash),
        .pointer => |pointer| {
            hash = hashNumber(hash, @intFromEnum(pointer.size));
            hash = hashNumber(hash, @intFromBool(pointer.is_const));
            hash = hashNumber(hash, @intFromBool(pointer.is_volatile));
            hash = hashNumber(hash, @intFromBool(pointer.is_allowzero));
            // Zig 0.16 represents natural alignment as null. Preserve whether
            // alignment was explicit without querying opaque child alignment.
            hash = hashNumber(hash, @intFromBool(pointer.alignment != null));
            hash = hashNumber(hash, pointer.alignment orelse 0);
            hash = hashNumber(hash, @intFromEnum(pointer.address_space));
            return typeFingerprint(pointer.child, hash);
        },
        .@"struct" => |structure| {
            hash = hashNumber(hash, @intFromEnum(structure.layout));
            hash = hashNumber(hash, structure.fields.len);
            inline for (structure.fields) |field| {
                hash = hashString(hash, field.name);
                hash = hashNumber(hash, @offsetOf(T, field.name));
                if (comptime structure.layout == .@"packed")
                    hash = hashNumber(hash, @bitOffsetOf(T, field.name));
                hash = typeFingerprint(field.type, hash);
            }
            return hash;
        },
        .@"enum" => |enumeration| {
            hash = typeFingerprint(enumeration.tag_type, hash);
            hash = hashNumber(hash, @intFromBool(enumeration.is_exhaustive));
            inline for (enumeration.fields) |field| {
                hash = hashString(hash, field.name);
                hash = hashNumber(hash, @intCast(field.value));
            }
            return hash;
        },
        else => @compileError("unsupported Brotli wide10 ABI layout type: " ++ @typeName(T)),
    }
}

comptime {
    if (@sizeOf(Status) != @sizeOf(c_int) or @alignOf(Status) != @alignOf(c_int))
        @compileError("Brotli wide10 status must use the C int ABI");
}
