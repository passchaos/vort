const std = @import("std");
const core = @import("../../../core.zig");
const count = core.stream_count;
const Count = core.StreamCount;
const member_prefix = @import("member_prefix.zig");
const member_checkpoint = @import("member_checkpoint.zig");
const zlib_header = @import("../../zlib_header.zig");
const wrapper_count = @import("wrapper_count.zig");
const clone_storage = @import("../clone_storage.zig");
const block_position = @import("../block_boundary_position.zig");
const block_restart = @import("../block_restart.zig");
const DecodeMark = @import("../decode_mark.zig").DecodeMark;
const step_borrows = @import("step_borrows.zig");
const dictionary_borrows = @import("dictionary_borrows.zig");
const history_export = @import("history_export.zig");
const sync_recovery = @import("sync_recovery.zig");
const PreparedDictionary = @import("../../zlib/prepared_dictionary.zig").PreparedDictionary;

/// Trusted progress after a zlib member in the original source and sink ranges.
pub const MemberCheckpoint = struct {
    /// End of the last complete Adler footer, relative to the source range.
    input_read: Count,
    /// Acknowledged plaintext relative to the destination offset.
    output_written: Count,
    /// Number of complete members, including empty ones.
    member_count: Count,
    /// Start of the last complete member, relative to the source range.
    member_offset: Count,
    /// Plaintext length of the last complete member.
    member_output: Count,
};

/// Incremental zlib wrapper around the raw stored/fixed/dynamic decoder. The
/// raw decoder stops at the final DEFLATE block and leaves the Adler footer
/// unconsumed for this wrapper.
pub fn Decoder(comptime Codec: type) type {
    return struct {
        options: Options,
        raw: Codec.RawDecoder,
        phase: Phase = .header,
        requested_stop: block_position.StepStop = .none,
        header: [2]u8 = undefined,
        header_received: usize = 0,
        footer: [4]u8 = undefined,
        footer_received: usize = 0,
        dictid: [4]u8 = undefined,
        dictid_received: usize = 0,
        required_dictionary_id: ?u32 = null,
        dictionary: []const u8 = &.{},
        dictionary_available: bool = false,
        prepared_dictionary_id: ?u32 = null,
        dictionaries: ?Codec.DictionarySet = null,
        adler: Codec.Adler32 = Codec.Adler32.init(),
        input_finished: bool = false,
        total_input: Count = 0,
        total_output: Count = 0,
        stream_output: Count = 0,
        stream_count: Count = 0,
        stream_offset: Count = 0,
        member_end_offset: ?Count = null,
        next_member_prefix: member_prefix.Prefix = member_prefix.Prefix.init(),
        last_error_name: []const u8 = "",
        last_error_phase: Phase = .header,
        last_error_stream_index: ?Count = null,
        last_error_stream_offset: ?Count = null,
        last_error_input_offset: ?Count = null,
        last_error_output_offset: ?Count = null,
        last_step_progress: core.Progress = .{},

        const Self = @This();
        pub const Error = Codec.Error;
        pub const CloneError = Codec.RawDecoder.CloneError;
        pub const CloneStorage = Codec.RawDecoder.CloneStorage;
        pub const Options = struct {
            max_output_len: Count = std.math.maxInt(Count),
            /// Maximum CMF/CINFO-declared window (8 through 15 bits).
            max_window_bits: u4 = 15,
            /// Reject matches outside the member's CMF/CINFO-declared window.
            enforce_window_distance: bool = false,
            /// Maximum zlib members per logical stream, including empty ones.
            max_members: Count = std.math.maxInt(Count),
            expected_output_len: ?Count = null,
            track_symbol_positions: bool = false,
            allow_concatenated: bool = false,
            /// Ignore the Adler comparison while still reading a full footer
            /// and maintaining the checksum of all produced bytes.
            ignore_adler: bool = false,
            /// Leave a nonmember suffix unconsumed. With concatenation, commit
            /// to the next member after its complete CMF/FLG pair is valid.
            allow_trailing_data: bool = false,
        };
        pub const Phase = enum { header, dictid, raw, footer, between_streams, done };
        pub const Snapshot = struct {
            phase: Phase,
            total_input: Count,
            total_output: Count,
            stream_output: Count,
            stream_count: Count,
            stream_index: Count,
            stream_offset: Count,
            stream_input: Count,
            member_end_offset: ?Count,
            trailing_prefix_len: usize,
            header_received: usize,
            dictid_received: usize,
            footer_received: usize,
            last_error_name: []const u8,
            last_error_phase: ?Phase,
            last_error_stream_index: ?Count,
            last_error_stream_offset: ?Count,
            last_error_input_offset: ?Count,
            last_error_output_offset: ?Count,
            last_step_progress: core.Progress,
            done: bool,
        };

        pub fn init(options: Options, history: []u8) Error!Self {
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
        /// Preserve header/DICTID/footer progress and checksum state. Configured
        /// dictionaries and set entries remain immutable borrows shared by both
        /// copies until neither copy will decode or reset with that configuration.
        /// Destination, history and attached workspace must stay at stable,
        /// independent addresses. Failure leaves all caller storage unchanged.
        pub fn cloneInto(self: *const Self, destination: *Self, storage: CloneStorage) CloneError!void {
            try clone_storage.validateWrapper(self, destination, storage);
            try clone_storage.rejectDestinationOverlap(destination, storage, self.dictionary);
            if (self.dictionaries) |dictionaries| {
                try clone_storage.rejectDestinationOverlap(destination, storage, std.mem.sliceAsBytes(dictionaries.entries));
                for (dictionaries.entries) |entry|
                    try clone_storage.rejectDestinationOverlap(destination, storage, entry.bytes);
            }
            var raw_copy: Codec.RawDecoder = undefined;
            try self.raw.cloneInto(&raw_copy, storage);
            destination.* = self.*;
            destination.raw = raw_copy;
            clone_storage.rebindRaw(&destination.raw);
        }
        /// Keep the configured dictionary borrowed for DICTID validation on
        /// this stream, reset, and later concatenated members. After a member
        /// is seeded, decoding uses its copied history suffix rather than the
        /// borrowed bytes; retain the configuration for any future reuse.
        pub fn initWithDictionary(options: Options, history: []u8, dictionary: []const u8) Error!Self {
            var decoder = try init(options, history);
            decoder.dictionary = dictionary;
            decoder.dictionary_available = true;
            return decoder;
        }
        /// Reuse the complete dictionary ID across members and reset. Only
        /// the prepared history suffix remains borrowed by this decoder.
        pub fn initWithPreparedDictionary(options: Options, history: []u8, dictionary: PreparedDictionary) Error!Self {
            var decoder = try initWithDictionary(options, history, dictionary.history);
            decoder.prepared_dictionary_id = dictionary.id;
            return decoder;
        }
        /// The set and its dictionary bytes remain borrowed for member lookup.
        /// A missing entry may be supplied explicitly for the current member.
        pub fn initWithDictionarySet(options: Options, history: []u8, dictionaries: Codec.DictionarySet) Error!Self {
            var decoder = try init(options, history);
            decoder.dictionaries = dictionaries;
            return decoder;
        }
        pub fn reset(self: *Self) void {
            self.raw.reset();
            self.phase = .header;
            self.header_received = 0;
            self.footer_received = 0;
            self.dictid_received = 0;
            self.required_dictionary_id = null;
            self.adler = Codec.Adler32.init();
            self.input_finished = false;
            self.total_input = 0;
            self.total_output = 0;
            self.stream_output = 0;
            self.stream_count = 0;
            self.stream_offset = 0;
            self.member_end_offset = null;
            self.next_member_prefix.reset();
            self.configureRawForStream();
            self.clearError();
            self.last_step_progress = .{};
        }

        /// Available only after all four DICTID bytes were accepted and while
        /// that request remains unresolved. Success, reset, and a new member
        /// clear it; a partial DICTID or a stream without FDICT returns null.
        pub fn requiredDictionaryId(self: *const Self) ?u32 {
            if (self.phase != .dictid or self.dictid_received != self.dictid.len) return null;
            return self.required_dictionary_id;
        }

        /// End of the last complete member whose footer passed the configured
        /// validation. Accepted bytes probing a suffix are excluded.
        pub fn memberEndOffset(self: *const Self) ?Count {
            return self.member_end_offset;
        }

        pub fn sourceZlibMemberCheckpoint(self: *const Self) ?MemberCheckpoint {
            if (!self.options.allow_concatenated or self.phase != .between_streams or self.member_end_offset != self.total_input)
                return null;
            return .{
                .input_read = self.total_input,
                .output_written = self.total_output,
                .member_count = self.stream_count,
                .member_offset = self.stream_offset,
                .member_output = self.stream_output,
            };
        }

        pub fn restoreZlibMemberCheckpoint(self: *Self, checkpoint: MemberCheckpoint) Error!void {
            if (!self.options.allow_concatenated or self.phase != .header or self.total_input != 0 or self.input_finished)
                return error.InvalidStreamState;
            // The shortest member holds CMF/FLG, a two-byte empty fixed block,
            // and Adler-32. A preset dictionary adds four more bytes.
            try member_checkpoint.validate(checkpoint, self.header.len + 2 + self.footer.len);
            if (checkpoint.member_count > self.options.max_members) return error.OutputLimitExceeded;
            if (checkpoint.output_written > self.remainingRawLimit()) return self.cumulativeLimitError();

            self.phase = .between_streams;
            self.total_input = checkpoint.input_read;
            self.total_output = checkpoint.output_written;
            self.stream_count = checkpoint.member_count;
            self.stream_offset = checkpoint.member_offset;
            self.stream_output = checkpoint.member_output;
            self.member_end_offset = checkpoint.input_read;
            self.header_received = self.header.len;
            self.footer_received = self.footer.len;
        }

        /// A possible next header accepted on an earlier step becomes trailing
        /// data only after the probe rejects the suffix or `finish` declares EOF.
        /// Prepend these borrowed bytes to the caller's unconsumed input suffix
        /// to recover all trailing data.
        pub fn trailingPrefix(self: *const Self) []const u8 {
            if (self.phase != .done) return &.{};
            return self.next_member_prefix.bytes[0..self.next_member_prefix.received];
        }

        /// Borrow bytes only during this call, verify their Adler-32 ID, and
        /// copy the required suffix into caller-owned raw history. The bytes
        /// may be released after return: this override is not cached for reset
        /// or later members. On mismatch the same request remains resumable.
        /// Supply the unconsumed input suffix again after successful provision.
        pub fn provideDictionary(self: *Self, dictionary: []const u8) Error!void {
            return self.provide(dictionary, null);
        }
        /// Copy the prepared suffix for this member only. The caller may
        /// release its storage as soon as this operation returns.
        pub fn providePreparedDictionary(self: *Self, dictionary: PreparedDictionary) Error!void {
            return self.provide(dictionary.history, dictionary.id);
        }
        fn provide(self: *Self, dictionary: []const u8, prepared_id: ?u32) Error!void {
            const id = self.requiredDictionaryId() orelse return error.InvalidStreamState;
            if (self.input_finished) return error.InvalidStreamState;
            try dictionary_borrows.validateSeed(std.mem.asBytes(self), self.raw.history, dictionary);
            if ((prepared_id orelse Codec.Adler32.hash(dictionary)) != id) return self.fail(.dictid, error.DictionaryMismatch);
            try self.acceptDictionary(dictionary);
        }
        pub fn snapshot(self: *const Self) Snapshot {
            return .{
                .phase = self.phase,
                .total_input = self.total_input,
                .total_output = self.total_output,
                .stream_output = self.stream_output,
                .stream_count = self.stream_count,
                .stream_index = self.diagnosticStreamIndex(self.phase),
                .stream_offset = self.stream_offset,
                .stream_input = self.streamInput(),
                .member_end_offset = self.member_end_offset,
                .trailing_prefix_len = self.trailingPrefix().len,
                .header_received = self.header_received,
                .dictid_received = self.dictid_received,
                .footer_received = self.footer_received,
                .last_error_name = self.last_error_name,
                .last_error_phase = if (self.last_error_name.len == 0) null else self.last_error_phase,
                .last_error_stream_index = self.last_error_stream_index,
                .last_error_stream_offset = self.last_error_stream_offset,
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
                .recoverability_hint_name = if (std.mem.eql(u8, self.last_error_name, @errorName(error.TruncatedFrame))) "truncated_input" else if (std.mem.eql(u8, self.last_error_name, @errorName(error.NeedDictionary)) or std.mem.eql(u8, self.last_error_name, @errorName(error.DictionaryMismatch))) "retry_with_dictionary" else if (self.last_error_name.len == 0) "none" else "payload_corrupt",
            };
        }
        /// A complete unresolved DICTID takes precedence over EOF: return
        /// NeedDictionary without sealing input, so the caller may supply the
        /// dictionary and resubmit bytes this decoder has not accepted. Call
        /// finish again after recovery and input consumption. All other finish
        /// calls seal input; nonempty input afterward is rejected.
        pub fn finish(self: *Self) Error!void {
            if (self.requiredDictionaryId() != null) return self.fail(.dictid, error.NeedDictionary);
            self.input_finished = true;
            if (self.options.allow_concatenated and self.phase == .between_streams) {
                try self.validateExpectedOutput();
                self.phase = .done;
                return;
            }
            if (self.phase != .done) return self.fail(self.phase, error.TruncatedFrame);
            try self.validateExpectedOutput();
        }

        pub fn step(self: *Self, input: []const u8, output: []u8) Error!core.StepResult {
            return self.stepAdmitted(input, output, .none);
        }

        /// Decode at most `limit` bytes into a contiguous history slice.
        /// A zero limit allows input progress. A positive result reports
        /// `need_output`; consume or copy it before the next mutating call.
        /// Drain any active raw semantic block before switching to this API.
        pub fn stepBorrowed(self: *Self, input: []const u8, limit: usize) Error!Codec.RawDecoder.BorrowedStepResult {
            return self.stepBorrowedInternal(input, limit, .none);
        }

        /// Borrow a contiguous history slice and pause at the next nonfinal
        /// DEFLATE block end. A `block_boundary` result has status `.need_input`
        /// and may contain plaintext. Consume or copy the slice before the next
        /// mutating call. After final block output, resume to read the Adler footer.
        pub fn stepBorrowedToBlockBoundary(self: *Self, input: []const u8, limit: usize) Error!Codec.RawDecoder.BorrowedStepResult {
            return self.stepBorrowedInternal(input, limit, .block);
        }

        /// Borrow output through the next block header. Check
        /// `blockHeaderEndPosition` for the pause before payload decoding.
        pub fn stepBorrowedToBlockHeaderEnd(self: *Self, input: []const u8, limit: usize) Error!Codec.RawDecoder.BorrowedStepResult {
            return self.stepBorrowedInternal(input, limit, .block_header);
        }

        /// In concatenated mode, stop after the next complete Adler footer.
        /// The pause returns `need_input` before accepting the next CMF/FLG.
        pub fn stepBorrowedToMemberBoundary(self: *Self, input: []const u8, limit: usize) Error!Codec.RawDecoder.BorrowedStepResult {
            return self.stepBorrowedInternal(input, limit, .member);
        }

        fn stepBorrowedInternal(self: *Self, input: []const u8, limit: usize, stop: BorrowedOutput.Stop) Error!Codec.RawDecoder.BorrowedStepResult {
            var output: BorrowedOutput = .{ .limit = limit, .stop = stop };
            const stepped = try self.stepAdmitted(input, &output, if (stop == .block_header) .block_header else .none);
            return .{
                .progress = stepped.progress,
                .status = stepped.status,
                .output = output.bytes,
                .block_boundary = stepped.block_boundary,
            };
        }

        const BorrowedOutput = struct {
            const Stop = enum { none, block, block_header, member };

            limit: usize,
            stop: Stop,
            bytes: []const u8 = &.{},
        };

        fn stepAdmitted(self: *Self, input: []const u8, output: anytype, stop: block_position.StepStop) Error!core.StepResult {
            const borrow_output = @TypeOf(output) == *BorrowedOutput;
            const semantic_admitted = if (borrow_output) admitted: {
                if (self.raw.phase == .fast_dynamic_block) return error.InvalidStreamState;
                if (self.raw.history.len == 0) return error.OutputTooSmall;
                const receiver = std.mem.asBytes(self);
                try step_borrows.validate(receiver, input, &.{}, self.raw.history);
                try self.validateSourceBorrows(receiver, &.{});
                break :admitted true;
            } else try self.admitStep(input, output);
            if (stop != .none) self.requested_stop = stop;
            defer if (stop != .none) {
                self.requested_stop = .none;
            };
            // Retain the attachment, while keeping an unsafe optional workspace
            // inactive for every raw drain and member transition in this call.
            const workspace = self.raw.semantic_decoder;
            if (!semantic_admitted) self.raw.semantic_decoder = null;
            defer if (!borrow_output) {
                self.raw.semantic_decoder = workspace;
            };
            self.last_step_progress = .{};
            const before = wrapper_count.Before.init(self.total_input, self.total_output);
            const stepped = self.stepInternal(input, output) catch |err| {
                self.last_step_progress = try before.progress(self.total_input, self.total_output);
                return self.fail(self.phase, err);
            };
            self.last_step_progress = stepped.progress;
            return stepped;
        }

        /// Advance through wrapper header/dictionary phases until the next
        /// compressed-block boundary, an input/output wait, or completion.
        /// `block_boundary` reports a stop between blocks with remaining input.
        pub fn stepToBlockBoundary(self: *Self, input: []const u8, output: []u8) Error!core.StepResult {
            return self.stepAdmitted(input, output, .block);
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
            return self.stepAdmitted(input, output, .block_header);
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
            return self.stepAdmitted(input, output, .sync_point);
        }

        /// Length of the current member's retained history.
        pub fn retainedHistoryLen(self: *const Self) usize {
            return self.raw.retainedHistoryLen();
        }

        /// Copy the current member's retained history oldest first.
        pub fn copyHistory(self: *const Self, output: []u8) Error![]u8 {
            return history_export.copyWrapper(self, self, output);
        }

        /// Capture the next payload block for raw restart, not wrapper replay.
        pub fn captureBlockRestart(self: *const Self, history_output: []u8) Error!block_restart.Point {
            return block_restart.captureWrapper(self, self, history_output);
        }

        /// Recover within the active DEFLATE payload. Any offered bytes must
        /// begin at this wrapper's accepted input offset. Footer checks still
        /// follow the caller's options, including ignore_adler.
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
        /// bytes. The member checksum cannot be reconstructed after corrupted
        /// input, so callers that need the recovered suffix should use
        /// `ignore_adler` (the footer is still consumed).
        pub fn resumeAfterSync(self: *Self, skipped_input: usize) Error!void {
            if (self.phase != .raw) return error.InvalidStreamState;
            const resumed_input = try count.addLocal(self.total_input, skipped_input);
            try self.raw.resumeAfterSync(skipped_input);
            self.total_input = resumed_input;
            self.clearError();
        }

        fn admitStep(self: *const Self, input: []const u8, output: []u8) Error!bool {
            const writers = if (self.input_finished or self.phase == .done)
                output[0..0]
            else
                step_borrows.outputPrefix(self.options, self.total_output, output);
            const receiver = std.mem.asBytes(self);
            var admitted = try step_borrows.rawAdmission(receiver, &self.raw, input, writers);
            if (self.dictionary_available) {
                const dictionary_admitted = try step_borrows.dictionaryAdmission(receiver, &self.raw, writers, self.dictionary);
                admitted = admitted and dictionary_admitted;
            }
            if (self.dictionaries) |dictionaries| {
                const set_admitted = try step_borrows.setAdmission(receiver, &self.raw, writers, dictionaries);
                admitted = admitted and set_admitted;
            }
            return admitted;
        }

        /// Check configured dictionaries against storage the source pump can overwrite.
        pub fn validateSourceBorrows(self: *const Self, receiver: []const u8, input_scratch: []u8) Error!void {
            if (self.dictionary_available)
                try step_borrows.validateDictionary(receiver, self.raw.history, input_scratch, self.dictionary);
            if (self.dictionaries) |dictionaries|
                try step_borrows.validateSet(receiver, self.raw.history, input_scratch, dictionaries);
        }

        fn stepInternal(self: *Self, input: []const u8, output: anytype) Error!core.StepResult {
            const borrow_output = @TypeOf(output) == *BorrowedOutput;
            if (self.input_finished) {
                if (input.len != 0) return self.fail(self.phase, error.TrailingData);
                if (self.phase != .done) return self.fail(self.phase, error.TruncatedFrame);
                return .{ .status = .done };
            }
            var input_read: usize = 0;
            var output_written: usize = 0;
            while (true) switch (self.phase) {
                .header => {
                    const n = @min(self.header.len - self.header_received, input.len - input_read);
                    if (n != 0) {
                        const next_input = try count.addLocal(self.total_input, n);
                        @memcpy(self.header[self.header_received..][0..n], input[input_read..][0..n]);
                        self.header_received += n;
                        input_read += n;
                        self.total_input = next_input;
                    }
                    if (self.header_received != self.header.len) return result(input_read, output_written, .need_input);
                    try self.validateHeader();
                    wrapper_count.admitMember(self.stream_count, self.options.max_members) catch |err| return self.fail(.header, err);
                    self.phase = if ((self.header[1] & 0x20) != 0) .dictid else .raw;
                },
                .dictid => {
                    const n = @min(self.dictid.len - self.dictid_received, input.len - input_read);
                    if (n != 0) {
                        const next_input = try count.addLocal(self.total_input, n);
                        @memcpy(self.dictid[self.dictid_received..][0..n], input[input_read..][0..n]);
                        self.dictid_received += n;
                        input_read += n;
                        self.total_input = next_input;
                    }
                    if (self.dictid_received != self.dictid.len) return result(input_read, output_written, .need_input);
                    const id = std.mem.readInt(u32, &self.dictid, .big);
                    self.required_dictionary_id = id;
                    if (self.dictionaries) |dictionaries| {
                        if (dictionaries.findEntry(id)) |entry| {
                            if (entry.prepared or Codec.Adler32.hash(entry.bytes) == id) {
                                try self.acceptDictionary(entry.bytes);
                                continue;
                            }
                        }
                    } else if (self.dictionary_available and id == (self.prepared_dictionary_id orelse Codec.Adler32.hash(self.dictionary))) {
                        try self.acceptDictionary(self.dictionary);
                        continue;
                    }
                    return self.fail(.dictid, error.NeedDictionary);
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
                        if (borrow_output and output_written != 0) return result(input_read, output_written, .need_output);
                        if (drained.status == .done) continue;
                        if (drained.status == .need_output) {
                            // A match copy can fill this output slice exactly and
                            // then return need_output after normalizing back to the
                            // symbol phase. Re-enter once to let an already-buffered
                            // EOB advance to the footer; zero-progress need_output
                            // below is the real request for caller space.
                            if (drained.progress.output_written != 0) continue;
                            if (self.remainingRawLimit() == 0) return self.fail(.raw, self.cumulativeLimitError());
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
                    if (borrow_output and output_written != 0) return result(input_read, output_written, .need_output);
                    if (supplied.status == .done) continue;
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
                    try Codec.validateFooter(self.footer, self.adler.digest(), self.options.ignore_adler);
                    try count.advance(&self.stream_count, 1);
                    self.member_end_offset = self.total_input;
                    self.next_member_prefix.reset();
                    self.phase = if (self.options.allow_concatenated) .between_streams else .done;
                    if (borrow_output and output.stop == .member and self.phase == .between_streams)
                        return result(input_read, output_written, .need_input);
                },
                .between_streams => {
                    if (input_read == input.len) return result(input_read, output_written, .need_input);
                    if (self.options.allow_trailing_data) {
                        const probed = try wrapper_count.probe(&self.next_member_prefix, .zlib, &self.total_input, input[input_read..]);
                        input_read += probed.accepted;
                        switch (probed.decision) {
                            .need_input => return result(input_read, output_written, .need_input),
                            .trailing => {
                                try self.validateExpectedOutput();
                                self.phase = .done;
                                return result(input_read, output_written, .done);
                            },
                            .member => {
                                self.beginStream();
                                self.stream_offset = self.total_input - count.fromLocal(self.header.len);
                                self.header = self.next_member_prefix.bytes;
                                self.header_received = self.header.len;
                                self.next_member_prefix.reset();
                                continue;
                            },
                        }
                    }
                    self.beginStream();
                },
                .done => {
                    if (!self.options.allow_trailing_data and input_read != input.len) return self.fail(.done, error.TrailingData);
                    return result(input_read, output_written, .done);
                },
            };
        }

        fn validateHeader(self: *Self) Error!void {
            const window_bits = zlib_header.windowBits(self.header[0], self.header[1]) catch |err| return self.fail(.header, err);
            zlib_header.admitWindow(window_bits, self.options.max_window_bits) catch |err| return self.fail(.header, err);
            self.raw.options.max_distance = zlib_header.maxDistance(window_bits, self.options.enforce_window_distance);
        }
        fn beginStream(self: *Self) void {
            self.raw.reset();
            self.configureRawForStream();
            self.phase = .header;
            self.header_received = 0;
            self.footer_received = 0;
            self.dictid_received = 0;
            self.required_dictionary_id = null;
            self.dictionary = if (self.dictionaries == null) self.dictionary else "";
            self.adler = Codec.Adler32.init();
            self.stream_output = 0;
            self.stream_offset = self.total_input;
        }
        fn configureRawForStream(self: *Self) void {
            self.raw.options.max_distance = Codec.RawDecoder.required_history_len;
            self.raw.options.max_output_len = self.remainingRawLimit();
            self.raw.options.expected_output_len = if (self.options.allow_concatenated) null else self.options.expected_output_len;
            self.raw.options.track_symbol_positions = self.options.track_symbol_positions;
        }
        fn remainingRawLimit(self: *const Self) Count {
            return rawLimit(self.options, self.total_output);
        }
        fn validateExpectedOutput(self: *Self) Error!void {
            if (self.options.expected_output_len) |expected|
                if (self.total_output != expected) return self.fail(self.phase, error.SizeMismatch);
        }
        fn acceptDictionary(self: *Self, dictionary: []const u8) Error!void {
            try self.raw.seedDictionary(dictionary);
            self.required_dictionary_id = null;
            self.phase = .raw;
            self.clearError();
        }
        fn clearError(self: *Self) void {
            self.last_error_name = "";
            self.last_error_phase = .header;
            self.last_error_stream_index = null;
            self.last_error_stream_offset = null;
            self.last_error_input_offset = null;
            self.last_error_output_offset = null;
        }
        fn stepRaw(self: *Self, input: []const u8, output: anytype, input_read: *usize, output_written: *usize) Error!core.StepResult {
            const borrow_output = @TypeOf(output) == *BorrowedOutput;
            // Raw decoding may consume input or write output before returning
            // an error. Bound both windows before handing them to the raw state.
            const supplied = wrapper_count.inputWindow(self.total_input, input);
            const available_output = if (borrow_output) available: {
                const tail = self.raw.history[self.raw.history_pos..];
                break :available tail[0..@min(output.limit, tail.len)];
            } else output[output_written.*..];
            const destination = wrapper_count.outputWindow(self.total_output, self.stream_output, available_output);
            const before = wrapper_count.Before.init(self.raw.total_input, self.raw.total_output);
            const stepped = (if (borrow_output) self.stepRawBorrowed(supplied, destination.len, output) else switch (self.requested_stop) {
                .none => self.raw.step(supplied, destination),
                .block => self.raw.stepToBlockBoundary(supplied, destination),
                .block_header => self.raw.stepToBlockHeaderEnd(supplied, destination),
                .sync_point => self.raw.stepToSyncPoint(supplied, destination),
            }) catch |err| {
                const partial = try before.progress(self.raw.total_input, self.raw.total_output);
                try self.recordRawProgress(partial, destination[0..partial.output_written], input_read, output_written);
                return self.failRaw(err);
            };
            const produced = if (borrow_output) output.bytes else destination[0..stepped.progress.output_written];
            try self.recordRawProgress(stepped.progress, produced, input_read, output_written);
            if (stepped.status == .need_input and supplied.len < input.len and stepped.progress.input_read == supplied.len and
                (!borrow_output or produced.len == 0) and !stepped.block_boundary and
                !self.requested_stop.reachedPayloadPause(&self.raw))
                return error.IntegerOverflow;
            // Re-enter once after a nonempty copy so a buffered EOB can still
            // complete a stream whose last byte filled the counter exactly.
            if (stepped.status == .need_output and stepped.progress.output_written == 0 and
                (self.total_output == std.math.maxInt(Count) or self.stream_output == std.math.maxInt(Count)))
                return error.IntegerOverflow;
            return stepped;
        }
        fn stepRawBorrowed(self: *Self, input: []const u8, limit: usize, output: *BorrowedOutput) Error!core.StepResult {
            const stepped = try switch (output.stop) {
                .block => self.raw.stepBorrowedToBlockBoundary(input, limit),
                .block_header => self.raw.stepBorrowedToBlockHeaderEnd(input, limit),
                .none, .member => self.raw.stepBorrowed(input, limit),
            };
            output.bytes = stepped.output;
            return .{ .progress = stepped.progress, .status = stepped.status, .block_boundary = stepped.block_boundary };
        }
        fn recordRawProgress(self: *Self, progress: core.Progress, produced: []const u8, input_read: *usize, output_written: *usize) Error!void {
            const next_input = try count.addLocal(self.total_input, progress.input_read);
            const next_output = try count.addLocal(self.total_output, produced.len);
            const next_member_output = try count.addLocal(self.stream_output, produced.len);
            input_read.* += progress.input_read;
            self.total_input = next_input;
            if (produced.len == 0) return;
            self.adler.update(produced);
            output_written.* += produced.len;
            self.total_output = next_output;
            self.stream_output = next_member_output;
        }
        fn cumulativeLimitError(self: *const Self) Error {
            if (self.options.expected_output_len) |expected| {
                if (expected <= self.options.max_output_len) return error.SizeMismatch;
            }
            return error.OutputLimitExceeded;
        }
        fn failRaw(self: *Self, err: Error) Error {
            // In concatenated mode the raw decoder's per-stream limit is the
            // remaining cumulative allowance. Reaching a caller-pledged exact
            // size is a size mismatch, not a configured safety-limit failure.
            if (self.options.allow_concatenated and err == error.OutputLimitExceeded)
                return self.fail(.raw, self.cumulativeLimitError());
            return self.fail(.raw, err);
        }
        fn diagnosticStreamIndex(self: *const Self, phase: Phase) Count {
            if ((phase == .between_streams or phase == .done) and self.stream_count != 0) return self.stream_count - 1;
            return self.stream_count;
        }
        fn streamInput(self: *const Self) Count {
            const end = if (self.phase == .between_streams or self.phase == .done)
                self.member_end_offset orelse self.total_input
            else
                self.total_input;
            return end - self.stream_offset;
        }
        fn fail(self: *Self, phase: Phase, err: Error) Error {
            self.last_error_name = @errorName(err);
            self.last_error_phase = phase;
            self.last_error_stream_index = self.diagnosticStreamIndex(phase);
            self.last_error_stream_offset = self.stream_offset;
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
