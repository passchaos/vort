const std = @import("std");
const core = @import("../../../core.zig");
const count = core.stream_count;
const Count = core.StreamCount;
const member_prefix = @import("member_prefix.zig");
const member_checkpoint = @import("member_checkpoint.zig");
const wrapper_count = @import("wrapper_count.zig");
const clone_storage = @import("../clone_storage.zig");
const block_position = @import("../block_boundary_position.zig");
const block_restart = @import("../block_restart.zig");
const DecodeMark = @import("../decode_mark.zig").DecodeMark;
const history_export = @import("history_export.zig");
const sync_recovery = @import("sync_recovery.zig");
const step_borrows = @import("step_borrows.zig");
const header_events = @import("gzip_header_events.zig");

/// Trusted progress at a complete member in the original source and sink ranges.
pub const MemberCheckpoint = struct {
    /// End of the last complete footer, relative to the original source range.
    input_read: Count,
    /// Confirmed plaintext bytes, relative to the original destination offset.
    output_written: Count,
    /// Number of complete members, including empty ones.
    member_count: Count,
    /// Start of the last complete member, relative to the original source range.
    member_offset: Count,
    /// Plaintext length of the last complete member.
    member_output: Count,
};

/// Incremental gzip decoder with opt-in concatenated-member support. The raw
/// decoder stops at the final DEFLATE block and leaves the footer unconsumed.
/// Each member gets independent header, history, CRC-32, and ISIZE state while
/// stream output limits remain cumulative.
pub fn Decoder(comptime Codec: type) type {
    return struct {
        options: Options,
        raw: Codec.RawDecoder,
        phase: Phase = .header,
        requested_stop: block_position.StepStop = .none,
        header: [10]u8 = undefined,
        header_received: usize = 0,
        header_crc: Codec.Crc32 = Codec.Crc32.init(),
        flags: u8 = 0,
        xlen_bytes: [2]u8 = undefined,
        xlen_received: usize = 0,
        optional_remaining: usize = 0,
        header_crc_bytes: [2]u8 = undefined,
        header_crc_received: usize = 0,
        footer: [8]u8 = undefined,
        footer_received: usize = 0,
        crc: Codec.Crc32 = Codec.Crc32.init(),
        input_finished: bool = false,
        total_input: Count = 0,
        total_output: Count = 0,
        member_output: Count = 0,
        member_count: Count = 0,
        member_offset: Count = 0,
        member_end_offset: ?Count = null,
        padding_started: bool = false,
        prefix: member_prefix.Prefix = .{},
        last_error_name: []const u8 = "",
        last_error_phase: Phase = .header,
        last_error_member_index: ?Count = null,
        last_error_member_offset: ?Count = null,
        last_error_input_offset: ?Count = null,
        last_error_output_offset: ?Count = null,
        last_step_progress: core.Progress = .{},

        const Self = @This();
        pub const Error = Codec.Error;
        pub const BorrowedStepResult = Codec.RawDecoder.BorrowedStepResult;
        pub const CloneError = Codec.RawDecoder.CloneError;
        pub const CloneStorage = Codec.RawDecoder.CloneStorage;
        pub const MemberHeader = header_events.MemberHeader;
        pub const HeaderField = header_events.Field;
        pub const HeaderEvent = header_events.Event;
        pub const HeaderObserver = header_events.Observer;
        pub const Options = struct {
            max_output_len: Count = std.math.maxInt(Count),
            /// Maximum gzip members per logical stream, including empty ones.
            max_members: Count = std.math.maxInt(Count),
            expected_output_len: ?Count = null,
            track_symbol_positions: bool = false,
            max_header_metadata_len: usize = 1 << 20,
            ignore_crc32: bool = false,
            ignore_isize: bool = false,
            allow_concatenated: bool = false,
            /// Leave a suffix unconsumed after a validated member. In
            /// concatenated mode, a complete gzip magic commits to validating
            /// the next member; a split candidate prefix can be recovered with
            /// `trailingPrefix` after this decoder reaches done.
            allow_trailing_data: bool = false,
            /// Consume an all-zero tail after the last validated footer.
            /// Once padding starts, no later member is allowed. Call finish
            /// at EOF. Mutually exclusive with allow_trailing_data.
            allow_trailing_zero_padding: bool = false,
        };
        pub const Phase = enum { header, extra_len, extra_payload, filename, comment, header_crc, raw, footer, between_members, done };
        pub const Snapshot = struct {
            phase: Phase,
            total_input: Count,
            total_output: Count,
            member_output: Count,
            /// Number of complete footers accepted under the selected checks.
            member_count: Count,
            /// Zero-based active member, or the last validated member at EOF.
            member_index: Count,
            /// Compressed-stream offset of the active or last validated member.
            member_offset: Count,
            member_input: Count,
            member_end_offset: ?Count,
            trailing_prefix_len: usize,
            header_received: usize,
            footer_received: usize,
            last_error_name: []const u8,
            last_error_phase: ?Phase,
            last_error_member_index: ?Count,
            last_error_member_offset: ?Count,
            /// Cumulative compressed offset at which the error was detected.
            last_error_input_offset: ?Count,
            last_error_output_offset: ?Count,
            last_step_progress: core.Progress,
            done: bool,
        };

        pub fn init(options: Options, history: []u8) Error!Self {
            if (options.allow_trailing_data and options.allow_trailing_zero_padding) return error.InvalidBlockPlan;
            return .{
                .options = options,
                .raw = try Codec.RawDecoder.initWithHistory(.{
                    .max_output_len = initialRawLimit(options),
                    .expected_output_len = if (options.allow_concatenated) null else options.expected_output_len,
                    .track_symbol_positions = options.track_symbol_positions,
                    .allow_trailing_data = true,
                }, history),
            };
        }
        pub fn cloneHistoryLen(self: *const Self) usize {
            return self.raw.cloneHistoryLen();
        }
        /// Copy complete wrapper and raw state, including partial optional
        /// headers, footer/checksum progress and concatenated-member counters.
        /// Destination, history and attached workspace must stay at stable,
        /// independent addresses. Failure leaves all caller storage unchanged.
        pub fn cloneInto(self: *const Self, destination: *Self, storage: CloneStorage) CloneError!void {
            try clone_storage.validateWrapper(self, destination, storage);
            var raw_copy: Codec.RawDecoder = undefined;
            try self.raw.cloneInto(&raw_copy, storage);
            destination.* = self.*;
            destination.raw = raw_copy;
            clone_storage.rebindRaw(&destination.raw);
        }
        pub fn reset(self: *Self) void {
            self.raw.reset();
            self.phase = .header;
            self.header_received = 0;
            self.footer_received = 0;
            self.header_crc = Codec.Crc32.init();
            self.flags = 0;
            self.xlen_received = 0;
            self.optional_remaining = 0;
            self.header_crc_received = 0;
            self.crc = Codec.Crc32.init();
            self.input_finished = false;
            self.total_input = 0;
            self.total_output = 0;
            self.member_output = 0;
            self.member_count = 0;
            self.member_offset = 0;
            self.member_end_offset = null;
            self.padding_started = false;
            self.prefix.reset();
            self.configureRawForMember();
            self.last_error_name = "";
            self.last_error_phase = .header;
            self.last_error_member_index = null;
            self.last_error_member_offset = null;
            self.last_error_input_offset = null;
            self.last_error_output_offset = null;
            self.last_step_progress = .{};
        }
        pub fn snapshot(self: *const Self) Snapshot {
            return .{
                .phase = self.phase,
                .total_input = self.total_input,
                .total_output = self.total_output,
                .member_output = self.member_output,
                .member_count = self.member_count,
                .member_index = self.diagnosticMemberIndex(self.phase),
                .member_offset = self.member_offset,
                .member_input = self.memberInput(),
                .member_end_offset = self.member_end_offset,
                .trailing_prefix_len = self.prefix.received,
                .header_received = self.header_received,
                .footer_received = self.footer_received,
                .last_error_name = self.last_error_name,
                .last_error_phase = if (self.last_error_name.len == 0) null else self.last_error_phase,
                .last_error_member_index = self.last_error_member_index,
                .last_error_member_offset = self.last_error_member_offset,
                .last_error_input_offset = self.last_error_input_offset,
                .last_error_output_offset = self.last_error_output_offset,
                .last_step_progress = self.last_step_progress,
                .done = self.phase == .done,
            };
        }
        pub fn diagnostics(self: *const Self) core.StreamingDiagnostics {
            return .{
                .phase_name = @tagName(self.phase),
                .input_read = self.total_input,
                .header_received = self.header_received,
                .frame_input_read = self.total_input,
                .output_written = self.total_output,
                .expected_output_len = self.options.expected_output_len,
                .last_error_name = self.last_error_name,
                .last_error_phase_name = if (self.last_error_name.len == 0) "" else @tagName(self.last_error_phase),
                .error_input_offset = self.last_error_input_offset,
                .error_output_offset = self.last_error_output_offset,
                .last_step_progress = self.last_step_progress,
                .recoverability_hint_name = if (std.mem.eql(u8, self.last_error_name, @errorName(error.TruncatedFrame))) "truncated_input" else if (std.mem.eql(u8, self.last_error_name, @errorName(error.BadGzipHeader))) "corrupt_header" else if (self.last_error_name.len == 0) "none" else "payload_corrupt",
            };
        }
        pub fn finish(self: *Self) Error!void {
            self.input_finished = true;
            if (self.phase == .between_members) {
                try self.validateExpectedOutput();
                self.phase = .done;
                return;
            }
            if (self.phase != .done) return self.fail(self.phase, error.TruncatedFrame);
            try self.validateExpectedOutput();
        }

        /// Bytes accepted while probing a split next-member magic which
        /// became trailing data. Prepend these to the caller's unconsumed
        /// suffix to recover the complete tail. Valid members never leave a
        /// prefix here, and reset clears it.
        pub fn trailingPrefix(self: *const Self) []const u8 {
            if (self.phase != .done) return &.{};
            return self.prefix.bytes[0..self.prefix.received];
        }
        /// Compressed offset immediately after the last validated footer.
        /// Unlike total_input this excludes trailing probes and zero padding.
        pub fn memberEndOffset(self: *const Self) ?Count {
            return self.member_end_offset;
        }

        pub fn sourceGzipMemberCheckpoint(self: *const Self) ?MemberCheckpoint {
            if (!self.options.allow_concatenated or self.phase != .between_members or self.member_end_offset != self.total_input)
                return null;
            return .{
                .input_read = self.total_input,
                .output_written = self.total_output,
                .member_count = self.member_count,
                .member_offset = self.member_offset,
                .member_output = self.member_output,
            };
        }

        pub fn restoreGzipMemberCheckpoint(self: *Self, checkpoint: MemberCheckpoint) Error!void {
            // Even an empty member needs a fixed header, a final DEFLATE
            // block of at least two bytes, and the footer.
            const min_member_len = self.header.len + 2 + self.footer.len;
            if (!self.options.allow_concatenated or self.phase != .header or self.total_input != 0 or self.input_finished)
                return error.InvalidStreamState;
            try member_checkpoint.validate(checkpoint, min_member_len);
            if (checkpoint.member_count > self.options.max_members) return error.OutputLimitExceeded;
            if (checkpoint.output_written > self.remainingRawLimit()) return self.cumulativeLimitError();

            self.phase = .between_members;
            self.total_input = checkpoint.input_read;
            self.total_output = checkpoint.output_written;
            self.member_count = checkpoint.member_count;
            self.member_offset = checkpoint.member_offset;
            self.member_output = checkpoint.member_output;
            self.member_end_offset = checkpoint.input_read;
            self.header_received = self.header.len;
            self.footer_received = self.footer.len;
        }

        /// Advance through wrapper header/footer phases until the next
        /// compressed-block boundary, an input/output wait, or completion.
        /// `block_boundary` reports a stop between blocks with remaining input.
        pub fn stepToBlockBoundary(self: *Self, input: []const u8, output: []u8) Error!core.StepResult {
            return self.stepAdmitted(input, output, .block, null);
        }

        /// Combine block-boundary stepping with synchronous header events.
        /// The same borrowing rules as `stepWithHeaderEvents` apply.
        pub fn stepToBlockBoundaryWithHeaderEvents(self: *Self, input: []const u8, output: []u8, observer: HeaderObserver) Error!core.StepResult {
            return self.stepAdmitted(input, output, .block, observer);
        }
        pub fn atBlockBoundary(self: *const Self) bool {
            return self.phase == .done or (self.phase == .raw and self.raw.atBlockBoundary());
        }

        /// Absolute payload checkpoint or the end of the last validated footer.
        pub fn blockBoundaryPosition(self: *const Self) ?block_position.Position {
            if (self.last_error_name.len != 0) return null;
            return switch (self.phase) {
                .raw => block_position.inWrapper(self.raw.blockBoundaryPosition() orelse return null, self.raw.total_input, self.total_input, self.total_output),
                .done => block_position.atByte(self.member_end_offset orelse return null, self.total_output),
                else => null,
            };
        }

        /// Pause after the next complete DEFLATE block header. A pause returns
        /// `.need_input` even with unconsumed input. The next step resumes decoding.
        pub fn stepToBlockHeaderEnd(self: *Self, input: []const u8, output: []u8) Error!core.StepResult {
            return self.stepAdmitted(input, output, .block_header, null);
        }

        /// Combine block-header stepping with synchronous member-header events.
        /// The same borrowing rules as `stepWithHeaderEvents` apply.
        pub fn stepToBlockHeaderEndWithHeaderEvents(self: *Self, input: []const u8, output: []u8, observer: HeaderObserver) Error!core.StepResult {
            return self.stepAdmitted(input, output, .block_header, observer);
        }

        pub fn atBlockHeaderEnd(self: *const Self) bool {
            return self.blockHeaderEndPosition() != null;
        }

        /// Absolute position of the intentional pause in the wrapped stream.
        pub fn blockHeaderEndPosition(self: *const Self) ?block_position.Position {
            if (self.input_finished or self.last_error_name.len != 0 or self.phase != .raw) return null;
            const position = self.raw.blockHeaderEndPosition() orelse return null;
            return block_position.inWrapper(position, self.raw.total_input, self.total_input, self.total_output);
        }

        /// Current payload mark in absolute wrapper coordinates.
        pub fn decodeMark(self: *const Self) ?DecodeMark {
            if (self.input_finished or self.last_error_name.len != 0 or self.phase != .raw) return null;
            const mark = self.raw.decodeMark() orelse return null;
            return mark.inWrapper(self.raw.total_input, self.raw.total_output, self.total_input, self.total_output);
        }

        pub fn atSyncPoint(self: *const Self) bool {
            return !self.input_finished and self.last_error_name.len == 0 and
                self.phase == .raw and self.raw.atSyncPoint();
        }

        pub fn syncPointPosition(self: *const Self) ?block_position.Position {
            if (!self.atSyncPoint()) return null;
            return block_position.atByte(self.total_input, self.total_output);
        }

        /// Stop before a stored block's LEN/NLEN in the active payload.
        pub fn stepToSyncPoint(self: *Self, input: []const u8, output: []u8) Error!core.StepResult {
            return self.stepAdmitted(input, output, .sync_point, null);
        }

        /// Combine sync-point stepping with synchronous header observation.
        pub fn stepToSyncPointWithHeaderEvents(self: *Self, input: []const u8, output: []u8, observer: HeaderObserver) Error!core.StepResult {
            return self.stepAdmitted(input, output, .sync_point, observer);
        }

        /// Length of the current member's retained history.
        pub fn retainedHistoryLen(self: *const Self) usize {
            return self.raw.retainedHistoryLen();
        }

        /// Copy the current member's retained history oldest first.
        pub fn copyHistory(self: *const Self, output: []u8) Error![]u8 {
            return history_export.copyWrapper(self, self, output);
        }

        /// Capture a raw restart point at the next payload block.
        pub fn captureBlockRestart(self: *const Self, history_output: []u8) Error!block_restart.Point {
            return block_restart.captureWrapper(self, self, history_output);
        }

        /// Recover within the active DEFLATE payload. Any offered bytes must
        /// begin at this wrapper's accepted input offset. Footer checks still
        /// follow the caller's options, including ignore_crc32 and ignore_isize.
        pub fn syncToFullFlush(self: *Self, input: []const u8) Error!sync_recovery.Result {
            if (self.input_finished or self.phase != .raw) return error.InvalidStreamState;
            const sync = try sync_recovery.advance(&self.raw, std.mem.asBytes(self), self.total_input, input);
            self.total_input += count.fromLocal(sync.input_read);
            self.last_step_progress = .{ .input_read = sync.input_read };
            if (sync.found) self.clearError();
            return sync;
        }

        /// Resume raw-DEFLATE decoding after an external scanner consumed the
        /// `00 00 ff ff` full-flush marker. The wrapper stays in the same
        /// member; its cumulative counters advance by the skipped payload
        /// bytes. The member checksums cannot be reconstructed after corrupted
        /// input, so callers that need the recovered suffix should use
        /// `ignore_crc32` and `ignore_isize` (the footer is still consumed).
        pub fn resumeAfterSync(self: *Self, skipped_input: usize) Error!void {
            if (self.phase != .raw) return error.InvalidStreamState;
            const resumed_input = try count.addLocal(self.total_input, skipped_input);
            try self.raw.resumeAfterSync(skipped_input);
            self.total_input = resumed_input;
            self.clearError();
        }

        fn clearError(self: *Self) void {
            self.last_error_name = "";
            self.last_error_phase = .header;
            self.last_error_member_index = null;
            self.last_error_member_offset = null;
            self.last_error_input_offset = null;
            self.last_error_output_offset = null;
        }

        pub fn step(self: *Self, input: []const u8, output: []u8) Error!core.StepResult {
            return self.stepAdmitted(input, output, .none, null);
        }

        /// Observe member headers during this step without buffering them.
        /// Pass an observer on every call that may consume header bytes; the
        /// observer is not retained and omitted events are not replayed.
        /// Do not reenter or mutate the decoder, input, output, history or
        /// workspace from the callback. Copy borrowed field bytes to keep them.
        pub fn stepWithHeaderEvents(self: *Self, input: []const u8, output: []u8, observer: HeaderObserver) Error!core.StepResult {
            return self.stepAdmitted(input, output, .none, observer);
        }

        /// Decode at most `limit` bytes into a contiguous span of the member's
        /// history. A nonempty span returns `.need_output` and stays readable
        /// until the next mutating call. Call again to process the footer or
        /// resume pending payload. A zero limit permits input-only progress.
        /// Input, decoder storage, and history must be disjoint. An active
        /// semantic raw block returns `InvalidStreamState`.
        pub fn stepBorrowed(self: *Self, input: []const u8, limit: usize) Error!BorrowedStepResult {
            return self.stepBorrowedInternal(input, limit, null, .none);
        }

        /// Observe headers while stepping with borrowed output. Header events
        /// follow the same rules as `stepWithHeaderEvents`.
        pub fn stepBorrowedWithHeaderEvents(self: *Self, input: []const u8, limit: usize, observer: HeaderObserver) Error!BorrowedStepResult {
            return self.stepBorrowedInternal(input, limit, observer, .none);
        }

        /// Borrow a contiguous history slice and pause at the next nonfinal
        /// DEFLATE block end. A `block_boundary` result has status `.need_input`
        /// and may contain plaintext. Consume or copy the slice before the next
        /// mutating call. After final block output, resume to read the gzip footer.
        /// The observer follows the borrowing rules of `stepWithHeaderEvents`.
        pub fn stepBorrowedToBlockBoundary(self: *Self, input: []const u8, limit: usize, observer: ?HeaderObserver) Error!BorrowedStepResult {
            return self.stepBorrowedInternal(input, limit, observer, .block);
        }

        /// Borrow output through the next block header. Check
        /// `blockHeaderEndPosition` for the pause before payload decoding.
        pub fn stepBorrowedToBlockHeaderEnd(self: *Self, input: []const u8, limit: usize, observer: ?HeaderObserver) Error!BorrowedStepResult {
            return self.stepBorrowedInternal(input, limit, observer, .block_header);
        }

        /// Stop after the next complete footer in concatenated mode, before
        /// accepting the next member's header. A pause returns `.need_input`.
        pub fn stepBorrowedToMemberBoundary(self: *Self, input: []const u8, limit: usize, observer: ?HeaderObserver) Error!BorrowedStepResult {
            return self.stepBorrowedInternal(input, limit, observer, .member);
        }

        const BorrowedOutput = struct {
            const Stop = enum { none, block, block_header, member };

            limit: usize,
            stop: Stop,
            span: []const u8 = &.{},
        };

        fn stepBorrowedInternal(self: *Self, input: []const u8, limit: usize, observer: ?HeaderObserver, stop: BorrowedOutput.Stop) Error!BorrowedStepResult {
            if (self.raw.phase == .fast_dynamic_block) return error.InvalidStreamState;
            if (self.raw.history.len == 0) return error.OutputTooSmall;
            try step_borrows.validate(std.mem.asBytes(self), input, &.{}, self.raw.history);
            var output: BorrowedOutput = .{ .limit = limit, .stop = stop };
            const stepped = try self.stepAdmitted(input, &output, if (stop == .block_header) .block_header else .none, observer);
            return .{
                .progress = stepped.progress,
                .status = stepped.status,
                .output = output.span,
                .block_boundary = stepped.block_boundary,
            };
        }

        fn stepAdmitted(self: *Self, input: []const u8, output: anytype, stop: block_position.StepStop, observer: ?HeaderObserver) Error!core.StepResult {
            const borrow_output = @TypeOf(output) == *BorrowedOutput;
            const semantic_admitted = if (borrow_output) true else try self.admitStep(input, output);
            if (stop != .none) self.requested_stop = stop;
            defer if (stop != .none) {
                self.requested_stop = .none;
            };
            const workspace = self.raw.semantic_decoder;
            if (!semantic_admitted) self.raw.semantic_decoder = null;
            defer if (!borrow_output) {
                self.raw.semantic_decoder = workspace;
            };
            self.last_step_progress = .{};
            const before = wrapper_count.Before.init(self.total_input, self.total_output);
            const stepped = self.stepInternal(input, output, observer) catch |err| {
                self.last_step_progress = try before.progress(self.total_input, self.total_output);
                return self.fail(self.phase, err);
            };
            self.last_step_progress = stepped.progress;
            return stepped;
        }

        fn admitStep(self: *const Self, input: []const u8, output: []u8) Error!bool {
            const writers = if (self.input_finished or self.phase == .done)
                output[0..0]
            else
                step_borrows.outputPrefix(self.options, self.total_output, output);
            return step_borrows.rawAdmission(std.mem.asBytes(self), &self.raw, input, writers);
        }

        fn stepInternal(self: *Self, input: []const u8, output: anytype, observer: ?HeaderObserver) Error!core.StepResult {
            const borrow_output = @TypeOf(output) == *BorrowedOutput;
            if (self.input_finished) {
                if (input.len != 0) return self.fail(self.phase, error.TrailingData);
                return .{ .status = if (self.phase == .done) .done else .need_input };
            }
            var input_read: usize = 0;
            var output_written: usize = 0;
            while (true) switch (self.phase) {
                .header => {
                    const n = @min(self.header.len - self.header_received, input.len - input_read);
                    if (n != 0) {
                        const next_input = try count.addLocal(self.total_input, n);
                        @memcpy(self.header[self.header_received..][0..n], input[input_read..][0..n]);
                        self.header_crc.update(input[input_read..][0..n]);
                        self.header_received += n;
                        input_read += n;
                        self.total_input = next_input;
                    }
                    if (self.header_received != self.header.len) return result(input_read, output_written, .need_input);
                    try self.validateHeader();
                    wrapper_count.admitMember(self.member_count, self.options.max_members) catch |err| return self.fail(.header, err);
                    self.flags = self.header[3];
                    if (observer) |sink| sink.emit(.{ .start = MemberHeader.fromFixed(
                        &self.header,
                        self.member_count,
                        self.member_offset,
                    ) });
                    self.advanceOptionalPhase(observer);
                },
                .extra_len => {
                    while (self.xlen_received < 2) {
                        if (input_read == input.len) return result(input_read, output_written, .need_input);
                        const next_input = try count.addLocal(self.total_input, 1);
                        const byte = input[input_read];
                        self.xlen_bytes[self.xlen_received] = byte;
                        self.header_crc.update(input[input_read .. input_read + 1]);
                        self.xlen_received += 1;
                        input_read += 1;
                        self.total_input = next_input;
                    }
                    self.optional_remaining = std.mem.readInt(u16, &self.xlen_bytes, .little);
                    if (self.optional_remaining > self.options.max_header_metadata_len) return self.fail(.extra_len, error.OutputLimitExceeded);
                    self.phase = .extra_payload;
                },
                .extra_payload => {
                    const n = @min(self.optional_remaining, input.len - input_read);
                    if (n != 0) {
                        const next_input = try count.addLocal(self.total_input, n);
                        const bytes = input[input_read..][0..n];
                        const previous_remaining = self.optional_remaining;
                        self.header_crc.update(bytes);
                        self.optional_remaining -= n;
                        input_read += n;
                        self.total_input = next_input;
                        if (observer) |sink| {
                            const size = std.mem.readInt(u16, &self.xlen_bytes, .little);
                            sink.emitField(self.member_count, .extra, size - previous_remaining, bytes);
                        }
                    }
                    if (self.optional_remaining != 0) return result(input_read, output_written, .need_input);
                    self.flags &= ~@as(u8, 0x04);
                    self.advanceOptionalPhase(observer);
                },
                .filename, .comment => {
                    const start = input_read;
                    const offset = self.optional_remaining;
                    var terminated = false;
                    while (input_read < input.len) {
                        const next_input = try count.addLocal(self.total_input, 1);
                        const next_optional = std.math.add(usize, self.optional_remaining, 1) catch return self.fail(self.phase, error.IntegerOverflow);
                        const byte = input[input_read];
                        self.header_crc.update(input[input_read .. input_read + 1]);
                        input_read += 1;
                        self.total_input = next_input;
                        self.optional_remaining = next_optional;
                        if (next_optional > self.options.max_header_metadata_len) return self.fail(self.phase, error.OutputLimitExceeded);
                        if (byte == 0) {
                            terminated = true;
                            break;
                        }
                    }
                    if (observer) |sink| {
                        const field: HeaderField = if (self.phase == .filename) .filename else .comment;
                        const end = input_read - @intFromBool(terminated);
                        sink.emitField(self.member_count, field, offset, input[start..end]);
                    }
                    if (!terminated) return result(input_read, output_written, .need_input);
                    self.flags &= if (self.phase == .filename) ~@as(u8, 0x08) else ~@as(u8, 0x10);
                    self.optional_remaining = 0;
                    self.advanceOptionalPhase(observer);
                },
                .header_crc => {
                    while (self.header_crc_received < 2) {
                        if (input_read == input.len) return result(input_read, output_written, .need_input);
                        const next_input = try count.addLocal(self.total_input, 1);
                        self.header_crc_bytes[self.header_crc_received] = input[input_read];
                        self.header_crc_received += 1;
                        input_read += 1;
                        self.total_input = next_input;
                    }
                    const expected = std.mem.readInt(u16, &self.header_crc_bytes, .little);
                    if (expected != @as(u16, @truncate(self.header_crc.digest()))) return self.fail(.header_crc, error.BadGzipHeader);
                    self.flags &= ~@as(u8, 0x02);
                    self.completeHeader(observer);
                },
                .raw => {
                    // A paused dynamic header can use the contiguous input
                    // below to choose its payload decoder. Otherwise drain
                    // buffered bits first, including EOB after an exact fill.
                    if (input_read == input.len or !self.raw.atBlockHeaderEnd()) {
                        const drained = try self.stepRaw("", output, &input_read, &output_written);
                        if (drained.status == .done) self.phase = .footer;
                        if (drained.block_boundary or self.requested_stop.reachedPayloadPause(&self.raw)) {
                            var paused = result(input_read, output_written, .need_input);
                            paused.block_boundary = drained.block_boundary;
                            return paused;
                        }
                        if (borrow_output and drained.progress.output_written != 0) return result(input_read, output_written, .need_output);
                        if (drained.status == .done) continue;
                        if (drained.status == .need_output) {
                            if (drained.progress.output_written != 0) continue;
                            // The raw decoder can retain one decoded literal when
                            // passed an empty output slice. If the cumulative cap is
                            // already exhausted, surface the limit now rather than
                            // asking the caller for output that may not be written.
                            if (self.options.allow_concatenated and self.remainingRawLimit() == 0)
                                return self.fail(.raw, self.cumulativeLimitError());
                            return result(input_read, output_written, .need_output);
                        }
                    }
                    if (input_read == input.len) return result(input_read, output_written, .need_input);

                    const supplied = try self.stepRaw(input[input_read..], output, &input_read, &output_written);
                    if (supplied.status == .done) self.phase = .footer;
                    if (supplied.block_boundary or self.requested_stop.reachedPayloadPause(&self.raw)) {
                        var paused = result(input_read, output_written, .need_input);
                        paused.block_boundary = supplied.block_boundary;
                        return paused;
                    }
                    if (borrow_output and supplied.progress.output_written != 0) return result(input_read, output_written, .need_output);
                    if (supplied.status == .done) continue;
                    // Re-enter the raw phase once so an EOB already buffered
                    // behind an exactly filled caller output can advance to the
                    // footer. A pending literal or match immediately returns
                    // need_output from the drain at the top of this phase.
                    if (supplied.status == .need_output) continue;
                    if (input_read == input.len) return result(input_read, output_written, .need_input);
                },
                .footer => {
                    sync_recovery.copyBufferedPrefix(&self.raw, &self.footer, &self.footer_received);
                    const n = @min(self.footer.len - self.footer_received, input.len - input_read);
                    if (n != 0) {
                        const next_input = try count.addLocal(self.total_input, n);
                        @memcpy(self.footer[self.footer_received..][0..n], input[input_read..][0..n]);
                        self.footer_received += n;
                        input_read += n;
                        self.total_input = next_input;
                    }
                    if (self.footer_received != self.footer.len) return result(input_read, output_written, .need_input);
                    Codec.validateFooter(self.footer, self.crc.digest(), @as(u32, @truncate(self.member_output)), self.options.ignore_crc32, self.options.ignore_isize) catch |err|
                        return self.fail(.footer, err);
                    try count.advance(&self.member_count, 1);
                    self.member_end_offset = self.total_input;
                    self.prefix.reset();
                    self.phase = if (self.options.allow_concatenated or self.options.allow_trailing_zero_padding) .between_members else .done;
                    if (borrow_output and output.stop == .member and self.options.allow_concatenated)
                        return result(input_read, output_written, .need_input);
                },
                .between_members => {
                    if (input_read == input.len) return result(input_read, output_written, .need_input);
                    if (self.padding_started or (self.options.allow_trailing_zero_padding and input[input_read] == 0)) {
                        const suffix = input[input_read..];
                        var zeros: usize = 0;
                        while (zeros < suffix.len and suffix[zeros] == 0) : (zeros += 1) {}
                        self.total_input = try count.addLocal(self.total_input, zeros);
                        self.padding_started = true;
                        input_read += zeros;
                        if (input_read != input.len) return self.fail(.between_members, error.TrailingData);
                        return result(input_read, output_written, .need_input);
                    }
                    if (!self.options.allow_concatenated) return self.fail(.between_members, error.TrailingData);
                    if (!self.options.allow_trailing_data) {
                        self.beginMember(self.total_input);
                        continue;
                    }
                    const probed = try wrapper_count.probe(&self.prefix, .gzip, &self.total_input, input[input_read..]);
                    input_read += probed.accepted;
                    switch (probed.decision) {
                        .need_input => return result(input_read, output_written, .need_input),
                        .trailing => {
                            try self.validateExpectedOutput();
                            self.phase = .done;
                        },
                        .member => {
                            self.beginMember(self.total_input - 2);
                            @memcpy(self.header[0..2], &self.prefix.bytes);
                            self.header_received = 2;
                            self.header_crc.update(self.header[0..2]);
                            self.prefix.reset();
                        },
                    }
                },
                .done => {
                    if (input_read != input.len and !self.options.allow_trailing_data)
                        return self.fail(.done, error.TrailingData);
                    return result(input_read, output_written, .done);
                },
            };
        }

        fn validateHeader(self: *Self) Error!void {
            if (!std.mem.eql(u8, self.header[0..2], &.{ 0x1f, 0x8b })) return self.fail(.header, error.BadGzipHeader);
            if (self.header[2] != 8 or (self.header[3] & 0xe0) != 0) return self.fail(.header, error.BadGzipHeader);
        }
        fn advanceOptionalPhase(self: *Self, observer: ?HeaderObserver) void {
            if ((self.flags & 0x04) != 0) {
                self.phase = .extra_len;
            } else if ((self.flags & 0x08) != 0) {
                self.phase = .filename;
            } else if ((self.flags & 0x10) != 0) {
                self.phase = .comment;
            } else if ((self.flags & 0x02) != 0) {
                self.phase = .header_crc;
            } else {
                self.completeHeader(observer);
            }
        }
        fn completeHeader(self: *Self, observer: ?HeaderObserver) void {
            self.phase = .raw;
            if (observer) |sink| sink.emit(.{ .complete = .{
                .member_index = self.member_count,
                .header_end_offset = self.total_input,
            } });
        }
        fn beginMember(self: *Self, offset: Count) void {
            // RFC 1952 members are independent streams: a later member cannot
            // reference the prior member's DEFLATE window. Only wrapper-wide
            // byte accounting and limits survive this reset.
            self.raw.reset();
            self.configureRawForMember();
            self.phase = .header;
            self.header_received = 0;
            self.header_crc = Codec.Crc32.init();
            self.flags = 0;
            self.xlen_received = 0;
            self.optional_remaining = 0;
            self.header_crc_received = 0;
            self.footer_received = 0;
            self.crc = Codec.Crc32.init();
            self.member_output = 0;
            self.member_offset = offset;
        }
        fn configureRawForMember(self: *Self) void {
            self.raw.options.max_output_len = self.remainingRawLimit();
            // In concatenated mode no individual member is required to fill
            // the stream's exact size. The wrapper checks that cumulative size
            // only once EOF is declared through finish().
            self.raw.options.expected_output_len = if (self.options.allow_concatenated) null else self.options.expected_output_len;
            self.raw.options.track_symbol_positions = self.options.track_symbol_positions;
        }
        fn remainingRawLimit(self: *const Self) Count {
            return rawLimit(self.options, self.total_output);
        }
        fn cumulativeLimitError(self: *const Self) Error {
            if (self.options.expected_output_len) |expected| {
                if (expected <= self.options.max_output_len) return error.SizeMismatch;
            }
            return error.OutputLimitExceeded;
        }
        fn validateExpectedOutput(self: *Self) Error!void {
            if (self.options.expected_output_len) |expected| {
                if (self.total_output != expected) return self.fail(self.phase, error.SizeMismatch);
            }
        }
        fn stepRaw(self: *Self, input: []const u8, output: anytype, input_read: *usize, output_written: *usize) Error!core.StepResult {
            const borrow_output = @TypeOf(output) == *BorrowedOutput;
            // Raw decoding may consume input or write output before returning
            // an error. Bound both windows before handing them to the raw state.
            const supplied = wrapper_count.inputWindow(self.total_input, input);
            const available_output = if (borrow_output) blk: {
                // Keep the original tail for partial writes on a raw error.
                const tail = self.raw.history[self.raw.history_pos..];
                break :blk tail[0..@min(output.limit, tail.len)];
            } else output[output_written.*..];
            const destination = wrapper_count.outputWindow(self.total_output, self.member_output, available_output);
            const before = wrapper_count.Before.init(self.raw.total_input, self.raw.total_output);
            const raw_result: Error!core.StepResult = if (borrow_output) blk: {
                const borrowed = switch (output.stop) {
                    .block => self.raw.stepBorrowedToBlockBoundary(supplied, destination.len),
                    .block_header => self.raw.stepBorrowedToBlockHeaderEnd(supplied, destination.len),
                    .none, .member => self.raw.stepBorrowed(supplied, destination.len),
                };
                if (borrowed) |stepped| {
                    output.span = stepped.output;
                    break :blk .{ .progress = stepped.progress, .status = stepped.status, .block_boundary = stepped.block_boundary };
                } else |err| break :blk err;
            } else switch (self.requested_stop) {
                .none => self.raw.step(supplied, destination),
                .block => self.raw.stepToBlockBoundary(supplied, destination),
                .block_header => self.raw.stepToBlockHeaderEnd(supplied, destination),
                .sync_point => self.raw.stepToSyncPoint(supplied, destination),
            };
            const stepped = raw_result catch |err| {
                const partial = try before.progress(self.raw.total_input, self.raw.total_output);
                try self.recordRawProgress(partial, destination, input_read, output_written);
                return self.failRaw(err);
            };
            try self.recordRawProgress(stepped.progress, if (borrow_output) output.span else destination, input_read, output_written);
            if (stepped.status == .need_input and supplied.len < input.len and stepped.progress.input_read == supplied.len and
                !stepped.block_boundary and !self.requested_stop.reachedPayloadPause(&self.raw))
                return error.IntegerOverflow;
            // Re-enter once after a nonempty copy so a buffered EOB can still
            // complete a stream whose last byte filled the counter exactly.
            if (stepped.status == .need_output and stepped.progress.output_written == 0 and
                (self.total_output == std.math.maxInt(Count) or self.member_output == std.math.maxInt(Count)))
                return error.IntegerOverflow;
            return stepped;
        }
        fn recordRawProgress(self: *Self, progress: core.Progress, output: []const u8, input_read: *usize, output_written: *usize) Error!void {
            const next_input = try count.addLocal(self.total_input, progress.input_read);
            const next_output = try count.addLocal(self.total_output, progress.output_written);
            const next_member_output = try count.addLocal(self.member_output, progress.output_written);
            input_read.* += progress.input_read;
            self.total_input = next_input;
            if (progress.output_written == 0) return;
            const produced = output[0..progress.output_written];
            self.crc.update(produced);
            output_written.* += produced.len;
            self.total_output = next_output;
            self.member_output = next_member_output;
        }
        fn failRaw(self: *Self, err: Error) Error {
            if (self.options.allow_concatenated and err == error.OutputLimitExceeded)
                return self.fail(.raw, self.cumulativeLimitError());
            return self.fail(.raw, err);
        }
        fn diagnosticMemberIndex(self: *const Self, phase: Phase) Count {
            if ((phase == .between_members or phase == .done) and self.member_count != 0)
                return self.member_count - 1;
            return self.member_count;
        }
        fn memberInput(self: *const Self) Count {
            const end = if (self.phase == .between_members or self.phase == .done)
                self.member_end_offset orelse self.total_input
            else
                self.total_input;
            return end - self.member_offset;
        }
        fn fail(self: *Self, phase: Phase, err: Error) Error {
            self.last_error_name = @errorName(err);
            self.last_error_phase = phase;
            self.last_error_member_index = self.diagnosticMemberIndex(phase);
            self.last_error_member_offset = self.member_offset;
            self.last_error_input_offset = self.total_input;
            self.last_error_output_offset = self.total_output;
            return err;
        }
        fn result(input_read: usize, output_written: usize, status: core.StepResult.Status) core.StepResult {
            return .{ .progress = .{ .input_read = input_read, .output_written = output_written }, .status = status };
        }
    };
}

fn initialRawLimit(options: anytype) Count {
    return rawLimit(options, 0);
}

fn rawLimit(options: anytype, total_output: Count) Count {
    const max_remaining = if (total_output < options.max_output_len) options.max_output_len - total_output else 0;
    if (!options.allow_concatenated) return max_remaining;
    if (options.expected_output_len) |expected| {
        const expected_remaining = if (total_output < expected) expected - total_output else 0;
        return @min(max_remaining, expected_remaining);
    }
    return max_remaining;
}
