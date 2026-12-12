//! Auto-detecting zlib-or-gzip incremental facade. Raw DEFLATE remains
//! explicit because it has no wrapper signature.
const std = @import("std");
const core = @import("../../../core.zig");
const Count = core.StreamCount;
const clone_storage = @import("../clone_storage.zig");
const block_position = @import("../block_boundary_position.zig");
const block_restart = @import("../block_restart.zig");
const DecodeMark = @import("../decode_mark.zig").DecodeMark;
const step_borrows = @import("step_borrows.zig");
const dictionary_borrows = @import("dictionary_borrows.zig");
const history_export = @import("history_export.zig");
const sync_recovery = @import("sync_recovery.zig");
const wrapper_count = @import("wrapper_count.zig");
const GzipMemberCheckpoint = @import("gzip.zig").MemberCheckpoint;
const ZlibMemberCheckpoint = @import("zlib.zig").MemberCheckpoint;
const PreparedDictionary = @import("../../zlib/prepared_dictionary.zig").PreparedDictionary;

pub fn Decoder(comptime Codec: type) type {
    return struct {
        options: Options,
        history: []u8,
        configured_dictionary: DictionaryConfig = .none,
        active: Active = .detecting,
        prefix: [2]u8 = undefined,
        prefix_received: u2 = 0,
        detection_input_finished: bool = false,
        detection_error_name: []const u8 = "",
        detection_error_input_offset: ?Count = null,
        last_step_progress: core.Progress = .{},

        const Self = @This();
        const RawDecoder = @FieldType(Codec.ZlibDecoder, "raw");
        pub const Error = Codec.Error;
        pub const BorrowedStepResult = RawDecoder.BorrowedStepResult;
        pub const CloneError = Codec.ZlibDecoder.CloneError;
        pub const CloneStorage = Codec.ZlibDecoder.CloneStorage;
        pub const DictionarySet = Codec.DictionarySet;
        pub const HeaderObserver = Codec.GzipDecoder.HeaderObserver;
        pub const HeaderEvent = Codec.GzipDecoder.HeaderEvent;
        pub const HeaderField = Codec.GzipDecoder.HeaderField;
        pub const MemberHeader = Codec.GzipDecoder.MemberHeader;
        pub const Format = Codec.Format;
        pub const Phase = enum { detecting, zlib, gzip };

        /// A trusted boundary together with the wrapper selected for the stream.
        pub const DetectedMemberCheckpoint = struct {
            format: Format,
            input_read: Count,
            output_written: Count,
            member_count: Count,
            member_offset: Count,
            member_output: Count,

            fn fromMember(format: Format, saved: anytype) DetectedMemberCheckpoint {
                return .{
                    .format = format,
                    .input_read = saved.input_read,
                    .output_written = saved.output_written,
                    .member_count = saved.member_count,
                    .member_offset = saved.member_offset,
                    .member_output = saved.member_output,
                };
            }

            fn asMember(self: DetectedMemberCheckpoint, comptime Checkpoint: type) Checkpoint {
                return .{
                    .input_read = self.input_read,
                    .output_written = self.output_written,
                    .member_count = self.member_count,
                    .member_offset = self.member_offset,
                    .member_output = self.member_output,
                };
            }
        };
        pub const Options = struct {
            max_output_len: Count = std.math.maxInt(Count),
            /// Maximum members of the detected wrapper, including empty ones.
            max_members: Count = std.math.maxInt(Count),
            expected_output_len: ?Count = null,
            track_symbol_positions: bool = false,
            allow_concatenated: bool = false,
            allow_trailing_data: bool = false,
            ignore_zlib_adler: bool = false,
            /// Limit the declared window only when zlib is selected.
            max_zlib_window_bits: u4 = 15,
            /// Reject zlib matches outside their member's declared window.
            enforce_zlib_window_distance: bool = false,
            ignore_gzip_crc32: bool = false,
            ignore_gzip_isize: bool = false,
            max_gzip_header_metadata_len: usize = 1 << 20,
        };
        pub const Snapshot = struct {
            phase: Phase,
            format: ?Format,
            total_input: Count,
            total_output: Count,
            member_end_offset: ?Count,
            trailing_prefix_len: usize,
            required_dictionary_id: ?u32,
            last_error_name: []const u8,
            last_error_input_offset: ?Count,
            last_error_output_offset: ?Count,
            last_step_progress: core.Progress,
            done: bool,
            detail: Detail,
        };
        pub const Detail = union(enum) {
            detecting,
            zlib: Codec.ZlibDecoder.Snapshot,
            gzip: Codec.GzipDecoder.Snapshot,
        };

        const DictionaryConfig = union(enum) {
            none,
            single: []const u8,
            prepared: PreparedDictionary,
            set: DictionarySet,

            pub fn validate(self: DictionaryConfig, receiver: []const u8, history: []const u8, writers: []const u8) Error!void {
                switch (self) {
                    .none => {},
                    .single => |dictionary| try step_borrows.validateDictionary(receiver, history, writers, dictionary),
                    .prepared => |dictionary| try step_borrows.validateDictionary(receiver, history, writers, dictionary.history),
                    .set => |dictionaries| try step_borrows.validateSet(receiver, history, writers, dictionaries),
                }
            }
        };
        const Active = union(enum) {
            detecting,
            zlib: Codec.ZlibDecoder,
            gzip: Codec.GzipDecoder,
        };
        const BorrowedStop = enum { none, block, block_header, gzip_member, detected_member };

        pub fn init(options: Options, history: []u8) Error!Self {
            _ = try Codec.ZlibDecoder.init(zlibOptions(options), history);
            _ = try Codec.GzipDecoder.init(gzipOptions(options), history);
            return .{ .options = options, .history = history };
        }

        pub fn initWithDictionary(options: Options, history: []u8, dictionary: []const u8) Error!Self {
            _ = try Codec.ZlibDecoder.initWithDictionary(zlibOptions(options), history, dictionary);
            _ = try Codec.GzipDecoder.init(gzipOptions(options), history);
            return .{ .options = options, .history = history, .configured_dictionary = .{ .single = dictionary } };
        }

        /// Retain the precomputed ID and borrow its immutable history suffix
        /// for zlib detection and for subsequent resets.
        pub fn initWithPreparedDictionary(options: Options, history: []u8, dictionary: PreparedDictionary) Error!Self {
            var decoder = try init(options, history);
            decoder.configured_dictionary = .{ .prepared = dictionary };
            return decoder;
        }

        pub fn initWithDictionarySet(options: Options, history: []u8, dictionaries: DictionarySet) Error!Self {
            _ = try Codec.ZlibDecoder.initWithDictionarySet(zlibOptions(options), history, dictionaries);
            _ = try Codec.GzipDecoder.init(gzipOptions(options), history);
            return .{ .options = options, .history = history, .configured_dictionary = .{ .set = dictionaries } };
        }

        pub fn reset(self: *Self) void {
            self.active = .detecting;
            self.prefix_received = 0;
            self.detection_input_finished = false;
            self.detection_error_name = "";
            self.detection_error_input_offset = null;
            self.last_step_progress = .{};
        }

        pub fn cloneHistoryLen(self: *const Self) usize {
            return switch (self.active) {
                .detecting => self.history.len,
                .zlib => |*decoder| decoder.cloneHistoryLen(),
                .gzip => |*decoder| decoder.cloneHistoryLen(),
            };
        }

        pub fn cloneInto(self: *const Self, destination: *Self, storage: CloneStorage) CloneError!void {
            const required = self.cloneHistoryLen();
            if (storage.history.len < required) return error.InvalidCloneStorage;
            try clone_storage.disjoint(std.mem.asBytes(self), std.mem.asBytes(destination));
            try clone_storage.disjoint(std.mem.asBytes(self), storage.history);
            try clone_storage.disjoint(std.mem.asBytes(destination), self.history);
            try clone_storage.disjoint(std.mem.asBytes(destination), storage.history);
            try clone_storage.disjoint(self.history, storage.history);
            switch (self.configured_dictionary) {
                .none => {},
                .single => |dictionary| try clone_storage.rejectDestinationOverlap(destination, storage, dictionary),
                .prepared => |dictionary| try clone_storage.rejectDestinationOverlap(destination, storage, dictionary.history),
                .set => |dictionaries| {
                    try clone_storage.rejectDestinationOverlap(destination, storage, std.mem.sliceAsBytes(dictionaries.entries));
                    for (dictionaries.entries) |entry| try clone_storage.rejectDestinationOverlap(destination, storage, entry.bytes);
                },
            }

            var copy = self.*;
            copy.history = storage.history[0..required];
            switch (self.active) {
                .detecting => {
                    if (storage.semantic_workspace != null) return error.InvalidCloneStorage;
                    copy.active = .detecting;
                },
                .zlib => |*decoder| {
                    var child: Codec.ZlibDecoder = undefined;
                    try decoder.cloneInto(&child, storage);
                    copy.active = .{ .zlib = child };
                },
                .gzip => |*decoder| {
                    var child: Codec.GzipDecoder = undefined;
                    try decoder.cloneInto(&child, storage);
                    copy.active = .{ .gzip = child };
                },
            }
            destination.* = copy;
            switch (destination.active) {
                .detecting => {},
                .zlib => |*decoder| clone_storage.rebindRaw(&decoder.raw),
                .gzip => |*decoder| clone_storage.rebindRaw(&decoder.raw),
            }
        }

        pub fn selectedFormat(self: *const Self) ?Format {
            return switch (self.active) {
                .detecting => null,
                .zlib => .zlib,
                .gzip => .gzip,
            };
        }

        pub fn isFreshForSource(self: *const Self) bool {
            return self.active == .detecting and self.prefix_received == 0 and !self.detection_input_finished;
        }

        /// Detection accepts the prefix before replaying it into a wrapper.
        pub fn sourceInputRead(self: *const Self) Count {
            return switch (self.active) {
                .detecting => self.prefix_received,
                .zlib => |*decoder| @max(self.prefix_received, decoder.total_input),
                .gzip => |*decoder| @max(self.prefix_received, decoder.total_input),
            };
        }

        pub fn sourceOutputWritten(self: *const Self) Count {
            return switch (self.active) {
                .detecting => 0,
                .zlib => |*decoder| decoder.total_output,
                .gzip => |*decoder| decoder.total_output,
            };
        }

        /// Borrowed output writes to the compact ring of the selected wrapper.
        pub fn sourceHistory(self: *const Self) []u8 {
            return switch (self.active) {
                .detecting => self.history[0..RawDecoder.required_history_len],
                .zlib => |*decoder| decoder.raw.history,
                .gzip => |*decoder| decoder.raw.history,
            };
        }

        pub fn sourceHistoryPosition(self: *const Self) usize {
            return switch (self.active) {
                .detecting => 0,
                .zlib => |*decoder| decoder.raw.history_pos,
                .gzip => |*decoder| decoder.raw.history_pos,
            };
        }

        /// Protect retained dictionary bytes and descriptor tables before a
        /// source callback can write to scratch.
        pub fn validateSourceBorrows(self: *const Self, receiver: []const u8, input_scratch: []u8) Error!void {
            try self.configured_dictionary.validate(receiver, self.sourceHistory(), input_scratch);
            if (self.active == .zlib)
                try self.active.zlib.validateSourceBorrows(receiver, input_scratch);
        }

        pub fn requiredDictionaryId(self: *const Self) ?u32 {
            return switch (self.active) {
                .zlib => |*decoder| decoder.requiredDictionaryId(),
                else => null,
            };
        }

        pub fn provideDictionary(self: *Self, dictionary: []const u8) Error!void {
            const decoder = try self.dictionaryRecipient(dictionary);
            return decoder.provideDictionary(dictionary);
        }

        pub fn providePreparedDictionary(self: *Self, dictionary: PreparedDictionary) Error!void {
            const decoder = try self.dictionaryRecipient(dictionary.history);
            return decoder.providePreparedDictionary(dictionary);
        }

        fn dictionaryRecipient(self: *Self, history: []const u8) Error!*Codec.ZlibDecoder {
            if (self.active != .zlib) return error.InvalidStreamState;
            const decoder = &self.active.zlib;
            if (decoder.requiredDictionaryId() == null or decoder.input_finished) return error.InvalidStreamState;
            // The child's seed must preserve outer facade metadata too.
            try dictionary_borrows.validateSeed(std.mem.asBytes(self), decoder.raw.history, history);
            return decoder;
        }

        pub fn memberEndOffset(self: *const Self) ?Count {
            return switch (self.active) {
                .detecting => null,
                .zlib => |*decoder| decoder.memberEndOffset(),
                .gzip => |*decoder| decoder.memberEndOffset(),
            };
        }

        pub fn sourceGzipMemberCheckpoint(self: *const Self) ?GzipMemberCheckpoint {
            return switch (self.active) {
                .gzip => |*decoder| decoder.sourceGzipMemberCheckpoint(),
                else => null,
            };
        }

        pub fn restoreGzipMemberCheckpoint(self: *Self, checkpoint: GzipMemberCheckpoint) Error!void {
            if (!self.isFreshForSource()) return error.InvalidStreamState;
            var decoder = try Codec.GzipDecoder.init(gzipOptions(self.options), self.history);
            try decoder.restoreGzipMemberCheckpoint(checkpoint);
            self.active = .{ .gzip = decoder };
        }

        pub fn sourceDetectedMemberCheckpoint(self: *const Self) ?DetectedMemberCheckpoint {
            return switch (self.active) {
                .detecting => null,
                .zlib => |*decoder| DetectedMemberCheckpoint.fromMember(.zlib, decoder.sourceZlibMemberCheckpoint() orelse return null),
                .gzip => |*decoder| DetectedMemberCheckpoint.fromMember(.gzip, decoder.sourceGzipMemberCheckpoint() orelse return null),
            };
        }

        pub fn restoreDetectedMemberCheckpoint(self: *Self, checkpoint: DetectedMemberCheckpoint) Error!void {
            switch (checkpoint.format) {
                .gzip => try self.restoreGzipMemberCheckpoint(checkpoint.asMember(GzipMemberCheckpoint)),
                .zlib => {
                    if (!self.isFreshForSource()) return error.InvalidStreamState;
                    var decoder = try self.createZlib();
                    try decoder.restoreZlibMemberCheckpoint(checkpoint.asMember(ZlibMemberCheckpoint));
                    self.active = .{ .zlib = decoder };
                },
            }
        }

        pub fn trailingPrefix(self: *const Self) []const u8 {
            return switch (self.active) {
                .detecting => &.{},
                .zlib => |*decoder| decoder.trailingPrefix(),
                .gzip => |*decoder| decoder.trailingPrefix(),
            };
        }

        pub fn atBlockBoundary(self: *const Self) bool {
            return switch (self.active) {
                .detecting => false,
                .zlib => |*decoder| decoder.atBlockBoundary(),
                .gzip => |*decoder| decoder.atBlockBoundary(),
            };
        }

        pub fn blockBoundaryPosition(self: *const Self) ?block_position.Position {
            return switch (self.active) {
                .detecting => null,
                .zlib => |*decoder| decoder.blockBoundaryPosition(),
                .gzip => |*decoder| decoder.blockBoundaryPosition(),
            };
        }

        pub fn atBlockHeaderEnd(self: *const Self) bool {
            return self.blockHeaderEndPosition() != null;
        }

        /// Absolute position of the intentional pause in the detected stream.
        pub fn blockHeaderEndPosition(self: *const Self) ?block_position.Position {
            return switch (self.active) {
                .detecting => null,
                .zlib => |*decoder| decoder.blockHeaderEndPosition(),
                .gzip => |*decoder| decoder.blockHeaderEndPosition(),
            };
        }

        /// Current payload mark in the detected stream's absolute coordinates.
        pub fn decodeMark(self: *const Self) ?DecodeMark {
            return switch (self.active) {
                .detecting => null,
                .zlib => |*decoder| decoder.decodeMark(),
                .gzip => |*decoder| decoder.decodeMark(),
            };
        }

        pub fn atSyncPoint(self: *const Self) bool {
            return self.syncPointPosition() != null;
        }

        pub fn syncPointPosition(self: *const Self) ?block_position.Position {
            return switch (self.active) {
                .detecting => null,
                .zlib => |*decoder| decoder.syncPointPosition(),
                .gzip => |*decoder| decoder.syncPointPosition(),
            };
        }

        /// Length of the selected member's retained history, or zero during detection.
        pub fn retainedHistoryLen(self: *const Self) usize {
            return switch (self.active) {
                .detecting => 0,
                .zlib => |*decoder| decoder.retainedHistoryLen(),
                .gzip => |*decoder| decoder.retainedHistoryLen(),
            };
        }

        /// Copy the selected member's retained history oldest first.
        pub fn copyHistory(self: *const Self, output: []u8) Error![]u8 {
            return switch (self.active) {
                .detecting => output[0..0],
                .zlib => |*decoder| history_export.copyWrapper(decoder, self, output),
                .gzip => |*decoder| history_export.copyWrapper(decoder, self, output),
            };
        }

        pub fn captureBlockRestart(self: *const Self, history_output: []u8) Error!block_restart.Point {
            return switch (self.active) {
                .detecting => error.InvalidStreamState,
                .zlib => |*decoder| block_restart.captureWrapper(decoder, self, history_output),
                .gzip => |*decoder| block_restart.captureWrapper(decoder, self, history_output),
            };
        }

        /// Recover a full-flush point in the detected wrapper's active payload.
        pub fn syncToFullFlush(self: *Self, input: []const u8) Error!sync_recovery.Result {
            if (self.active == .detecting) return error.InvalidStreamState;
            try step_borrows.validate(std.mem.asBytes(self), input, &.{}, self.history);
            const sync = try switch (self.active) {
                .detecting => unreachable,
                .zlib => |*decoder| decoder.syncToFullFlush(input),
                .gzip => |*decoder| decoder.syncToFullFlush(input),
            };
            self.last_step_progress = .{ .input_read = sync.input_read };
            return sync;
        }

        /// Forward raw-DEFLATE full-flush recovery to the detected wrapper.
        /// Detection must have completed; the caller scans the payload for the
        /// marker and supplies the skipped byte count.
        pub fn resumeAfterSync(self: *Self, skipped_input: usize) Error!void {
            switch (self.active) {
                .detecting => return error.InvalidStreamState,
                .zlib => |*decoder| try decoder.resumeAfterSync(skipped_input),
                .gzip => |*decoder| try decoder.resumeAfterSync(skipped_input),
            }
        }

        pub fn finish(self: *Self) Error!void {
            self.last_step_progress = .{};
            return switch (self.active) {
                .detecting => blk: {
                    self.detection_input_finished = true;
                    break :blk self.failDetection(error.TruncatedFrame);
                },
                .zlib => |*decoder| decoder.finish(),
                .gzip => |*decoder| decoder.finish(),
            };
        }

        pub fn step(self: *Self, input: []const u8, output: []u8) Error!core.StepResult {
            return self.stepInternal(input, output, .none, null);
        }

        /// Forward this call's synchronous header observer to gzip, if
        /// selected. Zlib emits no events. The observer is never retained;
        /// the same borrowing rules as for GzipDecoder apply.
        pub fn stepWithHeaderEvents(self: *Self, input: []const u8, output: []u8, observer: HeaderObserver) Error!core.StepResult {
            return self.stepInternal(input, output, .none, observer);
        }

        /// Decode at most `limit` bytes into one contiguous history span.
        /// A nonempty span returns `.need_output`. Consume it before the next
        /// mutating call. A zero limit permits input-only progress.
        /// Input, decoder storage, and history must be disjoint. Drain an
        /// active semantic raw block before switching to borrowed output.
        pub fn stepBorrowed(self: *Self, input: []const u8, limit: usize) Error!BorrowedStepResult {
            return self.stepBorrowedInternal(input, limit, null, .none);
        }

        /// Observe gzip headers during this step. The observer follows the
        /// same lifetime and borrowing rules as `stepWithHeaderEvents`.
        pub fn stepBorrowedWithHeaderEvents(self: *Self, input: []const u8, limit: usize, observer: HeaderObserver) Error!BorrowedStepResult {
            return self.stepBorrowedInternal(input, limit, observer, .none);
        }

        pub fn stepBorrowedToMemberBoundary(self: *Self, input: []const u8, limit: usize, observer: ?HeaderObserver) Error!BorrowedStepResult {
            return self.stepBorrowedInternal(input, limit, observer, .gzip_member);
        }

        pub fn stepBorrowedToDetectedMemberBoundary(self: *Self, input: []const u8, limit: usize, observer: ?HeaderObserver) Error!BorrowedStepResult {
            return self.stepBorrowedInternal(input, limit, observer, .detected_member);
        }

        /// Borrow output through the next nonfinal payload block.
        pub fn stepBorrowedToBlockBoundary(self: *Self, input: []const u8, limit: usize, observer: ?HeaderObserver) Error!BorrowedStepResult {
            return self.stepBorrowedInternal(input, limit, observer, .block);
        }

        /// Borrow output through the next DEFLATE block header in the detected
        /// wrapper. Check `blockHeaderEndPosition` for the payload position.
        pub fn stepBorrowedToBlockHeaderEnd(self: *Self, input: []const u8, limit: usize, observer: ?HeaderObserver) Error!BorrowedStepResult {
            return self.stepBorrowedInternal(input, limit, observer, .block_header);
        }

        pub fn stepToBlockBoundary(self: *Self, input: []const u8, output: []u8) Error!core.StepResult {
            return self.stepInternal(input, output, .block, null);
        }

        /// Combine block-boundary stepping with gzip header observation.
        pub fn stepToBlockBoundaryWithHeaderEvents(self: *Self, input: []const u8, output: []u8, observer: HeaderObserver) Error!core.StepResult {
            return self.stepInternal(input, output, .block, observer);
        }

        /// Pause after the next complete DEFLATE block header. A pause returns
        /// `.need_input` even with unconsumed input. The next step resumes decoding.
        pub fn stepToBlockHeaderEnd(self: *Self, input: []const u8, output: []u8) Error!core.StepResult {
            return self.stepInternal(input, output, .block_header, null);
        }

        /// Combine block-header stepping with gzip member-header observation.
        pub fn stepToBlockHeaderEndWithHeaderEvents(self: *Self, input: []const u8, output: []u8, observer: HeaderObserver) Error!core.StepResult {
            return self.stepInternal(input, output, .block_header, observer);
        }

        /// Stop before a stored block's LEN/NLEN in the detected payload.
        pub fn stepToSyncPoint(self: *Self, input: []const u8, output: []u8) Error!core.StepResult {
            return self.stepInternal(input, output, .sync_point, null);
        }

        pub fn stepToSyncPointWithHeaderEvents(self: *Self, input: []const u8, output: []u8, observer: HeaderObserver) Error!core.StepResult {
            return self.stepInternal(input, output, .sync_point, observer);
        }

        fn checkDetectionInput(self: *Self, input: []const u8) Error!void {
            if (self.detection_input_finished) {
                self.last_step_progress = .{};
                return self.failDetection(if (input.len == 0) error.TruncatedFrame else error.TrailingData);
            }
        }

        fn stepBorrowedInternal(self: *Self, input: []const u8, limit: usize, observer: ?HeaderObserver, comptime stop: BorrowedStop) Error!BorrowedStepResult {
            try self.checkDetectionInput(input);
            switch (self.active) {
                .detecting => {},
                .zlib => |*decoder| if (decoder.raw.phase == .fast_dynamic_block) return error.InvalidStreamState,
                .gzip => |*decoder| if (decoder.raw.phase == .fast_dynamic_block) return error.InvalidStreamState,
            }
            const history = self.sourceHistory();
            if (history.len == 0) return error.OutputTooSmall;
            const receiver = std.mem.asBytes(self);
            try step_borrows.validate(receiver, input, &.{}, history);
            try self.validateSourceBorrows(receiver, &.{});

            const detected_input = try self.detectPrefix(input);
            const remaining = input[detected_input..];
            const before = wrapper_count.Before.init(self.sourceInputRead(), self.sourceOutputWritten());
            var stepped = switch (self.active) {
                .detecting => return .{ .progress = self.last_step_progress, .status = .need_input, .output = &.{} },
                .zlib => |*decoder| switch (stop) {
                    .block => decoder.stepBorrowedToBlockBoundary(remaining, limit),
                    .block_header => decoder.stepBorrowedToBlockHeaderEnd(remaining, limit),
                    .detected_member => decoder.stepBorrowedToMemberBoundary(remaining, limit),
                    else => decoder.stepBorrowed(remaining, limit),
                },
                .gzip => |*decoder| switch (stop) {
                    .block => decoder.stepBorrowedToBlockBoundary(remaining, limit, observer),
                    .block_header => decoder.stepBorrowedToBlockHeaderEnd(remaining, limit, observer),
                    .gzip_member, .detected_member => decoder.stepBorrowedToMemberBoundary(remaining, limit, observer),
                    .none => if (observer) |sink|
                        decoder.stepBorrowedWithHeaderEvents(remaining, limit, sink)
                    else
                        decoder.stepBorrowed(remaining, limit),
                },
            } catch |err| {
                const partial = try before.progress(self.sourceInputRead(), self.sourceOutputWritten());
                try self.recordChildProgress(detected_input, partial);
                return err;
            };
            try self.recordChildProgress(detected_input, stepped.progress);
            stepped.progress = self.last_step_progress;
            return stepped;
        }

        fn stepInternal(self: *Self, input: []const u8, output: []u8, stop: block_position.StepStop, observer: ?HeaderObserver) Error!core.StepResult {
            try self.checkDetectionInput(input);
            const semantic_admitted = try self.admitStep(input, output);
            const workspace = switch (self.active) {
                .detecting => null,
                .zlib => |*decoder| decoder.raw.semantic_decoder,
                .gzip => |*decoder| decoder.raw.semantic_decoder,
            };
            if (!semantic_admitted) switch (self.active) {
                .detecting => unreachable,
                .zlib => |*decoder| decoder.raw.semantic_decoder = null,
                .gzip => |*decoder| decoder.raw.semantic_decoder = null,
            };
            defer if (!semantic_admitted) switch (self.active) {
                .detecting => unreachable,
                .zlib => |*decoder| decoder.raw.semantic_decoder = workspace,
                .gzip => |*decoder| decoder.raw.semantic_decoder = workspace,
            };
            const detected_input = try self.detectPrefix(input);
            const remaining = input[detected_input..];
            const child_result = switch (self.active) {
                .detecting => return .{ .progress = self.last_step_progress, .status = .need_input },
                .zlib => |*decoder| switch (stop) {
                    .none => decoder.step(remaining, output),
                    .block => decoder.stepToBlockBoundary(remaining, output),
                    .block_header => decoder.stepToBlockHeaderEnd(remaining, output),
                    .sync_point => decoder.stepToSyncPoint(remaining, output),
                },
                .gzip => |*decoder| switch (stop) {
                    .none => if (observer) |sink| decoder.stepWithHeaderEvents(remaining, output, sink) else decoder.step(remaining, output),
                    .block => if (observer) |sink| decoder.stepToBlockBoundaryWithHeaderEvents(remaining, output, sink) else decoder.stepToBlockBoundary(remaining, output),
                    .block_header => if (observer) |sink| decoder.stepToBlockHeaderEndWithHeaderEvents(remaining, output, sink) else decoder.stepToBlockHeaderEnd(remaining, output),
                    .sync_point => if (observer) |sink| decoder.stepToSyncPointWithHeaderEvents(remaining, output, sink) else decoder.stepToSyncPoint(remaining, output),
                },
            };
            var stepped = child_result catch |err| {
                try self.recordChildProgress(detected_input, self.childLastProgress());
                return err;
            };
            try self.recordChildProgress(detected_input, stepped.progress);
            stepped.progress = self.last_step_progress;
            return stepped;
        }

        fn recordChildProgress(self: *Self, detected_input: usize, progress: core.Progress) Error!void {
            self.last_step_progress = .{
                .input_read = std.math.add(usize, detected_input, progress.input_read) catch return error.IntegerOverflow,
                .output_written = progress.output_written,
            };
        }

        fn detectPrefix(self: *Self, input: []const u8) Error!usize {
            self.last_step_progress = .{};
            if (self.active != .detecting) return 0;
            const accepted = @min(self.prefix.len - self.prefix_received, input.len);
            @memcpy(self.prefix[self.prefix_received..][0..accepted], input[0..accepted]);
            self.prefix_received += @intCast(accepted);
            self.last_step_progress.input_read = accepted;
            if (self.prefix_received == self.prefix.len) {
                self.select() catch |err| return self.failDetection(err);
                try self.bootstrapSelected();
            }
            return accepted;
        }

        fn admitStep(self: *const Self, input: []const u8, output: []u8) Error!bool {
            const receiver = std.mem.asBytes(self);
            switch (self.active) {
                .detecting => {
                    const writers = step_borrows.outputPrefix(self.options, 0, output);
                    const history = self.sourceHistory();
                    try step_borrows.validate(receiver, input, writers, history);
                    try self.configured_dictionary.validate(receiver, history, writers);
                    return true;
                },
                .zlib => |*decoder| return self.admitSelected(receiver, decoder, input, output),
                .gzip => |*decoder| return self.admitSelected(receiver, decoder, input, output),
            }
        }

        fn admitSelected(self: *const Self, receiver: []const u8, decoder: anytype, input: []const u8, output: []u8) Error!bool {
            const writers = if (decoder.input_finished or decoder.phase == .done)
                output[0..0]
            else
                step_borrows.outputPrefix(self.options, decoder.total_output, output);
            var admitted = try step_borrows.rawAdmission(receiver, &decoder.raw, input, writers);
            const configured_admitted = switch (self.configured_dictionary) {
                .none => true,
                .single => |dictionary| try step_borrows.dictionaryAdmission(receiver, &decoder.raw, writers, dictionary),
                .prepared => |dictionary| try step_borrows.dictionaryAdmission(receiver, &decoder.raw, writers, dictionary.history),
                .set => |dictionaries| try step_borrows.setAdmission(receiver, &decoder.raw, writers, dictionaries),
            };
            admitted = admitted and configured_admitted;
            return admitted;
        }

        fn select(self: *Self) Error!void {
            if (self.prefix[0] == 0x1f and self.prefix[1] == 0x8b) {
                self.active = .{ .gzip = try Codec.GzipDecoder.init(gzipOptions(self.options), self.history) };
                return;
            }
            const cmf = self.prefix[0];
            const flg = self.prefix[1];
            const combined = (@as(u16, cmf) << 8) | flg;
            if (cmf & 0x0f != 8 or cmf >> 4 > 7 or combined % 31 != 0)
                return error.InvalidMagic;
            self.active = .{ .zlib = try self.createZlib() };
        }

        fn createZlib(self: *const Self) Error!Codec.ZlibDecoder {
            const options = zlibOptions(self.options);
            return switch (self.configured_dictionary) {
                .none => Codec.ZlibDecoder.init(options, self.history),
                .single => |dictionary| Codec.ZlibDecoder.initWithDictionary(options, self.history, dictionary),
                .prepared => |dictionary| Codec.ZlibDecoder.initWithPreparedDictionary(options, self.history, dictionary),
                .set => |dictionaries| Codec.ZlibDecoder.initWithDictionarySet(options, self.history, dictionaries),
            };
        }

        fn bootstrapSelected(self: *Self) Error!void {
            // Replay just the two detection bytes. Neither wrapper can have
            // finished a gzip fixed header or produced plaintext here.
            var no_output: [0]u8 = .{};
            const boot = switch (self.active) {
                .detecting => unreachable,
                .zlib => |*decoder| try decoder.step(&self.prefix, &no_output),
                .gzip => |*decoder| try decoder.step(&self.prefix, &no_output),
            };
            if (boot.progress.input_read != self.prefix.len or boot.progress.output_written != 0)
                return error.InvalidStreamState;
        }

        pub fn snapshot(self: *const Self) Snapshot {
            return switch (self.active) {
                .detecting => .{
                    .phase = .detecting,
                    .format = null,
                    .total_input = self.prefix_received,
                    .total_output = 0,
                    .member_end_offset = null,
                    .trailing_prefix_len = 0,
                    .required_dictionary_id = null,
                    .last_error_name = self.detection_error_name,
                    .last_error_input_offset = self.detection_error_input_offset,
                    .last_error_output_offset = null,
                    .last_step_progress = self.last_step_progress,
                    .done = false,
                    .detail = .detecting,
                },
                .zlib => |*decoder| blk: {
                    const child = decoder.snapshot();
                    var observed = childSnapshot(.zlib, child, decoder.requiredDictionaryId(), self.last_step_progress);
                    observed.detail = .{ .zlib = child };
                    break :blk observed;
                },
                .gzip => |*decoder| blk: {
                    const child = decoder.snapshot();
                    var observed = childSnapshot(.gzip, child, null, self.last_step_progress);
                    observed.detail = .{ .gzip = child };
                    break :blk observed;
                },
            };
        }

        pub fn diagnostics(self: *const Self) core.StreamingDiagnostics {
            return switch (self.active) {
                .detecting => .{
                    .phase_name = "detecting",
                    .input_read = self.prefix_received,
                    .header_received = self.prefix_received,
                    .frame_input_read = self.prefix_received,
                    .last_error_name = self.detection_error_name,
                    .last_error_phase_name = if (self.detection_error_name.len == 0) "" else "detecting",
                    .error_input_offset = self.detection_error_input_offset,
                    .last_step_progress = self.last_step_progress,
                    .recoverability_hint_name = if (std.mem.eql(u8, self.detection_error_name, @errorName(error.TruncatedFrame))) "truncated_input" else if (self.detection_error_name.len == 0) "none" else "corrupt_header",
                },
                .zlib => |*decoder| blk: {
                    var observed = decoder.diagnostics();
                    observed.last_step_progress = self.last_step_progress;
                    break :blk observed;
                },
                .gzip => |*decoder| blk: {
                    var observed = decoder.diagnostics();
                    observed.last_step_progress = self.last_step_progress;
                    break :blk observed;
                },
            };
        }

        fn childLastProgress(self: *const Self) core.Progress {
            return switch (self.active) {
                .detecting => .{},
                .zlib => |*decoder| decoder.last_step_progress,
                .gzip => |*decoder| decoder.last_step_progress,
            };
        }

        fn failDetection(self: *Self, err: Error) Error {
            self.detection_error_name = @errorName(err);
            self.detection_error_input_offset = self.prefix_received;
            return err;
        }

        fn childSnapshot(format: Format, child: anytype, dictionary_id: ?u32, last_progress: core.Progress) Snapshot {
            return .{
                .phase = if (format == .zlib) .zlib else .gzip,
                .format = format,
                .total_input = child.total_input,
                .total_output = child.total_output,
                .member_end_offset = child.member_end_offset,
                .trailing_prefix_len = child.trailing_prefix_len,
                .required_dictionary_id = dictionary_id,
                .last_error_name = child.last_error_name,
                .last_error_input_offset = child.last_error_input_offset,
                .last_error_output_offset = child.last_error_output_offset,
                .last_step_progress = last_progress,
                .done = child.done,
                .detail = .detecting,
            };
        }

        fn zlibOptions(options: Options) Codec.ZlibDecoder.Options {
            return .{
                .max_output_len = options.max_output_len,
                .max_members = options.max_members,
                .expected_output_len = options.expected_output_len,
                .track_symbol_positions = options.track_symbol_positions,
                .allow_concatenated = options.allow_concatenated,
                .ignore_adler = options.ignore_zlib_adler,
                .max_window_bits = options.max_zlib_window_bits,
                .enforce_window_distance = options.enforce_zlib_window_distance,
                .allow_trailing_data = options.allow_trailing_data,
            };
        }

        fn gzipOptions(options: Options) Codec.GzipDecoder.Options {
            return .{
                .max_output_len = options.max_output_len,
                .max_members = options.max_members,
                .expected_output_len = options.expected_output_len,
                .track_symbol_positions = options.track_symbol_positions,
                .max_header_metadata_len = options.max_gzip_header_metadata_len,
                .ignore_crc32 = options.ignore_gzip_crc32,
                .ignore_isize = options.ignore_gzip_isize,
                .allow_concatenated = options.allow_concatenated,
                .allow_trailing_data = options.allow_trailing_data,
            };
        }
    };
}
