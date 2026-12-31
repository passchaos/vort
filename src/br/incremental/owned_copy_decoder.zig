const std = @import("std");
const compressed_input = @import("compressed_input.zig");
const core = @import("../../core.zig");
const counts = core.stream_count;
const working = @import("../../io/working_allocator.zig");
const metadata_events = @import("metadata_events.zig");
const history_growth = @import("history_growth.zig");
const borrowed_output = @import("borrowed_output.zig");
const meta_block_boundary = @import("../decode/meta_block_boundary.zig");
const dictionary_attachments = @import("dictionary_attachments.zig");
const decode_memory = @import("decode_memory.zig");
const output_admission = @import("output_admission.zig");
const SerializedDictionary = @import("../serialized_dictionary.zig").Dictionary;

/// Allocator-owning facade for the true symbol-progressive Brotli decoder.
/// It owns the bounded history ring and, only for an entropy header larger than
/// the embedded capacity, bounded grow-on-demand header scratch. Compressed
/// input and decoded output remain caller-provided on every step.
pub fn Decoder(comptime Codec: type) type {
    const supports_output_retry = @hasDecl(Codec.ProgressiveDecoder, "retryOutputLimits");
    return struct {
        allocator: std.mem.Allocator,
        options: Options,
        budget: working.WorkingAllocator,
        active_memory_profile: ?*decode_memory.Profile = null,
        history: std.ArrayList(u8) = .empty,
        compressed_header: std.ArrayList(u8) = .empty,
        progressive_active: bool = false,
        progressive_storage: Codec.ProgressiveDecoder = undefined,
        window_prefix: [2]u8 = undefined,
        window_prefix_len: u2 = 0,
        window_prefix_offset: u2 = 0,
        decode_options_validated: bool = false,
        attachments: dictionary_attachments.State = .{},
        history_capped: bool = false,
        window_limit_exceeded: bool = false,
        history_limit: usize = 0,
        phase: Phase = .input,
        last_status: core.StepResult.Status = .need_input,
        frame_input_read: Counter = 0,
        frame_output_written: Counter = 0,
        total_compressed: Counter = 0,
        total_output: Counter = 0,
        frame_count: Counter = 0,
        input_finished: bool = false,
        last_error_name: []const u8 = "",
        last_error_phase: Phase = .input,
        fatal_error: ?Error = null,
        output_failure: ?OutputLimitFailure = null,
        error_input_offset: ?Counter = null,
        error_output_offset: ?Counter = null,
        last_step_progress: core.Progress = .{},

        const Self = @This();
        pub const Error = Codec.Error;
        pub const Counter = core.StreamCount;
        pub const BorrowedStepResult = borrowed_output.Result;
        pub const OutputLimitFailure = output_admission.Failure;
        pub const OutputLimits = output_admission.Limits;
        pub const MetadataEvent = metadata_events.Event;
        pub const MetadataObserver = metadata_events.Observer;
        pub const Options = struct {
            max_compressed_len: Counter = std.math.maxInt(Counter),
            expected_compressed_len: ?Counter = null,
            max_output_len: Counter = std.math.maxInt(Counter),
            /// Cap on total decoded output across nextFrame calls. Only reset
            /// or resetWithOptions begins a new operation.
            max_total_output_len: Counter = std.math.maxInt(Counter),
            /// Pause at an output pledge or data meta-block length that exceeds a cap.
            retry_output_limits: bool = false,
            /// Live requested heap bytes, including retained capacities and
            /// old/new buffers simultaneously alive during replacement. The
            /// lower of this and decode.max_total_working_memory applies.
            max_working_memory: usize = std.math.maxInt(usize),
            expected_output_len: ?Counter = null,
            /// Maximum owned history. The default covers every RFC 7932
            /// window; Large Window streams may opt into a larger bound.
            max_history_len: usize = (@as(usize, 1) << 24) - 16,
            /// Maximum header bytes the owned facade may allocate on demand.
            /// The embedded 16 KiB remains available even when this is lower;
            /// raise the bound for unusually large but legal entropy headers.
            max_compressed_header_len: usize = 1024 * 1024,
            decode: Codec.DecodeOptions = .{},
            dictionary_attachment_order: dictionary_attachments.Order = .serialized_last,
            compressed_header_scratch: []u8 = &.{},
            metadata_output: []u8 = &.{},
            metadata_block_lengths: []usize = &.{},
            /// Maximum total metadata body bytes in one Brotli stream.
            max_metadata_bytes: Counter = std.math.maxInt(Counter),
            /// Maximum metadata blocks in one stream, including empty blocks.
            max_metadata_blocks: Counter = std.math.maxInt(Counter),
            /// Receive metadata synchronously, independent of fixed capture.
            metadata_observer: ?MetadataObserver = null,
            allow_trailing_data: bool = false,
        };
        pub const Phase = enum { input, output, done };
        pub const Snapshot = struct {
            phase: Phase,
            compressed_bytes: Counter,
            expected_compressed_len: ?Counter,
            output_written: Counter,
            expected_output_len: ?Counter,
            payload_remaining: usize,
            retained_input_bytes: usize,
            compressed_header_capacity: usize,
            owned_compressed_header_capacity: usize,
            history_bytes: usize,
            history_capacity: usize,
            total_compressed: Counter,
            total_output: Counter,
            frame_count: Counter,
            frame_index: Counter,
            last_error_name: []const u8,
            last_error_phase: Phase,
            trailing_input_bytes: usize,
            working_bytes: usize,
            peak_working_bytes: usize,
            error_input_offset: ?Counter,
            error_output_offset: ?Counter,
            last_step_progress: core.Progress,
        };

        pub fn init(allocator: std.mem.Allocator) Self {
            return initWithOptions(allocator, .{});
        }

        pub fn initWithOptions(allocator: std.mem.Allocator, options: Options) Self {
            return .{
                .allocator = allocator,
                .options = options,
                .budget = working.WorkingAllocator.init(allocator, decode_memory.ownedLimit(options) orelse std.math.maxInt(usize)),
            };
        }

        pub fn initExactCompressedSize(allocator: std.mem.Allocator, options: Options, expected_compressed_len: Counter) Self {
            var exact = options;
            exact.expected_compressed_len = expected_compressed_len;
            return initWithOptions(allocator, exact);
        }

        pub fn deinit(self: *Self) void {
            self.deinitBuffers();
            self.* = undefined;
        }

        pub inline fn progressiveDecoder(self: *Self) ?*Codec.ProgressiveDecoder {
            return if (self.progressive_active) &self.progressive_storage else null;
        }

        pub inline fn progressiveDecoderConst(self: *const Self) ?*const Codec.ProgressiveDecoder {
            return if (self.progressive_active) &self.progressive_storage else null;
        }

        fn deinitBuffers(self: *Self) void {
            self.progressive_active = false;
            self.history.deinit(self.budget.allocator());
            self.compressed_header.deinit(self.budget.allocator());
            std.debug.assert(self.budget.live == 0);
            self.releaseMemoryProfile();
        }

        /// Append a borrowed RAW prefix for this frame before accepting input.
        /// Does not reset counters or release retained decoder allocations.
        pub fn attachRawDictionary(self: *Self, prefix: []const u8) Error!void {
            try self.checkAttachmentBoundary();
            if (prefix.len == 0) return;
            try Codec.validateDecodeOptions(self.options.decode);
            _ = try self.attachments.append(self.options.decode.shared_dictionary, self.options.dictionary_attachment_order, prefix, &self.dictionaryWriters());
        }

        /// Borrow a parsed serialized dictionary without resetting the
        /// operation or replacing retained decoder allocations.
        pub fn attachSerializedDictionary(self: *Self, dictionary: *const SerializedDictionary) Error!void {
            try self.checkAttachmentBoundary();
            try Codec.validateDecodeOptions(self.options.decode);
            _ = try self.attachments.attachSerialized(self.options.decode.shared_dictionary, self.options.dictionary_attachment_order, dictionary, &self.dictionaryWriters());
        }

        fn checkAttachmentBoundary(self: *const Self) Error!void {
            if (self.phase != .input or self.progressive_active or self.frame_input_read != 0 or
                self.input_finished or self.fatal_error != null) return error.InvalidStreamState;
        }

        fn otherWriters(self: *const Self) [5][]const u8 {
            return .{
                std.mem.asBytes(self),
                self.compressed_header.allocatedSlice(),
                self.options.compressed_header_scratch,
                self.options.metadata_output,
                std.mem.sliceAsBytes(self.options.metadata_block_lengths),
            };
        }

        fn dictionaryWriters(self: *const Self) [8][]const u8 {
            return self.otherWriters() ++ .{
                self.history.allocatedSlice(),
                decode_memory.profileBytes(decode_memory.profile(self.options.decode)),
                decode_memory.profileBytes(self.active_memory_profile),
            };
        }

        /// Validate writable source scratch before the first read callback.
        pub fn validateSourceBorrows(self: *const Self, receiver: []const u8, input_scratch: []u8, additional_writer: []u8) Error!void {
            var writers = self.otherWriters() ++ .{ input_scratch, additional_writer };
            writers[0] = receiver;
            const history = self.history.allocatedSlice();
            const configured = self.options.decode.shared_dictionary;
            try borrowed_output.validate(&.{}, history, &writers, self.attachments.view(configured), configured.raw_prefixes);
            if (self.attachments.len != 0)
                try borrowed_output.validateDictionary(history, &writers, configured, &.{});
            const spans = writers ++ .{history};
            try decode_memory.validateProfile(decode_memory.profile(self.options.decode), self.options.decode, &self.attachments, &spans);
            try decode_memory.validateProfile(self.active_memory_profile, self.options.decode, &self.attachments, &spans);
        }

        /// Change the observer between calls to step. Only future events are
        /// delivered; null detaches without changing decode state or captures.
        pub fn setMetadataObserver(self: *Self, observer: ?MetadataObserver) void {
            self.options.metadata_observer = observer;
            if (self.progressiveDecoder()) |decoder| decoder.setMetadataObserver(observer);
        }

        /// Retain allocations and start a new operation with the current caps.
        pub fn reset(self: *Self) void {
            self.total_compressed = 0;
            self.total_output = 0;
            self.frame_count = 0;
            self.budget.peak = self.budget.live;
            self.budget.hit_limit = false;
            self.budget.last_failure_was_limit = false;
            self.resetFrame(self.options);
            self.reportMemory();
        }

        /// Explicit reconfiguration releases retained memory, allowing a lower
        /// working cap, and starts a new operation. Validation is transactional.
        pub fn resetWithOptions(self: *Self, options: Options) Error!void {
            try self.validateFrameOptions(options);
            const allocator = self.allocator;
            self.deinitBuffers();
            self.* = initWithOptions(allocator, options);
            self.bindMemoryProfile();
            self.reportMemory();
        }

        pub fn workingMemoryBytes(self: *const Self) usize {
            return self.budget.live;
        }

        pub fn peakWorkingMemoryBytes(self: *const Self) usize {
            return self.budget.peak;
        }

        fn resetFrame(self: *Self, options: Options) void {
            self.options = options;
            self.budget.limit = decode_memory.ownedLimit(options) orelse std.math.maxInt(usize);
            self.history.clearRetainingCapacity();
            self.progressive_active = false;
            self.window_prefix_len = 0;
            self.window_prefix_offset = 0;
            self.decode_options_validated = false;
            self.attachments = .{};
            self.history_capped = false;
            self.window_limit_exceeded = false;
            self.history_limit = 0;
            self.phase = .input;
            self.last_status = .need_input;
            self.frame_input_read = 0;
            self.frame_output_written = 0;
            self.input_finished = false;
            self.last_error_name = "";
            self.last_error_phase = .input;
            self.fatal_error = null;
            self.output_failure = null;
            self.error_input_offset = null;
            self.error_output_offset = null;
            self.last_step_progress = .{};
        }

        /// Frame settings may change, while operation caps may only tighten.
        /// A cap below retained live memory is rejected without changing state.
        pub fn nextFrame(self: *Self, options: Options) Error!void {
            if (self.fatal_error) |err| return err;
            if (self.phase != .done) return error.InvalidBlockPlan;
            var next = options;
            next.max_working_memory = @min(self.options.max_working_memory, next.max_working_memory);
            next.max_total_output_len = @min(self.options.max_total_output_len, next.max_total_output_len);
            next.decode = decode_memory.nextDecodeOptions(self.options.decode, next.decode);
            try self.validateFrameOptions(next);
            if (self.budget.live > (decode_memory.ownedLimit(next) orelse std.math.maxInt(usize))) return error.WorkingMemoryLimitExceeded;
            if (self.total_output > next.max_total_output_len) return error.OutputLimitExceeded;
            if (self.active_memory_profile != decode_memory.localProfile(self.allocator, next.decode)) self.releaseMemoryProfile();
            self.resetFrame(next);
            self.bindMemoryProfile();
            self.reportMemory();
        }

        fn validateFrameOptions(self: *const Self, options: Options) Error!void {
            try Codec.validateDecodeOptions(options.decode);
            const observer = decode_memory.profile(options.decode);
            try self.validateMemoryProfile(observer, options, null, &.{}, &.{});
            if (self.active_memory_profile != observer)
                try self.validateMemoryProfile(self.active_memory_profile, options, null, &.{}, &.{});
            try decode_memory.validateProfileChange(self.active_memory_profile, observer);
            try decode_memory.validateInherited(self.allocator, options.decode);
        }

        fn validateMemoryProfile(self: *const Self, observer: ?*decode_memory.Profile, options: Options, attachments: ?*const dictionary_attachments.State, input: []const u8, output: []const u8) Error!void {
            if (observer == null) return;
            try decode_memory.validateProfile(observer, options.decode, attachments, &.{
                std.mem.asBytes(self),
                self.history.allocatedSlice(),
                self.compressed_header.allocatedSlice(),
                input,
                output,
                options.compressed_header_scratch,
                options.metadata_output,
                std.mem.sliceAsBytes(options.metadata_block_lengths),
            });
        }

        fn validateStepMemoryProfile(self: *const Self, input: []const u8, output: []const u8) Error!void {
            const observer = decode_memory.profile(self.options.decode);
            try self.validateMemoryProfile(observer, self.options, &self.attachments, input, output);
            if (self.active_memory_profile != observer)
                try self.validateMemoryProfile(self.active_memory_profile, self.options, &self.attachments, input, output);
            try decode_memory.validateProfileChange(self.active_memory_profile, observer);
        }

        fn bindMemoryProfile(self: *Self) void {
            const observer = decode_memory.localProfile(self.allocator, self.options.decode);
            if (self.active_memory_profile != observer) self.releaseMemoryProfile();
            self.active_memory_profile = observer;
        }

        fn releaseMemoryProfile(self: *Self) void {
            if (self.active_memory_profile) |observer| observer.record(0, decode_memory.ownedLimit(self.options));
            self.active_memory_profile = null;
        }

        fn reportMemory(self: *const Self) void {
            const observer = self.active_memory_profile orelse return;
            decode_memory.observeOwned(observer, &self.budget, decode_memory.ownedLimit(self.options));
        }

        pub fn nextFrameExactCompressedSize(self: *Self, options: Options, expected_compressed_len: Counter) Error!void {
            var exact = options;
            exact.expected_compressed_len = expected_compressed_len;
            return self.nextFrame(exact);
        }

        pub fn snapshot(self: *const Self) Snapshot {
            const inner = if (self.progressiveDecoderConst()) |decoder| decoder.snapshot() else null;
            return .{
                .phase = self.phase,
                .compressed_bytes = self.frame_input_read,
                .expected_compressed_len = self.options.expected_compressed_len,
                .output_written = self.frame_output_written,
                .expected_output_len = self.options.expected_output_len,
                // Until a meta-block is parsed no local payload length is known.
                // A whole-frame expected length may exceed addressable memory.
                .payload_remaining = if (inner) |snap| snap.payload_remaining else 0,
                .retained_input_bytes = if (inner) |snap| snap.retained_input_bytes else 0,
                .compressed_header_capacity = if (inner) |snap|
                    snap.compressed_header_capacity
                else
                    Codec.ProgressiveDecoder.embedded_compressed_header_capacity,
                .owned_compressed_header_capacity = self.compressed_header.capacity,
                .history_bytes = if (inner) |snap| snap.history_bytes else 0,
                .history_capacity = self.history.capacity,
                .total_compressed = counts.add(self.total_compressed, if (self.phase == .done) 0 else self.frame_input_read) catch unreachable,
                .total_output = counts.add(self.total_output, if (self.phase == .done) 0 else self.frame_output_written) catch unreachable,
                .frame_count = self.frame_count,
                .frame_index = if (self.phase == .done and self.frame_count != 0) self.frame_count - 1 else self.frame_count,
                .last_error_name = self.last_error_name,
                .last_error_phase = self.last_error_phase,
                .trailing_input_bytes = self.trailingInput().len,
                .working_bytes = self.budget.live,
                .peak_working_bytes = self.budget.peak,
                .error_input_offset = self.error_input_offset,
                .error_output_offset = self.error_output_offset,
                .last_step_progress = self.last_step_progress,
            };
        }

        pub fn diagnostics(self: *const Self) core.StreamingDiagnostics {
            const snap = self.snapshot();
            return .{
                .phase_name = @tagName(snap.phase),
                .input_read = snap.total_compressed,
                .error_input_offset = snap.error_input_offset,
                .error_output_offset = snap.error_output_offset,
                .last_step_progress = snap.last_step_progress,
                .frame_input_read = snap.compressed_bytes,
                .output_written = snap.output_written,
                .expected_output_len = snap.expected_output_len,
                .payload_remaining = snap.payload_remaining,
                .last_error_name = snap.last_error_name,
                .last_error_phase_name = if (snap.last_error_name.len == 0) "" else @tagName(snap.last_error_phase),
                .recoverability_hint_name = if (self.window_limit_exceeded)
                    "raise_window_limit"
                else if (self.historyCapacityExceeded())
                    "raise_history_limit"
                else if (std.mem.eql(u8, snap.last_error_name, @errorName(error.TruncatedFrame)))
                    "truncated_input"
                else if (std.mem.eql(u8, snap.last_error_name, @errorName(error.UnsupportedBrotliFeature)))
                    "unsupported_feature"
                else if (std.mem.eql(u8, snap.last_error_name, @errorName(error.WorkingMemoryLimitExceeded)))
                    "raise_working_memory_limit"
                else if (std.mem.eql(u8, snap.last_error_name, @errorName(error.OutputLimitExceeded)))
                    "raise_output_limit"
                else if (snap.last_error_name.len == 0) "none" else "payload_corrupt",
            };
        }

        pub fn step(self: *Self, input: []const u8, output: []u8) Error!core.StepResult {
            return self.stepInternal(false, false, input, output, output.len);
        }

        /// Decode up to limit bytes directly into owned history. The returned
        /// read-only slice is valid until the next mutating decoder call.
        /// A zero limit permits parsing without producing plaintext.
        pub fn stepBorrowed(self: *Self, input: []const u8, limit: usize) Error!BorrowedStepResult {
            return self.stepBorrowedInternal(false, input, limit);
        }

        /// Lend a contiguous output span and stop at the next meta-block end.
        pub fn stepBorrowedToMetaBlock(self: *Self, input: []const u8, limit: usize) Error!BorrowedStepResult {
            return self.stepBorrowedInternal(true, input, limit);
        }

        pub fn metaBlockBoundary(self: *const Self) ?meta_block_boundary.Position {
            return if (self.progressiveDecoderConst()) |decoder| decoder.metaBlockBoundary() else null;
        }

        pub fn outputLimitFailure(self: *const Self) ?OutputLimitFailure {
            return self.output_failure;
        }

        /// Resume the retained header with new caps. Null keeps a current cap.
        pub fn retryOutputLimits(self: *Self, limits: OutputLimits) Error!void {
            const required = self.output_failure orelse return error.InvalidStreamState;
            var options = self.options;
            try required.apply(&options, limits);
            if (supports_output_retry) {
                if (self.progressiveDecoder()) |decoder| try decoder.retryOutputLimits(limits);
            }
            self.options = options;
            self.output_failure = null;
            self.last_status = .need_output; // Resume from the bit reservoir before waiting for input.
            self.last_error_name = "";
            self.error_input_offset = null;
            self.error_output_offset = null;
        }

        fn stepBorrowedInternal(self: *Self, comptime stop: bool, input: []const u8, limit: usize) Error!BorrowedStepResult {
            if (self.fatal_error == null) {
                const configured = self.options.decode.shared_dictionary;
                const descriptors = if (self.attachments.len == 0) configured.raw_prefixes else &.{};
                try borrowed_output.validate(input, self.history.allocatedSlice(), &self.otherWriters(), self.attachments.view(configured), descriptors);
            }
            const start = self.frame_output_written;
            const step_result = try self.stepInternal(true, stop, input, &.{}, limit);
            return borrowed_output.result(step_result, self.history.items, start);
        }

        fn stepInternal(self: *Self, comptime borrow_output: bool, comptime stop: bool, input: []const u8, output: []u8, limit: usize) Error!core.StepResult {
            if (self.fatal_error == null) try self.validateStepMemoryProfile(input, output);
            self.last_step_progress = .{};
            if (self.fatal_error) |err| return err;
            if (self.output_failure != null) return error.OutputLimitExceeded;
            defer self.reportMemory();
            const before_input = self.frame_input_read;
            const before_output = self.frame_output_written;
            const stepped = self.stepImpl(borrow_output, stop, input, output, limit) catch |original| {
                const err = decode_memory.mapOwnedError(&self.budget, original);
                self.last_step_progress = .{
                    .input_read = localDelta(self.frame_input_read, before_input, input.len),
                    .output_written = localDelta(self.frame_output_written, before_output, limit),
                };
                self.publishFailure(err);
                return err;
            };
            self.last_step_progress = stepped.progress;
            return stepped;
        }

        fn validateOptions(self: *Self) Error!void {
            if (self.decode_options_validated) return;
            Codec.validateDecodeOptions(self.options.decode) catch |err|
                return self.fail(.input, err);
            decode_memory.validateInherited(self.allocator, self.options.decode) catch |err|
                return self.fail(.input, err);
            self.bindMemoryProfile();
            if (self.budget.live > self.budget.limit) return self.fail(.input, error.WorkingMemoryLimitExceeded);
        }

        fn inputWindow(self: *Self, offered: []const u8) Error![]const u8 {
            if (!self.options.allow_trailing_data and self.input_finished and offered.len != 0)
                return self.fail(self.phase, error.TrailingData);
            const input = compressed_input.window(self.options, self.total_compressed, self.frame_input_read, offered) catch |err|
                return self.fail(.input, err);
            if (self.input_finished and input.len != 0) return self.fail(self.phase, error.TrailingData);
            return input;
        }

        fn stepImpl(self: *Self, comptime borrow_output: bool, comptime stop: bool, offered: []const u8, output: []u8, limit: usize) Error!core.StepResult {
            try self.validateOptions();
            if (self.phase == .done) {
                if (offered.len != 0 and !self.options.allow_trailing_data)
                    return self.fail(.done, error.TrailingData);
                return result(0, 0, .done);
            }
            if (self.options.expected_output_len) |expected| {
                if (expected > self.options.max_output_len or expected > self.options.max_total_output_len -| self.total_output) {
                    if (self.options.retry_output_limits)
                        self.output_failure = OutputLimitFailure.init(self.total_output, expected) catch |err|
                            return self.fail(.input, err);
                    return self.fail(.input, error.OutputLimitExceeded);
                }
            }
            const input = try self.inputWindow(offered);
            self.checkFrameRoom() catch |err| return self.fail(.input, err);
            self.decode_options_validated = true;
            var input_read: usize = 0;
            var output_written: usize = 0;
            while (true) {
                if (!self.progressive_active) {
                    while (input_read < input.len and self.window_prefix_len < self.window_prefix.len) {
                        self.window_prefix[self.window_prefix_len] = input[input_read];
                        self.window_prefix_len += 1;
                        input_read += 1;
                        const ready = self.prepareProgressive() catch |err|
                            return self.failWithProgress(.input, err, input_read, output_written);
                        if (ready) break;
                    }
                    if (!self.progressive_active) {
                        if (self.window_prefix_len == self.window_prefix.len)
                            return self.failWithProgress(.input, error.CorruptFrame, input_read, output_written);
                        return self.completeStep(input_read, output_written, .need_input);
                    }
                }

                if (self.window_prefix_offset < self.window_prefix_len) {
                    const inner = self.stepProgressive(
                        borrow_output,
                        stop,
                        self.window_prefix[self.window_prefix_offset..self.window_prefix_len],
                        output[output_written..],
                        limit,
                        &input_read,
                        &output_written,
                        true,
                    ) catch |err| return self.failWithProgress(self.phase, self.mapHistoryError(err), input_read, output_written);
                    self.window_prefix_offset += @intCast(inner.progress.input_read);
                    output_written += inner.progress.output_written;
                    if (stop and inner.block_boundary) return self.completeBoundary(input_read, output_written);
                    if (inner.status == .done and input_read != input.len and !self.options.allow_trailing_data)
                        return self.failWithProgress(.done, error.TrailingData, input_read, output_written);
                    if (inner.status == .done or inner.status == .need_output)
                        return self.completeStep(input_read, output_written, inner.status);
                    if (borrow_output and output_written != 0)
                        return self.completeStep(input_read, output_written, .need_output);
                    if (self.window_prefix_offset < self.window_prefix_len) {
                        if (inner.progress.input_read == 0 and inner.progress.output_written == 0)
                            return self.failWithProgress(.input, error.CorruptFrame, input_read, output_written);
                        continue;
                    }
                }

                if (input_read == input.len and self.last_status != .need_output and !self.input_finished)
                    return self.completeStep(input_read, output_written, .need_input);
                self.ensureCompressedHeaderCapacity(input.len - input_read) catch |err|
                    return self.failWithProgress(.input, err, input_read, output_written);
                const input_end = input_read + @min(
                    input.len - input_read,
                    self.progressiveInputChunkLen(),
                );
                const inner = self.stepProgressive(
                    borrow_output,
                    stop,
                    input[input_read..input_end],
                    output[output_written..],
                    limit,
                    &input_read,
                    &output_written,
                    false,
                ) catch |err| return self.failWithProgress(self.phase, self.mapHistoryError(err), input_read, output_written);
                input_read += inner.progress.input_read;
                output_written += inner.progress.output_written;
                if (stop and inner.block_boundary) return self.completeBoundary(input_read, output_written);
                if (inner.status == .need_input and input_read < input.len) {
                    if (borrow_output and output_written != 0)
                        return self.completeStep(input_read, output_written, .need_output);
                    if (inner.progress.input_read == 0 and inner.progress.output_written == 0)
                        return self.failWithProgress(.input, error.CorruptFrame, input_read, output_written);
                    continue;
                }
                if (inner.status == .done and input_read != input.len and !self.options.allow_trailing_data)
                    return self.failWithProgress(.done, error.TrailingData, input_read, output_written);
                return self.completeStep(input_read, output_written, inner.status);
            }
        }

        pub fn finish(self: *Self) Error!void {
            if (self.fatal_error == null) try self.validateStepMemoryProfile(&.{}, &.{});
            self.last_step_progress = .{};
            if (self.fatal_error) |err| return err;
            if (self.output_failure != null) return error.OutputLimitExceeded;
            defer self.reportMemory();
            self.finishImpl() catch |original| {
                const err = decode_memory.mapOwnedError(&self.budget, original);
                self.publishFailure(err);
                return err;
            };
        }

        fn finishImpl(self: *Self) Error!void {
            try self.validateOptions();
            if (self.phase == .done) return;
            self.checkFrameRoom() catch |err| return self.fail(self.phase, err);
            compressed_input.checkComplete(self.options.expected_compressed_len, self.frame_input_read) catch |err|
                return self.fail(.input, err);
            self.decode_options_validated = true;
            self.input_finished = true;
            if (self.last_status == .need_output) return;
            const ready = self.prepareProgressive() catch |err| return self.fail(.input, err);
            if (!ready) return self.fail(.input, error.TruncatedFrame);
            while (self.window_prefix_offset < self.window_prefix_len) {
                var input_read: usize = 0;
                var output_written: usize = 0;
                const inner = self.stepProgressive(
                    false,
                    false,
                    self.window_prefix[self.window_prefix_offset..self.window_prefix_len],
                    &.{},
                    0,
                    &input_read,
                    &output_written,
                    true,
                ) catch |err| return self.fail(.input, self.mapHistoryError(err));
                self.window_prefix_offset += @intCast(inner.progress.input_read);
                if (inner.status == .need_output) return;
                if (inner.status == .done) {
                    self.commitFrame() catch |err| return self.fail(self.phase, err);
                    self.phase = .done;
                    return;
                }
                if (inner.progress.input_read == 0 and inner.progress.output_written == 0)
                    return self.fail(.input, error.TruncatedFrame);
            }
            self.progressive_storage.finish() catch |err| return self.fail(self.phase, self.mapHistoryError(err));
            if (self.progressive_storage.snapshot().phase == .done) {
                self.commitFrame() catch |err| return self.fail(self.phase, err);
                self.phase = .done;
            }
        }

        pub fn trailingInput(self: *const Self) []const u8 {
            return if (self.progressiveDecoderConst()) |decoder| decoder.trailingInput() else &.{};
        }

        fn growsHistoryOnDemand(self: *const Self) bool {
            return @hasDecl(Codec, "stepWithHistory") and self.options.expected_output_len == null;
        }

        fn prepareProgressive(self: *Self) Error!bool {
            if (self.progressive_active) return true;
            const grow_on_demand = self.growsHistoryOnDemand();
            // A quota may change after the ring has wrapped. Preserve the
            // fixed history geometry and grow only as data blocks are admitted.
            const output_bound = if (self.options.retry_output_limits and grow_on_demand)
                std.math.maxInt(Counter)
            else
                @min(
                    self.options.expected_output_len orelse self.options.max_output_len,
                    self.options.max_total_output_len -| self.total_output,
                );
            const decode = if (@hasField(Codec.DecodeOptions, "shared_dictionary")) blk: {
                var configured = self.options.decode;
                configured.shared_dictionary = self.attachments.view(configured.shared_dictionary);
                break :blk configured;
            } else self.options.decode;
            const plan = (Codec.historyPlanFromPrefix(
                self.window_prefix[0..self.window_prefix_len],
                output_bound,
                self.options.max_history_len,
                decode,
            ) catch |err| {
                self.window_limit_exceeded = err == error.OutputLimitExceeded;
                return err;
            }) orelse return false;
            if (!grow_on_demand) {
                if (plan.capped and plan.allocation_len == 0) return error.OutputLimitExceeded;
                try self.history.ensureTotalCapacityPrecise(self.budget.allocator(), plan.allocation_len);
            }
            self.history.items.len = @min(plan.allocation_len, self.history.capacity);
            self.history_capped = plan.capped;
            self.history_limit = plan.allocation_len;
            const header_limit = self.compressedHeaderLimit();
            const header_scratch: []u8 = if (self.options.compressed_header_scratch.len >
                Codec.ProgressiveDecoder.embedded_compressed_header_capacity)
                self.options.compressed_header_scratch[0..@min(
                    self.options.compressed_header_scratch.len,
                    header_limit,
                )]
            else if (self.compressed_header.items.len >
                Codec.ProgressiveDecoder.embedded_compressed_header_capacity)
                self.compressed_header.items[0..@min(
                    self.compressed_header.items.len,
                    header_limit,
                )]
            else
                &.{};
            var options: Codec.ProgressiveDecoder.Options = .{
                .max_output_len = self.options.max_output_len,
                .max_total_output_len = self.options.max_total_output_len -| self.total_output,
                .expected_output_len = self.options.expected_output_len,
                .decode = decode_memory.withoutPolicy(self.options.decode),
                .compressed_header_scratch = header_scratch,
                .metadata_output = self.options.metadata_output,
                .metadata_block_lengths = self.options.metadata_block_lengths,
                .max_metadata_bytes = self.options.max_metadata_bytes,
                .max_metadata_blocks = self.options.max_metadata_blocks,
                .metadata_observer = self.options.metadata_observer,
                .allow_trailing_data = self.options.allow_trailing_data,
            };
            if (supports_output_retry) {
                options.max_total_output_len = self.options.max_total_output_len;
                options.retry_output_limits = self.options.retry_output_limits;
            }
            if (comptime @hasDecl(Codec.ProgressiveDecoder, "resetInPlace")) {
                self.progressive_storage.resetInPlace(self.history.items, options);
            } else {
                self.progressive_storage = Codec.ProgressiveDecoder.initWithOptions(self.history.items, options);
            }
            self.progressive_active = true;
            if (supports_output_retry) self.progressive_storage.operation_output = self.total_output;
            if (@hasField(Codec.ProgressiveDecoder, "attachments"))
                self.progressive_storage.attachments = self.attachments;
            return true;
        }

        const progressive_input_chunk_len: usize = 4096;

        fn compressedHeaderLimit(self: *const Self) usize {
            return @max(
                Codec.ProgressiveDecoder.embedded_compressed_header_capacity,
                self.options.max_compressed_header_len,
            );
        }

        fn progressiveInputChunkLen(self: *const Self) usize {
            if (comptime @hasField(Codec.ProgressiveDecoder, "phase") and @hasDecl(Codec.ProgressiveDecoder, "compressedHeaderCapacity")) {
                const decoder = &self.progressive_storage;
                const cap = decoder.compressedHeaderCapacity();
                if (decoder.phase == .compressed_header) {
                    return cap - decoder.header_len;
                }
                if (decoder.final_meta_block and (decoder.phase == .command or decoder.phase == .literals or decoder.phase == .distance or decoder.phase == .copy or decoder.phase == .dictionary)) {
                    return std.math.maxInt(usize);
                }
                return cap;
            }
            const snap = self.progressive_storage.snapshot();
            if (snap.phase != .compressed_header) return progressive_input_chunk_len;
            return @min(progressive_input_chunk_len, snap.compressed_header_capacity - snap.retained_input_bytes);
        }

        fn ensureCompressedHeaderCapacity(self: *Self, available_input: usize) Error!void {
            const decoder = self.progressiveDecoder() orelse return;
            if (comptime @hasField(Codec.ProgressiveDecoder, "phase")) {
                if (decoder.phase != .compressed_header or available_input == 0) return;
            }
            const snap = decoder.snapshot();
            if (snap.phase != .compressed_header or available_input == 0) return;
            // The caller chunk never exceeds available header storage. Grow
            // only after the parser has actually exhausted its current buffer,
            // so offered payload bytes cannot falsely exhaust a header bound.
            if (snap.retained_input_bytes < snap.compressed_header_capacity) return;
            const limit = self.compressedHeaderLimit();
            if (snap.compressed_header_capacity >= limit) return error.OutputLimitExceeded;
            const doubled = std.math.mul(usize, snap.compressed_header_capacity, 2) catch limit;
            const target = @min(limit, doubled);
            var replacement: std.ArrayList(u8) = .empty;
            const allocator = self.budget.allocator();
            errdefer replacement.deinit(allocator);
            try replacement.ensureTotalCapacityPrecise(allocator, target);
            replacement.items.len = target;
            try decoder.replaceCompressedHeaderScratch(replacement.items);
            self.compressed_header.deinit(allocator);
            self.compressed_header = replacement;
        }

        fn stepProgressive(self: *Self, comptime borrow_output: bool, comptime stop: bool, input: []const u8, output: []u8, limit: usize, input_read: *usize, output_written: *usize, prefix: bool) Error!core.StepResult {
            const frame_output = try counts.addLocal(self.frame_output_written, output_written.*);
            const operation_output = try counts.add(self.total_output, frame_output);
            const remaining = @min(std.math.maxInt(Counter) - frame_output, std.math.maxInt(Counter) - operation_output);
            const bounded_len = counts.bounded(remaining, if (borrow_output) limit else output.len);
            const decoder = &self.progressive_storage;
            const before_input = if (comptime @hasField(Codec.ProgressiveDecoder, "total_input")) decoder.total_input else decoder.snapshot().input_read;
            const before_output = if (comptime @hasField(Codec.ProgressiveDecoder, "total_output")) decoder.total_output else decoder.snapshot().output_written;
            const reservation: ?history_growth.Reservation = if (self.growsHistoryOnDemand())
                .{
                    .storage = &self.history,
                    .budget = &self.budget,
                    .limit = self.history_limit,
                }
            else
                null;
            const outcome = if (stop)
                Codec.stepBorrowedWithHistoryToMetaBlock(decoder, input, bounded_len, reservation)
            else if (borrow_output)
                Codec.stepBorrowedWithHistory(decoder, input, bounded_len, reservation)
            else if (@hasDecl(Codec, "stepWithHistory"))
                Codec.stepWithHistory(decoder, input, output[0..bounded_len], reservation)
            else
                decoder.step(input, output[0..bounded_len]);
            const stepped = outcome catch |err| {
                const after = self.progressive_storage.snapshot();
                self.recordInnerProgress(.{
                    .input_read = localDelta(after.input_read, before_input, input.len),
                    .output_written = localDelta(after.output_written, before_output, bounded_len),
                }, input_read, output_written, prefix);
                return self.mapHistoryError(err);
            };
            if (remaining == 0 and stepped.status == .need_output) {
                // Empty output still lets the inner parser consume final bits
                // or metadata. Only an actual payload request exhausts credit.
                self.recordInnerProgress(stepped.progress, input_read, output_written, prefix);
                return error.IntegerOverflow;
            }
            return stepped;
        }

        fn recordInnerProgress(self: *Self, progress: core.Progress, input_read: *usize, output_written: *usize, prefix: bool) void {
            if (prefix) {
                // These prefix bytes already belong to the outer cursor.
                self.window_prefix_offset += @intCast(progress.input_read);
            } else {
                input_read.* += progress.input_read;
            }
            output_written.* += progress.output_written;
        }

        fn localDelta(after: Counter, before: Counter, limit: usize) usize {
            std.debug.assert(after >= before);
            const delta = after - before;
            std.debug.assert(delta <= counts.fromLocal(limit));
            return @intCast(delta);
        }

        fn mapHistoryError(self: *const Self, err: Error) Error {
            return if (err == error.InvalidMatch and self.historyCapacityExceeded()) error.OutputLimitExceeded else err;
        }

        fn historyCapacityExceeded(self: *const Self) bool {
            if (!self.history_capped) return false;
            const decoder = self.progressiveDecoderConst() orelse return false;
            return decoder.history_capacity_exceeded;
        }

        fn completeBoundary(self: *Self, input_read: usize, output_written: usize) Error!core.StepResult {
            try self.recordStepProgress(input_read, output_written);
            // The reservoir can advance the next meta-block or final padding
            // even when the outer input has no bytes left in this call.
            self.last_status = .need_output;
            self.phase = .output;
            var step_result = result(input_read, output_written, .need_input);
            step_result.block_boundary = true;
            return step_result;
        }

        fn completeStep(self: *Self, input_read: usize, output_written: usize, initial_status: core.StepResult.Status) Error!core.StepResult {
            try self.recordStepProgress(input_read, output_written);
            var status = initial_status;
            if (self.options.expected_compressed_len) |expected| {
                if (self.frame_input_read == expected) self.input_finished = true;
            }
            if (self.input_finished and status == .need_input) {
                const decoder = self.progressiveDecoder() orelse return self.fail(.input, error.TruncatedFrame);
                decoder.finish() catch |err| return self.fail(.input, self.mapHistoryError(err));
                status = .done;
            }
            if (status == .need_input) compressed_input.checkPrefixRoom(self.options, self.total_compressed, self.frame_input_read) catch |err|
                return self.fail(.input, err);
            if (status == .done) try self.commitFrame();
            self.last_status = status;
            self.phase = switch (status) {
                .need_input => .input,
                .need_output => .output,
                .done => .done,
            };
            return result(input_read, output_written, status);
        }

        fn failWithProgress(self: *Self, phase: Phase, err: Error, input_read: usize, output_written: usize) Error {
            self.recordStepProgress(input_read, output_written) catch |counter_err|
                return self.fail(phase, counter_err);
            return self.fail(phase, err);
        }

        fn recordStepProgress(self: *Self, input_read: usize, output_written: usize) Error!void {
            const frame_input = try counts.addLocal(self.frame_input_read, input_read);
            const frame_output = try counts.addLocal(self.frame_output_written, output_written);
            _ = try counts.add(self.total_compressed, frame_input);
            _ = try counts.add(self.total_output, frame_output);
            self.frame_input_read = frame_input;
            self.frame_output_written = frame_output;
        }

        fn checkFrameRoom(self: *const Self) Error!void {
            _ = try counts.add(self.total_compressed, self.frame_input_read);
            _ = try counts.add(self.total_output, self.frame_output_written);
            _ = try counts.add(self.frame_count, 1);
        }

        fn commitFrame(self: *Self) Error!void {
            const frame_len = self.frame_input_read - counts.fromLocal(self.trailingInput().len);
            compressed_input.checkComplete(self.options.expected_compressed_len, frame_len) catch |err|
                return self.fail(.done, err);
            const compressed = try counts.add(self.total_compressed, frame_len);
            const output = try counts.add(self.total_output, self.frame_output_written);
            const frame_count = try counts.add(self.frame_count, 1);
            self.total_compressed = compressed;
            self.total_output = output;
            self.frame_count = frame_count;
        }

        fn result(input_read: usize, output_written: usize, status: core.StepResult.Status) core.StepResult {
            return .{ .progress = .{ .input_read = input_read, .output_written = output_written }, .status = status };
        }

        fn publishFailure(self: *Self, err: Error) void {
            if (supports_output_retry and err == error.OutputLimitExceeded) {
                if (self.progressiveDecoder()) |decoder| self.output_failure = decoder.outputLimitFailure();
            }
            if (self.output_failure == null) self.fatal_error = err;
            self.last_error_name = @errorName(err);
            self.error_input_offset = self.snapshot().total_compressed;
            self.error_output_offset = self.snapshot().total_output;
        }

        fn fail(self: *Self, phase: Phase, err: Error) Error {
            self.last_error_name = @errorName(err);
            self.last_error_phase = phase;
            return err;
        }
    };
}

test {
    _ = @import("owned_counter_tests.zig");
}
