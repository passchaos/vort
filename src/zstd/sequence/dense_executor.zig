//! Execute Dense all-FSE sequences against an already decoded, padded literal
//! buffer. Huffman preparation and block routing remain with the caller. The
//! grouped transition word stays compact until the sequence output is copied,
//! so three next-state values do not remain live through the copy branches.
const literal_copy = @import("../literals/copy.zig");
const sequence_match_copy = @import("match_copy.zig");
const sequence_field_group = @import("field_group.zig");
const sequence_transition_group = @import("transition_group.zig");

pub inline fn execute(
    comptime Codec: type,
    literals: anytype,
    regenerated_size: usize,
    output: []u8,
    written: *usize,
    frame_output_start: usize,
    frame_state: *Codec.FrameState,
    continuation: Codec.Continuation,
    state: *Codec.State,
    comptime allow_wildcopy: bool,
) Codec.DecodeError!void {
    const spec = state.spec;
    var repeated_offsets = state.repeated_offsets;
    var reader = state.reader;
    var remaining = state.remaining;
    var ll_state = state.ll_state;
    var ml_state = state.ml_state;
    var of_state = state.of_state;
    var output_cursor = written.*;
    defer written.* = output_cursor;
    var literal_offset: usize = 0;
    const output_limit = output.len -| 15;
    while (remaining > 1) {
        const ll_entry = Codec.entryUnchecked(&spec.literal_fse, ll_state);
        const of_entry = Codec.entryUnchecked(&spec.offset_fse, of_state);
        const ml_entry = Codec.entryUnchecked(&spec.match_fse, ml_state);
        remaining -= 1;
        const ll_additional_bits = ll_entry.additional_bits;
        const of_additional_bits = of_entry.additional_bits;
        const ml_additional_bits = ml_entry.additional_bits;
        const transition_bits: u8 = ll_entry.state_bits + ml_entry.state_bits + of_entry.state_bits;
        const total_bits: u8 = of_additional_bits + ml_additional_bits +
            ll_additional_bits + transition_bits;
        const fields_are_grouped = total_bits <= 56 and reader.remaining_bits >= 64;
        Codec.observeGroup(fields_are_grouped);
        var offset_extra: usize = undefined;
        var match_extra: usize = undefined;
        var literal_extra: usize = undefined;
        var joined: usize = undefined;
        if (fields_are_grouped) {
            var group = sequence_field_group.ShiftingGroup.initProven(&reader);
            reader.remaining_bits -= total_bits;
            offset_extra = group.read(of_additional_bits);
            match_extra = group.read(ml_additional_bits);
            literal_extra = group.read(ll_additional_bits);
            joined = group.read(transition_bits);
        } else {
            @branchHint(.unlikely);
            const ungrouped = try Codec.readUngrouped(
                &reader,
                of_additional_bits,
                ml_additional_bits,
                ll_additional_bits,
                ll_entry.state_bits,
                ml_entry.state_bits,
                of_entry.state_bits,
                true,
            );
            offset_extra = ungrouped.offset_extra;
            match_extra = ungrouped.match_extra;
            literal_extra = ungrouped.literal_extra;
            joined = (ungrouped.ll_state_delta << @intCast(ml_entry.state_bits + of_entry.state_bits)) |
                (ungrouped.ml_state_delta << @intCast(of_entry.state_bits)) | ungrouped.of_state_delta;
        }
        const match_len = @as(usize, ml_entry.base) + match_extra;
        const literal_len = @as(usize, ll_entry.base) + literal_extra;
        const match_offset = try Codec.resolveOffset(
            @as(usize, of_entry.base),
            of_additional_bits,
            offset_extra,
            literal_len,
            &repeated_offsets,
        );

        const literal_end = literal_offset + literal_len;
        if (allow_wildcopy and literal_end <= regenerated_size and
            match_offset >= 16 and
            match_offset <= output_cursor - frame_output_start + literal_len and
            output_cursor + literal_len + match_len <= output_limit)
        {
            if (literal_len <= 16)
                literal_copy.appendUpTo16Wildcopy16(
                    output,
                    &output_cursor,
                    literals,
                    &literal_offset,
                    literal_len,
                )
            else {
                @branchHint(.unlikely);
                literal_copy.appendBulkWildcopy16(
                    output,
                    &output_cursor,
                    literals,
                    &literal_offset,
                    literal_len,
                );
            }
            if (match_len <= 16)
                sequence_match_copy.appendForwardWildcopy16Once(
                    output,
                    &output_cursor,
                    output_cursor - match_offset,
                    match_len,
                )
            else
                _ = sequence_match_copy.appendForwardWildcopy(
                    output,
                    &output_cursor,
                    output_cursor - match_offset,
                    match_len,
                );
        } else {
            try Codec.executeCold(
                literals,
                regenerated_size,
                output,
                &output_cursor,
                frame_output_start,
                &literal_offset,
                literal_len,
                match_offset,
                match_len,
            );
        }
        const transitions = sequence_transition_group.split(joined, ll_entry.state_bits, ml_entry.state_bits, of_entry.state_bits);
        ll_state = @as(usize, ll_entry.next_state) + transitions[0];
        ml_state = @as(usize, ml_entry.next_state) + transitions[1];
        of_state = @as(usize, of_entry.next_state) + transitions[2];
    }
    if (remaining == 1) {
        const last_states = try Codec.executeLast(
            literals,
            regenerated_size,
            output,
            &output_cursor,
            frame_output_start,
            &literal_offset,
            &reader,
            spec,
            &repeated_offsets,
            ll_state,
            ml_state,
            of_state,
        );
        ll_state = last_states.ll;
        ml_state = last_states.ml;
        of_state = last_states.of;
        remaining = 0;
    }
    if (regenerated_size < literal_offset) return error.CorruptFrame;
    const last_literals = regenerated_size - literal_offset;
    if (output.len - output_cursor < last_literals) return error.OutputTooSmall;
    @memcpy(output[output_cursor..][0..last_literals], literals[literal_offset..][0..last_literals]);
    output_cursor += last_literals;
    state.remaining = remaining;
    state.reader = reader;
    state.ll_state = ll_state;
    state.ml_state = ml_state;
    state.of_state = of_state;
    state.repeated_offsets = repeated_offsets;
    if (continuation.retainsState()) frame_state.repeated_offsets = repeated_offsets;
}
