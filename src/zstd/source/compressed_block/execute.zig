//! Internal phase machine for a prepared compressed-block executor.
const std = @import("std");
const core = @import("../../../core.zig");
const block_limit = @import("../../frame/block_limit.zig");
const literal_copy = @import("../../literals/copy.zig");
const short_copy_shape = @import("short_copy_shape.zig");
const match_copy = @import("../../sequence/match_copy.zig");
const output_history = @import("../output_history.zig");
const source_input = @import("../input.zig");

const count = core.stream_count;

pub const Error = core.Error || source_input.Error;

pub fn drive(self: anytype, comptime mode: output_history.Mode, block: output_history.BlockFor(mode)) Error!void {
    // Dispatch once to resume the interrupted operation. Each sequence then
    // records the same phases as it reads fields, copies literals, and matches.
    switch (self.phase) {
        .sequence => {},
        .sequence_literals => {
            try copyLiteralRun(self, .sequence_match);
            try copyPendingMatch(self, mode, block);
        },
        .sequence_match => try copyPendingMatch(self, mode, block),
        .tail_literals => return copyTailAndCommit(self, mode),
        .finalize => return finishAndCommit(self, mode),
        .committed, .drained => return error.InvalidStreamState,
    }

    if (self.sequences) |*cursor| {
        while (try cursor.next()) |sequence| {
            try beginSequence(self, sequence);
            if (sequence.literal_len != 0)
                try copyLiteralRun(self, .sequence_match);
            try copyPendingMatch(self, mode, block);
        }
    }
    self.phase = .tail_literals;
    return copyTailAndCommit(self, mode);
}

/// The frame executor discards this temporary block executor on a read
/// failure. Keep progress in this loop until the complete block can commit.
pub fn driveFresh(self: anytype, comptime mode: output_history.Mode, block: output_history.BlockFor(mode)) Error!void {
    const unbounded = std.math.maxInt(core.StreamCount);
    const frame_cap = @min(
        self.limits.frame_decoded_max,
        self.limits.expected_frame_size orelse unbounded,
        self.limits.container_decoded_size orelse unbounded,
    );
    if (self.initial_frame_decoded > frame_cap) return drive(self, mode, block);
    const local_cap = if (mode == .staging)
        @min(self.staging.len, self.limits.block_decoded_max, self.limits.max_block_size)
    else
        self.staging.len;
    const ceiling = count.bounded(frame_cap - self.initial_frame_decoded, local_cap);
    if (self.sequences) |*cursor| {
        self.written = if (cursor.borrowWholePage()) |whole|
            try driveWholePage(self, cursor, whole, mode, block, ceiling)
        else
            try driveSequences(self, cursor, mode, block, ceiling);
    }
    self.phase = .tail_literals;
    return copyTailAndCommit(self, mode);
}

noinline fn driveWholePage(
    self: anytype,
    cursor: anytype,
    initial: anytype,
    comptime mode: output_history.Mode,
    block: output_history.BlockFor(mode),
    ceiling: usize,
) Error!usize {
    var whole = initial;
    const source = self.prepared.literals.header_range.source;
    // validateHistory bounds the retained frame history by initial_frame_decoded.
    // Before the first output byte, a dictionary-free match can only use this block.
    const written = if (mode == .staging and self.initial_frame_decoded == 0 and
        self.dictionary_history.len == 0 and self.literals == .huffman and
        !source.allowsBlockReads() and source.residentBacking() == null and
        short_copy_shape.prefer(whole.tables.literal, whole.tables.match, whole.remaining_count))
        if (self.literals.huffman.borrowDecodedSegment()) |first|
            try driveStagedSegments(self, &whole, first, ceiling)
        else
            try driveSequences(self, &whole, mode, block, ceiling)
    else
        try driveSequences(self, &whole, mode, block, ceiling);
    whole.publish(cursor);
    return written;
}

inline fn driveSequences(
    self: anytype,
    cursor: anytype,
    comptime mode: output_history.Mode,
    block: output_history.BlockFor(mode),
    ceiling: usize,
) Error!usize {
    if (mode == .wrapping) return driveWrapped(self, cursor, block, ceiling);
    return driveSequencesAt(self, cursor, mode, ceiling, 0);
}

inline fn driveSequencesAt(self: anytype, cursor: anytype, comptime mode: output_history.Mode, ceiling: usize, start: usize) Error!usize {
    var written = start;
    var remaining_literals = self.literals.remaining();
    while (cursor.remaining_count != 0) {
        const sequence = try cursor.nextNonEmpty();
        if (sequence.literal_len > remaining_literals) return error.CorruptFrame;
        const length = std.math.add(usize, sequence.literal_len, sequence.match_len) catch
            return error.IntegerOverflow;
        if (length > ceiling - written) {
            self.written = written;
            try validateGrowth(self, length);
            return error.OutputTooSmall;
        }
        if (sequence.literal_len != 0) {
            try copyFreshLiterals(self, written, sequence.literal_len);
            written += sequence.literal_len;
            remaining_literals -= sequence.literal_len;
        }
        if (mode == .staging)
            try copyStagedMatch(self, &written, sequence.match_offset, sequence.match_len)
        else
            try copyLinearMatch(self, &written, sequence.match_offset, sequence.match_len);
    }
    return written;
}

/// Entropy pages are already resident. Keep the materialized literals, their
/// local position and the staged output cursor live for a complete segment.
noinline fn driveStagedSegments(self: anytype, cursor: anytype, first: []const u8, ceiling: usize) Error!usize {
    const huf = &self.literals.huffman;
    var segment = first;
    var written: usize = 0;
    while (true) {
        var used: usize = 0;
        while (cursor.remaining_count != 0) {
            const sequence = try cursor.nextNonEmpty();
            const ll = sequence.literal_len;
            const ml = sequence.match_len;
            const distance = sequence.match_offset;
            const available = segment.len - used;
            const room = ceiling - written;

            // These two 16-byte copies stay wholly within the initialized
            // literal segment and private output. The next operation replaces
            // any speculative bytes before block publication.
            if (available > 16 and room >= 32 and ll <= 16 and ml <= 16 and
                distance >= 16 and distance <= written + ll)
            {
                literal_copy.appendUpTo16Wildcopy16(self.staging, &written, segment, &used, ll);
                match_copy.appendForwardWildcopy16Once(self.staging, &written, written - distance, ml);
                continue;
            }
            if (ll > huf.remaining() - used) return error.CorruptFrame;
            const length = std.math.add(usize, ll, ml) catch return error.IntegerOverflow;
            if (length > room) {
                self.written = written;
                try validateGrowth(self, length);
                return error.OutputTooSmall;
            }
            if (ll < available) {
                @memcpy(self.staging[written..][0..ll], segment[used..][0..ll]);
                written += ll;
                used += ll;
                try copyStagedMatch(self, &written, distance, ml);
                continue;
            }

            // A checked copy may initialize later source segments. Complete
            // the current segment at the original literal boundary, before
            // validating or executing this pending match.
            @memcpy(self.staging[written..][0..available], segment[used..]);
            written += available;
            try huf.finishBorrowedSegment();
            if (ll > available) {
                try copyFreshLiterals(self, written, ll - available);
                written += ll - available;
            }
            try copyStagedMatch(self, &written, distance, ml);
            if (cursor.remaining_count == 0) return written;
            segment = huf.borrowDecodedSegment() orelse
                return driveSequencesAt(self, cursor, .staging, ceiling, written);
            break;
        } else {
            // The checked tail validates its entire growth before one more
            // source call. Preserve that precedence while consuming the
            // uncommitted suffix of a materialized segment.
            self.written = written;
            try validateGrowth(self, huf.remaining() - used);
            @memcpy(self.staging[written..][0 .. segment.len - used], segment[used..]);
            written += segment.len - used;
            try huf.finishBorrowedSegment();
            return written;
        }
    }
}

inline fn driveWrapped(self: anytype, cursor: anytype, block: output_history.Block, ceiling: usize) Error!usize {
    const start = block.start;
    const destination_end = start + ceiling;
    const window = self.history.window;
    var position = start;
    var remaining_literals = self.literals.remaining();
    while (cursor.remaining_count != 0) {
        const sequence = try cursor.nextNonEmpty();
        if (sequence.literal_len > remaining_literals) return error.CorruptFrame;
        // Both admitted length fields are bounded by the format to
        // 131071 literals and 131074 match bytes, even on 32-bit.
        const length = sequence.literal_len + sequence.match_len;
        if (length > destination_end - position) {
            self.written = position - start;
            try validateGrowth(self, length);
            return error.OutputTooSmall;
        }
        if (sequence.literal_len != 0) {
            try copyFreshLiterals(self, position - start, sequence.literal_len);
            position += sequence.literal_len;
            remaining_literals -= sequence.literal_len;
        }
        const distance = sequence.match_offset;
        if (distance -% 1 < @min(position, window)) {
            match_copy.append(block.bytes, &position, position - distance, sequence.match_len);
        } else {
            var relative = position - start;
            try block.copyMatch(window, &relative, distance, sequence.match_len);
            position = start + relative;
        }
    }
    return position - start;
}

inline fn copyFreshLiterals(self: anytype, written: usize, length: usize) Error!void {
    if (length == 1) {
        if (self.literals.takeResidentByte()) |byte| {
            self.staging[written] = byte;
            return;
        }
    }
    var committed: usize = 0;
    const result = self.literals.copyNextDisjoint(self.staging[written..][0..length], &committed);
    if (committed > length) return error.InvalidStreamState;
    try result;
    if (committed != length) return error.InvalidStreamState;
}

inline fn beginSequence(self: anytype, sequence: anytype) Error!void {
    if (sequence.literal_len > self.literals.remaining())
        return error.CorruptFrame;
    const sequence_len = std.math.add(
        usize,
        sequence.literal_len,
        sequence.match_len,
    ) catch return error.IntegerOverflow;
    try validateGrowth(self, sequence_len);
    self.literal_run_remaining = sequence.literal_len;
    self.match_offset = sequence.match_offset;
    self.match_len = sequence.match_len;
    self.phase = if (sequence.literal_len == 0)
        .sequence_match
    else
        .sequence_literals;
}

fn copyLiteralRun(self: anytype, next_phase: anytype) Error!void {
    if (self.literal_run_remaining == 0) {
        self.phase = next_phase;
        return;
    }
    if (self.written > self.staging.len or
        self.literal_run_remaining > self.staging.len - self.written)
        return error.OutputTooSmall;
    const requested = self.literal_run_remaining;
    if (requested == 1) {
        if (self.literals.takeResidentByte()) |byte| {
            // Executor initialization validated staging against the literal
            // page and other workspaces.
            self.staging[self.written] = byte;
            self.written += 1;
            self.literal_run_remaining = 0;
            self.phase = next_phase;
            return;
        }
    }
    const end = self.written + requested;
    var literal_error: ?Error = null;
    var committed_prefix: usize = 0;
    // Executor initialization proved staging and the caller page disjoint.
    self.literals.copyNextDisjoint(
        self.staging[self.written..end],
        &committed_prefix,
    ) catch |err| {
        literal_error = err;
    };
    if (committed_prefix > requested)
        return error.InvalidStreamState;
    self.written += committed_prefix;
    self.literal_run_remaining -= committed_prefix;
    if (literal_error) |err| return err;
    if (committed_prefix != requested)
        return error.InvalidStreamState;
    self.phase = next_phase;
}

fn copyPendingMatch(self: anytype, comptime mode: output_history.Mode, block: output_history.BlockFor(mode)) Error!void {
    if (self.written > self.staging.len or
        self.match_len > self.staging.len - self.written)
        return error.OutputTooSmall;
    const distance = self.match_offset;
    if (mode == .wrapping) {
        try block.copyMatch(self.history.window, &self.written, distance, self.match_len);
        self.phase = .sequence;
        return;
    }
    if (mode == .linear) {
        try copyLinearMatch(self, &self.written, distance, self.match_len);
        self.phase = .sequence;
        return;
    }
    try copyStagedMatch(self, &self.written, distance, self.match_len);
    self.phase = .sequence;
}

inline fn copyStagedMatch(self: anytype, written: *usize, distance: usize, len: usize) Error!void {
    if (self.dictionary_history.len == 0 and distance != 0) {
        if (distance <= written.*) {
            // Sequence admission bounds written by the block limit, which
            // workspace validation bounds by the window.
            std.debug.assert(written.* <= self.history.window);
            match_copy.append(self.staging, written, written.* - distance, len);
            return;
        }
        if (distance <= self.history.window) {
            // While the distance reaches before staging, the ring's visible
            // suffix starts distance - written bytes back. Admission and
            // workspace checks already bound the frame and window arithmetic.
            const back = distance - written.*;
            const seed = @min(len, back);
            try self.history.copyBack(back, self.staging[written.*..][0..seed]);
            written.* += seed;
            if (seed < len)
                match_copy.append(self.staging, written, 0, len - seed);
            return;
        }
    }
    const available = try self.history.availableLenWithCurrent(
        self.dictionary_history.len,
        self.initial_frame_decoded,
        written.*,
    );
    _ = std.math.add(usize, available, len) catch
        return error.IntegerOverflow;
    if (distance == 0 or distance > available)
        return error.InvalidMatch;
    try self.history.copyMatch(
        self.dictionary_history,
        self.staging,
        written,
        0,
        self.initial_frame_decoded,
        distance,
        len,
    );
}

inline fn copyLinearMatch(self: anytype, written: *usize, distance: usize, len: usize) Error!void {
    // Block initialization proved the prefix and staging are successive
    // parts of the same arena, all within one frame window.
    const prefix: usize = @intCast(self.initial_frame_decoded);
    var absolute = prefix + written.*;
    if (distance == 0 or distance > absolute) return error.InvalidMatch;
    match_copy.append(self.history.storage[0..self.history.limit], &absolute, absolute - distance, len);
    written.* = absolute - prefix;
}

test "Zstd source ring matches preserve staging and history" {
    try @import("ring_match_tests.zig").contracts(copyPendingMatch);
}

fn copyTailAndCommit(self: anytype, comptime mode: output_history.Mode) Error!void {
    if (self.literal_run_remaining == 0) {
        const tail = self.literals.remaining();
        try validateGrowth(self, tail);
        self.literal_run_remaining = tail;
    }
    try copyLiteralRun(self, .finalize);
    return finishAndCommit(self, mode);
}

fn validateGrowth(self: anytype, additional: usize) Error!void {
    const next_block = std.math.add(usize, self.written, additional) catch
        return error.IntegerOverflow;
    try block_limit.validateDecoded(next_block, self.limits.block_decoded_max, self.limits.max_block_size);
    const next_frame = try count.addLocal(
        self.initial_frame_decoded,
        next_block,
    );
    if (next_frame > self.limits.frame_decoded_max)
        return error.OutputLimitExceeded;
    if (self.limits.container_decoded_size) |size|
        if (next_frame > size) return error.SizeMismatch;
    if (self.limits.expected_frame_size) |expected|
        if (next_frame > expected) return error.SizeMismatch;
}

fn finishAndCommit(self: anytype, comptime mode: output_history.Mode) Error!void {
    var final_repeated_offsets = self.committed.repeated_offsets;
    if (self.sequences) |*cursor| {
        if (!cursor.isFinished()) return error.CorruptFrame;
        final_repeated_offsets = try cursor.finalRepeatedOffsets();
    } else if (self.prepared.literals.sequence_count != 0) {
        return error.CorruptFrame;
    }
    if (self.literals.remaining() != 0) return error.CorruptFrame;
    try self.literals.expectEnd();
    if (!self.literals.isFinished()) return error.CorruptFrame;
    try validateGrowth(self, 0);

    const next_frame_decoded = try count.addLocal(
        self.initial_frame_decoded,
        self.written,
    );
    if (self.prepared.last)
        if (self.limits.expected_frame_size) |expected|
            if (next_frame_decoded != expected) return error.SizeMismatch;

    // Every operation below is infallible. History and frame state therefore
    // become visible as one successful block publication.
    if (mode == .linear)
        self.history.commitContiguous(@intCast(next_frame_decoded))
    else if (self.limits.history_commit == .retain)
        self.history.append(self.staging[0..self.written]);
    if (self.prepared.pending_huffman) |pending| {
        if (pending.replace_on_block_success) {
            self.committed.huffman = pending.table;
        }
    }
    if (self.prepared.pending_sequences) |pending| {
        self.committed.sequence_tables = pending.tables;
        self.committed.repeated_offsets = final_repeated_offsets;
    }
    self.committed.frame_decoded = next_frame_decoded;
    self.phase = .committed;
}
