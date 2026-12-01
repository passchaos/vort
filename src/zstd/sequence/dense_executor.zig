//! Dense all-FSE sequence execution over separately prepared Huffman literals.
//! The adapter supplies codec-private types and helpers; this module imports no
//! codec root and keeps the original single-sequence read/copy schedule.
const builtin = @import("builtin");

/// Only the mutable sequence cursor crosses the noinline executor boundary.
/// The reader's borrowed wire bytes retain their ordinary aliasing contract.
pub fn Cursor(comptime S: type) type {
    return struct {
        reader: S.Reader,
        remaining: usize,
        ll_state: usize,
        ml_state: usize,
        of_state: usize,
        output_cursor: usize,
    };
}

/// The caller prepares the same bounded literal scratch and table pointer used
/// by the reference executor; this descriptor owns no additional workspace.
pub fn Prepared(comptime S: type) type {
    return struct {
        spec: *const S.Spec,
        literals: *const [S.capacity + 16]u8,
        regenerated_size: usize,
    };
}

/// Pure extraction of the established eligibility, Huffman preparation and
/// sequence loop, retained as the control path and differential oracle.
pub inline fn reference(
    comptime S: type,
    section: S.Section,
    output: []u8,
    written: *usize,
    frame_output_start: usize,
    frame_state: *S.FrameState,
    continuation: S.Continuation,
    state: *S.State,
    comptime allow_wildcopy: bool,
    comptime observe: bool,
) !bool {
    if (section.regenerated_size > S.capacity or
        section.huffman_streams != .four)
        return false;
    if (frame_output_start > written.*) return error.CorruptFrame;

    var literals: [S.capacity + 16]u8 = undefined;
    if (!try S.decodeHuffman(section, literals[0..section.regenerated_size])) return false;
    @memset(literals[section.regenerated_size..][0..16], 0);
    if (comptime observe) S.recordDecoded();
    try referencePrepared(S, &literals, section.regenerated_size, output, written, frame_output_start, frame_state, continuation, state, allow_wildcopy, observe);
    return true;
}

/// The original prepared loop can also exercise synthetic field tails and
/// repeat-offset failures without constructing a Huffman literal section.
/// Its caller supplies the frame-start and padded-literal preconditions proved
/// by reference before entering the unchanged loop.
pub inline fn referencePrepared(
    comptime S: type,
    literals: *const [S.capacity + 16]u8,
    regenerated_size: usize,
    output: []u8,
    written: *usize,
    frame_output_start: usize,
    frame_state: *S.FrameState,
    continuation: S.Continuation,
    state: *S.State,
    comptime allow_wildcopy: bool,
    comptime observe: bool,
) !void {
    const spec = state.spec;
    var reader = state.reader;
    var remaining = state.remaining;
    var ll_state = state.ll_state;
    var ml_state = state.ml_state;
    var of_state = state.of_state;
    var output_cursor = written.*;
    defer written.* = output_cursor;
    var literal_offset: usize = 0;
    while (remaining != 0) {
        const ll_word = S.word(&spec.literal_fse, ll_state);
        const of_word = S.word(&spec.offset_fse, of_state);
        const ml_word = S.word(&spec.match_fse, ml_state);
        const literal_base_value = S.base(ll_word);
        const offset_base_value = S.base(of_word);
        const match_base_value = S.base(ml_word);
        const ll_additional_bits = S.extraBits(ll_word);
        const of_additional_bits = S.extraBits(of_word);
        const ml_additional_bits = S.extraBits(ml_word);
        const ll_state_bits = S.stateBits(ll_word);
        const of_state_bits = S.stateBits(of_word);
        const ml_state_bits = S.stateBits(ml_word);
        const ll_next_state = S.nextState(ll_word);
        const of_next_state = S.nextState(of_word);
        const ml_next_state = S.nextState(ml_word);
        remaining -= 1;
        const transition_bits: u8 = if (remaining == 0)
            0
        else
            ll_state_bits + ml_state_bits + of_state_bits;
        const total_bits: u8 = of_additional_bits + ml_additional_bits +
            ll_additional_bits + transition_bits;
        const fields_are_grouped = total_bits <= 56 and reader.remaining_bits >= 64;
        if (comptime observe) {
            if (fields_are_grouped) S.recordGrouped();
        }
        // Keep the grouped and ungrouped field reads in one branch each. The
        // shifting group removes the running consumed-position dependency from
        // every extraction; the whole group is committed before the copies.
        var offset_extra: usize = undefined;
        var match_extra: usize = undefined;
        var literal_extra: usize = undefined;
        if (fields_are_grouped) {
            var group = S.group.ShiftingGroup.initProven(&reader);
            reader.remaining_bits -= total_bits;
            offset_extra = group.read(of_additional_bits);
            match_extra = group.read(ml_additional_bits);
            literal_extra = group.read(ll_additional_bits);
            if (remaining != 0) {
                const transitions = S.transitions.read(&group, ll_state_bits, ml_state_bits, of_state_bits);
                ll_state = ll_next_state + transitions[0];
                ml_state = ml_next_state + transitions[1];
                of_state = of_next_state + transitions[2];
            }
        } else {
            const ungrouped = try S.readUngrouped(
                &reader,
                of_additional_bits,
                ml_additional_bits,
                ll_additional_bits,
                ll_state_bits,
                ml_state_bits,
                of_state_bits,
                remaining != 0,
            );
            offset_extra = ungrouped.offset_extra;
            match_extra = ungrouped.match_extra;
            literal_extra = ungrouped.literal_extra;
            ll_state = ll_next_state + ungrouped.ll_state_delta;
            ml_state = ml_next_state + ungrouped.ml_state_delta;
            of_state = of_next_state + ungrouped.of_state_delta;
        }
        if (remaining == 0) try reader.expectEnd();
        const match_len = match_base_value + match_extra;
        const literal_len = literal_base_value + literal_extra;
        const match_offset = try S.resolveOffset(
            offset_base_value,
            of_additional_bits,
            offset_extra,
            literal_len,
            &state.repeated_offsets,
        );

        if (comptime allow_wildcopy) {
            const rounded_match_len = (match_len + 15) & ~@as(usize, 15);
            if (literal_offset <= regenerated_size and
                regenerated_size - literal_offset >= literal_len and
                match_offset >= 16 and
                match_offset <= output_cursor - frame_output_start + literal_len and
                output.len - output_cursor >= literal_len + rounded_match_len)
            {
                if (literal_len <= 16)
                    S.literalCopy.appendUpTo16Wildcopy16(
                        output,
                        &output_cursor,
                        literals,
                        &literal_offset,
                        literal_len,
                    )
                else
                    S.literalCopy.appendBulkWildcopy16(
                        output,
                        &output_cursor,
                        literals,
                        &literal_offset,
                        literal_len,
                    );
                if (match_len <= 16)
                    S.matchCopy.appendForwardWildcopy16Once(
                        output,
                        &output_cursor,
                        output_cursor - match_offset,
                        match_len,
                    )
                else
                    _ = S.matchCopy.appendForwardWildcopy(
                        output,
                        &output_cursor,
                        output_cursor - match_offset,
                        match_len,
                    );
                continue;
            }
        }

        try S.coldSequence(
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
    if (continuation.retainsState()) frame_state.repeated_offsets = state.repeated_offsets;
}

/// Preserve the rejected compact boundary as a test oracle. Production keeps
/// its original decoder; this facade is instantiated only by contract tests.
pub inline fn testCandidate(comptime S: type, section: S.Section, output: []u8, written: *usize, frame_output_start: usize, frame_state: *S.FrameState, continuation: S.Continuation, state: *S.State, comptime allow_wildcopy: bool, comptime observe: bool) !bool {
    if (!builtin.is_test) @compileError("dense boundary experiment is test-only");
    if (section.regenerated_size > S.capacity or section.huffman_streams != .four) return false;
    if (frame_output_start > written.*) return error.CorruptFrame;
    var literals: [S.capacity + 16]u8 = undefined;
    if (!try S.decodeHuffman(section, literals[0..section.regenerated_size])) return false;
    @memset(literals[section.regenerated_size..][0..16], 0);
    if (comptime observe) S.recordDecoded();
    var cursor: Cursor(S) = .{ .reader = state.reader, .remaining = state.remaining, .ll_state = state.ll_state, .ml_state = state.ml_state, .of_state = state.of_state, .output_cursor = written.* };
    defer written.* = cursor.output_cursor;
    try execute(S, state.spec, &literals, section.regenerated_size, output, frame_output_start, &cursor, &state.repeated_offsets, allow_wildcopy, observe);
    state.reader = cursor.reader;
    state.remaining = cursor.remaining;
    state.ll_state = cursor.ll_state;
    state.ml_state = cursor.ml_state;
    state.of_state = cursor.of_state;
    if (continuation.retainsState()) frame_state.repeated_offsets = state.repeated_offsets;
    return true;
}

/// The disjoint objects are the caller's fresh cursor, literal scratch, spec
/// and repeat-offset array. Their noalias promises do not constrain the wire
/// bytes borrowed by the reader or the output slice: compressed input/output
/// may overlap, and LZ history source and destination may overlap.
/// Native keeps the established function alignment; WASM has no alignment
/// annotation because its target does not support function alignment.
pub const execute = if (builtin.target.cpu.arch.isWasm()) executePortable else executeNative;

noinline fn executeNative(
    comptime S: type,
    noalias spec: *const S.Spec,
    noalias literals: *const [S.capacity + 16]u8,
    regenerated_size: usize,
    output: []u8,
    frame_output_start: usize,
    noalias cursor: *Cursor(S),
    noalias repeated_offsets: *[3]usize,
    comptime allow_wildcopy: bool,
    comptime observe: bool,
) align(64) !void {
    return executeImpl(S, spec, literals, regenerated_size, output, frame_output_start, cursor, repeated_offsets, allow_wildcopy, observe);
}

noinline fn executePortable(
    comptime S: type,
    noalias spec: *const S.Spec,
    noalias literals: *const [S.capacity + 16]u8,
    regenerated_size: usize,
    output: []u8,
    frame_output_start: usize,
    noalias cursor: *Cursor(S),
    noalias repeated_offsets: *[3]usize,
    comptime allow_wildcopy: bool,
    comptime observe: bool,
) !void {
    return executeImpl(S, spec, literals, regenerated_size, output, frame_output_start, cursor, repeated_offsets, allow_wildcopy, observe);
}

inline fn executeImpl(
    comptime S: type,
    noalias spec: *const S.Spec,
    noalias literals: *const [S.capacity + 16]u8,
    regenerated_size: usize,
    output: []u8,
    frame_output_start: usize,
    noalias cursor: *Cursor(S),
    noalias repeated_offsets: *[3]usize,
    comptime allow_wildcopy: bool,
    comptime observe: bool,
) !void {
    var reader = cursor.reader;
    var remaining = cursor.remaining;
    var ll_state = cursor.ll_state;
    var ml_state = cursor.ml_state;
    var of_state = cursor.of_state;
    var output_cursor = cursor.output_cursor;
    defer cursor.output_cursor = output_cursor;
    var literal_offset: usize = 0;
    while (remaining != 0) {
        const ll_word = S.word(&spec.literal_fse, ll_state);
        const of_word = S.word(&spec.offset_fse, of_state);
        const ml_word = S.word(&spec.match_fse, ml_state);
        const literal_base_value = S.base(ll_word);
        const offset_base_value = S.base(of_word);
        const match_base_value = S.base(ml_word);
        const ll_additional_bits = S.extraBits(ll_word);
        const of_additional_bits = S.extraBits(of_word);
        const ml_additional_bits = S.extraBits(ml_word);
        const ll_state_bits = S.stateBits(ll_word);
        const of_state_bits = S.stateBits(of_word);
        const ml_state_bits = S.stateBits(ml_word);
        const ll_next_state = S.nextState(ll_word);
        const of_next_state = S.nextState(of_word);
        const ml_next_state = S.nextState(ml_word);
        remaining -= 1;
        const transition_bits: u8 = if (remaining == 0)
            0
        else
            ll_state_bits + ml_state_bits + of_state_bits;
        const total_bits: u8 = of_additional_bits + ml_additional_bits +
            ll_additional_bits + transition_bits;
        const fields_are_grouped = total_bits <= 56 and reader.remaining_bits >= 64;
        if (comptime observe) {
            if (fields_are_grouped) S.recordGrouped();
        }
        // Keep the grouped and ungrouped field reads in one branch each. The
        // shifting group removes the running consumed-position dependency from
        // every extraction; the whole group is committed before the copies.
        var offset_extra: usize = undefined;
        var match_extra: usize = undefined;
        var literal_extra: usize = undefined;
        if (fields_are_grouped) {
            var group = S.group.ShiftingGroup.initProven(&reader);
            reader.remaining_bits -= total_bits;
            offset_extra = group.read(of_additional_bits);
            match_extra = group.read(ml_additional_bits);
            literal_extra = group.read(ll_additional_bits);
            if (remaining != 0) {
                const transitions = S.transitions.read(&group, ll_state_bits, ml_state_bits, of_state_bits);
                ll_state = ll_next_state + transitions[0];
                ml_state = ml_next_state + transitions[1];
                of_state = of_next_state + transitions[2];
            }
        } else {
            const ungrouped = try S.readUngrouped(
                &reader,
                of_additional_bits,
                ml_additional_bits,
                ll_additional_bits,
                ll_state_bits,
                ml_state_bits,
                of_state_bits,
                remaining != 0,
            );
            offset_extra = ungrouped.offset_extra;
            match_extra = ungrouped.match_extra;
            literal_extra = ungrouped.literal_extra;
            ll_state = ll_next_state + ungrouped.ll_state_delta;
            ml_state = ml_next_state + ungrouped.ml_state_delta;
            of_state = of_next_state + ungrouped.of_state_delta;
        }
        if (remaining == 0) try reader.expectEnd();
        const match_len = match_base_value + match_extra;
        const literal_len = literal_base_value + literal_extra;
        const match_offset = try S.resolveOffset(
            offset_base_value,
            of_additional_bits,
            offset_extra,
            literal_len,
            repeated_offsets,
        );

        if (comptime allow_wildcopy) {
            const rounded_match_len = (match_len + 15) & ~@as(usize, 15);
            if (literal_offset <= regenerated_size and
                regenerated_size - literal_offset >= literal_len and
                match_offset >= 16 and
                match_offset <= output_cursor - frame_output_start + literal_len and
                output.len - output_cursor >= literal_len + rounded_match_len)
            {
                if (literal_len <= 16)
                    S.literalCopy.appendUpTo16Wildcopy16(
                        output,
                        &output_cursor,
                        literals,
                        &literal_offset,
                        literal_len,
                    )
                else
                    S.literalCopy.appendBulkWildcopy16(
                        output,
                        &output_cursor,
                        literals,
                        &literal_offset,
                        literal_len,
                    );
                if (match_len <= 16)
                    S.matchCopy.appendForwardWildcopy16Once(
                        output,
                        &output_cursor,
                        output_cursor - match_offset,
                        match_len,
                    )
                else
                    _ = S.matchCopy.appendForwardWildcopy(
                        output,
                        &output_cursor,
                        output_cursor - match_offset,
                        match_len,
                    );
                continue;
            }
        }

        try S.coldSequence(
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
    if (regenerated_size < literal_offset) return error.CorruptFrame;
    const last_literals = regenerated_size - literal_offset;
    if (output.len - output_cursor < last_literals) return error.OutputTooSmall;
    @memcpy(output[output_cursor..][0..last_literals], literals[literal_offset..][0..last_literals]);
    output_cursor += last_literals;
    cursor.remaining = remaining;
    cursor.reader = reader;
    cursor.ll_state = ll_state;
    cursor.ml_state = ml_state;
    cursor.of_state = of_state;
}
