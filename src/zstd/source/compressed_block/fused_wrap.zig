//! Execute one admitted history-backed block from immutable input.
const std = @import("std");
const core = @import("../../../core.zig");
const bit_reader = @import("../../sequence/bit_reader.zig");
const literal_copy = @import("../../literals/copy.zig");
const match_copy = @import("../../sequence/match_copy.zig");
const output_history = @import("../output_history.zig");
const workspace = @import("workspace.zig");

const Count = core.StreamCount;
const count = core.stream_count;

pub const Result = struct {
    written: usize,
    repeated_offsets: [3]usize,
};

pub fn execute(
    comptime Codec: type,
    prepared: anytype,
    repeated_offsets: [3]usize,
    block: output_history.Block,
    window: usize,
    ceiling: usize,
    literals: []const u8,
) workspace.Error!Result {
    const wire = prepared.bitstream.residentBytes() orelse return error.InvalidBlockPlan;
    var reader = try bit_reader.Reader.init(wire);
    var state = try Codec.initState(&reader, &prepared.tables, repeated_offsets);
    const tables = Codec.bindResidentTables(&prepared.tables) orelse return error.InvalidBlockPlan;
    var sequences_left = prepared.sequence_count;
    var position = block.start;
    var literal_position: usize = 0;
    const end = position + ceiling;
    while (sequences_left != 0) {
        sequences_left -= 1;
        const last = sequences_left == 0;
        const sequence = (try Codec.readResidentSequence(&reader, &tables, &state, last)) orelse
            try readTail(Codec, &reader, &prepared.tables, &state, last);
        const literal_len = sequence.literal_len;
        const match_len = sequence.match_len;
        if (literal_len > literals.len - literal_position) return error.CorruptFrame;
        if (literal_len + match_len > end - position) return error.OutputTooSmall;

        switch (literal_len) {
            0 => {},
            1 => {
                block.bytes[position] = literals[literal_position];
                position += 1;
                literal_position += 1;
            },
            2...15 => literal_copy.append2To15(block.bytes, &position, literals, &literal_position, literal_len),
            else => {
                @memcpy(block.bytes[position..][0..literal_len], literals[literal_position..][0..literal_len]);
                position += literal_len;
                literal_position += literal_len;
            },
        }
        const distance = sequence.match_offset;
        if (distance -% 1 < @min(position, window)) {
            match_copy.append(block.bytes, &position, position - distance, match_len);
        } else {
            var relative = position - block.start;
            try block.copyMatch(window, &relative, distance, match_len);
            position = block.start + relative;
        }
    }
    const tail = literals[literal_position..];
    if (tail.len > end - position) return error.OutputTooSmall;
    @memcpy(block.bytes[position..][0..tail.len], tail);
    return .{ .written = position + tail.len - block.start, .repeated_offsets = Codec.repeatedOffsets(&state) };
}

noinline fn readTail(
    comptime Codec: type,
    reader: *bit_reader.Reader,
    tables: *const Codec.Tables,
    state: *Codec.State,
    last: bool,
) workspace.Error!Codec.Sequence {
    return Codec.readSequence(reader, tables, state, last);
}

pub fn outputCeiling(frame_decoded: Count, block_size: usize, limits: anytype) workspace.Error!usize {
    const unbounded = std.math.maxInt(Count);
    const end = @min(limits.frame_decoded_max, limits.expected_frame_size orelse unbounded, limits.container_decoded_size orelse unbounded);
    if (frame_decoded > end) return error.OutputTooSmall;
    return count.bounded(end - frame_decoded, block_size);
}
