//! A grouped body for Generic split blocks with three parser-owned FSE tables.
const std = @import("std");
const field_group = @import("field_group.zig");
const transition_group = @import("transition_group.zig");

fn maximumFieldWidth(table: anytype) ?u16 {
    if (table.len == 0 or table.len > table.entries.len) return null;
    var maximum: u16 = 0;
    for (table.entries[0..table.len]) |symbol| {
        if (symbol.additional_bits > 32 or symbol.state_bits > 9) return null;
        maximum = @max(maximum, @as(u16, symbol.additional_bits) + symbol.state_bits);
    }
    return maximum;
}

/// Table completeness and in-range initial states are the parser's contract.
/// This additional bound covers the extras and all three transitions for any
/// triple of reachable states in the block.
pub fn fits(comptime S: type, spec: *const S.Spec) bool {
    if (spec.ll_mode != .compressed or spec.of_mode != .compressed or spec.ml_mode != .compressed)
        return false;

    const ll = maximumFieldWidth(&spec.literal_fse) orelse return false;
    const of = maximumFieldWidth(&spec.offset_fse) orelse return false;
    const ml = maximumFieldWidth(&spec.match_fse) orelse return false;
    return ll + of + ml <= 56;
}

/// Read one nonterminal sequence after the block-width proof and the physical
/// 64-bit reader check. A failing repeat offset still publishes the three
/// extra-field reads without advancing the sequence or the FSE states.
pub inline fn readOne(comptime S: type, state: *S.State) S.Error!S.Sequence {
    return readOneTables(S, state.spec, state);
}

/// Both callers retain the same validated table entries and initial FSE states.
/// The stream cursor borrows its tables from the incremental decoder.
pub inline fn readOneTables(comptime S: type, tables: anytype, state: anytype) S.Error!S.Sequence {
    std.debug.assert(state.remaining > 1 and state.reader.remaining_bits >= 64);
    const ll = S.symbolUnchecked(&tables.literal_fse, state.ll_state);
    const of = S.symbolUnchecked(&tables.offset_fse, state.of_state);
    const ml = S.symbolUnchecked(&tables.match_fse, state.ml_state);
    var group = field_group.Group.initProven(&state.reader);
    const offset_extra = group.read(of.additional_bits);
    const match_len = @as(usize, ml.base) + group.read(ml.additional_bits);
    const literal_len = @as(usize, ll.base) + group.read(ll.additional_bits);
    const match_offset = S.resolveOffset(of.base, of.additional_bits, offset_extra, literal_len, &state.repeated_offsets) catch |err| {
        state.reader.remaining_bits -= group.consumed;
        return err;
    };

    const transitions = transition_group.read(&group, ll.state_bits, ml.state_bits, of.state_bits);
    state.reader.remaining_bits -= group.consumed;
    state.remaining -= 1;
    state.ll_state = @as(usize, ll.next_state) + transitions[0];
    state.ml_state = @as(usize, ml.next_state) + transitions[1];
    state.of_state = @as(usize, of.next_state) + transitions[2];

    return .{ .literal_len = literal_len, .match_len = match_len, .match_offset = match_offset };
}

inline fn append(comptime S: type, sequence: S.Sequence, literals: []const u8, literal_offset: *usize, output: []u8, written: *usize, frame_start: usize) S.Error!void {
    if (literal_offset.* > literals.len or literals.len - literal_offset.* < sequence.literal_len)
        return error.CorruptFrame;
    if (output.len - written.* < sequence.literal_len) return error.OutputTooSmall;
    if (sequence.literal_len != 0) {
        @memcpy(output[written.*..][0..sequence.literal_len], literals[literal_offset.*..][0..sequence.literal_len]);
        written.* += sequence.literal_len;
        literal_offset.* += sequence.literal_len;
    }
    try S.copyMatch(output, written, frame_start, &.{}, sequence.match_offset, sequence.match_len);
}

/// Keep one local cursor for the grouped body. Publish on every return, with
/// the ordinary reader handling the physical tail and the terminal sequence.
pub fn execute(
    comptime S: type,
    section: S.Section,
    output: []u8,
    written: *usize,
    frame_start: usize,
    frame: *S.FrameState,
    continuation: S.Continuation,
    state: *S.State,
) S.Error!bool {
    if (section.huffman_streams != .four) return false;
    if (frame_start > written.*) return error.CorruptFrame;
    var staging: [S.literal_capacity]u8 = undefined;
    const literals = staging[0..section.regenerated_size];
    if (!try S.decodeHuffman(section, literals)) return false;
    S.observeGeneric();

    var cursor = state.*;
    defer state.* = cursor;
    var literal_offset: usize = 0;
    while (cursor.remaining > 1 and cursor.reader.remaining_bits >= 64) {
        const sequence = try readOne(S, &cursor);
        try append(S, sequence, literals, &literal_offset, output, written, frame_start);
    }
    while (cursor.remaining != 0) {
        const sequence = try S.readReference(&cursor);
        try append(S, sequence, literals, &literal_offset, output, written, frame_start);
    }

    const last_literals = literals.len - literal_offset;
    if (output.len - written.* < last_literals) return error.OutputTooSmall;
    @memcpy(output[written.*..][0..last_literals], literals[literal_offset..]);
    written.* += last_literals;
    if (continuation.retainsState()) {
        S.snapshotTables(&frame.previous_tables, cursor.spec);
        frame.repeated_offsets = cursor.repeated_offsets;
    }
    return true;
}
