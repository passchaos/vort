//! Source-to-sink decoding with retained output across short writes.
const std = @import("std");
const core = @import("../../core.zig");
const byte_source = @import("../../io/source.zig");
const byte_sink = @import("../../io/sink.zig");
const history_workspace = @import("../decode/history_workspace.zig");
const block_limit = @import("../frame/block_limit.zig");
const skippable_frame = @import("../frame/skippable.zig");
const skippable_observation = @import("../incremental/skippable_observer.zig");
const legacy_decoder = @import("../legacy/decoder.zig");
const prefix = @import("../prefix/binding.zig");
const frame_api = @import("decode_api.zig");
const legacy = @import("legacy_frame_executor.zig");
const output_alias = @import("output_alias.zig");
const source_frame = @import("frame.zig");
const source_input = @import("input.zig");
const stream_cursor = @import("stream_cursor.zig");
const stream_progress = @import("stream_progress.zig");

const Count = core.StreamCount;
const count = core.stream_count;

pub fn Decoder(comptime Api: type, comptime Dictionary: type, comptime validatePrefixDictionary: anytype) type {
    const DictionarySet = @typeInfo(@FieldType(Api.StreamOptions, "dictionary_set")).optional.child;
    return struct {
        const Self = @This();
        pub const Error = frame_api.Error || byte_sink.Error;
        pub const Checkpoint = Api.StreamCheckpoint;
        pub const SkippableObserver = skippable_observation.Observer;
        pub const SkippableObservation = skippable_observation.Observation;
        pub const Result = struct {
            /// Compressed span since the original range start.
            input_read: Count,
            /// Acknowledged bytes since output_offset, including the checkpoint.
            output_written: Count,
            next_input_offset: u64,
            next_output_offset: u64,
            data_frames: Count,
            skipped_data_frames: Count = 0,
            skippable_frames: Count,
            skippable_bytes: Count,
        };

        pub const Block = struct {
            /// Absolute compressed position at the frame's start.
            frame_input_offset: u64,
            /// Absolute position immediately after this block, before any footer.
            next_input_offset: u64,
            /// Acknowledged bytes within this frame, including this block.
            frame_output_written: Count,
            next_output_offset: u64,
            block_output_written: usize,
            /// Number of delivered data blocks in this frame, including empty ones.
            block_count: Count,
            /// Legacy frames use a separate end marker.
            last_block: ?bool,
        };

        pub const BlockResult = union(enum) { block: Block, element: Result };

        pub const ElementHeader = union(enum) {
            data: Data,
            skippable: Skippable,

            pub const Data = struct {
                input_offset: u64,
                /// Absolute offset of the first block header.
                header_end_offset: u64,
                format: stream_cursor.FrameFormat,
                /// Declared size. For v0.6 this is a hint.
                content_size: ?u64,
                window_size: ?u64,
                dictionary_id: u32,
                has_checksum: bool,
                block_size_max: ?usize,
                legacy_version: ?legacy_decoder.Version = null,
            };

            pub const Skippable = struct {
                input_offset: u64,
                /// Absolute offset of the first payload byte.
                header_end_offset: u64,
                payload_len: u32,
                id: u4,
            };
        };

        const FrameAdmissionError = error{ OutputLimitExceeded, OutputTooSmall };
        pub const FrameAdmissionQuota = source_frame.StreamQuota;

        pub const FrameAdmissionFailure = struct {
            reason: FrameAdmissionError,
            frame_input_offset: u64,
            window_size: ?u64,
            content_size: ?u64,
            dictionary_id: u32,
            quota: ?FrameAdmissionQuota = null,
            skippable_id: ?u4 = null,
            skippable_payload_len: ?u32 = null,
        };

        /// Limits that can change while a frame header is paused.
        pub const FrameAdmissionLimits = struct {
            max_window_size: ?Count = null,
            frame_decoded_max: ?Count = null,
            total_decoded_max: ?Count = null,
            max_block_size: ?usize = null,
            max_frames: ?Count = null,
            max_skippable_bytes: ?Count = null,
        };

        /// Decoded lengths needed to deliver the retained block in full.
        pub const FrameOutputFailure = struct {
            /// Absolute source offset of the frame header.
            frame_input_offset: u64,
            /// Absolute source offset of the retained block header.
            block_input_offset: u64,
            block_output_len: usize,
            frame_decoded_len: Count,
            /// Includes the decoded prefix recorded by `checkpoint()`.
            total_decoded_len: Count,
        };

        /// Null keeps the corresponding cap of the active decoder.
        pub const FrameOutputLimits = struct {
            frame_decoded_max: ?Count = null,
            total_decoded_max: ?Count = null,
        };

        pub const Snapshot = struct {
            /// End of the last completed element, or the beginning of a pending frame.
            next_input_offset: u64,
            next_output_offset: u64,
            /// Bytes acknowledged by the sink, including output of an incomplete frame.
            output_written: Count,
            /// Acknowledged output through the last successfully completed data frame.
            complete_output_written: Count,
            pending_output: usize,
            data_frames: Count,
            skipped_data_frames: Count = 0,
            skippable_frames: Count,
            skippable_bytes: Count,
            /// Payload bytes observed in an incomplete skippable frame.
            skippable_payload_read: ?u32 = null,
            done: bool,
        };

        pub const Options = struct {
            input_offset: u64 = 0,
            /// Available bytes at input_offset. Null uses the rest of the source.
            input_len: ?u64 = null,
            output_offset: u64 = 0,
            decode: Api.StreamOptions = .{},
            /// Use decode.dictionary for one admitted element. A prefix and a
            /// dictionary catalog cannot be configured together.
            dictionary_usage: prefix.Usage = .persistent,
            /// Resume from a complete element in the same source range and
            /// destination mapping. Limits include this completed prefix.
            checkpoint: ?Checkpoint = null,
            /// Retain a frame header refused by limits or workspace size.
            retry_frame_admission_limits: bool = false,
            /// Retain a decoded block refused by the frame or stream output cap.
            retry_frame_output_limits: bool = false,
            /// Borrow plaintext from history for current dictionary-free frames.
            /// Long and unknown-size frames need room for the window and two
            /// maximum blocks. Sink backing must be disjoint from every
            /// mutable workspace.
            history_as_output: bool = false,
            /// Deliver admitted skippable payloads synchronously in bounded chunks.
            skippable_observer: ?SkippableObserver = null,
        };

        const Active = union(enum) {
            none,
            current: Api.FrameExecutor,
            legacy: legacy.LegacyExecutor,
            /// Compressed end of a validated frame whose plaintext is pending.
            verified: u64,
            skippable: ObservedSkippable,
        };

        const ObservedSkippable = struct {
            layout: source_frame.SkippableFrameLayout,
            read: u32 = 0,
        };

        const Verification = struct {
            scratch: []u8,
            staged_len: usize = 0,
            required_len: ?Count = null,
        };

        location: *const Self,
        cursor: stream_cursor.Cursor,
        output_offset: u64,
        workspace: Api.Workspace,
        options: Api.StreamOptions,
        prefix_state: prefix.State = .{},
        frame_state: Api.FrameState = undefined,
        history: history_workspace.Binding = undefined,
        pending_header: ?stream_cursor.Header = null,
        admission_error: ?FrameAdmissionError = null,
        retry_frame_admission_limits: bool,
        retry_frame_output_limits: bool,
        history_as_output: bool,
        output_failure: ?FrameOutputFailure = null,
        skippable_observer: ?SkippableObserver,
        dictionary_wait: ?u32 = null,
        /// A supplied dictionary stays borrowed through this frame's delivery.
        frame_dictionary: ?Dictionary = null,
        active: Active = .none,
        verification: ?Verification = null,
        pending_output: []const u8 = &.{},
        written: Count = 0,
        complete_written: Count = 0,
        data_frames: Count = 0,
        skipped_data_frames: Count = 0,
        skippable_frames: Count = 0,
        failure: ?Error = null,
        done: bool = false,

        /// Bind the source and workspaces. Keep this decoder at the same
        /// address through every pump because an active frame borrows its state.
        pub fn init(self: *Self, source: byte_source.Source, workspace: Api.Workspace, options: Options) Error!void {
            return self.initMode(source, workspace, null, options);
        }

        /// Stage one frame in caller scratch and deliver it after all frame
        /// checks have passed. Retain scratch and workspaces across retries.
        pub fn initVerified(self: *Self, source: byte_source.Source, workspace: Api.Workspace, frame_scratch: []u8, options: Options) Error!void {
            return self.initMode(source, workspace, frame_scratch, options);
        }

        fn initMode(self: *Self, source: byte_source.Source, workspace: Api.Workspace, frame_scratch: ?[]u8, options: Options) Error!void {
            var decode = options.decode;
            var prefix_state: prefix.State = .{};
            if (options.dictionary_usage == .prefix) {
                if (decode.dictionary_set != null) return error.InvalidBlockPlan;
                if (decode.dictionary) |dictionary| {
                    prefix_state.install(dictionary);
                    if (prefix_state.phase == .none) decode.dictionary = null;
                }
            }
            try block_limit.validate(decode.max_block_size);
            try self.validateWorkspace(workspace, decode);
            if (frame_scratch) |scratch| {
                if (decode.ignore_checksum) return error.InvalidBlockPlan;
                try validateFrameScratch(self, scratch, workspace, decode);
            }
            if (prefix_state.phase == .pending) try validatePrefixDictionary(decode.dictionary.?);
            if (options.input_offset > source.len) return error.TruncatedFrame;
            const range = try source_input.Range.init(source, options.input_offset, options.input_len orelse (source.len - options.input_offset));
            const start = options.checkpoint orelse Checkpoint{
                .compressed_offset = range.offset,
                .format = decode.format,
            };
            if (start.format != decode.format) return error.InvalidBlockPlan;
            if (start.compressed_offset < range.offset or start.compressed_offset > try range.end())
                return error.RangeOutOfBounds;
            const limits = try remainingLimits(start, decode, false);
            _ = try count.add(options.output_offset, start.decoded_len);
            var cursor = stream_cursor.Cursor.initWithLimits(range, start.format, limits);
            cursor.next_offset = start.compressed_offset;
            cursor.skippable_bytes = start.skippable_bytes;
            self.* = .{
                .location = self,
                .cursor = cursor,
                .output_offset = options.output_offset,
                .workspace = workspace,
                .options = decode,
                .prefix_state = prefix_state,
                .retry_frame_admission_limits = options.retry_frame_admission_limits,
                .retry_frame_output_limits = options.retry_frame_output_limits,
                .history_as_output = options.history_as_output,
                .skippable_observer = options.skippable_observer,
                .verification = if (frame_scratch) |scratch| .{ .scratch = scratch } else null,
                .written = start.decoded_len,
                .complete_written = start.decoded_len,
                .data_frames = start.data_frames,
                .skipped_data_frames = start.skipped_data_frames,
                .skippable_frames = start.skippable_frames,
            };
        }

        fn remainingLimits(start: Checkpoint, options: Api.StreamOptions, reserved_frame: bool) Error!stream_cursor.Limits {
            if (start.decoded_len > options.total_decoded_max or start.skippable_bytes > options.max_skippable_bytes)
                return error.OutputLimitExceeded;
            const frames_left = try stream_progress.remainingFrames(start, options.max_frames);
            // Keep frame counters representable even when no explicit cap is set.
            const count_room = std.math.maxInt(Count) - try stream_progress.completedFrames(start);
            const available = @min(frames_left, count_room);
            if (reserved_frame and available == 0) return error.OutputLimitExceeded;
            return .{
                .max_frames = available - @intFromBool(reserved_frame),
                .max_skippable_bytes = options.max_skippable_bytes - start.skippable_bytes,
            };
        }

        fn validateWorkspace(self: *const Self, workspace: Api.Workspace, options: Api.StreamOptions) Error!void {
            try output_alias.validateOperation(std.mem.asBytes(self), workspace, options);
            const buffers = [_][]const u8{ workspace.history, workspace.staging, workspace.literal_page, workspace.sequence_page, workspace.legacy };
            for (buffers, 0..) |buffer, i| try output_alias.validateRegions(buffer, buffers[i + 1 ..]);
        }

        /// Inspect the refused frame without reading its header again.
        pub fn frameAdmissionFailure(self: *const Self) ?FrameAdmissionFailure {
            const reason = self.admission_error orelse return null;
            const header = self.pending_header.?;
            const quota = if (self.cursor.pending()) null else source_frame.refusedQuota(header, self.cursor.remaining_limits);
            return switch (header) {
                .skippable => |skippable| .{
                    .reason = reason,
                    .frame_input_offset = self.cursor.offset(),
                    .window_size = null,
                    .content_size = null,
                    .dictionary_id = 0,
                    .quota = quota,
                    .skippable_id = skippable.header.id,
                    .skippable_payload_len = skippable.header.payload_len,
                },
                inline else => |frame| .{
                    .reason = reason,
                    .frame_input_offset = self.cursor.offset(),
                    .window_size = frame.header.window_size,
                    .content_size = frame.header.content_size,
                    .dictionary_id = frame.header.dictionary_id,
                    .quota = quota,
                },
            };
        }

        /// Rearm a paused header. The next pump retries admission before any
        /// block reads. The completed prefix still counts against the limits.
        pub fn retryFrameAdmission(self: *Self, limits: FrameAdmissionLimits) Error!void {
            return self.retryFrameAdmissionWithWorkspace(limits, self.workspace);
        }

        /// Rearm the header and change caller workspaces before opening the
        /// frame. The replacement may reuse parts of the previous workspace.
        pub fn retryFrameAdmissionWithWorkspace(self: *Self, limits: FrameAdmissionLimits, workspace: Api.Workspace) Error!void {
            if (self.location != self or self.admission_error == null) return error.InvalidStreamState;
            var options = self.options;
            options.max_window_size = limits.max_window_size orelse options.max_window_size;
            options.frame_decoded_max = limits.frame_decoded_max orelse options.frame_decoded_max;
            options.total_decoded_max = limits.total_decoded_max orelse options.total_decoded_max;
            options.max_block_size = limits.max_block_size orelse options.max_block_size;
            options.max_frames = limits.max_frames orelse options.max_frames;
            options.max_skippable_bytes = limits.max_skippable_bytes orelse options.max_skippable_bytes;
            try block_limit.validate(options.max_block_size);
            const remaining = try remainingLimits(self.checkpoint(), options, self.cursor.pending());
            try self.validateWorkspace(workspace, options);
            if (self.verification) |verification|
                try self.validateFrameScratch(verification.scratch, workspace, options);
            if (self.frame_dictionary) |dictionary| try self.validateBindings(workspace, .{ .dictionary = dictionary });
            self.workspace = workspace;
            self.options = options;
            self.cursor.remaining_limits = remaining;
            self.admission_error = null;
        }

        /// Inspect the retained block and its cumulative decoded size.
        pub fn frameOutputFailure(self: *const Self) ?FrameOutputFailure {
            return self.output_failure;
        }

        /// Admit the retained block without rereading its source or changing
        /// its workspaces. The new limits also apply to subsequent frames.
        /// If the block exceeds either proposed cap, the current caps and pause remain in effect.
        pub fn retryFrameOutput(self: *Self, limits: FrameOutputLimits) Error!void {
            if (self.location != self) return error.InvalidStreamState;
            const required = self.output_failure orelse return error.InvalidStreamState;
            const frame_max = limits.frame_decoded_max orelse self.options.frame_decoded_max;
            const total_max = limits.total_decoded_max orelse self.options.total_decoded_max;
            if (required.frame_decoded_len > frame_max or required.total_decoded_len > total_max)
                return error.OutputLimitExceeded;
            if (self.verification == null) {
                self.pending_output = switch (self.active) {
                    inline .current, .legacy => |*executor| try executor.committedBytes(),
                    else => unreachable,
                };
            }
            self.options.frame_decoded_max = frame_max;
            self.options.total_decoded_max = total_max;
            self.output_failure = null;
        }

        /// Exact capacity for a pledged frame or the lower bound required by
        /// the next staged block of an unpledged frame.
        pub fn requiredFrameScratchLen(self: *const Self) ?Count {
            return if (self.verification) |verification| verification.required_len else null;
        }

        /// Preserve the staged prefix when growing or moving frame scratch.
        /// A verified span stays bound to its scratch until the sink drains it.
        pub fn replaceFrameScratch(self: *Self, scratch: []u8) Error!void {
            if (self.location != self or self.done or self.active == .verified) return error.InvalidStreamState;
            if (self.failure) |err| return err;
            const verification = if (self.verification) |*value| value else return error.InvalidStreamState;
            try validateFrameScratch(self, scratch, self.workspace, self.options);
            if (self.frame_dictionary) |dictionary|
                try output_alias.validateOptions(scratch, Api.StreamOptions{ .dictionary = dictionary });
            if (scratch.len < verification.staged_len) return error.OutputTooSmall;
            @memmove(scratch[0..verification.staged_len], verification.scratch[0..verification.staged_len]);
            verification.scratch = scratch;
            if (verification.required_len) |needed|
                if (needed <= scratch.len) {
                    verification.required_len = null;
                };
        }

        fn validateFrameScratch(self: *const Self, scratch: []u8, workspace: Api.Workspace, options: Api.StreamOptions) Error!void {
            try output_alias.validateRegions(scratch, &.{std.mem.asBytes(self)});
            try output_alias.validateOperation(scratch, workspace, options);
        }

        pub fn snapshot(self: *const Self) Snapshot {
            return .{
                .next_input_offset = self.cursor.offset(),
                .next_output_offset = self.output_offset + self.written,
                .output_written = self.written,
                .complete_output_written = self.complete_written,
                .pending_output = self.pending_output.len,
                .data_frames = self.data_frames,
                .skipped_data_frames = self.skipped_data_frames,
                .skippable_frames = self.skippable_frames,
                .skippable_bytes = self.cursor.skippable_bytes,
                .skippable_payload_read = if (self.active == .skippable) self.active.skippable.read else null,
                .done = self.done,
            };
        }

        /// Capture the last completely acknowledged element boundary.
        /// Resuming at this boundary replays any partially written frame.
        pub fn checkpoint(self: *const Self) Checkpoint {
            return .{
                .compressed_offset = self.cursor.offset(),
                .decoded_len = self.complete_written,
                .data_frames = self.data_frames,
                .skipped_data_frames = self.skipped_data_frames,
                .skippable_frames = self.skippable_frames,
                .skippable_bytes = self.cursor.skippable_bytes,
                .format = self.options.format,
            };
        }

        /// Read and retain the next element's wire header at an element
        /// boundary. The checkpoint and quotas do not advance. Subsequent
        /// calls and the next pump reuse the header. Null marks range end.
        pub fn peekNextElementHeader(self: *Self) Error!?ElementHeader {
            if (self.location != self or self.active != .none) return error.InvalidStreamState;
            if (self.failure) |err| return err;
            if (self.pending_header == null and !try self.loadNextHeader()) return null;

            const offset = self.cursor.offset();
            return switch (self.pending_header.?) {
                .data => |frame| .{ .data = .{
                    .input_offset = offset,
                    .header_end_offset = frame.first_block_offset,
                    .format = frame.format,
                    .content_size = frame.header.content_size,
                    .window_size = frame.header.window_size,
                    .dictionary_id = frame.header.dictionary_id,
                    .has_checksum = frame.header.has_checksum,
                    .block_size_max = frame.header.block_size_max,
                } },
                .legacy => |frame| .{ .data = .{
                    .input_offset = offset,
                    .header_end_offset = frame.first_block_offset,
                    .format = .standard,
                    .content_size = frame.header.content_size,
                    .window_size = frame.header.window_size,
                    .dictionary_id = frame.header.dictionary_id,
                    .has_checksum = frame.header.checksum,
                    .block_size_max = null,
                    .legacy_version = frame.version,
                } },
                .skippable => |frame| .{ .skippable = .{
                    .input_offset = offset,
                    .header_end_offset = offset + skippable_frame.encoded_len,
                    .payload_len = frame.header.payload_len,
                    .id = frame.header.id,
                } },
            };
        }

        /// Advance past an unopened data frame using its peeked or admitted
        /// header. Only block headers and extents are checked. Failed scans
        /// preserve the pending frame, quotas and last complete checkpoint.
        pub fn skipPendingData(self: *Self) Error!Api.FrameInfo {
            try self.admitBinding();
            if (self.admission_error != null and !self.cursor.pending()) return error.InvalidStreamState;
            const header = self.pending_header orelse return error.InvalidStreamState;
            const frame: source_frame.DataHeader = switch (header) {
                .data => |layout| .{ .data = layout },
                .legacy => |layout| .{ .legacy = layout },
                .skippable => return error.InvalidStreamState,
            };
            const skipped = try count.add(self.skipped_data_frames, 1);
            // Keep any new frame credit provisional until the scan succeeds.
            var cursor = self.cursor;
            if (!cursor.pending()) _ = try cursor.admitHeader(header);
            const info = try Api.inspectFrameExtent(frame);
            try cursor.finishData(info.frame_end_offset);
            self.cursor = cursor;
            self.skipped_data_frames = skipped;
            self.pending_header = null;
            self.admission_error = null;
            self.dictionary_wait = null;
            self.frame_dictionary = null;
            if (self.verification) |*verification| verification.required_len = null;
            _ = self.prefix_state.activate(.frame);
            self.completePrefix();
            return info;
        }

        pub fn requiredDictionaryId(self: *const Self) ?u32 {
            return self.dictionary_wait;
        }

        /// Bind a fallback for the next frame or resolve a pending ID.
        /// The configured dictionary set still takes precedence for nonzero IDs.
        pub fn setDictionary(self: *Self, dictionary: ?Dictionary) Error!void {
            try self.bindDictionary(dictionary, .persistent);
        }

        /// Replace the persistent catalog and any fallback or single-use prefix.
        /// An empty catalog clears the binding. If a header is waiting for a
        /// dictionary, the replacement must contain its ID.
        pub fn setDictionarySet(self: *Self, dictionary_set: DictionarySet) Error!void {
            try self.admitBinding();
            var options = self.options;
            options.dictionary = null;
            options.dictionary_set = if (dictionary_set.dictionaries.len == 0) null else dictionary_set;
            try self.validateBindings(self.workspace, options);
            try dictionary_set.validate();
            if (self.dictionary_wait) |id|
                if (dictionary_set.find(id) == null) return error.NeedDictionary;
            for (dictionary_set.dictionaries) |dictionary| try validatePrefixDictionary(dictionary);
            self.options = options;
            self.prefix_state = .{};
            self.frame_dictionary = null;
            self.dictionary_wait = null;
        }

        /// Supply the dictionary requested by the cached header. This override
        /// applies to the pending frame and leaves persistent bindings intact.
        pub fn provideDictionary(self: *Self, dictionary: Dictionary) Error!void {
            try self.admitBinding();
            const required = self.dictionary_wait orelse return error.InvalidStreamState;
            if (dictionary.id != required) return error.DictionaryMismatch;
            try self.provideFrameDictionary(dictionary);
        }

        /// Select the requested ID for one frame. Only the selected dictionary
        /// remains borrowed after this call.
        pub fn provideDictionarySet(self: *Self, dictionary_set: DictionarySet) Error!void {
            try self.admitBinding();
            const required = self.dictionary_wait orelse return error.InvalidStreamState;
            try dictionary_set.validate();
            try self.provideFrameDictionary(dictionary_set.find(required) orelse return error.NeedDictionary);
        }

        fn provideFrameDictionary(self: *Self, dictionary: Dictionary) Error!void {
            try self.validateBindings(self.workspace, .{ .dictionary = dictionary });
            try validatePrefixDictionary(dictionary);
            self.frame_dictionary = dictionary;
            self.dictionary_wait = null;
        }

        /// Borrow a raw prefix for the next admitted data or skippable frame.
        /// Replaces the current dictionary or catalog. Empty bytes clear it.
        pub fn setPrefix(self: *Self, bytes: []const u8) Error!void {
            try self.setPrefixWithDictionary(Dictionary.initRawContent(bytes));
        }

        /// Bind a raw or full dictionary for one element, preserving its ID
        /// and entropy tables. A matching dictionary can resolve a waiting ID.
        pub fn setPrefixWithDictionary(self: *Self, dictionary: Dictionary) Error!void {
            try self.bindDictionary(if (prefix.hasBytes(dictionary)) dictionary else null, .prefix);
        }

        /// Clear both the fallback and any configured catalog.
        pub fn clearDictionary(self: *Self) Error!void {
            try self.bindDictionary(null, .prefix);
        }

        pub fn prefixSnapshot(self: *const Self) prefix.Snapshot {
            var observed = self.prefix_state.snapshot();
            observed.setter_eligible = self.atBindingBoundary() and self.failure == null;
            return observed;
        }

        fn atBindingBoundary(self: *const Self) bool {
            return self.location == self and !self.done and self.active == .none;
        }

        fn admitBinding(self: *const Self) Error!void {
            if (!self.atBindingBoundary()) return error.InvalidStreamState;
            if (self.failure) |err| return err;
        }

        fn validateBindings(self: *const Self, workspace: Api.Workspace, options: Api.StreamOptions) Error!void {
            try output_alias.validateOperation(std.mem.asBytes(self), workspace, options);
            if (self.verification) |verification|
                try validateFrameScratch(self, verification.scratch, workspace, options);
        }

        fn bindDictionary(self: *Self, dictionary: ?Dictionary, usage: prefix.Usage) Error!void {
            try self.admitBinding();
            if (self.dictionary_wait) |id| {
                const proposed = dictionary orelse return error.NeedDictionary;
                if (proposed.id != id) return error.DictionaryMismatch;
            }
            var options = self.options;
            options.dictionary = dictionary;
            if (usage == .prefix) options.dictionary_set = null;
            try self.validateBindings(self.workspace, options);
            var prefix_state: prefix.State = .{};
            if (usage == .prefix) {
                if (dictionary) |value| {
                    try validatePrefixDictionary(value);
                    prefix_state.install(value);
                }
            }
            self.options = options;
            self.prefix_state = prefix_state;
            self.frame_dictionary = null;
            self.dictionary_wait = null;
        }

        /// Decode the bound range and publish each block through short writes.
        /// After a callback fails, call again with the same stable sink.
        pub fn pump(self: *Self, sink: byte_sink.Sink) Error!Result {
            try self.admitPump(sink);
            while (try self.driveElement(sink)) {}
            return self.result();
        }

        /// Complete one data frame or skippable element and report cumulative
        /// progress. Null indicates that the bound range has ended.
        pub fn pumpNext(self: *Self, sink: byte_sink.Sink) Error!?Result {
            try self.admitPump(sink);
            return if (try self.driveElement(sink)) self.result() else null;
        }

        /// Deliver one complete data block, or finish a frame or skippable
        /// element. A modern last block is reported before checking its footer.
        /// Retry callback failures with the same sink and source. Whole-frame
        /// verified publication uses pump or pumpNext.
        pub fn pumpNextBlock(self: *Self, sink: byte_sink.Sink) Error!?BlockResult {
            if (self.location != self or self.verification != null) return error.InvalidStreamState;
            try self.admitPump(sink);
            var boundary: ?Block = null;
            if (!try self.drive(sink, &boundary)) return null;
            if (boundary) |block| return .{ .block = block };
            return .{ .element = self.result() };
        }

        fn admitPump(self: *const Self, sink: byte_sink.Sink) Error!void {
            if (self.location != self) return error.InvalidStreamState;
            if (self.failure) |err| return err;
            if (self.admission_error) |err| return err;
            if (self.output_failure != null) return error.OutputLimitExceeded;
            if (!self.done and sink.max_write_size == 0) return error.SinkWriteFailed;
        }

        fn driveElement(self: *Self, sink: byte_sink.Sink) Error!bool {
            return self.drive(sink, null);
        }

        fn loadNextHeader(self: *Self) Error!bool {
            if (self.done) return false;
            self.pending_header = self.cursor.readNextHeader() catch |err| {
                return if (source_input.isRetryable(err)) err else self.reject(err);
            };
            if (self.pending_header != null) return true;
            self.done = true;
            return false;
        }

        fn drive(self: *Self, sink: byte_sink.Sink, boundary: anytype) Error!bool {
            const stop_at_block = @TypeOf(boundary) != @TypeOf(null);
            if (self.done) return false;
            while (true) {
                switch (self.active) {
                    .current => |*executor| try self.driveFrame(executor, sink, boundary),
                    .legacy => |*executor| try self.driveFrame(executor, sink, boundary),
                    .verified => |end| {
                        try self.flushPending(sink);
                        try self.finishPublication(end);
                    },
                    .skippable => |*frame| try self.driveSkippable(frame),
                    .none => {
                        if (self.pending_header == null and !try self.loadNextHeader()) return false;
                        const header = self.pending_header.?;
                        if (!self.cursor.pending()) {
                            const observe = header == .skippable and self.skippable_observer != null;
                            const element = (if (observe) self.cursor.prepareHeader(header) else self.cursor.admitHeader(header)) catch |err| {
                                if (!self.retry_frame_admission_limits and source_input.isRetryable(err)) {
                                    self.pending_header = null;
                                    return err;
                                }
                                return self.rejectAdmission(err);
                            };
                            if (element == .skippable) {
                                self.pending_header = null;
                                _ = self.prefix_state.activate(.skippable);
                                if (observe) {
                                    self.startSkippable(element.skippable);
                                    continue;
                                }
                                count.advance(&self.skippable_frames, 1) catch |err| return self.reject(err);
                                self.completePrefix();
                                return true;
                            }
                        }
                        const data_header: source_frame.DataHeader = switch (header) {
                            .data => |frame| .{ .data = frame },
                            .legacy => |frame| .{ .legacy = frame },
                            .skippable => unreachable,
                        };
                        self.active = self.openFrame(data_header) catch |err| {
                            if (err == error.NeedDictionary or err == error.DictionaryMismatch) {
                                self.dictionary_wait = switch (data_header) {
                                    inline else => |frame| frame.header.dictionary_id,
                                };
                                return err;
                            }
                            if (err == error.OutputTooSmall and self.requiredFrameScratchLen() != null) return err;
                            return self.rejectAdmission(err);
                        };
                        _ = self.prefix_state.activate(.frame);
                        self.pending_header = null;
                        self.dictionary_wait = null;
                    },
                }
                if (stop_at_block) if (boundary.* != null) return true;
                if (self.active == .none) return true;
            }
        }

        fn startSkippable(self: *Self, layout: source_frame.SkippableFrameLayout) void {
            self.active = .{ .skippable = .{ .layout = layout } };
            self.skippable_observer.?.emit(.{ .start = .{
                .skippable_index = self.skippable_frames,
                .id = layout.skippable_id,
                .frame_offset = layout.header_range.offset,
                .payload_len = @intCast(layout.payload.len),
            } });
        }

        noinline fn driveSkippable(self: *Self, frame: *ObservedSkippable) Error!void {
            const payload = frame.layout.payload;
            const observer = self.skippable_observer.?;
            // Data-frame staging is idle until the next data frame opens.
            var fallback: [256]u8 = undefined;
            const scratch = if (self.workspace.staging.len != 0) self.workspace.staging else &fallback;
            const max_read = @min(scratch.len, payload.source.max_read_size);
            while (frame.read < payload.len) {
                if (max_read == 0) return error.SourceReadFailed;
                const size = count.bounded(payload.len - frame.read, max_read);
                const bytes = scratch[0..size];
                const amount = try payload.source.read_at(payload.source.context, payload.offset + frame.read, bytes);
                if (amount == 0) return error.TruncatedFrame;
                if (amount > size) return error.SourceReadFailed;
                const offset = frame.read;
                frame.read += @intCast(amount);
                observer.emit(.{ .chunk = .{
                    .skippable_index = self.skippable_frames,
                    .id = frame.layout.skippable_id,
                    .offset = offset,
                    .bytes = bytes[0..amount],
                } });
            }
            self.cursor.commitElement(.{ .skippable = frame.layout }) catch |err| return self.reject(err);
            count.advance(&self.skippable_frames, 1) catch |err| return self.reject(err);
            self.completePrefix();
            self.active = .none;
        }

        fn openFrame(self: *Self, header: source_frame.DataHeader) Error!Active {
            const remaining = self.options.total_decoded_max - self.complete_written;
            var options = Api.frameOptions(self.options, @min(self.options.frame_decoded_max, remaining));
            if (self.frame_dictionary) |dictionary| {
                options.dictionary = dictionary;
                options.dictionary_set = null;
            }
            // With output retry, the sink checks the size of each retained
            // block before delivery. Enforced sizes still use header admission.
            return switch (header) {
                .data => |frame| blk: {
                    const admitted = try Api.admitFrame(frame, options);
                    try self.admitKnownFrameSize(frame.header.content_size, options.frame_decoded_max);
                    if (self.retry_frame_output_limits and frame.header.content_size == null)
                        options.frame_decoded_max = std.math.maxInt(Count);
                    break :blk .{ .current = try Api.openFrame(admitted, self.workspace, options, .{ .sink = self.history_as_output }, &self.history, &self.frame_state) };
                },
                .legacy => |frame| blk: {
                    if (frame.version == .v07)
                        try self.admitKnownFrameSize(frame.header.content_size, options.frame_decoded_max);
                    if (self.retry_frame_output_limits and (frame.version != .v07 or frame.header.content_size == null))
                        options.frame_decoded_max = std.math.maxInt(Count);
                    break :blk .{ .legacy = try Api.openLegacyFrame(frame, self.workspace, options, &self.history) };
                },
            };
        }

        fn admitKnownFrameSize(self: *Self, declared: ?Count, limit: Count) Error!void {
            if (self.verification == null and !self.retry_frame_admission_limits) return;
            const size = declared orelse return;
            if (size > limit) return error.OutputLimitExceeded;
            if (self.verification != null) try self.requireFrameScratch(size);
        }

        fn requireFrameScratch(self: *Self, size: Count) Error!void {
            const verification = &self.verification.?;
            const available_output = std.math.maxInt(u64) - (self.output_offset + self.written);
            if (size > available_output) return error.IntegerOverflow;
            if (size > verification.scratch.len) {
                verification.required_len = size;
                return error.OutputTooSmall;
            }
            verification.required_len = null;
        }

        fn stageBlock(self: *Self, block: []const u8) Error!void {
            const staged = self.verification.?.staged_len;
            const size = count.addLocal(count.fromLocal(staged), block.len) catch |err| return self.reject(err);
            self.requireFrameScratch(size) catch |err|
                return if (err == error.OutputTooSmall) err else self.reject(err);
            const verification = &self.verification.?;
            const end: usize = @intCast(size);
            @memcpy(verification.scratch[staged..end], block);
            verification.staged_len = end;
        }

        fn driveFrame(self: *Self, executor: anytype, sink: byte_sink.Sink, boundary: anytype) Error!void {
            const stop_at_block = @TypeOf(boundary) != @TypeOf(null);
            const legacy_frame = @TypeOf(executor.*) == legacy.LegacyExecutor;
            while (executor.phase != .done) {
                if (executor.phase == .drain) {
                    if (self.verification != null)
                        try self.stageBlock(executor.committedBytes() catch |err| return self.reject(err))
                    else
                        try self.flushPending(sink);
                    const block_len = if (stop_at_block) executor.staged_len else 0;
                    executor.discardCommittedBlock() catch |err| return self.reject(err);
                    if (stop_at_block) {
                        boundary.* = self.blockBoundary(executor, block_len);
                        return;
                    }
                } else {
                    const block_offset = executor.next_header_offset;
                    executor.execute() catch |err| {
                        return if (executor.failure == null and source_input.isRetryable(err)) err else self.reject(err);
                    };
                    if (executor.phase == .drain) {
                        if (self.retry_frame_output_limits) {
                            const frame_decoded = if (legacy_frame) executor.frame_decoded else executor.state.frame_decoded;
                            try self.admitBlockOutput(block_offset, executor.staged_len, frame_decoded);
                        }
                        if (self.verification == null)
                            self.pending_output = executor.committedBytes() catch |err| return self.reject(err);
                    }
                    if (stop_at_block and legacy_frame and executor.phase == .next_block) {
                        // The legacy executor keeps no lease for an empty block.
                        boundary.* = self.blockBoundary(executor, 0);
                        return;
                    }
                }
            }
            const end = executor.frameEndOffset() catch |err| return self.reject(err);
            if (self.verification) |verification| {
                self.pending_output = verification.scratch[0..verification.staged_len];
                self.active = .{ .verified = end };
                return;
            }
            try self.finishPublication(end);
        }

        fn admitBlockOutput(self: *Self, block_offset: u64, block_len: usize, frame_decoded: Count) Error!void {
            const total = count.add(self.complete_written, frame_decoded) catch |err| return self.reject(err);
            if (frame_decoded > self.options.frame_decoded_max or total > self.options.total_decoded_max) {
                self.output_failure = .{
                    .frame_input_offset = self.cursor.offset(),
                    .block_input_offset = block_offset,
                    .block_output_len = block_len,
                    .frame_decoded_len = frame_decoded,
                    .total_decoded_len = total,
                };
                return error.OutputLimitExceeded;
            }
        }

        fn blockBoundary(self: *const Self, executor: anytype, len: usize) Block {
            return .{
                .frame_input_offset = self.cursor.offset(),
                .next_input_offset = executor.next_header_offset,
                .frame_output_written = self.written - self.complete_written,
                .next_output_offset = self.output_offset + self.written,
                .block_output_written = len,
                .block_count = executor.block_index,
                .last_block = if (@hasField(@TypeOf(executor.*), "last_block")) executor.last_block else null,
            };
        }

        fn finishPublication(self: *Self, end: u64) Error!void {
            self.cursor.finishData(end) catch |err| return self.reject(err);
            count.advance(&self.data_frames, 1) catch |err| return self.reject(err);
            self.complete_written = self.written;
            if (self.verification) |*verification| verification.staged_len = 0;
            self.pending_output = &.{};
            self.completePrefix();
            self.frame_dictionary = null;
            self.active = .none;
        }

        fn completePrefix(self: *Self) void {
            if (self.prefix_state.phase == .active) self.prefix_state.complete(&self.options.dictionary);
        }

        fn flushPending(self: *Self, sink: byte_sink.Sink) Error!void {
            while (self.pending_output.len != 0) {
                const offset = self.output_offset + self.written;
                const size = count.bounded(std.math.maxInt(u64) - offset, @min(self.pending_output.len, sink.max_write_size));
                if (size == 0) return self.reject(error.IntegerOverflow);
                const n = try sink.write_at(sink.context, offset, self.pending_output[0..size]);
                if (n == 0 or n > size) return error.SinkWriteFailed;
                self.pending_output = self.pending_output[n..];
                self.written += count.fromLocal(n);
            }
        }

        fn result(self: *const Self) Result {
            return .{
                .input_read = self.cursor.offset() - self.cursor.stream.offset,
                .output_written = self.written,
                .next_input_offset = self.cursor.offset(),
                .next_output_offset = self.output_offset + self.written,
                .data_frames = self.data_frames,
                .skipped_data_frames = self.skipped_data_frames,
                .skippable_frames = self.skippable_frames,
                .skippable_bytes = self.cursor.skippable_bytes,
            };
        }

        fn reject(self: *Self, err: Error) Error {
            self.completePrefix();
            self.frame_dictionary = null;
            self.failure = err;
            return err;
        }

        fn rejectAdmission(self: *Self, err: Error) Error {
            if (self.retry_frame_admission_limits) switch (err) {
                error.OutputLimitExceeded, error.OutputTooSmall => |reason| {
                    self.admission_error = reason;
                    return reason;
                },
                else => {},
            };
            return self.reject(err);
        }
    };
}
