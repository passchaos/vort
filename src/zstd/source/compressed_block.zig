//! Transactional execution of one source-backed Zstandard compressed block.
//!
//! Preparation retains only checked source ranges and pending entropy state.
//! Execution writes into caller-owned block staging; history and frame state
//! are published together only after the complete block has validated. The
//! prepared value, frame state, history binding, staging, and both exclusive
//! pages must keep stable addresses for the executor lifetime. Source backing
//! and dictionary-history bytes must remain alive and immutable for that whole
//! lifetime, and must not alias any executor state or mutable workspace.
//!
//! A successfully executed block leases `staging[0..committedBytes().len]`
//! until `drain` has consumed it. The caller must not reuse or mutate that
//! storage while the lease is active.
const std = @import("std");
const core = @import("../../core.zig");
const history_workspace = @import("../decode/history_workspace.zig");
const output_history = @import("output_history.zig");
const stable_output = @import("../decode/stable_output.zig");
const block_limit = @import("../frame/block_limit.zig");
const execution = @import("compressed_block/execute.zig");
const fused_wrap = @import("compressed_block/fused_wrap.zig");
const preparation = @import("compressed_block/prepare.zig");
const staged_match = @import("compressed_block/staged_match.zig");
const workspace = @import("compressed_block/workspace.zig");
const source_frame = @import("frame.zig");
const source_huffman = @import("huffman.zig");
const literal_stream = @import("literal_stream.zig");
const source_sequence_cursor = @import("sequence_cursor.zig");
const source_input = @import("input.zig");

const Count = core.StreamCount;

pub const Error = core.Error || source_input.Error;

pub const HistoryCommit = enum { retain, retire, contiguous, wrapping };

pub const Limits = struct {
    /// Maximum decoded block size imposed by the frame format.
    block_decoded_max: usize,
    /// Independent caller policy.
    max_block_size: usize = block_limit.maximum,
    frame_decoded_max: Count,
    expected_frame_size: ?Count = null,
    container_decoded_size: ?Count = null,
    history_commit: HistoryCommit = .retain,
};

pub const Phase = enum {
    sequence,
    sequence_literals,
    sequence_match,
    tail_literals,
    finalize,
    committed,
    drained,
};

pub const Snapshot = struct {
    phase: Phase,
    staged_len: usize,
    drained_len: usize,
    committed: bool,
    failed: bool,
};

pub const DrainResult = struct {
    written: usize,
    status: Status,

    pub const Status = enum {
        need_output,
        done,
    };
};

pub fn FrameState(comptime HuffmanCodec: type, comptime SequenceCodec: type) type {
    return struct {
        huffman: ?HuffmanCodec.Table = null,
        sequence_tables: ?SequenceCodec.Tables = null,
        repeated_offsets: [3]usize = .{ 1, 4, 8 },
        frame_decoded: Count = 0,
    };
}

pub const Prepared = preparation.Prepared;

/// Parse one outer compressed block in the same error-priority order as the
/// slice decoder: literal prefix, Huffman preparation, literal layout finish,
/// then sequence preparation. The committed frame state is never modified.
pub fn prepare(
    comptime HuffmanCodec: type,
    comptime SequenceCodec: type,
    block: source_frame.BlockLayout,
    committed: *const FrameState(HuffmanCodec, SequenceCodec),
    scratch: []u8,
) Error!Prepared(HuffmanCodec, SequenceCodec) {
    return preparation.prepare(
        HuffmanCodec,
        SequenceCodec,
        block,
        committed,
        scratch,
    );
}

pub fn Executor(comptime HuffmanCodec: type, comptime SequenceCodec: type) type {
    return struct {
        const Self = @This();
        const State = FrameState(HuffmanCodec, SequenceCodec);
        const BlockPrepared = Prepared(HuffmanCodec, SequenceCodec);
        const LiteralStream = literal_stream.Stream(HuffmanCodec);
        const SequenceCursor = source_sequence_cursor.Cursor(SequenceCodec);

        prepared: *const BlockPrepared,
        committed: *State,
        history: *history_workspace.Binding,
        dictionary_history: []const u8,
        staging: []u8,
        limits: Limits,
        literals: LiteralStream,
        sequences: ?SequenceCursor,
        initial_frame_decoded: Count,
        initial_history_head: usize,
        initial_history_len: usize,
        phase: Phase,
        written: usize = 0,
        literal_run_remaining: usize = 0,
        match_offset: usize = 0,
        match_len: usize = 0,
        drain_offset: usize = 0,
        failure: ?Error = null,

        /// Validate every caller-owned workspace before initializing either
        /// source cursor. This makes undersized, inactive, or aliasing plans
        /// fail before the first source callback. `dictionary_history` must
        /// be the exact immutable history slice whose length configured the
        /// binding; it is borrowed for the full executor lifetime and must
        /// not alias executor state or mutable workspace. Pass `&.{}` when
        /// the frame has no dictionary history.
        pub fn init(
            prepared: *const BlockPrepared,
            committed: *State,
            history: *history_workspace.Binding,
            dictionary_history: []const u8,
            staging: []u8,
            literal_page: []u8,
            sequence_page: []u8,
            limits: Limits,
        ) Error!Self {
            return initImpl(prepared, committed, history, dictionary_history, staging, literal_page, sequence_page, limits, false, {});
        }

        pub fn executeHistoryBlock(
            prepared: *const BlockPrepared,
            committed: *State,
            history: *history_workspace.Binding,
            staging: []u8,
            literal_page: []u8,
            sequence_page: []u8,
            limits: Limits,
            comptime mode: output_history.Mode,
            block: output_history.BlockFor(mode),
        ) Error![]const u8 {
            var executor = if (mode == .wrapping)
                try initImpl(prepared, committed, history, &.{}, staging, literal_page, sequence_page, limits, true, block)
            else
                try init(prepared, committed, history, &.{}, staging, literal_page, sequence_page, limits);
            try execution.driveFresh(&executor, mode, block);
            return try executor.committedBytes();
        }

        pub fn executeStagedBlock(
            prepared: *const BlockPrepared,
            committed: *State,
            history: *history_workspace.Binding,
            dictionary_history: []const u8,
            staging: []u8,
            literal_page: []u8,
            sequence_page: []u8,
            limits: Limits,
        ) Error![]const u8 {
            var executor = try init(prepared, committed, history, dictionary_history, staging, literal_page, sequence_page, limits);
            try execution.driveFresh(&executor, .staging, {});
            return try executor.committedBytes();
        }

        /// Trial over immutable bytes. A rejected trial leaves all published
        /// state intact so the original executor can determine the error.
        pub fn executeFusedHistory(
            comptime raw_literals: bool,
            prepared: *const BlockPrepared,
            committed: *State,
            history: *history_workspace.Binding,
            staging: []u8,
            literal_page: []u8,
            sequence_page: []u8,
            limits: Limits,
            block: output_history.Block,
        ) Error![]const u8 {
            return executeFused(raw_literals, prepared, committed, history, &.{}, staging, literal_page, sequence_page, limits, block);
        }

        /// Decode into independent staging. Only a successful trial appends
        /// the output to the history ring or advances decoded frame state.
        pub fn executeFusedStaged(
            comptime raw_literals: bool,
            prepared: *const BlockPrepared,
            committed: *State,
            history: *history_workspace.Binding,
            dictionary_history: []const u8,
            staging: []u8,
            literal_page: []u8,
            sequence_page: []u8,
            limits: Limits,
        ) Error![]const u8 {
            const block: staged_match.Block = .{
                .bytes = staging,
                .history = history,
                .dictionary = dictionary_history,
                .frame_decoded = committed.frame_decoded,
            };
            return executeFused(raw_literals, prepared, committed, history, dictionary_history, staging, literal_page, sequence_page, limits, block);
        }

        fn executeFused(
            comptime raw_literals: bool,
            prepared: *const BlockPrepared,
            committed: *State,
            history: *history_workspace.Binding,
            dictionary_history: []const u8,
            staging: []u8,
            literal_page: []u8,
            sequence_page: []u8,
            limits: Limits,
            block: anytype,
        ) Error![]const u8 {
            const staged = @TypeOf(block) == staged_match.Block;
            const linear = limits.history_commit == .contiguous;
            if (staged) {
                if (limits.history_commit != .retain and limits.history_commit != .retire)
                    return error.InvalidBlockPlan;
            } else if (!linear and limits.history_commit != .wrapping) return error.InvalidBlockPlan;
            const backing = prepared.literals.header_range.source.residentBacking() orelse
                return error.InvalidBlockPlan;
            const source_huf = if (raw_literals) {} else if (prepared.pending_huffman) |*huf|
                huf
            else
                return error.InvalidBlockPlan;
            if (raw_literals) {
                if (prepared.literals.kind != .raw or prepared.pending_huffman != null or
                    prepared.literals.streams != .none)
                    return error.InvalidBlockPlan;
            } else if (prepared.literals.streams != .four or
                prepared.literals.regenerated_size == 0 or prepared.literals.regenerated_size > literal_page.len)
            {
                return error.InvalidBlockPlan;
            }
            const sequences = if (prepared.pending_sequences) |*seq| seq else return error.InvalidBlockPlan;
            const block_max = @min(limits.block_decoded_max, limits.max_block_size);
            if (staging.len < block_max or (!staged and staging.len != block_max) or
                sequences.sequence_count == 0 or
                literal_page.len < literal_stream.minimum_page_len or
                sequence_page.len < literal_stream.minimum_page_len)
                return error.InvalidBlockPlan;
            try workspace.validatePrepared(prepared, limits.block_decoded_max);
            try block_limit.admit(prepared.literals.regenerated_size, limits.max_block_size);
            try workspace.validateHistory(
                history.*,
                if (staged or linear) committed.frame_decoded else 0,
                dictionary_history.len,
                limits.block_decoded_max,
            );
            if (!staged) {
                if (linear) {
                    if (block.previous_end != 0) return error.InvalidBlockPlan;
                    try workspace.validateContiguousOutput(history.*, committed.frame_decoded, 0, staging);
                }
                try block.validate(history.storage, history.window, block_max, committed.frame_decoded);
                if (staging.ptr != block.destination(block_max).ptr) return error.InvalidBlockPlan;
            }
            try workspace.validateAliases(prepared, committed, history, dictionary_history, if (staged) staging else &.{}, literal_page, sequence_page);
            if (stable_output.overlaps(backing, history.storage) or
                (staged and stable_output.overlaps(backing, staging)) or
                stable_output.overlaps(backing, literal_page) or
                stable_output.overlaps(backing, sequence_page) or
                stable_output.overlaps(backing, std.mem.asBytes(committed)) or
                stable_output.overlaps(backing, std.mem.asBytes(history)))
                return error.InvalidBlockPlan;

            const available = try fused_wrap.outputCeiling(committed.frame_decoded, block_max, limits);
            const literals: []const u8 = if (raw_literals) raw: {
                const bytes = prepared.literals.literal_payload.residentBytes() orelse
                    return error.InvalidBlockPlan;
                if (bytes.len != prepared.literals.regenerated_size or
                    stable_output.overlaps(bytes, history.storage) or
                    (staged and stable_output.overlaps(bytes, staging)))
                    return error.InvalidBlockPlan;
                break :raw bytes;
            } else huffman: {
                const dest = literal_page[0..prepared.literals.regenerated_size];
                try HuffmanCodec.decodeResident(prepared.literals.streams, &source_huf.table, dest);
                break :huffman dest;
            };
            const result = try fused_wrap.execute(
                SequenceCodec,
                sequences,
                committed.repeated_offsets,
                block,
                history.window,
                available,
                literals,
            );
            const next = try core.stream_count.addLocal(committed.frame_decoded, result.written);
            if (prepared.last)
                if (limits.expected_frame_size) |expected|
                    if (next != expected) return error.SizeMismatch;

            if (linear) history.commitContiguous(block.start + result.written);
            if (staged and limits.history_commit == .retain)
                history.append(staging[0..result.written]);
            if (!raw_literals) {
                if (source_huf.replace_on_block_success) committed.huffman = source_huf.table;
            }
            committed.sequence_tables = sequences.tables;
            committed.repeated_offsets = result.repeated_offsets;
            committed.frame_decoded = next;
            return staging[0..result.written];
        }

        fn initImpl(
            prepared: *const BlockPrepared,
            committed: *State,
            history: *history_workspace.Binding,
            dictionary_history: []const u8,
            staging: []u8,
            literal_page: []u8,
            sequence_page: []u8,
            limits: Limits,
            comptime wrapping: bool,
            block: if (wrapping) output_history.Block else void,
        ) Error!Self {
            try block_limit.validate(limits.max_block_size);
            const staging_required = @min(limits.block_decoded_max, limits.max_block_size);
            if (staging.len < staging_required)
                return error.OutputTooSmall;
            if (literal_page.len < literal_stream.minimum_page_len or
                sequence_page.len < literal_stream.minimum_page_len)
                return error.OutputTooSmall;
            try workspace.validatePrepared(prepared, limits.block_decoded_max);
            try block_limit.admit(prepared.literals.regenerated_size, limits.max_block_size);
            try workspace.validateHistory(
                history.*,
                if (wrapping) 0 else committed.frame_decoded,
                dictionary_history.len,
                limits.block_decoded_max,
            );
            if (wrapping) {
                try block.validate(history.storage, history.window, staging_required, committed.frame_decoded);
                if (staging.ptr != block.destination(staging_required).ptr or staging.len != staging_required)
                    return error.InvalidBlockPlan;
            } else if (limits.history_commit == .contiguous) {
                try workspace.validateContiguousOutput(history.*, committed.frame_decoded, dictionary_history.len, staging);
            } else if (limits.history_commit == .wrapping) {
                return error.InvalidBlockPlan;
            }
            try workspace.validateAliases(
                prepared,
                committed,
                history,
                dictionary_history,
                // The contiguous reservation was proved to be in the
                // unused tail of the fully checked history storage.
                if (wrapping or limits.history_commit == .contiguous) &.{} else staging,
                literal_page,
                sequence_page,
            );
            try workspace.validateInitialFrameLimits(
                committed.frame_decoded,
                limits.frame_decoded_max,
                limits.expected_frame_size,
            );

            const pending_huffman: ?*const source_huffman.Prepared(HuffmanCodec) =
                if (prepared.pending_huffman) |*pending| pending else null;
            const literals = try literal_stream.init(
                HuffmanCodec,
                prepared.literals,
                pending_huffman,
                literal_page,
            );

            var sequences: ?SequenceCursor = null;
            if (prepared.pending_sequences) |*pending| {
                sequences = try source_sequence_cursor.init(
                    SequenceCodec,
                    pending,
                    committed.repeated_offsets,
                    sequence_page,
                );
            }

            return .{
                .prepared = prepared,
                .committed = committed,
                .history = history,
                .dictionary_history = dictionary_history,
                .staging = staging,
                .limits = limits,
                .literals = literals,
                .sequences = sequences,
                .initial_frame_decoded = committed.frame_decoded,
                .initial_history_head = history.head,
                .initial_history_len = history.len,
                .phase = if (sequences == null) .tail_literals else .sequence,
            };
        }

        /// Execute the rest of the block. `SourceReadFailed` and
        /// `TruncatedFrame` preserve a retryable instance. Literal execution
        /// advances `written` by the exact committed prefix reported by the
        /// literal stream; sequence reads remain atomic in their own cursor.
        pub fn execute(self: *Self) Error!void {
            return self.executeMode(.staging, {});
        }

        pub fn executeInHistory(self: *Self) Error!void {
            return self.executeMode(.linear, {});
        }

        fn executeMode(self: *Self, comptime mode: output_history.Mode, block: output_history.BlockFor(mode)) Error!void {
            if (self.phase == .committed or self.phase == .drained)
                return error.InvalidStreamState;
            if (self.failure != null) return error.InvalidStreamState;
            if (self.committed.frame_decoded != self.initial_frame_decoded or
                self.history.head != self.initial_history_head or
                self.history.len != self.initial_history_len)
                return error.InvalidStreamState;

            std.debug.assert((self.limits.history_commit == .contiguous) == (mode == .linear));
            std.debug.assert((self.limits.history_commit == .wrapping) == (mode == .wrapping));
            execution.drive(self, mode, block) catch |err| {
                if (!isRetryableSourceError(err)) self.failure = err;
                return err;
            };
        }

        /// Copy committed bytes into an arbitrarily small destination. A zero
        /// destination makes no progress. Before successful execution there
        /// is no public output and this returns `InvalidStreamState`.
        pub fn drain(self: *Self, destination: []u8) Error!DrainResult {
            switch (self.phase) {
                .committed => {},
                .drained => return .{ .written = 0, .status = .done },
                else => return error.InvalidStreamState,
            }
            const remaining = self.written - self.drain_offset;
            const amount = @min(destination.len, remaining);
            if (amount == 0) {
                if (remaining == 0) {
                    self.phase = .drained;
                    return .{ .written = 0, .status = .done };
                }
                return .{ .written = 0, .status = .need_output };
            }
            if (stable_output.overlaps(
                destination[0..amount],
                self.staging[0..self.written],
            )) return error.InvalidBlockPlan;
            @memcpy(
                destination[0..amount],
                self.staging[self.drain_offset..][0..amount],
            );
            self.drain_offset += amount;
            if (self.drain_offset == self.written) self.phase = .drained;
            return .{
                .written = amount,
                .status = if (self.phase == .drained) .done else .need_output,
            };
        }

        /// Borrow the successful block lease before it has been fully drained.
        pub fn committedBytes(self: *const Self) Error![]const u8 {
            if (self.phase != .committed) return error.InvalidStreamState;
            return self.staging[0..self.written];
        }

        pub fn snapshot(self: *const Self) Snapshot {
            const committed_block = self.phase == .committed or self.phase == .drained;
            return .{
                .phase = self.phase,
                .staged_len = self.written,
                .drained_len = self.drain_offset,
                .committed = committed_block,
                .failed = self.failure != null,
            };
        }
    };
}

fn isRetryableSourceError(err: Error) bool {
    return err == error.SourceReadFailed or err == error.TruncatedFrame;
}
