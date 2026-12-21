//! Single-pass owning decode for a dictionary-free, unknown-size member with
//! one compressed block. Only publish a complete block. On a declined shape
//! or an invalid stream, the regular member decoder owns error precedence.
const std = @import("std");
const block_header = @import("block.zig");
const checksum = @import("checksum.zig");
const literal_header = @import("../literals/header.zig");
const sequence_count = @import("../sequence/count.zig");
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
    if (block.kind != .compressed or !block.last or
        frame.len - payload_start < block.wire_len) return false;

    const end = payload_start + block.wire_len;
    const start = out.items.len;
    if (!try stagePayload(Codec, allocator, out, frame[payload_start..end], limit)) return false;
    offset.* = end;
    if (header.has_checksum) try checksum.consumeFooter(frame, offset, out.items[start..], ignore_content_checksum);
    return true;
}

inline fn stagePayload(comptime Codec: type, allocator: std.mem.Allocator, out: *std.ArrayList(u8), payload: []const u8, limit: usize) Codec.Dense.DecodeError!bool {
    if (payload.len >= 2048) {
        if (try stageBlock(Codec, .dense, allocator, out, payload, limit)) return true;
        if (limit > small_capacity) return false;
    }
    // Raw, RLE, treeless and one-stream sections cannot use either split
    // kernel. Avoid the out-of-line mode probe on such short members.
    if (payload.len != 0 and payload[0] & 3 == 2 and payload[0] & 12 != 0) {
        switch (classifyHeader(payload, @min(Codec.literal_capacity, limit))) {
            .dense => if (payload.len < 2048 and try stageBlock(Codec, .short_dense, allocator, out, payload, limit)) return true,
            .mixed => if (limit <= small_capacity and try stageBlock(Codec, .mixed, allocator, out, payload, limit)) return true,
            .other => {},
        }
    }
    if (limit > small_capacity) return false;
    return appendSmallOutput(Codec, .ordinary, small_capacity, allocator, out, payload, limit);
}

const HeaderKind = enum { dense, mixed, other };

// This lookahead selects a kernel. The selected decoder still parses and
// validates the complete entropy sections before any output is committed.
noinline fn classifyHeader(payload: []const u8, literal_limit: usize) HeaderKind {
    const h = literal_header.parse(payload) catch return .other;
    if (h.kind != .compressed or h.size_format == 0 or h.regenerated_size > literal_limit) return .other;
    const contents = payload[h.encoded_len..];
    if (h.compressed_size >= contents.len) return .other;
    const sequences = contents[h.compressed_size..];
    const n = sequence_count.parse(sequences) catch return .other;
    const count_bytes = sequence_count.encodedLen(sequences[0]);
    if (n == 0 or count_bytes == sequences.len) return .other;
    const modes = sequences[count_bytes];
    if (modes == 0xa8 and n >= 64) return .dense;
    const ll = modes >> 6;
    const of = (modes >> 4) & 3;
    const ml = (modes >> 2) & 3;
    if (modes & 3 == 0 and ll != 3 and of != 3 and ml != 3 and (ll != of or of != ml)) return .mixed;
    return .other;
}

test "Zstd staged terminal decode short header admission" {
    try @import("terminal_staging_tests.zig").checkShortHeader(classifyHeader);
}

const Preparation = enum { dense, short_dense, mixed };
const Executor = enum { mixed, ordinary };
const Literals = struct {
    count: usize,
    sequences: usize,
    sequence_offset: usize,
};

// Only literal bytes and these three sizes live across phases. The Huffman
// tree and lookup leave the stack before sequence tables or output enter.
noinline fn stageBlock(
    comptime Codec: type,
    comptime prep: Preparation,
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    payload: []const u8,
    limit: usize,
) Codec.Dense.DecodeError!bool {
    const mixed = prep == .mixed;
    var literals: [if (mixed) small_capacity else Codec.literal_capacity + 16]u8 = undefined;
    const section = decodeLiterals(Codec, mixed, payload, limit, &literals) orelse return false;
    return decodeSequences(Codec, prep, allocator, out, payload, section, &literals, limit);
}

noinline fn decodeLiterals(comptime Codec: type, comptime mixed: bool, payload: []const u8, limit: usize, literals: anytype) ?Literals {
    var previous: ?Codec.Tree = null;
    const section = Codec.parseLiterals(payload, &previous) catch return null;
    Codec.validateLiterals(section) catch return null;
    const capacity = if (mixed) small_capacity else Codec.literal_capacity;
    const minimum_sequences: usize = if (mixed) 1 else 64;
    if (section.kind != .compressed or section.huffman_streams != .four or
        section.regenerated_size > @min(capacity, limit) or section.sequence_count < minimum_sequences)
        return null;
    const n = section.regenerated_size;
    if (!(Codec.decodeLiterals(section, literals[0..n]) catch return null)) return null;
    if (!mixed) @memset(literals[n..][0..16], 0);
    return .{ .count = n, .sequences = section.sequence_count, .sequence_offset = section.sequence_payload_offset };
}

noinline fn decodeSequences(
    comptime Codec: type,
    comptime prep: Preparation,
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    payload: []const u8,
    section: Literals,
    literals: anytype,
    limit: usize,
) Codec.Dense.DecodeError!bool {
    var offset = section.sequence_offset;
    var spec: Codec.Spec = undefined;
    Codec.parseModes(&spec, payload, &offset, section.sequences) catch return false;
    if (prep == .mixed) {
        if (spec.repeat_mask != 0) return false; // A sole block has no earlier table.
    } else if (!Codec.allFse(&spec)) return false;
    Codec.expectEnd(offset, payload.len) catch return false;
    const reader = Reader.init(payload[spec.bitstream_offset..]) catch return false;
    var state = Codec.initSequences(&spec, section.sequences, reader, Codec.initial_offsets) catch return false;
    if (prep == .mixed) {
        const prepared = .{ .literals = literals, .count = section.count, .state = &state };
        return appendSmallOutput(Codec, .mixed, small_capacity, allocator, out, prepared, limit);
    }
    if (limit <= small_capacity)
        return appendOutput(Codec, small_capacity, allocator, out, section.count, literals, &state, limit);
    if (prep == .short_dense and limit <= 16 * 1024)
        return appendOutput(Codec, 16 * 1024, allocator, out, section.count, literals, &state, limit);
    return appendOutput(Codec, large_capacity, allocator, out, section.count, literals, &state, limit);
}

// Each executor and capacity gets its own stack frame. The ordinary executor
// takes a compressed payload; split executors take decoded literals and FSE
// state. All three publish only after complete decoding into the wire bound.
noinline fn appendSmallOutput(
    comptime Codec: type,
    comptime executor: Executor,
    comptime capacity: usize,
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    input: anytype,
    limit: usize,
) Codec.Dense.DecodeError!bool {
    var buffer: [capacity]u8 = undefined;
    const dest = buffer[0..limit];
    var written: usize = 0;
    switch (executor) {
        .ordinary => Codec.decodeFresh(input, dest, &written) catch return false,
        .mixed => Codec.executeLiterals(input.literals[0..input.count], dest, &written, 0, input.state) catch return false,
    }
    try out.appendSlice(allocator, dest[0..written]);
    return true;
}

// Keep the dense kernel ABI identical across long and admitted short blocks.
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
