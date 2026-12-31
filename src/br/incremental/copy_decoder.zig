const std = @import("std");
const core = @import("../../core.zig");
const stream_count = core.stream_count;
const progressive_bits = @import("bit_reader.zig");
const decode_window = @import("../decode/window.zig");
const boundary = @import("../decode/meta_block_boundary.zig");
const shared_dictionary = @import("../shared_dictionary.zig");
const dictionary_attachments = @import("dictionary_attachments.zig");
const SerializedDictionary = @import("../serialized_dictionary.zig").Dictionary;
const empty_reference = @import("../summary/empty_reference.zig");
const metadata_events = @import("metadata_events.zig");
const metadata_limits = @import("metadata_limits.zig");
const history_growth = @import("history_growth.zig");
const borrowed_output = @import("borrowed_output.zig");
const decode_memory = @import("decode_memory.zig");
const compressed_input = @import("compressed_input.zig");
const output_admission = @import("output_admission.zig");
const match_copy = @import("../match_copy.zig");

pub const trailing_capacity = 16;
const InputLimits = enum { apply, already_applied };

/// Internal bridge used by the allocator-owning facade. Do not retain the
/// reservation, which borrows the owner for this call only.
pub fn stepOwned(decoder: anytype, input: []const u8, output: []u8, reservation: ?history_growth.Reservation) @TypeOf(decoder.*).Error!core.StepResult {
    return decoder.stepInternal(false, false, .already_applied, input, output, 0, reservation);
}

/// The owner admits external borrows before the inner decoder replays its
/// private window prefix or writes into the history allocation.
pub fn stepBorrowedOwned(decoder: anytype, input: []const u8, limit: usize, reservation: ?history_growth.Reservation) @TypeOf(decoder.*).Error!core.StepResult {
    return decoder.stepInternal(true, false, .already_applied, input, &.{}, limit, reservation);
}

/// Borrowed owner bridge with an intentional pause at the next meta-block end.
pub fn stepBorrowedOwnedToMetaBlock(decoder: anytype, input: []const u8, limit: usize, reservation: ?history_growth.Reservation) @TypeOf(decoder.*).Error!core.StepResult {
    return decoder.stepInternal(true, true, .already_applied, input, &.{}, limit, reservation);
}

/// Progressive decoder for compressed Brotli streams with explicit distances.
/// History is caller-owned, which makes memory use visible and lets overlapping
/// copies and persistent RFC distance/context state resume across meta-blocks
/// and arbitrarily small output buffers.
pub fn Decoder(comptime Codec: type) type {
    return struct {
        options: Options,
        history: []u8,
        phase: Phase = .window,
        window_state: decode_window.State = .first,
        window_bits: u5 = 16,
        large_window: bool = false,
        header_bytes: [Codec.max_stream_header_bytes]u8 = undefined,
        header_len: usize = 0,
        header_bit_count: usize = 0,
        /// Retained byte count at the last failed header parse. Multi-step
        /// headers would otherwise re-parse the same prefix before appending.
        header_parse_len: usize = 0,
        /// Completed compressed-header sub-parsers and trees. A retry resumes
        /// at the next unit instead of re-reading the complete prefix.
        header_progress: if (@hasDecl(Codec, "HeaderParseProgress")) Codec.HeaderParseProgress else void =
            if (@hasDecl(Codec, "HeaderParseProgress")) .{} else {},
        header_parse_attempts: Counter = 0,
        header_resumes: Counter = 0,
        header_trees: Counter = 0,
        header_tree_attempts: Counter = 0,
        header_tree_symbol_resumes: Counter = 0,
        header: Codec.Header = undefined,
        staged_bits: u128 = 0,
        staged_bit_count: u8 = 0,
        trailing_bytes: [trailing_capacity]u8 = undefined,
        trailing_len: u5 = 0,
        /// Wrapping consumed-bit phase for alignment, not an absolute offset.
        /// Stored/metadata bytes do not affect it; diagnostics count bytes.
        stream_bits: usize = 0,
        decoded_len: Counter = 0,
        final_meta_block: bool = true,
        last_meta_block: ?boundary.Kind = null,
        next_header_state: NextHeaderState = .is_last,
        next_length_width: u6 = 0,
        stored_remaining: usize = 0,
        metadata: bool = false,
        metadata_remaining: usize = 0,
        metadata_output: []u8 = &.{},
        metadata_written: usize = 0,
        metadata_total: Counter = 0,
        current_metadata_len: usize = 0,
        metadata_block_lengths: []usize = &.{},
        metadata_block_count: Counter = 0,
        pending_literals: usize = 0,
        pending_copy: usize = 0,
        copy_distance: usize = 0,
        implicit_last_distance: bool = false,
        update_distance_ring: bool = false,
        shared_dictionary_validated: bool = false,
        shared_dictionary_size: usize = 0,
        attachments: dictionary_attachments.State = .{},
        dictionary_source: DictionarySource = .static,
        compound_cursor: shared_dictionary.Cursor = undefined,
        dictionary_scratch: [shared_dictionary.max_static_output_len]u8 = undefined,
        dictionary_offset: usize = 0,
        dictionary_len: usize = 0,
        last_distances: [4]usize = .{ 16, 15, 11, 4 },
        previous: [2]u8 = .{ 0, 0 },
        total_input: Counter = 0,
        total_output: Counter = 0,
        finished: bool = false,
        drain_pending: bool = false,
        operation_input: Counter = 0,
        operation_output: Counter = 0,
        frame_count: Counter = 0,
        fatal_error: ?Error = null,
        output_failure: ?OutputLimitFailure = null,
        compressed_limit_exceeded: bool = false,
        header_storage_exhausted: bool = false,
        /// Internal failure cause for the owned facade. Caller-owned history
        /// keeps its existing InvalidMatch error for an undersized ring.
        history_capacity_exceeded: bool = false,
        error_input_offset: ?Counter = null,
        error_output_offset: ?Counter = null,
        last_step_progress: core.Progress = .{},
        last_error_name: []const u8 = "",
        last_error_phase: Phase = .window,

        const Self = @This();
        const owned_history = @hasDecl(Codec, "owned_history");
        const Reservation = if (owned_history) ?history_growth.Reservation else @TypeOf(null);
        pub const Error = Codec.Error;
        pub const Counter = core.StreamCount;
        pub const BorrowedStepResult = borrowed_output.Result;
        pub const OutputLimitFailure = output_admission.Failure;
        pub const OutputLimits = output_admission.Limits;
        pub const MetadataEvent = metadata_events.Event;
        pub const MetadataObserver = metadata_events.Observer;
        pub const embedded_compressed_header_capacity: usize = Codec.max_stream_header_bytes;
        pub const Options = struct {
            /// Compressed byte cap for the current stream.
            max_compressed_len: Counter = std.math.maxInt(Counter),
            /// Exact wire length through final padding, excluding any suffix.
            expected_compressed_len: ?Counter = null,
            max_output_len: Counter = std.math.maxInt(Counter),
            /// Output cap across frames until reset or resetWithOptions.
            max_total_output_len: Counter = std.math.maxInt(Counter),
            /// Pause at an output pledge or data meta-block length that exceeds a cap.
            retry_output_limits: bool = false,
            expected_output_len: ?Counter = null,
            decode: Codec.DecodeOptions = .{},
            dictionary_attachment_order: dictionary_attachments.Order = .serialized_last,
            /// Optional caller-owned storage for compressed meta-block headers.
            /// The decoder uses it only when it is larger than the built-in
            /// bounded buffer. It must remain valid and must not alias input,
            /// output, or history for the lifetime of the decoder.
            compressed_header_scratch: []u8 = &.{},
            metadata_output: []u8 = &.{},
            metadata_block_lengths: []usize = &.{},
            /// Maximum total metadata body bytes in one Brotli stream.
            max_metadata_bytes: Counter = std.math.maxInt(Counter),
            /// Maximum metadata blocks in one stream, including empty blocks.
            max_metadata_blocks: Counter = std.math.maxInt(Counter),
            /// Receive metadata synchronously, independent of fixed capture.
            metadata_observer: ?MetadataObserver = null,
            /// Complete one Brotli stream and retain whole-byte lookahead for
            /// an outer member dispatcher instead of rejecting trailing data.
            allow_trailing_data: bool = false,
        };
        pub const Phase = enum { window, compressed_header, command, literals, distance, copy, dictionary, trailer, stored, metadata, padding, done };
        const NextHeaderState = enum { is_last, last_empty, nibbles, metadata_reserved, metadata_count, metadata_len, block_len, block_admission, uncompressed, alignment };
        const DictionarySource = enum { static, compound };
        pub const Snapshot = struct {
            phase: Phase,
            window_bits: u5,
            input_read: Counter,
            expected_compressed_len: ?Counter = null,
            output_written: Counter,
            payload_remaining: usize,
            pending_literals: usize,
            pending_copy: usize,
            copy_distance: usize,
            last_distances: [4]usize,
            retained_input_bytes: usize,
            compressed_header_capacity: usize,
            history_bytes: usize,
            metadata_written: usize,
            metadata_total: Counter,
            metadata_truncated: bool,
            metadata_block_count: Counter,
            metadata_blocks_captured: usize,
            metadata_blocks_truncated: bool,
            trailing_input_bytes: usize,
            last_error_name: []const u8,
            last_error_phase: Phase,
            total_compressed: Counter,
            total_output: Counter,
            frame_count: Counter,
            error_input_offset: ?Counter,
            error_output_offset: ?Counter,
            last_step_progress: core.Progress,
            header_parse_attempts: Counter = 0,
            header_resumes: Counter = 0,
            header_trees: Counter = 0,
            header_tree_attempts: Counter = 0,
            header_tree_symbol_resumes: Counter = 0,
        };

        pub fn init(history: []u8) Self {
            return initWithOptions(history, .{});
        }
        pub fn initWithOptions(history: []u8, options: Options) Self {
            return .{
                .options = options,
                .history = history,
                .metadata_output = options.metadata_output,
                .metadata_block_lengths = options.metadata_block_lengths,
            };
        }

        pub fn initExactCompressedSize(history: []u8, options: Options, expected_compressed_len: Counter) Self {
            var exact = options;
            exact.expected_compressed_len = expected_compressed_len;
            return initWithOptions(history, exact);
        }
        /// Append a borrowed RAW prefix for this frame before accepting input.
        /// An empty poll does not lock the dictionary. Empty attachments use
        /// no slot; rejected attachments leave the old binding unchanged.
        pub fn attachRawDictionary(self: *Self, prefix: []const u8) Error!void {
            try self.checkAttachmentBoundary();
            if (prefix.len == 0) return;
            if (@hasDecl(Codec, "validateDecodeOptions")) try Codec.validateDecodeOptions(self.options.decode);
            self.shared_dictionary_size = try self.attachments.append(self.options.decode.shared_dictionary, self.options.dictionary_attachment_order, prefix, &self.dictionaryWriters());
            self.shared_dictionary_validated = true;
        }

        /// Borrow a parsed serialized dictionary for the current frame.
        /// Call-order mode also accepts multiple prefix-only dictionaries.
        pub fn attachSerializedDictionary(self: *Self, dictionary: *const SerializedDictionary) Error!void {
            try self.checkAttachmentBoundary();
            if (@hasDecl(Codec, "validateDecodeOptions")) try Codec.validateDecodeOptions(self.options.decode);
            self.shared_dictionary_size = try self.attachments.attachSerialized(self.options.decode.shared_dictionary, self.options.dictionary_attachment_order, dictionary, &self.dictionaryWriters());
            self.shared_dictionary_validated = true;
        }

        fn checkAttachmentBoundary(self: *const Self) Error!void {
            if (self.phase != .window or self.total_input != 0 or self.finished or self.fatal_error != null)
                return error.InvalidStreamState;
        }

        fn otherWriters(self: *const Self) [4][]const u8 {
            return .{
                std.mem.asBytes(self),
                self.options.compressed_header_scratch,
                self.metadata_output,
                std.mem.sliceAsBytes(self.metadata_block_lengths),
            };
        }

        fn dictionaryWriters(self: *const Self) [6][]const u8 {
            return self.otherWriters() ++ .{ self.history, decode_memory.profileBytes(decode_memory.profile(self.options.decode)) };
        }

        /// The source callback writes into input scratch before the codec
        /// reads it. Admit that scratch as a writer, along with the transport.
        pub fn validateSourceBorrows(self: *const Self, receiver: []const u8, input_scratch: []u8, additional_writer: []u8) Error!void {
            var writers = self.otherWriters() ++ .{ input_scratch, additional_writer };
            writers[0] = receiver;
            const configured = self.options.decode.shared_dictionary;
            try borrowed_output.validate(&.{}, self.history, &writers, self.effectiveDictionary(), configured.raw_prefixes);
            if (self.attachments.len != 0)
                try borrowed_output.validateDictionary(self.history, &writers, configured, &.{});
            try decode_memory.validateProfile(decode_memory.profile(self.options.decode), self.options.decode, &self.attachments, &(writers ++ .{self.history}));
        }

        /// Change the observer between calls to step. Only future events are
        /// delivered; null detaches without changing decode state or captures.
        pub fn setMetadataObserver(self: *Self, observer: ?MetadataObserver) void {
            self.options.metadata_observer = observer;
        }

        pub fn reset(self: *Self) void {
            self.resetWithOptions(self.options);
        }
        /// Caller storage is retained; a reset begins a new operation.
        pub fn resetWithOptions(self: *Self, options: Options) void {
            self.resetInPlace(self.history, options);
        }

        /// Initialize scalar control state in place without zeroing the
        /// embedded header scratch or Huffman table union.
        pub fn resetInPlace(self: *Self, history: []u8, options: Options) void {
            self.options = options;
            self.history = history;
            self.phase = .window;
            self.window_state = .first;
            self.window_bits = 16;
            self.large_window = false;
            self.header_len = 0;
            self.header_bit_count = 0;
            self.header_parse_len = 0;
            if (comptime @hasDecl(Codec, "HeaderParseProgress")) {
                self.header_progress = .{};
            }
            self.header_parse_attempts = 0;
            self.header_resumes = 0;
            self.header_trees = 0;
            self.header_tree_attempts = 0;
            self.header_tree_symbol_resumes = 0;
            if (@hasField(Codec.Header, "fast_active")) {
                self.header.fast_active = false;
            }
            self.staged_bits = 0;
            self.staged_bit_count = 0;
            self.trailing_len = 0;
            self.stream_bits = 0;
            self.decoded_len = 0;
            self.final_meta_block = true;
            self.last_meta_block = null;
            self.next_header_state = .is_last;
            self.next_length_width = 0;
            self.stored_remaining = 0;
            self.metadata = false;
            self.metadata_remaining = 0;
            self.metadata_output = options.metadata_output;
            self.metadata_written = 0;
            self.metadata_total = 0;
            self.current_metadata_len = 0;
            self.metadata_block_lengths = options.metadata_block_lengths;
            self.metadata_block_count = 0;
            self.pending_literals = 0;
            self.pending_copy = 0;
            self.copy_distance = 0;
            self.implicit_last_distance = false;
            self.update_distance_ring = false;
            self.shared_dictionary_validated = false;
            self.shared_dictionary_size = 0;
            self.attachments = .{};
            self.dictionary_source = .static;
            self.dictionary_offset = 0;
            self.dictionary_len = 0;
            self.last_distances = .{ 16, 15, 11, 4 };
            self.previous = .{ 0, 0 };
            self.total_input = 0;
            self.total_output = 0;
            self.finished = false;
            self.drain_pending = false;
            self.operation_input = 0;
            self.operation_output = 0;
            self.frame_count = 0;
            self.fatal_error = null;
            self.output_failure = null;
            self.compressed_limit_exceeded = false;
            self.header_storage_exhausted = false;
            self.history_capacity_exceeded = false;
            self.error_input_offset = null;
            self.error_output_offset = null;
            self.last_step_progress = .{};
            self.last_error_name = "";
            self.last_error_phase = .window;
        }

        pub inline fn compressedHeaderCapacity(self: *const Self) usize {
            return self.headerStorageConst().len;
        }
        /// Continue an operation without relaxing its total output cap.
        pub fn nextFrame(self: *Self, options: Options) Error!void {
            try self.advanceFrame(options, null);
        }

        /// Bind history for the next independent frame after completion.
        /// The replacement history starts empty and may overlap the old ring.
        pub fn nextFrameWithHistory(self: *Self, options: Options, history: []u8) Error!void {
            try self.advanceFrame(options, history);
        }

        fn advanceFrame(self: *Self, options: Options, replacement: ?[]u8) Error!void {
            if (self.fatal_error) |err| return err;
            if (self.phase != .done) return error.InvalidBlockPlan;
            if (@hasDecl(Codec, "validateDecodeOptions"))
                try Codec.validateDecodeOptions(options.decode);
            var next = options;
            next.decode = decode_memory.nextDecodeOptions(self.options.decode, next.decode);
            const history = replacement orelse self.history;
            if (replacement != null) {
                const dictionary = next.decode.shared_dictionary;
                try borrowed_output.validate(&.{}, history, &.{
                    std.mem.asBytes(self),
                    next.compressed_header_scratch,
                    next.metadata_output,
                    std.mem.sliceAsBytes(next.metadata_block_lengths),
                }, dictionary, dictionary.raw_prefixes);
            }
            try self.validateMemoryProfile(next, null, &.{}, &.{}, history);
            next.max_total_output_len = @min(self.options.max_total_output_len, next.max_total_output_len);
            const read = try stream_count.add(self.operation_input, self.frameCompressedLen());
            const written = try stream_count.add(self.operation_output, self.total_output);
            if (written > next.max_total_output_len) return error.OutputLimitExceeded;
            const count = try stream_count.add(self.frame_count, 1);
            self.resetInPlace(history, next);
            self.operation_input = read;
            self.operation_output = written;
            self.frame_count = count;
            decode_memory.observeNoHeap(next.decode);
        }

        pub fn nextFrameExactCompressedSize(self: *Self, options: Options, expected_compressed_len: Counter) Error!void {
            var exact = options;
            exact.expected_compressed_len = expected_compressed_len;
            return self.nextFrame(exact);
        }

        pub fn snapshot(self: *const Self) Snapshot {
            return .{
                .phase = self.phase,
                .window_bits = self.window_bits,
                .input_read = self.total_input,
                .expected_compressed_len = self.options.expected_compressed_len,
                .output_written = self.total_output,
                .payload_remaining = @intCast(self.decoded_len -| self.total_output),
                .pending_literals = self.pending_literals,
                .pending_copy = self.pending_copy,
                .copy_distance = self.copy_distance,
                .last_distances = self.last_distances,
                .retained_input_bytes = self.header_len,
                .compressed_header_capacity = self.headerStorageConst().len,
                .history_bytes = stream_count.bounded(self.total_output, self.history.len),
                .metadata_written = self.metadata_written,
                .metadata_total = self.metadata_total,
                .metadata_truncated = self.metadata_written != self.metadata_total,
                .metadata_block_count = self.metadata_block_count,
                .metadata_blocks_captured = stream_count.bounded(self.metadata_block_count, self.metadata_block_lengths.len),
                .metadata_blocks_truncated = self.metadata_block_count > self.metadata_block_lengths.len,
                .trailing_input_bytes = self.trailing_len,
                .last_error_name = self.last_error_name,
                .last_error_phase = self.last_error_phase,
                .total_compressed = self.operation_input + self.frameCompressedLen(),
                .total_output = self.operation_output + self.total_output,
                .frame_count = self.frame_count + @intFromBool(self.phase == .done),
                .error_input_offset = self.error_input_offset,
                .error_output_offset = self.error_output_offset,
                .last_step_progress = self.last_step_progress,
                .header_parse_attempts = self.header_parse_attempts,
                .header_resumes = self.header_resumes,
                .header_trees = self.header_trees,
                .header_tree_attempts = self.header_tree_attempts,
                .header_tree_symbol_resumes = self.header_tree_symbol_resumes,
            };
        }
        pub fn diagnostics(self: *const Self) core.StreamingDiagnostics {
            const snap = self.snapshot();
            return .{
                .phase_name = @tagName(snap.phase),
                .input_read = snap.input_read,
                .error_input_offset = snap.error_input_offset,
                .error_output_offset = snap.error_output_offset,
                .last_step_progress = snap.last_step_progress,
                .frame_input_read = snap.input_read,
                .output_written = snap.output_written,
                .expected_output_len = self.options.expected_output_len,
                .payload_remaining = snap.payload_remaining,
                .last_error_name = snap.last_error_name,
                .last_error_phase_name = if (snap.last_error_name.len == 0) "" else @tagName(snap.last_error_phase),
                .recoverability_hint_name = if (self.header_storage_exhausted)
                    "grow_compressed_header"
                else if (self.compressed_limit_exceeded)
                    "raise_compressed_limit"
                else if (self.output_failure != null)
                    "raise_output_limit"
                else if (self.history_capacity_exceeded)
                    "grow_history"
                else if (std.mem.eql(u8, snap.last_error_name, @errorName(error.TruncatedFrame)))
                    "truncated_input"
                else if (std.mem.eql(u8, snap.last_error_name, @errorName(error.UnsupportedBrotliFeature)))
                    "unsupported_feature"
                else if (snap.last_error_phase == .window and std.mem.eql(u8, snap.last_error_name, @errorName(error.OutputLimitExceeded)))
                    "raise_window_limit"
                else if (snap.last_error_name.len == 0) "none" else "payload_corrupt",
            };
        }
        pub fn finish(self: *Self) Error!void {
            if (self.fatal_error == null) try self.validateMemoryProfile(self.options, &self.attachments, &.{}, &.{}, self.history);
            self.last_step_progress = .{};
            if (self.fatal_error) |err| return err;
            if (self.output_failure != null) return error.OutputLimitExceeded;
            self.validateOptions() catch |err| {
                self.publishFailure(err);
                return err;
            };
            self.finishInput() catch |err| {
                self.publishFailure(err);
                return err;
            };
            self.finished = true;
        }

        fn finishInput(self: *Self) Error!void {
            compressed_input.checkComplete(self.options.expected_compressed_len, self.frameCompressedLen()) catch |err|
                return self.fail(self.phase, err);
            if (self.phase != .done and !(self.options.expected_compressed_len != null and self.drain_pending))
                return self.fail(self.phase, error.TruncatedFrame);
        }

        pub fn trailingInput(self: *const Self) []const u8 {
            if (!self.options.allow_trailing_data) return &.{};
            return self.trailing_bytes[0..self.trailing_len];
        }

        pub fn outputLimitFailure(self: *const Self) ?OutputLimitFailure {
            return self.output_failure;
        }

        /// Resume the retained header with new caps. Null keeps a current cap.
        pub fn retryOutputLimits(self: *Self, limits: OutputLimits) Error!void {
            const required = self.output_failure orelse return error.InvalidStreamState;
            try required.apply(&self.options, limits);
            self.output_failure = null;
            self.last_error_name = "";
            self.error_input_offset = null;
            self.error_output_offset = null;
        }

        fn frameCompressedLen(self: *const Self) Counter {
            return self.total_input - stream_count.fromLocal(self.trailingInput().len);
        }

        /// Replace compressed-header storage without resetting the progressive
        /// state. The new slice must not alias decoder input, output, history,
        /// or the previous scratch and must remain valid for the decoder's
        /// lifetime (or until another successful replacement).
        pub fn replaceCompressedHeaderScratch(self: *Self, scratch: []u8) Error!void {
            if (self.fatal_error) |err| return err;
            const current = self.headerStorageConst();
            if (scratch.len <= current.len or scratch.len < self.header_len)
                return error.OutputTooSmall;
            try decode_memory.validateProfile(decode_memory.profile(self.options.decode), self.options.decode, &self.attachments, &.{scratch});
            @memcpy(scratch[0..self.header_len], current[0..self.header_len]);
            self.options.compressed_header_scratch = scratch;
            if (self.header_storage_exhausted) {
                self.header_storage_exhausted = false;
                self.last_error_name = "";
                self.error_input_offset = null;
                self.error_output_offset = null;
            }
        }

        pub fn step(self: *Self, input: []const u8, output: []u8) Error!core.StepResult {
            return self.stepInternal(false, false, .apply, input, output, 0, null);
        }

        /// Decode up to limit bytes directly into history and return the
        /// contiguous bytes produced by this call. A zero limit polls without
        /// producing plaintext. Use the view before the next mutating call.
        pub fn stepBorrowed(self: *Self, input: []const u8, limit: usize) Error!BorrowedStepResult {
            return self.stepBorrowedInternal(input, limit, false);
        }

        /// Borrow a contiguous history span and stop after the next completed
        /// meta-block, or when decoding needs input or output space.
        /// `block_boundary` marks the pause before the next header or padding.
        pub fn stepBorrowedToMetaBlock(self: *Self, input: []const u8, limit: usize) Error!BorrowedStepResult {
            return self.stepBorrowedInternal(input, limit, true);
        }

        /// Position of the meta-block end reported by the last admitted step.
        /// Coordinates are relative to the current Brotli stream.
        pub fn metaBlockBoundary(self: *const Self) ?boundary.Position {
            const kind = self.last_meta_block orelse return null;
            return boundary.fromReservoir(self.total_input, self.staged_bit_count, self.total_output, kind, self.final_meta_block);
        }

        fn stepBorrowedInternal(self: *Self, input: []const u8, limit: usize, comptime stop_at_meta_block: bool) Error!BorrowedStepResult {
            if (self.fatal_error == null) {
                const descriptors = if (self.attachments.len == 0) self.options.decode.shared_dictionary.raw_prefixes else &.{};
                try borrowed_output.validate(input, self.history, &self.otherWriters(), self.effectiveDictionary(), descriptors);
            }
            const start = self.total_output;
            const step_result = try self.stepInternal(true, stop_at_meta_block, .apply, input, &.{}, limit, null);
            return borrowed_output.result(step_result, self.history, start);
        }

        fn stepInternal(self: *Self, comptime borrow_output: bool, comptime stop_at_meta_block: bool, comptime input_limits: InputLimits, input: []const u8, output: []u8, limit: usize, reservation: Reservation) Error!core.StepResult {
            if (self.fatal_error == null) try self.validateMemoryProfile(self.options, &self.attachments, input, output, self.history);
            self.last_step_progress = .{};
            self.last_meta_block = null;
            if (self.fatal_error) |err| return err;
            if (self.output_failure != null) return error.OutputLimitExceeded;
            self.header_storage_exhausted = false;
            self.drain_pending = false;
            const before_input = self.total_input;
            const before_output = self.total_output;
            var accepted_input: usize = 0;
            const outcome = self.stepImpl(borrow_output, stop_at_meta_block, input_limits, input, output, limit, &accepted_input, reservation);
            // stepImpl bounds its input before parsing, including on failure.
            self.total_input = stream_count.addLocal(self.total_input, accepted_input) catch unreachable;
            const stepped = outcome catch |err| {
                self.last_step_progress = .{
                    .input_read = @intCast(self.total_input - before_input),
                    .output_written = @intCast(self.total_output - before_output),
                };
                self.publishFailure(err);
                return err;
            };
            self.last_step_progress = stepped.progress;
            if (input_limits == .apply and stepped.status == .need_input and !stepped.block_boundary) {
                self.checkInputWait() catch |err| {
                    self.publishFailure(err);
                    return err;
                };
            }
            if (input_limits == .apply and self.options.expected_compressed_len == self.total_input) {
                self.finished = true;
                self.drain_pending = stepped.status == .need_output or stepped.block_boundary;
            }
            return stepped;
        }

        fn checkInputWait(self: *Self) Error!void {
            if (self.options.expected_compressed_len == self.total_input) return self.fail(self.phase, error.TruncatedFrame);
            compressed_input.checkPrefixRoom(self.options, self.operation_input, self.total_input) catch |err|
                return self.failCompressedInput(err);
        }

        fn failCompressedInput(self: *Self, err: Error) Error {
            self.compressed_limit_exceeded = err == error.OutputLimitExceeded;
            return self.fail(self.phase, err);
        }

        fn validateMemoryProfile(self: *const Self, options: Options, attachments: ?*const dictionary_attachments.State, input: []const u8, output: []const u8, history: []u8) Error!void {
            const observer = decode_memory.profile(options.decode) orelse return;
            try decode_memory.validateProfile(observer, options.decode, attachments, &.{
                std.mem.asBytes(self),
                history,
                input,
                output,
                options.compressed_header_scratch,
                options.metadata_output,
                std.mem.sliceAsBytes(options.metadata_block_lengths),
            });
        }

        fn validateOptions(self: *Self) Error!void {
            if (!self.shared_dictionary_validated) {
                if (@hasDecl(Codec, "validateDecodeOptions"))
                    Codec.validateDecodeOptions(self.options.decode) catch |err|
                        return self.fail(self.phase, err);
                self.shared_dictionary_size = self.effectiveDictionary().totalSize() catch |err| switch (err) {
                    error.IntegerOverflow => return self.fail(self.phase, error.IntegerOverflow),
                    error.TooManyRawPrefixes, error.RawDictionaryTooLarge => return self.fail(self.phase, error.CorruptFrame),
                };
                self.shared_dictionary_validated = true;
            }
            decode_memory.observeNoHeap(self.options.decode);
        }

        fn stepImpl(self: *Self, comptime borrow_output: bool, comptime stop_at_meta_block: bool, comptime input_limits: InputLimits, offered: []const u8, destination: []u8, limit: usize, accepted_input: *usize, reservation: Reservation) Error!core.StepResult {
            if (self.options.expected_output_len) |expected| {
                if (expected > self.outputLimit()) return self.refuseOutput(expected);
            }
            if (self.finished and offered.len != 0 and !self.options.allow_trailing_data)
                return self.fail(self.phase, error.TrailingData);
            if (self.phase == .done) {
                if (offered.len != 0 and !self.options.allow_trailing_data)
                    return self.fail(.done, error.TrailingData);
                return result(0, 0, .done);
            }
            const input = if (input_limits == .already_applied) retained: {
                // The owner already clipped the offer and tracks its own
                // counters. Keep the progressive parser's safety preflight.
                const cumulative = stream_count.add(self.operation_input, self.total_input) catch
                    return self.fail(self.phase, error.IntegerOverflow);
                _ = stream_count.addLocal(cumulative, offered.len) catch
                    return self.fail(self.phase, error.IntegerOverflow);
                break :retained offered;
            } else compressed_input.window(self.options, self.operation_input, self.total_input, offered) catch |err|
                return self.failCompressedInput(err);
            var input_read: usize = 0;
            var output_written: usize = 0;
            var output = if (borrow_output) borrowed_output.writable(self.history, self.total_output, limit) else destination;
            defer accepted_input.* = input_read;
            try self.validateOptions();
            while (true) switch (self.phase) {
                .window => {
                    var reader = progressive_bits.Reader.init(input, &input_read, &self.staged_bits, &self.staged_bit_count, &self.stream_bits);
                    const window = self.window_state.read(&reader, self.options.decode.allow_large_window) catch |err| switch (err) {
                        error.TruncatedFrame => return result(input_read, output_written, .need_input),
                        else => return self.fail(.window, err),
                    };
                    self.window_bits = window.bits;
                    self.large_window = window.large;
                    if (@hasField(Codec.DecodeOptions, "max_window_bits"))
                        decode_window.admit(window, self.options.decode.max_window_bits) catch |err| return self.fail(.window, err);
                    self.phase = .trailer;
                },
                .compressed_header => {
                    while (true) {
                        // The normalized header may start and end partway
                        // through bytes. Pass its exact logical bit length so
                        // the ordinary parser can inspect the final retained
                        // byte without treating synthetic high padding as input.
                        if (self.header_len != 0 and self.header_len != self.header_parse_len) {
                            if (comptime @hasDecl(Codec, "HeaderParseProgress")) {
                                self.header_parse_attempts +|= 1;
                                if (self.header_progress.stage != .switches) self.header_resumes +|= 1;
                            }
                            const parsed_bits = (if (comptime @hasDecl(Codec, "parseMetaBlockHeaderIntoWithProgress"))
                                Codec.parseMetaBlockHeaderIntoWithProgress(
                                    self.headerStorage()[0..self.header_len],
                                    self.header_bit_count,
                                    self.decoded_len,
                                    self.final_meta_block,
                                    self.large_window,
                                    &self.header,
                                    &self.header_progress,
                                )
                            else if (comptime @hasDecl(Codec, "parseMetaBlockHeaderInto"))
                                Codec.parseMetaBlockHeaderInto(
                                    self.headerStorage()[0..self.header_len],
                                    self.header_bit_count,
                                    self.decoded_len,
                                    self.final_meta_block,
                                    self.large_window,
                                    &self.header,
                                )
                            else
                                self.parseReturnedHeader()) catch |err| switch (err) {
                                error.TruncatedFrame => blk: {
                                    // Do not re-parse the same prefix on the
                                    // next step; wait for newly appended bytes.
                                    self.header_parse_len = self.header_len;
                                    break :blk null;
                                },
                                else => return self.fail(.compressed_header, err),
                            };
                            if (parsed_bits) |bits_read| {
                                if (comptime @hasDecl(Codec, "HeaderParseProgress")) {
                                    self.header_trees +|= self.header_progress.completed_trees;
                                    self.header_tree_attempts +|= self.header_progress.tree_attempts;
                                    self.header_tree_symbol_resumes +|= self.header_progress.tree_symbol_resumes;
                                }
                                const unread_bytes = (self.header_bit_count - bits_read) / 8;
                                std.debug.assert(unread_bytes <= input_read);
                                input_read -= unread_bytes;
                                self.header_bit_count -= unread_bytes * 8;
                                self.header_len = (self.header_bit_count + 7) / 8;
                                try self.installCompressedHeaderBits(bits_read);
                                break;
                            }
                        }
                        if (input_read == input.len) return result(input_read, output_written, .need_input);
                        // Parse bounded batches rather than restarting the
                        // complete header parser after every byte. On success,
                        // whole over-read bytes are returned to the caller input
                        // cursor below and only the sub-byte suffix enters the
                        // u128 reservoir.
                        const available = self.headerStorage().len - self.header_len;
                        if (available == 0) {
                            // The full buffer was parsed above and still needs
                            // input. Publishing storage exhaustion here leaves
                            // no complete payload bytes to rewind across calls.
                            self.header_storage_exhausted = true;
                            return self.fail(.compressed_header, error.UnsupportedBrotliFeature);
                        }
                        // Into-style hooks can rewind whole-byte lookahead before
                        // the common installation. Returned headers must validate
                        // their retained-bit suffix, so legacy codecs retry one
                        // byte at a time and never over-read the header prefix.
                        const batch_size: usize = if (comptime @hasDecl(Codec, "parseMetaBlockHeaderInto")) available else 1;
                        const to_append = @min(available, @min(batch_size, input.len - input_read));
                        if (self.header_bit_count % 8 == 0 and to_append > 1) {
                            const storage = self.headerStorage();
                            const byte_index = self.header_bit_count / 8;
                            match_copy.copyBytesFast(storage[byte_index..][0..to_append], input[input_read..][0..to_append]);
                            self.header_bit_count += to_append * 8;
                            self.header_len = self.header_bit_count / 8;
                            input_read += to_append;
                        } else {
                            const append_end = input_read + to_append;
                            while (input_read < append_end) : (input_read += 1)
                                try self.appendHeaderByte(input[input_read]);
                        }
                    }
                },
                .command => {
                    if (self.total_output == self.decoded_len) {
                        self.phase = if (self.final_meta_block) .padding else .trailer;
                        if (comptime stop_at_meta_block) return self.boundaryResult(.compressed, input_read, output_written);
                        continue;
                    }
                    if (comptime @hasDecl(Codec, "stepFastBurst")) {
                        switch (try self.runFastBurst(borrow_output, input, &input_read, output, &output_written, 0)) {
                            .none => {},
                            .done_continue => continue,
                            .need_output_return => return result(input_read, output_written, .need_output),
                            .meta_block_done => {
                                if (comptime stop_at_meta_block) return self.boundaryResult(.compressed, input_read, output_written);
                                continue;
                            },
                        }
                    }
                    var reader = progressive_bits.Reader.init(input, &input_read, &self.staged_bits, &self.staged_bit_count, &self.stream_bits);
                    const saved = reader.checkpoint();
                    const saved_command = Codec.commandState(&self.header);
                    const command = Codec.readCommand(&self.header, &reader) catch |err| switch (err) {
                        error.TruncatedFrame => {
                            Codec.restoreCommandState(&self.header, saved_command);
                            try reader.restoreKeepingInput(saved);
                            return result(input_read, output_written, .need_input);
                        },
                        else => return self.fail(.command, err),
                    };
                    const remaining = self.decoded_len - self.total_output;
                    if (command.insert_len > remaining) return self.fail(.command, error.CorruptFrame);
                    // RFC 7932 ignores the copy half of the final command when
                    // its insert reaches MLEN exactly. Otherwise both spans
                    // must fit before any caller output is mutated.
                    self.pending_literals = command.insert_len;
                    self.pending_copy = command.copy_len;
                    self.implicit_last_distance = command.implicit_last_distance;
                    self.phase = if (self.pending_literals == 0) .distance else .literals;
                },
                .literals => {
                    if (comptime @hasDecl(Codec, "stepFastBurst")) {
                        if (self.pending_literals != 0) {
                            switch (try self.runFastBurst(borrow_output, input, &input_read, output, &output_written, self.pending_literals)) {
                                .none => {},
                                .done_continue => continue,
                                .need_output_return => return result(input_read, output_written, .need_output),
                                .meta_block_done => {
                                    if (comptime stop_at_meta_block) return self.boundaryResult(.compressed, input_read, output_written);
                                    continue;
                                },
                            }
                        }
                    }
                    // Keep one reader and one ring cursor for the whole run.
                    // The output limit is checked once for the largest run this
                    // buffer can accept instead of once per literal.
                    var reader = progressive_bits.Reader.init(input, &input_read, &self.staged_bits, &self.staged_bit_count, &self.stream_bits);
                    const output_room = output.len - output_written;
                    const total_room = self.outputLimit() -| self.total_output;
                    const cap = @min(output_room, total_room);
                    if (cap == 0 and output_room != 0 and self.pending_literals != 0)
                        return self.fail(.literals, error.OutputLimitExceeded);
                    var emitted: usize = 0;
                    var ring: usize = if (borrow_output) 0 else stream_count.ringIndex(self.total_output, self.history.len);
                    while (self.pending_literals != 0 and emitted < cap) {
                        const saved = reader.checkpoint();
                        const saved_literal = Codec.literalState(&self.header);
                        const literal = Codec.readLiteral(&self.header, &reader, self.previous[1], self.previous[0]) catch |err| switch (err) {
                            error.TruncatedFrame => {
                                Codec.restoreLiteralState(&self.header, saved_literal);
                                try reader.restoreKeepingInput(saved);
                                output_written += emitted;
                                self.total_output += emitted;
                                return result(input_read, output_written, .need_input);
                            },
                            else => {
                                output_written += emitted;
                                self.total_output += emitted;
                                return self.fail(.literals, err);
                            },
                        };
                        output[output_written + emitted] = literal;
                        if (!borrow_output) {
                            self.history[ring] = literal;
                            ring += 1;
                            if (ring == self.history.len) ring = 0;
                        }
                        self.previous[0] = self.previous[1];
                        self.previous[1] = literal;
                        emitted += 1;
                        self.pending_literals -= 1;
                        // As soon as sub-byte leftovers from a prior chunk have
                        // been drained into `input`, hand the remaining literal
                        // run straight back to the SIMD burst decoder.
                        if (comptime @hasDecl(Codec, "stepFastBurst")) {
                            if (Codec.isFastActive(&self.header) and
                                self.pending_literals != 0 and
                                self.staged_bit_count <= input_read * 8 and
                                input.len >= 40 and
                                ((input_read * 8 - @as(usize, self.staged_bit_count)) >> 3) < input.len - 32)
                            {
                                break;
                            }
                        }
                    }
                    output_written += emitted;
                    // `cap` was checked against the cumulative limit above, so
                    // this add cannot overflow.
                    self.total_output += emitted;
                    if (self.pending_literals != 0) {
                        if (emitted < cap) continue;
                        return result(input_read, output_written, .need_output);
                    }
                    if (self.total_output == self.decoded_len) {
                        self.pending_copy = 0;
                        self.phase = if (self.final_meta_block) .padding else .trailer;
                        if (comptime stop_at_meta_block) return self.boundaryResult(.compressed, input_read, output_written);
                    } else {
                        self.phase = .distance;
                    }
                },
                .distance => {
                    if (self.implicit_last_distance) {
                        self.copy_distance = self.last_distances[3];
                        self.update_distance_ring = false;
                        if (try self.tryBeginHistoryCopy()) continue;
                        try self.beginCopy();
                        continue;
                    }
                    var reader = progressive_bits.Reader.init(input, &input_read, &self.staged_bits, &self.staged_bit_count, &self.stream_bits);
                    const saved = reader.checkpoint();
                    const saved_distance = Codec.distanceState(&self.header);
                    const decoded = Codec.readDistance(&self.header, &reader, self.pending_copy, &self.last_distances) catch |err| switch (err) {
                        error.TruncatedFrame => {
                            Codec.restoreDistanceState(&self.header, saved_distance);
                            try reader.restoreKeepingInput(saved);
                            return result(input_read, output_written, .need_input);
                        },
                        else => return self.fail(.distance, err),
                    };
                    self.copy_distance = decoded.distance;
                    self.update_distance_ring = decoded.update_ring;
                    if (try self.tryBeginHistoryCopy()) continue;
                    try self.beginCopy();
                },
                .copy => {
                    const copy_len = @min(self.pending_copy, output.len - output_written);
                    if (copy_len == 0) return result(input_read, output_written, .need_output);
                    const next_output = try self.outputEnd(copy_len);
                    const target = output[output_written..][0..copy_len];
                    self.copySpan(borrow_output, target);
                    output_written += copy_len;
                    self.total_output = next_output;
                    self.pending_copy -= copy_len;
                    if (self.pending_copy != 0) return result(input_read, output_written, .need_output);
                    self.phase = .command;
                },
                .trailer => {
                    // The next data meta-block can grow the owned ring.
                    // Deliver this contiguous span before admitting it.
                    if (borrow_output and output_written != 0)
                        return result(input_read, output_written, .need_output);
                    var reader = progressive_bits.Reader.init(input, &input_read, &self.staged_bits, &self.staged_bit_count, &self.stream_bits);
                    while (true) switch (self.next_header_state) {
                        .is_last => {
                            const value = reader.readBits(u1, 1) catch |err| switch (err) {
                                error.TruncatedFrame => return result(input_read, output_written, .need_input),
                                else => return self.fail(.trailer, err),
                            };
                            self.final_meta_block = value != 0;
                            self.next_header_state = if (self.final_meta_block) .last_empty else .nibbles;
                        },
                        .last_empty => {
                            const value = reader.readBits(u1, 1) catch |err| switch (err) {
                                error.TruncatedFrame => return result(input_read, output_written, .need_input),
                                else => return self.fail(.trailer, err),
                            };
                            if (value != 0) {
                                try self.validateFinalOutputSize();
                                self.phase = .padding;
                                break;
                            }
                            self.next_header_state = .nibbles;
                        },
                        .nibbles => {
                            const code = reader.readBits(u2, 2) catch |err| switch (err) {
                                error.TruncatedFrame => return result(input_read, output_written, .need_input),
                                else => return self.fail(.trailer, err),
                            };
                            if (code == 3) {
                                self.metadata = true;
                                self.next_header_state = .metadata_reserved;
                                continue;
                            }
                            self.next_length_width = @intCast((4 + @as(usize, code)) * 4);
                            self.next_header_state = .block_len;
                        },
                        .metadata_reserved => {
                            const value = reader.readBits(u1, 1) catch |err| switch (err) {
                                error.TruncatedFrame => return result(input_read, output_written, .need_input),
                                else => return self.fail(.trailer, err),
                            };
                            if (value != 0) return self.fail(.trailer, error.CorruptFrame);
                            self.next_header_state = .metadata_count;
                        },
                        .metadata_count => {
                            const count = reader.readBits(u2, 2) catch |err| switch (err) {
                                error.TruncatedFrame => return result(input_read, output_written, .need_input),
                                else => return self.fail(.trailer, err),
                            };
                            self.next_length_width = @intCast(@as(usize, count) * 8);
                            if (count == 0) {
                                self.metadata_remaining = 0;
                                self.next_header_state = .alignment;
                            } else self.next_header_state = .metadata_len;
                        },
                        .metadata_len => {
                            const len_minus_one = reader.readBits(usize, self.next_length_width) catch |err| switch (err) {
                                error.TruncatedFrame => return result(input_read, output_written, .need_input),
                                else => return self.fail(.trailer, err),
                            };
                            const bytes = self.next_length_width / 8;
                            if (bytes > 1 and ((len_minus_one >> @intCast((bytes - 1) * 8)) & 0xff) == 0) return self.fail(.trailer, error.CorruptFrame);
                            self.metadata_remaining = std.math.add(usize, len_minus_one, 1) catch return self.fail(.trailer, error.IntegerOverflow);
                            self.next_header_state = .alignment;
                        },
                        .block_len => {
                            const len_minus_one = reader.readBits(usize, self.next_length_width) catch |err| switch (err) {
                                error.TruncatedFrame => return result(input_read, output_written, .need_input),
                                else => return self.fail(.trailer, err),
                            };
                            const nibbles = self.next_length_width / 4;
                            if (nibbles > 4 and ((len_minus_one >> @intCast((nibbles - 1) * 4)) & 0xf) == 0) return self.fail(.trailer, error.CorruptFrame);
                            self.stored_remaining = std.math.add(usize, len_minus_one, 1) catch return self.fail(.trailer, error.IntegerOverflow);
                            self.next_header_state = .block_admission;
                        },
                        .block_admission => {
                            const cap = self.outputLimit();
                            if (self.total_output > cap or self.stored_remaining > cap - self.total_output) {
                                if (!self.options.retry_output_limits) return self.fail(.trailer, error.OutputLimitExceeded);
                                const required = stream_count.addLocal(self.total_output, self.stored_remaining) catch
                                    return self.fail(.trailer, error.IntegerOverflow);
                                return self.refuseOutput(required);
                            }
                            if (self.options.expected_output_len) |expected|
                                if (self.total_output > expected or self.stored_remaining > expected - self.total_output) return self.fail(.trailer, error.SizeMismatch);
                            if (reservation == null and self.history.len == 0) return self.fail(.trailer, error.OutputTooSmall);
                            if (self.final_meta_block) {
                                try self.admitHistory(reservation);
                                if (borrow_output) output = borrowed_output.writable(self.history, self.total_output, limit);
                                try self.beginCompressedHeader();
                                break;
                            }
                            self.next_header_state = .uncompressed;
                        },
                        .uncompressed => {
                            const value = reader.readBits(u1, 1) catch |err| switch (err) {
                                error.TruncatedFrame => return result(input_read, output_written, .need_input),
                                else => return self.fail(.trailer, err),
                            };
                            if (value == 0) {
                                try self.admitHistory(reservation);
                                if (borrow_output) output = borrowed_output.writable(self.history, self.total_output, limit);
                                try self.beginCompressedHeader();
                                break;
                            }
                            self.next_header_state = .alignment;
                        },
                        .alignment => {
                            const padding: u6 = @intCast((8 - self.stream_bits % 8) % 8);
                            const value = reader.readBits(u8, padding) catch |err| switch (err) {
                                error.TruncatedFrame => return result(input_read, output_written, .need_input),
                                else => return self.fail(.trailer, err),
                            };
                            if (value != 0 or self.staged_bit_count % 8 != 0) return self.fail(.trailer, error.CorruptFrame);
                            // Huffman lookahead can leave complete bytes after
                            // the padding. They belong to the aligned body or
                            // the next meta-block, not to the padding.
                            if (self.metadata) {
                                metadata_limits.validate(
                                    self.metadata_total,
                                    self.metadata_block_count,
                                    self.metadata_remaining,
                                    self.options.max_metadata_bytes,
                                    self.options.max_metadata_blocks,
                                ) catch |err| return self.fail(.trailer, err);
                                const next_count = if (self.metadata_remaining == 0) try self.nextMetadataBlockCount() else null;
                                if (self.options.metadata_observer) |observer|
                                    observer.emitStart(self.metadata_block_count, self.metadata_remaining, self.final_meta_block);
                                if (next_count) |count| {
                                    try self.finishMetadataBlock(count);
                                    if (comptime stop_at_meta_block) {
                                        self.next_header_state = .is_last;
                                        return self.boundaryResult(.metadata, input_read, output_written);
                                    }
                                } else self.phase = .metadata;
                            } else {
                                try self.admitHistory(reservation);
                                if (borrow_output) output = borrowed_output.writable(self.history, self.total_output, limit);
                                self.phase = .stored;
                            }
                            self.next_header_state = .is_last;
                            break;
                        },
                    };
                },
                .stored => {
                    while (self.staged_bit_count != 0 and self.stored_remaining != 0 and output_written < output.len) {
                        try self.emit(borrow_output, output, &output_written, @truncate(self.staged_bits));
                        self.dropAlignedBytes(1);
                        self.stored_remaining -= 1;
                    }
                    const n = @min(self.stored_remaining, @min(input.len - input_read, output.len - output_written));
                    if (n != 0) {
                        if (self.outputEnd(n)) |next_output| {
                            const src = input[input_read..][0..n];
                            match_copy.copyBytesFast(output[output_written..][0..n], src);
                            if (!borrow_output) self.commitSpanToHistory(src);
                            self.updatePreviousFromSpan(src);
                            output_written += n;
                            self.total_output = next_output;
                            input_read += n;
                            self.stored_remaining -= n;
                        } else |_| {
                            var left = n;
                            while (left != 0) : (left -= 1) {
                                try self.emit(borrow_output, output, &output_written, input[input_read]);
                                input_read += 1;
                                self.stored_remaining -= 1;
                            }
                        }
                    }
                    if (self.stored_remaining != 0) return result(input_read, output_written, if (output_written == output.len) .need_output else .need_input);
                    if (self.options.expected_output_len) |expected| if (self.total_output > expected) return self.fail(.stored, error.SizeMismatch);
                    self.phase = .trailer;
                    if (comptime stop_at_meta_block) return self.boundaryResult(.uncompressed, input_read, output_written);
                },
                .metadata => {
                    const retained = @min(self.metadata_remaining, self.staged_bit_count / 8);
                    if (retained != 0) {
                        var staged: [@sizeOf(u128)]u8 = undefined;
                        for (staged[0..retained], 0..) |*byte, index|
                            byte.* = @truncate(self.staged_bits >> @intCast(index * 8));
                        const next_count = try self.acceptMetadataBytes(staged[0..retained]);
                        self.dropAlignedBytes(retained);
                        if (next_count) |count| {
                            try self.finishMetadataBlock(count);
                            if (comptime stop_at_meta_block) return self.boundaryResult(.metadata, input_read, output_written);
                            continue;
                        }
                    }
                    const n = @min(self.metadata_remaining, input.len - input_read);
                    if (n != 0) {
                        const next_count = try self.acceptMetadataBytes(input[input_read..][0..n]);
                        input_read += n;
                        if (next_count) |count| try self.finishMetadataBlock(count);
                    }
                    if (self.phase == .metadata) return result(input_read, output_written, .need_input);
                    if (comptime stop_at_meta_block) return self.boundaryResult(.metadata, input_read, output_written);
                },
                .dictionary => {
                    if (self.dictionary_source == .compound) {
                        // The cursor writes directly to caller output, so check
                        // its bounded span before advancing dictionary state.
                        const n_bound = @min(self.pending_copy, output.len - output_written);
                        _ = try self.outputEnd(n_bound);
                        const n = self.copyCompound(output[output_written..][0..n_bound]);
                        if (n != 0) {
                            try self.commitDictionarySpan(borrow_output, output[output_written..][0..n]);
                            output_written += n;
                            self.pending_copy -= n;
                        }
                        if (!self.compound_cursor.isDone()) return result(input_read, output_written, .need_output);
                        self.pending_copy = 0;
                        self.dictionary_source = .static;
                        self.phase = .command;
                        continue;
                    }
                    const remaining = self.dictionary_scratch[self.dictionary_offset..self.dictionary_len];
                    const n = @min(output.len - output_written, remaining.len);
                    if (n != 0) {
                        const span = remaining[0..n];
                        if (self.outputEnd(n)) |next_output| {
                            match_copy.copyBytesFast(output[output_written..][0..n], span);
                            if (!borrow_output) self.commitSpanToHistory(span);
                            self.updatePreviousFromSpan(span);
                            output_written += n;
                            self.total_output = next_output;
                            self.dictionary_offset += n;
                        } else |_| {
                            for (span) |byte| {
                                try self.emit(borrow_output, output, &output_written, byte);
                                self.dictionary_offset += 1;
                            }
                        }
                    }
                    if (self.dictionary_offset != self.dictionary_len) return result(input_read, output_written, .need_output);
                    self.dictionary_offset = 0;
                    self.dictionary_len = 0;
                    self.pending_copy = 0;
                    self.phase = .command;
                },
                .padding => {
                    _ = stream_count.add(self.frame_count, 1) catch return self.fail(.padding, error.IntegerOverflow);
                    const padding_bits: u8 = @intCast((8 - self.stream_bits % 8) % 8);
                    if (self.staged_bit_count < padding_bits) return result(input_read, output_written, .need_input);
                    if (padding_bits != 0) {
                        const mask = (@as(u128, 1) << @intCast(padding_bits)) - 1;
                        if ((self.staged_bits & mask) != 0) return self.fail(.padding, error.CorruptFrame);
                        self.staged_bits >>= @intCast(padding_bits);
                        self.staged_bit_count -= padding_bits;
                    }
                    if (self.staged_bit_count % 8 != 0)
                        return self.fail(.padding, error.CorruptFrame);
                    const trailing_len: u5 = @intCast(self.staged_bit_count / 8);
                    if ((trailing_len != 0 or input_read != input.len) and
                        !self.options.allow_trailing_data)
                    {
                        return self.fail(.padding, error.TrailingData);
                    }
                    for (0..trailing_len) |index|
                        self.trailing_bytes[index] = @truncate(
                            self.staged_bits >> @intCast(index * 8),
                        );
                    self.trailing_len = trailing_len;
                    self.staged_bits = 0;
                    self.staged_bit_count = 0;
                    if (input_limits == .apply and self.options.expected_compressed_len != null) {
                        const frame_len = self.total_input + stream_count.fromLocal(input_read) - trailing_len;
                        compressed_input.checkComplete(self.options.expected_compressed_len, frame_len) catch |err|
                            return self.fail(.padding, err);
                    }
                    self.phase = .done;
                },
                .done => {
                    if (input_read != input.len and !self.options.allow_trailing_data)
                        return self.fail(.done, error.TrailingData);
                    return result(input_read, output_written, .done);
                },
            };
        }

        fn admitHistory(self: *Self, reservation: Reservation) Error!void {
            if (owned_history) {
                if (reservation) |storage| self.history = storage.admit(self.total_output, self.stored_remaining) catch |err|
                    return self.fail(.trailer, err);
            }
        }

        const FastBurstAction = enum { none, done_continue, need_output_return, meta_block_done };

        inline fn runFastBurst(
            self: *Self,
            comptime borrow_output: bool,
            input: []const u8,
            input_read: *usize,
            output: []u8,
            output_written: *usize,
            entry_pending_literals: usize,
        ) Error!FastBurstAction {
            if (!Codec.isFastActive(&self.header)) return .none;
            if (self.history.len == 0) return .none;
            if (self.staged_bit_count > input_read.* * 8) return .none;
            const start_byte = (input_read.* * 8 - @as(usize, self.staged_bit_count)) >> 3;
            if (input.len < 40 or start_byte >= input.len - 32) return .none;
            const output_room = output.len - output_written.*;
            if (output_room == 0) return .none;
            const total_room_u64 = self.outputLimit() -| self.total_output;
            const meta_rem_u64 = self.decoded_len - self.total_output;
            const rem_op_u64 = std.math.maxInt(u64) - self.operation_output;
            if (self.total_output >= rem_op_u64) return .none;
            const op_room_u64 = rem_op_u64 - self.total_output;
            const ring_pos = stream_count.ringIndex(self.total_output, self.history.len);
            const ring_room = self.history.len - ring_pos;
            const cap_u64 = @min(
                @min(@as(u64, @min(output_room, ring_room)), @min(total_room_u64, meta_rem_u64)),
                op_room_u64,
            );
            if (cap_u64 == 0) return .none;
            const burst_cap: usize = @intCast(cap_u64);
            if (borrow_output) {
                std.debug.assert(output.ptr + output_written.* == self.history.ptr + ring_pos);
            }

            const window_max_hist: usize = (@as(usize, 1) << self.window_bits) - 16;
            const eff_dict = self.effectiveDictionary();
            const has_serialized_static = eff_dict.serialized != null;
            const single_raw_dict: ?[]const u8 = if (!has_serialized_static and eff_dict.raw_prefixes.len == 1) eff_dict.raw_prefixes[0] else null;

            const maybe_outcome = Codec.stepFastBurst(
                &self.header,
                input,
                input_read,
                &self.staged_bits,
                &self.staged_bit_count,
                &self.stream_bits,
                self.history,
                ring_pos,
                burst_cap,
                self.total_output,
                self.decoded_len,
                window_max_hist,
                &self.last_distances,
                &self.previous,
                self.shared_dictionary_size,
                single_raw_dict,
                has_serialized_static,
                entry_pending_literals,
                if (entry_pending_literals != 0) self.pending_copy else 0,
                if (entry_pending_literals != 0) self.implicit_last_distance else false,
            ) catch |err| return self.fail(self.phase, err);

            const outcome = maybe_outcome orelse return .none;
            if (outcome.emitted != 0) {
                if (!borrow_output) {
                    match_copy.copyBytesFast(output[output_written.*..][0..outcome.emitted], self.history[ring_pos..][0..outcome.emitted]);
                }
                output_written.* += outcome.emitted;
                self.total_output += outcome.emitted;
            }
            switch (outcome.status) {
                .command_boundary => {
                    if (entry_pending_literals != 0) {
                        if (outcome.emitted == 0) return .none;
                        self.pending_literals = 0;
                        self.pending_copy = 0;
                    }
                    if (self.total_output == self.decoded_len) {
                        self.phase = if (self.final_meta_block) .padding else .trailer;
                        return .meta_block_done;
                    }
                    self.phase = .command;
                    if (output_written.* == output.len) return .need_output_return;
                    if (outcome.emitted == 0) return .none;
                    return .done_continue;
                },
                .paused_literals => {
                    if (outcome.emitted == 0 and entry_pending_literals != 0 and outcome.pending_literals == entry_pending_literals) {
                        return .none;
                    }
                    self.pending_literals = outcome.pending_literals;
                    self.pending_copy = outcome.pending_copy;
                    self.implicit_last_distance = outcome.implicit_last_distance;
                    self.phase = if (outcome.pending_literals != 0) .literals else .distance;
                    if (output_written.* == output.len) return .need_output_return;
                    return .done_continue;
                },
                .paused_copy => {
                    self.pending_literals = 0;
                    self.pending_copy = outcome.pending_copy;
                    self.copy_distance = outcome.copy_distance;
                    self.update_distance_ring = false;
                    self.implicit_last_distance = false;
                    self.phase = .copy;
                    if (output_written.* == output.len) return .need_output_return;
                    return .done_continue;
                },
                .handoff_dict => {
                    self.pending_literals = 0;
                    self.pending_copy = outcome.pending_copy;
                    self.copy_distance = outcome.copy_distance;
                    self.update_distance_ring = outcome.update_ring;
                    self.implicit_last_distance = false;
                    try self.beginCopy();
                    return .done_continue;
                },
                .history_capacity_exceeded => {
                    self.history_capacity_exceeded = true;
                    return self.fail(.copy, error.InvalidMatch);
                },
            }
        }

        fn emit(self: *Self, comptime borrow_output: bool, output: []u8, output_written: *usize, value: u8) Error!void {
            const next_output = try self.outputEnd(1);
            output[output_written.*] = value;
            output_written.* += 1;
            if (!borrow_output)
                self.history[stream_count.ringIndex(self.total_output, self.history.len)] = value;
            self.previous[0] = self.previous[1];
            self.previous[1] = value;
            self.total_output = next_output;
        }
        fn copySpan(self: *Self, comptime borrow_output: bool, output: []u8) void {
            std.debug.assert(output.len != 0 and self.copy_distance <= self.history.len);
            // A ring-backed target can overwrite slots in the source period.
            // A forward recurrence works even at distance == history.len.
            if (borrow_output) return self.copySpanScalar(true, output);
            // Brotli copy lengths are mostly small; the vectorized seed/double
            // path wins from four bytes up, while one-to-three bytes stay on
            // the single-pass scalar loop (libbrotli's memmove16 shortcut needs
            // ring-buffer slack that a caller-owned output slice does not have).
            if (output.len < 4) return self.copySpanScalar(borrow_output, output);
            const seed_len = @min(output.len, self.copy_distance);
            const source = stream_count.ringIndex(self.total_output - self.copy_distance, self.history.len);
            const first_source_len = @min(seed_len, self.history.len - source);
            @memcpy(output[0..first_source_len], self.history[source..][0..first_source_len]);
            if (first_source_len != seed_len)
                @memcpy(output[first_source_len..seed_len], self.history[0 .. seed_len - first_source_len]);

            // Once one complete distance period is materialized, the output
            // buffer itself is the cheapest source for the RFC forward-copy
            // recurrence. Doubling preserves arbitrary overlap patterns.
            var produced = seed_len;
            while (produced < output.len) {
                const n = @min(produced, output.len - produced);
                std.mem.copyForwards(u8, output[produced..][0..n], output[0..n]);
                produced += n;
            }

            // Only the newest history-sized suffix survives after a long copy.
            // Commit that suffix once instead of repeatedly round-tripping each
            // full ring through history while the output already contains the
            // complete forward-copy recurrence.
            self.commitSpanToHistory(output);
            self.updatePreviousFromSpan(output);
        }
        /// Write the newest history-sized suffix of `span` into the ring. The
        /// caller already has the full span in its output buffer, so anything
        /// older than the ring capacity is dropped.
        fn commitSpanToHistory(self: *Self, span: []const u8) void {
            if (span.len == 0) return;
            const retained_len = @min(span.len, self.history.len);
            const retained = span[span.len - retained_len ..];
            const destination = stream_count.ringIndex(self.total_output + stream_count.fromLocal(span.len - retained_len), self.history.len);
            const first_destination_len = @min(retained.len, self.history.len - destination);
            @memcpy(self.history[destination..][0..first_destination_len], retained[0..first_destination_len]);
            if (first_destination_len != retained.len)
                @memcpy(self.history[0 .. retained.len - first_destination_len], retained[first_destination_len..]);
        }
        fn copySpanScalar(self: *Self, comptime borrow_output: bool, output: []u8) void {
            var source = stream_count.ringIndex(self.total_output - self.copy_distance, self.history.len);
            var destination: usize = if (borrow_output) 0 else stream_count.ringIndex(self.total_output, self.history.len);
            for (output) |*out| {
                const value = self.history[source];
                out.* = value;
                if (!borrow_output) {
                    self.history[destination] = value;
                    destination += 1;
                    if (destination == self.history.len) destination = 0;
                }
                source += 1;
                if (source == self.history.len) source = 0;
            }
            self.updatePreviousFromSpan(output);
        }
        fn updatePreviousFromSpan(self: *Self, output: []const u8) void {
            if (output.len == 1) {
                self.previous = .{ self.previous[1], output[0] };
            } else {
                self.previous = .{ output[output.len - 2], output[output.len - 1] };
            }
        }
        fn commitDictionarySpan(self: *Self, comptime borrow_output: bool, output: []const u8) Error!void {
            std.debug.assert(output.len != 0);
            const next_output = try self.outputEnd(output.len);
            if (!borrow_output) self.commitSpanToHistory(output);
            self.updatePreviousFromSpan(output);
            self.total_output = next_output;
        }
        /// Common case: no shared dictionary and the distance fits the RFC
        /// window, so the reference is a plain history copy. Keeping this inline
        /// avoids the out-of-line classifier call for almost every command.
        inline fn tryBeginHistoryCopy(self: *Self) Error!bool {
            if (self.shared_dictionary_size != 0) return false;
            const distance = self.copy_distance;
            if (distance == 0 or distance > self.maxBackwardDistance()) return false;
            const remaining = self.decoded_len - self.total_output;
            if (self.pending_copy > remaining) return self.fail(.copy, error.CorruptFrame);
            if (distance > self.history.len) {
                self.history_capacity_exceeded = true;
                return self.fail(.copy, error.InvalidMatch);
            }
            if (self.update_distance_ring) pushLastDistance(&self.last_distances, distance);
            self.update_distance_ring = false;
            self.phase = .copy;
            return true;
        }
        fn effectiveDictionary(self: *const Self) shared_dictionary.Dictionary {
            return self.attachments.view(self.options.decode.shared_dictionary);
        }

        fn copyCompound(self: *Self, output: []u8) usize {
            if (self.attachments.len == 0) return self.compound_cursor.copyInto(output);
            self.compound_cursor.raw_prefixes = self.effectiveDictionary().raw_prefixes;
            defer self.compound_cursor.raw_prefixes = &.{};
            return self.compound_cursor.copyInto(output);
        }

        fn beginCopy(self: *Self) Error!void {
            const remaining = self.decoded_len - self.total_output;
            const max_backward_distance = self.maxBackwardDistance();
            const target = shared_dictionary.classifyDistance(
                self.copy_distance,
                max_backward_distance,
                self.shared_dictionary_size,
            ) catch return self.fail(.copy, error.InvalidMatch);
            switch (target) {
                .history => |distance| {
                    if (self.pending_copy > remaining) return self.fail(.copy, error.CorruptFrame);
                    // A caller may intentionally provide a history ring smaller
                    // than the protocol window. Such a reference is still a
                    // history match, not a compound-dictionary distance.
                    if (distance > self.history.len) {
                        self.history_capacity_exceeded = true;
                        return self.fail(.copy, error.InvalidMatch);
                    }
                    if (self.update_distance_ring) pushLastDistance(&self.last_distances, distance);
                    self.update_distance_ring = false;
                    self.phase = .copy;
                },
                .compound => |address| {
                    const cursor = self.effectiveDictionary().cursor(address, self.pending_copy) catch |err| switch (err) {
                        error.CompoundDictionaryOutOfBounds, error.IntegerOverflow => return self.fail(.copy, error.InvalidMatch),
                        error.TooManyRawPrefixes, error.RawDictionaryTooLarge => return self.fail(.copy, error.CorruptFrame),
                    };
                    if (self.pending_copy > remaining) return self.fail(.copy, error.CorruptFrame);
                    if (self.update_distance_ring) pushLastDistance(&self.last_distances, self.copy_distance);
                    self.update_distance_ring = false;
                    self.compound_cursor = cursor;
                    // Only cursor progress crosses a call when prefix descriptors
                    // are inline. A moved decoder must reborrow its own array.
                    if (self.attachments.len != 0) self.compound_cursor.raw_prefixes = &.{};
                    self.dictionary_source = .compound;
                    self.phase = .dictionary;
                },
                .static_dictionary => |address| {
                    // Static words, including contextual serialized choices,
                    // never update the RFC recent-distance ring.
                    const context = try Codec.dictionaryContext(
                        &self.header,
                        self.previous[1],
                        self.previous[0],
                    );
                    const word = self.effectiveDictionary().staticWord(
                        context,
                        address,
                        self.pending_copy,
                        &self.dictionary_scratch,
                    ) catch |err| switch (err) {
                        error.IntegerOverflow => return self.fail(.dictionary, error.IntegerOverflow),
                        else => return self.fail(.dictionary, error.InvalidMatch),
                    };
                    if (word.len > remaining or word.len > self.dictionary_scratch.len) return self.fail(.dictionary, error.CorruptFrame);
                    empty_reference.validate(self.copy_distance, word.len) catch |err|
                        return self.fail(.dictionary, err);
                    if (word.ptr != self.dictionary_scratch[0..].ptr) @memcpy(self.dictionary_scratch[0..word.len], word);
                    self.update_distance_ring = false;
                    self.dictionary_offset = 0;
                    self.dictionary_len = word.len;
                    self.dictionary_source = .static;
                    self.phase = .dictionary;
                },
            }
        }
        fn maxBackwardDistance(self: *const Self) usize {
            return Codec.maxBackwardDistance(self.window_bits, self.total_output);
        }
        fn beginCompressedHeader(self: *Self) Error!void {
            const block_end = stream_count.addLocal(self.total_output, self.stored_remaining) catch
                return self.fail(.trailer, error.IntegerOverflow);
            if (self.final_meta_block) {
                if (self.options.expected_output_len) |expected|
                    if (block_end != expected) return self.fail(.trailer, error.SizeMismatch);
            }
            self.decoded_len = block_end;
            self.stored_remaining = 0;
            self.next_header_state = .is_last;

            // Normalize the already-prefetched low bits so the regular bounded
            // header parser can start at bit zero. Later caller bytes are packed
            // behind this prefix without retaining the original input slices.
            self.header_bit_count = self.staged_bit_count;
            self.header_len = (@as(usize, self.staged_bit_count) + 7) / 8;
            self.header_parse_len = 0;
            if (comptime @hasDecl(Codec, "HeaderParseProgress")) self.header_progress = .{};
            var bits = self.staged_bits;
            for (self.headerStorage()[0..self.header_len]) |*byte| {
                byte.* = @truncate(bits);
                bits >>= 8;
            }
            self.staged_bits = 0;
            self.staged_bit_count = 0;
            self.phase = .compressed_header;
        }
        fn appendHeaderByte(self: *Self, value: u8) Error!void {
            const storage = self.headerStorage();
            const byte_index = self.header_bit_count / 8;
            const bit_index: u3 = @intCast(self.header_bit_count % 8);
            if (byte_index >= storage.len or (bit_index != 0 and byte_index + 1 >= storage.len)) {
                // Storage exhaustion preserves the parser state for explicit
                // grow/retry. Other unsupported-feature errors remain fatal.
                self.header_storage_exhausted = true;
                return self.fail(.compressed_header, error.UnsupportedBrotliFeature);
            }
            if (bit_index == 0) {
                storage[byte_index] = value;
            } else {
                storage[byte_index] |= value << bit_index;
                storage[byte_index + 1] = value >> @intCast(8 - @as(usize, bit_index));
            }
            self.header_bit_count += 8;
            self.header_len = (self.header_bit_count + 7) / 8;
        }
        // Compatibility path is isolated so codecs without the Into hook do
        // not add a large returned-header temporary to the normal step frame.
        noinline fn parseReturnedHeader(self: *Self) Error!usize {
            const parsed = try Codec.parseMetaBlockHeader(self.headerStorage()[0..self.header_len], self.header_bit_count, self.decoded_len, self.final_meta_block, self.large_window);
            if (parsed.bits_read > self.header_bit_count) return self.fail(.compressed_header, error.CorruptFrame);
            if (self.header_bit_count - parsed.bits_read > 127) return self.fail(.compressed_header, error.CorruptFrame);
            self.header = parsed.header;
            return parsed.bits_read;
        }
        fn installCompressedHeaderBits(self: *Self, bits_read: usize) Error!void {
            if (bits_read > self.header_bit_count) return self.fail(.compressed_header, error.CorruptFrame);
            const remaining = self.header_bit_count - bits_read;
            if (remaining > 127) return self.fail(.compressed_header, error.CorruptFrame);
            var staged: u128 = 0;
            const storage = self.headerStorage();
            for (0..remaining) |bit| {
                const source = bits_read + bit;
                const value = (storage[source / 8] >> @intCast(source % 8)) & 1;
                staged |= @as(u128, value) << @intCast(bit);
            }
            self.staged_bits = staged;
            self.staged_bit_count = @intCast(remaining);
            self.stream_bits +%= bits_read;
            if (comptime @hasDecl(Codec, "resetLookupStates")) Codec.resetLookupStates(&self.header);
            self.header_len = 0;
            self.header_bit_count = 0;
            self.phase = .command;
        }
        fn headerStorage(self: *Self) []u8 {
            if (self.options.compressed_header_scratch.len > self.header_bytes.len)
                return self.options.compressed_header_scratch;
            return &self.header_bytes;
        }
        fn headerStorageConst(self: *const Self) []const u8 {
            if (self.options.compressed_header_scratch.len > self.header_bytes.len)
                return self.options.compressed_header_scratch;
            return &self.header_bytes;
        }
        fn pushLastDistance(last_distances: *[4]usize, distance: usize) void {
            last_distances[0] = last_distances[1];
            last_distances[1] = last_distances[2];
            last_distances[2] = last_distances[3];
            last_distances[3] = distance;
        }
        fn outputLimit(self: *const Self) Counter {
            return @min(self.options.max_output_len, self.options.max_total_output_len -| self.operation_output);
        }
        fn refuseOutput(self: *Self, required: Counter) Error {
            if (self.options.retry_output_limits)
                self.output_failure = OutputLimitFailure.init(self.operation_output, required) catch |err|
                    return self.fail(self.phase, err);
            return self.fail(self.phase, error.OutputLimitExceeded);
        }
        fn outputEnd(self: *Self, len: usize) Error!Counter {
            const end = stream_count.addLocal(self.total_output, len) catch
                return self.fail(self.phase, error.IntegerOverflow);
            _ = stream_count.add(self.operation_output, end) catch
                return self.fail(self.phase, error.IntegerOverflow);
            if (end > self.outputLimit()) return self.fail(self.phase, error.OutputLimitExceeded);
            return end;
        }
        fn publishFailure(self: *Self, err: Error) void {
            if ((err != error.UnsupportedBrotliFeature or !self.header_storage_exhausted) and self.output_failure == null) {
                self.header_storage_exhausted = false;
                self.fatal_error = err;
            }
            if (self.last_error_name.len == 0) {
                self.last_error_name = @errorName(err);
                self.last_error_phase = self.phase;
            }
            self.error_input_offset = self.operation_input + self.total_input;
            self.error_output_offset = self.operation_output + self.total_output;
        }
        fn fail(self: *Self, phase: Phase, err: Error) Error {
            self.last_error_name = @errorName(err);
            self.last_error_phase = phase;
            return err;
        }
        fn validateFinalOutputSize(self: *Self) Error!void {
            if (self.options.expected_output_len) |expected|
                if (self.total_output != expected) return self.fail(.trailer, error.SizeMismatch);
        }
        fn dropAlignedBytes(self: *Self, length: usize) void {
            std.debug.assert(self.stream_bits % 8 == 0 and self.staged_bit_count % 8 == 0);
            std.debug.assert(length <= self.staged_bit_count / 8);
            self.staged_bits = if (length == @sizeOf(u128)) 0 else self.staged_bits >> @intCast(length * 8);
            self.staged_bit_count -= @intCast(length * 8);
        }
        fn acceptMetadataBytes(self: *Self, bytes: []const u8) Error!?Counter {
            const n = bytes.len;
            const next_total = stream_count.addLocal(self.metadata_total, n) catch
                return self.fail(.metadata, error.IntegerOverflow);
            const next_count = if (n == self.metadata_remaining) try self.nextMetadataBlockCount() else null;
            if (self.options.metadata_observer) |observer|
                observer.emitChunk(self.metadata_block_count, self.current_metadata_len, bytes);
            const capture = @min(n, self.metadata_output.len -| self.metadata_written);
            if (capture != 0) @memcpy(self.metadata_output[self.metadata_written..][0..capture], bytes[0..capture]);
            self.metadata_written += capture;
            self.metadata_total = next_total;
            self.current_metadata_len += n;
            self.metadata_remaining -= n;
            return next_count;
        }
        fn nextMetadataBlockCount(self: *Self) Error!Counter {
            return stream_count.add(self.metadata_block_count, 1) catch
                return self.fail(self.phase, error.IntegerOverflow);
        }
        fn finishMetadataBlock(self: *Self, next_count: Counter) Error!void {
            if (self.metadata_block_count < self.metadata_block_lengths.len)
                self.metadata_block_lengths[@intCast(self.metadata_block_count)] = self.current_metadata_len;
            self.metadata_block_count = next_count;
            self.current_metadata_len = 0;
            self.metadata = false;
            if (self.final_meta_block) try self.validateFinalOutputSize();
            self.phase = if (self.final_meta_block) .padding else .trailer;
        }
        fn result(input_read: usize, output_written: usize, status: core.StepResult.Status) core.StepResult {
            return .{ .progress = .{ .input_read = input_read, .output_written = output_written }, .status = status };
        }

        fn boundaryResult(self: *Self, kind: boundary.Kind, input_read: usize, output_written: usize) core.StepResult {
            self.last_meta_block = kind;
            return .{
                .progress = .{ .input_read = input_read, .output_written = output_written },
                .status = .need_input,
                .block_boundary = true,
            };
        }
    };
}

test {
    _ = @import("copy_counter_tests.zig");
}

test "Brotli returned header fallback validation precedes state publication" {
    _ = @import("header_fallback_tests.zig");
}
