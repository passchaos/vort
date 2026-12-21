//! Single-pass owning decode for a dictionary-free, unknown-size member with
//! one compressed block. Only publish a complete block. On a declined shape
//! or an invalid stream, the regular member decoder owns error precedence.
const std = @import("std");
const block_header = @import("block.zig");
const checksum = @import("checksum.zig");
const Reader = @import("../sequence/bit_reader.zig").Reader;
const dense = @import("../sequence/dense_executor.zig");

const small_capacity = 8 * 1024;
const large_capacity = 64 * 1024;

pub inline fn tryAppend(
    comptime Codec: type,
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    frame: []const u8,
    offset: *usize,
    header: anytype,
    ignore_content_checksum: bool,
) Codec.Dense.DecodeError!bool {
    const limit = header.block_size_max;
    if (limit > large_capacity or out.capacity - out.items.len >= limit) return false;
    const block = try block_header.parse(frame[offset.*..]);
    try block_header.validateSize(block, limit);
    const payload_start = offset.* + 3;
    if (block.kind != .compressed or !block.last or block.wire_len < 2048 or
        frame.len - payload_start < block.wire_len) return false;

    const end = payload_start + block.wire_len;
    const start = out.items.len;
    if (!try stageBlock(Codec, allocator, out, frame[payload_start..end], limit)) return false;
    offset.* = end;
    if (header.has_checksum) try checksum.consumeFooter(frame, offset, out.items[start..], ignore_content_checksum);
    return true;
}

const Literals = struct {
    count: usize,
    sequences: usize,
    sequence_offset: usize,
};

// Keep only the padded literals and these three sizes alive across phases.
// The Huffman tree and table leave the stack before FSE tables or output enter.
noinline fn stageBlock(
    comptime Codec: type,
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    payload: []const u8,
    limit: usize,
) Codec.Dense.DecodeError!bool {
    var literals: [Codec.literal_capacity + 16]u8 = undefined;
    const section = decodeLiterals(Codec, payload, limit, &literals) orelse return false;
    return decodeSequences(Codec, allocator, out, payload, section, &literals, limit);
}

noinline fn decodeLiterals(
    comptime Codec: type,
    payload: []const u8,
    limit: usize,
    literals: *[Codec.literal_capacity + 16]u8,
) ?Literals {
    var previous: ?Codec.Tree = null;
    const section = Codec.parseLiterals(payload, &previous) catch return null;
    if (section.kind != .compressed or section.huffman_streams != .four or
        section.regenerated_size > @min(Codec.literal_capacity, limit) or section.sequence_count < 64)
        return null;
    const n = section.regenerated_size;
    if (!(Codec.decodeLiterals(section, literals[0..n]) catch return null)) return null;
    @memset(literals[n..][0..16], 0);
    return .{ .count = n, .sequences = section.sequence_count, .sequence_offset = section.sequence_payload_offset };
}

noinline fn decodeSequences(
    comptime Codec: type,
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    payload: []const u8,
    section: Literals,
    literals: *[Codec.literal_capacity + 16]u8,
    limit: usize,
) Codec.Dense.DecodeError!bool {
    var offset = section.sequence_offset;
    var spec: Codec.Spec = undefined;
    Codec.parseModes(&spec, payload, &offset, section.sequences) catch return false;
    if (!Codec.allFse(&spec)) return false;
    Codec.expectEnd(offset, payload.len) catch return false;
    const reader = Reader.init(payload[spec.bitstream_offset..]) catch return false;
    var state = Codec.initSequences(&spec, section.sequences, reader, Codec.initial_offsets) catch return false;
    if (limit <= small_capacity)
        return appendOutput(Codec, small_capacity, allocator, out, section.count, literals, &state, limit);
    return appendOutput(Codec, large_capacity, allocator, out, section.count, literals, &state, limit);
}

// Materialize the output only after both entropy headers have been accepted.
// Each capacity has a separate stack frame, bounded further by the wire limit.
noinline fn appendOutput(
    comptime Codec: type,
    comptime capacity: usize,
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    literal_count: usize,
    literals: *[Codec.literal_capacity + 16]u8,
    state: *Codec.Dense.State,
    limit: usize,
) Codec.Dense.DecodeError!bool {
    var buffer: [capacity]u8 = undefined;
    var written: usize = 0;
    dense.execute(Codec.Dense, literals, literal_count, buffer[0..limit], &written, 0, null, state, true) catch return false;
    try out.appendSlice(allocator, buffer[0..written]);
    return true;
}
