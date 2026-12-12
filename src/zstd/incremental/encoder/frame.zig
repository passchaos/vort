const std = @import("std");
const core = @import("../../../core.zig");
const Count = core.StreamCount;
const count = core.stream_count;
const XxHash64 = @import("../../../checksum/xxh64_stream.zig").XxHash64;
const history_mod = @import("history.zig");
const sequence_producer = @import("sequence_producer.zig");
const allocator_adapter = @import("allocator_adapter.zig");
const total_budget = @import("../../encode/total_budget.zig");
const controls = @import("../../encode/controls.zig");
const prefix = @import("../../prefix/binding.zig");
const prefix_errors = @import("prefix_errors.zig");
const step_borrows = @import("step_borrows.zig");
const skippable_wire = @import("../../frame/skippable.zig");
const skippable_stream = @import("../skippable_stream.zig");
const DirectOutput = @import("direct_output.zig").Destination;

/// Build an incremental Zstd frame encoder. One bounded block is retained;
/// completed raw, RLE, or entropy-coded blocks drain through arbitrary caller
/// output. The final block bit is delayed until `finish`, as required by Zstd.
pub fn Encoder(comptime Codec: type, comptime BlockEmitter: type) type {
    return struct {
        allocator: std.mem.Allocator,
        allocation: allocator_adapter.Binding,
        options: Codec.Options,
        block: std.ArrayList(u8) = .empty,
        stable_input: ?StableInput = null,
        pending: std.ArrayList(u8) = .empty,
        pending_offset: usize = 0,
        hasher: XxHash64 = XxHash64.init(0),
        header_written: bool = false,
        flush_requested: bool = false,
        finishing: bool = false,
        final_written: bool = false,
        done: bool = false,
        total_input: Count = 0,
        total_output: Count = 0,
        expected_input_len: ?Count = null,
        dictionary_id: ?u32 = null,
        dictionary: ?Codec.Dictionary = null,
        prefix_state: prefix.State = .{},
        prefix_failure: ?Codec.Error = null,
        codec_state: Codec.State = .{},
        producer: if (supports_sequence_producer) sequence_producer.Binding else void = if (supports_sequence_producer) .{} else {},
        history: history_mod.Rolling = .{},
        stream_input: Count = 0,
        stream_output: Count = 0,
        frame_count: Count = 0,
        skippable_only: bool = false,
        streamed_skippable: ?skippable_stream.State = null,

        const Self = @This();
        const StableInput = struct { storage: []const u8, block_start: usize = 0 };
        const allow_zero_dictionary_id = if (@hasDecl(Codec, "allow_zero_dictionary_id")) Codec.allow_zero_dictionary_id else false;
        const supports_sequence_producer = @hasDecl(Codec, "sequenceProducerInput");
        pub const Error = Codec.Error;
        pub const StepOutcome = core.StepOutcome(Error);
        pub const PrefixSnapshot = prefix.Snapshot;
        pub const Directive = prefix.Directive;
        pub const Snapshot = struct {
            input_read: Count,
            output_written: Count,
            frame_input: Count,
            frame_output: Count,
            buffered_input: usize,
            pending_output: usize,
            frame_count: Count,
            frame_index: Count,
            skippable_streaming: bool = false,
            skippable_remaining: u32 = 0,
            finishing: bool,
            done: bool,
        };
        pub fn init(allocator: std.mem.Allocator, options: Codec.Options) Error!Self {
            try Codec.validate(options, null, null);
            return initialState(allocator, options, null, null, null);
        }
        pub fn initExactSize(allocator: std.mem.Allocator, options: Codec.Options, expected_input_len: Count) Error!Self {
            try Codec.validate(options, expected_input_len, null);
            return initialState(allocator, options, expected_input_len, null, null);
        }
        /// Retained for callers that only need Dictionary_ID metadata in a
        /// raw/RLE stream. Use `initWithPresetDictionary` when blocks should
        /// actually reference preset history.
        pub fn initWithDictionary(allocator: std.mem.Allocator, options: Codec.Options, dictionary_id: u32) Error!Self {
            if (dictionary_id == 0) return error.NeedDictionary;
            if (options.selection != .raw_or_rle) return error.InvalidBlockPlan;
            try Codec.validate(options, null, dictionary_id);
            return initialState(allocator, options, null, dictionary_id, null);
        }
        pub fn initExactSizeWithDictionary(allocator: std.mem.Allocator, options: Codec.Options, expected_input_len: Count, dictionary_id: u32) Error!Self {
            if (dictionary_id == 0) return error.NeedDictionary;
            if (options.selection != .raw_or_rle) return error.InvalidBlockPlan;
            try Codec.validate(options, expected_input_len, dictionary_id);
            return initialState(allocator, options, expected_input_len, dictionary_id, null);
        }
        /// Borrow preset history. Persistent bindings survive session reset;
        /// dictionary_usage=.prefix borrows through only the first active frame.
        pub fn initWithPresetDictionary(allocator: std.mem.Allocator, options: Codec.Options, dictionary: Codec.Dictionary) Error!Self {
            if (prefixUsage(options)) return initPrefixDictionary(allocator, options, null, dictionary);
            if (dictionary.id == 0 and !allow_zero_dictionary_id) return error.NeedDictionary;
            try Codec.validate(options, null, dictionary.id);
            return initialState(allocator, options, null, dictionary.id, dictionary);
        }
        pub fn initExactSizeWithPresetDictionary(allocator: std.mem.Allocator, options: Codec.Options, expected_input_len: Count, dictionary: Codec.Dictionary) Error!Self {
            if (prefixUsage(options)) return initPrefixDictionary(allocator, options, expected_input_len, dictionary);
            if (dictionary.id == 0 and !allow_zero_dictionary_id) return error.NeedDictionary;
            try Codec.validate(options, expected_input_len, dictionary.id);
            return initialState(allocator, options, expected_input_len, dictionary.id, dictionary);
        }
        /// Prefix bytes are borrowed through one frame, including output drain.
        pub fn initWithPrefix(allocator: std.mem.Allocator, options: Codec.Options, bytes: []const u8) Error!Self {
            return initPrefixDictionary(allocator, options, null, Codec.rawPrefix(bytes));
        }
        pub fn initExactSizeWithPrefix(allocator: std.mem.Allocator, options: Codec.Options, expected_input_len: Count, bytes: []const u8) Error!Self {
            return initPrefixDictionary(allocator, options, expected_input_len, Codec.rawPrefix(bytes));
        }
        fn prefixUsage(options: Codec.Options) bool {
            return if (@hasField(Codec.Options, "dictionary_usage")) options.dictionary_usage == .prefix else false;
        }
        fn withPrefix(options: Codec.Options, id: u32) Codec.Options {
            var selected = options;
            if (@hasField(Codec.Options, "dictionary_usage")) selected.dictionary_usage = .prefix;
            if (@hasField(Codec.Options, "dictionary_id")) selected.dictionary_id = id;
            return selected;
        }
        fn initPrefixDictionary(allocator: std.mem.Allocator, options: Codec.Options, expected: ?Count, dictionary: Codec.Dictionary) Error!Self {
            const selected = if (prefix.hasBytes(dictionary)) @as(?Codec.Dictionary, dictionary) else null;
            const id: ?u32 = if (selected) |dict| dict.id else null;
            const configured = withPrefix(options, id orelse 0);
            try Codec.validate(configured, expected, id);
            var self = try initialState(allocator, configured, expected, id, selected);
            self.prefix_state.install(dictionary);
            return self;
        }
        fn setterEligible(self: *const Self) bool {
            return self.prefix_failure == null and !self.prefix_state.busy and
                (self.done or (!self.header_written and !self.finishing and !self.flush_requested and self.block.items.len == 0)) and
                self.pending_offset == self.pending.items.len;
        }
        pub fn prefixSnapshot(self: *const Self) prefix.Snapshot {
            var observed = self.prefix_state.snapshot();
            observed.setter_eligible = self.setterEligible();
            return observed;
        }
        pub fn setPrefix(self: *Self, bytes: []const u8) Error!void {
            try self.setPrefixWithDictionary(Codec.rawPrefix(bytes));
        }
        pub fn setPrefixWithDictionary(self: *Self, dictionary: Codec.Dictionary) Error!void {
            if (!self.setterEligible()) return error.InvalidStreamState;
            const selected = if (prefix.hasBytes(dictionary)) @as(?Codec.Dictionary, dictionary) else null;
            try self.validateSetterBorrows(selected);
            self.clearBinding();
            self.dictionary = selected;
            self.dictionary_id = if (self.dictionary) |dict| dict.id else null;
            self.options = withPrefix(self.options, self.dictionary_id orelse 0);
            self.prefix_state.install(dictionary);
        }
        pub fn setDictionary(self: *Self, dictionary: Codec.Dictionary) Error!void {
            if (!self.setterEligible()) return error.InvalidStreamState;
            const selected = if (prefix.hasBytes(dictionary)) @as(?Codec.Dictionary, dictionary) else null;
            try self.validateSetterBorrows(selected);
            if (prefix.hasBytes(dictionary)) {
                if (dictionary.id == 0 and !allow_zero_dictionary_id) return error.NeedDictionary;
                if (@hasDecl(Codec, "validatePrefixMetadata")) try Codec.validatePrefixMetadata(dictionary);
            }
            self.clearBinding();
            self.dictionary = selected;
            self.dictionary_id = if (self.dictionary) |dict| dict.id else null;
            if (@hasField(Codec.Options, "dictionary_id")) self.options.dictionary_id = self.dictionary_id orelse 0;
            if (@hasField(Codec.Options, "dictionary_usage")) self.options.dictionary_usage = .persistent;
        }
        pub fn clearDictionary(self: *Self) Error!void {
            if (!self.setterEligible()) return error.InvalidStreamState;
            try self.validateSetterBorrows(null);
            self.clearBinding();
        }
        /// Install a borrowed callback at a fresh or drained frame boundary.
        /// Session resets and nextFrame retain the binding.
        pub fn setSequenceProducer(self: *Self, producer: ?sequence_producer.Producer) Error!void {
            if (comptime !supports_sequence_producer) return error.InvalidBlockPlan;
            if (!self.setterEligible()) return error.InvalidStreamState;
            if (producer != null and self.options.selection == .raw_or_rle) return error.InvalidBlockPlan;
            self.producer.registration = producer;
        }

        fn validateProducerSelection(self: *const Self, options: Codec.Options) Error!void {
            if (comptime supports_sequence_producer)
                if (self.producer.registration != null and options.selection == .raw_or_rle) return error.InvalidBlockPlan;
        }
        fn clearCodingState(self: *Self) void {
            if (@hasDecl(Codec, "resetState")) Codec.resetState(&self.codec_state) else self.codec_state = .{};
        }
        fn clearBinding(self: *Self) void {
            self.prefix_state.clear(&self.dictionary);
            self.dictionary_id = null;
            if (@hasField(Codec.Options, "dictionary_id")) self.options.dictionary_id = 0;
            self.clearCodingState();
        }
        fn completePrefix(self: *Self) void {
            const consumed = self.prefix_state.phase == .active;
            self.prefix_state.complete(&self.dictionary);
            if (consumed) {
                self.dictionary_id = null;
                if (@hasField(Codec.Options, "dictionary_id")) self.options.dictionary_id = 0;
                self.clearCodingState();
            }
        }
        fn failedPrefix(self: *Self, err: Error) Error {
            if (!prefix_errors.retryable(err) and self.prefix_state.phase == .active) {
                self.completePrefix();
                self.prefix_failure = err;
            }
            return err;
        }
        pub fn initWithDictionarySet(allocator: std.mem.Allocator, options: Codec.Options, dictionary_set: anytype, dictionary_id: u32) Error!Self {
            const dictionary = dictionary_set.find(dictionary_id) orelse return error.NeedDictionary;
            return initWithPresetDictionary(allocator, options, dictionary);
        }
        pub fn initExactSizeWithDictionarySet(allocator: std.mem.Allocator, options: Codec.Options, expected_input_len: Count, dictionary_set: anytype, dictionary_id: u32) Error!Self {
            const dictionary = dictionary_set.find(dictionary_id) orelse return error.NeedDictionary;
            return initExactSizeWithPresetDictionary(allocator, options, expected_input_len, dictionary);
        }
        pub fn deinit(self: *Self) void {
            const a = self.allocation.current();
            if (@hasDecl(Codec, "deinitState")) Codec.deinitState(&self.codec_state, a);
            if (comptime supports_sequence_producer) self.producer.deinit(a);
            self.history.deinit(a);
            self.block.deinit(a);
            self.pending.deinit(a);
            self.allocation.deinit();
            self.* = undefined;
        }
        fn initialState(allocator: std.mem.Allocator, options: Codec.Options, expected_input_len: ?Count, dictionary_id: ?u32, dictionary: ?Codec.Dictionary) Error!Self {
            var state: Self = .{ .allocator = allocator, .allocation = try allocator_adapter.Binding.init(allocator), .options = options, .expected_input_len = expected_input_len, .dictionary_id = dictionary_id, .dictionary = dictionary };
            errdefer state.allocation.deinit();
            try state.bindAllocator(options);
            return state;
        }
        fn retainedIoBytes(self: *const Self) Error!usize {
            var bytes = std.math.add(usize, self.block.capacity, self.pending.capacity) catch return error.IntegerOverflow;
            bytes = std.math.add(usize, bytes, self.history.bytes.capacity) catch return error.IntegerOverflow;
            const entries = std.math.add(usize, self.history.index.recent_entries.capacity, self.history.index.long_entries.capacity) catch return error.IntegerOverflow;
            const indexed = std.math.mul(usize, entries, @sizeOf(Count)) catch return error.IntegerOverflow;
            if (comptime supports_sequence_producer)
                bytes = std.math.add(usize, bytes, try self.producer.retainedBytes()) catch return error.IntegerOverflow;
            return std.math.add(usize, bytes, indexed) catch error.IntegerOverflow;
        }
        fn bindAllocator(self: *Self, options: Codec.Options) Error!void {
            self.allocator = try self.allocation.activate(Codec, options, &self.codec_state, try self.retainedIoBytes());
        }
        pub fn memorySnapshot(self: *const Self) total_budget.Snapshot {
            return self.allocation.snapshot();
        }
        pub fn reset(self: *Self) void {
            self.resetSession();
        }
        /// Keep pending prefixes; aborting an active frame drops its prefix.
        /// Caller-selected codec policy and safety limits stay configured.
        pub fn resetSession(self: *Self) void {
            const expected_input_len = self.expected_input_len;
            self.completePrefix();
            self.prefix_failure = null;
            self.stream_input = 0;
            self.stream_output = 0;
            self.frame_count = 0;
            self.resetFrame(self.options, expected_input_len, self.dictionary_id, self.dictionary);
        }
        /// Clear bindings at a fresh or drained boundary, retaining Zig policy.
        pub fn resetParameters(self: *Self) Error!void {
            if (!self.setterEligible()) return error.InvalidStreamState;
            self.clearBinding();
            if (comptime supports_sequence_producer) self.producer.registration = null;
        }
        pub fn resetAll(self: *Self) void {
            self.resetSession();
            self.clearBinding();
            if (comptime supports_sequence_producer) self.producer.registration = null;
        }
        fn resetFrame(self: *Self, options: Codec.Options, expected_input_len: ?Count, dictionary_id: ?u32, dictionary: ?Codec.Dictionary) void {
            self.options = options;
            self.block.clearRetainingCapacity();
            self.pending.clearRetainingCapacity();
            self.pending_offset = 0;
            self.hasher = XxHash64.init(0);
            self.header_written = false;
            self.flush_requested = false;
            self.finishing = false;
            self.final_written = false;
            self.done = false;
            self.total_input = 0;
            self.total_output = 0;
            self.expected_input_len = expected_input_len;
            if (@hasDecl(Codec, "resetState")) Codec.resetState(&self.codec_state) else self.codec_state = .{};
            self.releaseStableInput();
            self.history.clearRetainingCapacity();
            if (comptime supports_sequence_producer) self.producer.resetBlock();
            self.dictionary_id = dictionary_id;
            self.dictionary = dictionary;
            self.skippable_only = false;
            self.streamed_skippable = null;
            self.prefix_failure = null;
        }
        pub fn nextFrame(self: *Self, options: Codec.Options) Error!void {
            if (!self.done or self.pending_offset != self.pending.items.len) return error.InvalidBlockPlan;
            try self.advanceFrame(options, null);
        }
        pub fn nextFrameExactSize(self: *Self, options: Codec.Options, expected_input_len: Count) Error!void {
            if (!self.done or self.pending_offset != self.pending.items.len) return error.InvalidBlockPlan;
            try self.advanceFrame(options, expected_input_len);
        }
        fn advanceFrame(self: *Self, options: Codec.Options, expected: ?Count) Error!void {
            try self.validateProducerSelection(options);
            const retained = self.prefix_state.phase == .pending;
            const id = if (retained) self.dictionary_id else null;
            const dictionary = if (retained) self.dictionary else null;
            const configured = if (retained) withPrefix(options, id orelse 0) else options;
            try self.validateNextFrameBorrows(configured, dictionary, &.{});
            try Codec.validate(configured, expected, id);
            try self.bindAllocator(configured);
            self.resetFrame(configured, expected, id, dictionary);
            if (!retained) self.prefix_state = .{};
        }
        pub fn nextFrameWithPresetDictionary(self: *Self, options: Codec.Options, dictionary: Codec.Dictionary) Error!void {
            try self.nextFramePreset(options, null, dictionary);
        }
        pub fn nextFrameExactSizeWithPresetDictionary(self: *Self, options: Codec.Options, expected_input_len: Count, dictionary: Codec.Dictionary) Error!void {
            try self.nextFramePreset(options, expected_input_len, dictionary);
        }
        fn nextFramePreset(self: *Self, options: Codec.Options, expected_input_len: ?Count, dictionary: Codec.Dictionary) Error!void {
            if (!self.done or self.pending_offset != self.pending.items.len) return error.InvalidBlockPlan;
            try self.validateProducerSelection(options);
            if (prefixUsage(options)) {
                const selected = if (prefix.hasBytes(dictionary)) @as(?Codec.Dictionary, dictionary) else null;
                const id: ?u32 = if (selected) |dict| dict.id else null;
                const configured = withPrefix(options, id orelse 0);
                try self.validateNextFrameBorrows(configured, selected, &.{});
                try Codec.validate(configured, expected_input_len, id);
                try self.bindAllocator(configured);
                self.resetFrame(configured, expected_input_len, id, selected);
                self.prefix_state.install(dictionary);
                return;
            }
            if (dictionary.id == 0 and !allow_zero_dictionary_id) return error.NeedDictionary;
            try self.validateNextFrameBorrows(options, dictionary, &.{});
            try Codec.validate(options, expected_input_len, dictionary.id);
            try self.bindAllocator(options);
            self.resetFrame(options, expected_input_len, dictionary.id, dictionary);
            self.prefix_state = .{};
        }
        pub fn snapshot(self: *const Self) Snapshot {
            return .{
                .input_read = self.stream_input,
                .output_written = self.stream_output,
                .frame_input = self.total_input,
                .frame_output = self.total_output,
                .buffered_input = if (self.stable_input != null) self.bufferedLen(true) else self.block.items.len,
                .pending_output = if (self.streamed_skippable) |*active| active.pendingHeaderLen() else self.pending.items.len - self.pending_offset,
                .frame_count = self.frame_count,
                .frame_index = if (self.done and self.frame_count != 0) self.frame_count - 1 else self.frame_count,
                .skippable_streaming = self.streamed_skippable != null,
                .skippable_remaining = if (self.streamed_skippable) |active| active.remaining else 0,
                .finishing = self.finishing,
                .done = self.done,
            };
        }

        /// Borrow one fixed buffer for this data frame. Expose its initialized
        /// prefix through `stepStableInput`. Keep accepted bytes immutable and
        /// the allocation alive until frame completion or reset.
        pub fn bindStableInput(self: *Self, storage: []const u8) Error!void {
            if (!self.setterEligible() or self.done or self.total_input != 0) return error.InvalidStreamState;
            try self.validateStepBorrows(storage, &.{});
            self.stable_input = .{ .storage = storage };
            self.history.borrowed = storage;
        }

        /// Release a binding at an idle frame boundary.
        pub fn clearStableInput(self: *Self) Error!void {
            if (!self.setterEligible()) return error.InvalidStreamState;
            self.releaseStableInput();
        }

        fn releaseStableInput(self: *Self) void {
            if (self.stable_input == null) return;
            self.stable_input = null;
            self.history.borrowed = null;
            self.history.borrowed_len = 0;
            self.history.borrowed_window = 0;
            self.history.absolute_start = self.history.absolute_end;
        }

        /// Advance the frame from its fixed input allocation. Only bytes in
        /// the offered prefix are readable. Input progress is local to this call.
        pub fn stepStableInput(self: *Self, available_len: usize, output: []u8, directive: Directive) Error!core.StepResult {
            return self.stepStableInputDetailed(available_len, output, directive).unwrap();
        }

        pub fn stepStableInputDetailed(self: *Self, available_len: usize, output: []u8, directive: Directive) StepOutcome {
            return self.stepStableInputOutcome(false, available_len, output, directive);
        }

        /// Borrow stable input and write complete output units to this call's
        /// destination. Retry a capacity refusal with another destination.
        pub fn stepStableInputDirect(self: *Self, available_len: usize, output: []u8, directive: Directive) Error!core.StepResult {
            return self.stepStableInputDirectDetailed(available_len, output, directive).unwrap();
        }

        pub fn stepStableInputDirectDetailed(self: *Self, available_len: usize, output: []u8, directive: Directive) StepOutcome {
            return self.stepStableInputOutcome(true, available_len, output, directive);
        }

        fn stepStableInputOutcome(self: *Self, comptime direct: bool, available_len: usize, output: []u8, directive: Directive) StepOutcome {
            if (self.done) return self.stepDirectiveOutcome(false, direct, &.{}, output, directive);
            const binding = self.stable_input orelse return rejected(error.InvalidStreamState);
            const accepted = std.math.cast(usize, self.total_input) orelse return rejected(error.IntegerOverflow);
            if (available_len < accepted or available_len > binding.storage.len) return rejected(error.InvalidBlockPlan);
            return self.stepDirectiveOutcome(true, direct, binding.storage[accepted..available_len], output, directive);
        }

        /// Wire queued by the normal frame step. Streamed skippable frames
        /// use their own inline header and `stepSkippable`.
        pub fn pendingOutputLen(self: *const Self) usize {
            return self.pending.items.len - self.pending_offset;
        }

        /// Lend ready bytes until the next mutating call. Zero takes all ready
        /// bytes. Step again after draining to acknowledge a flush or finish.
        pub fn takeOutput(self: *Self, limit: usize) Error![]const u8 {
            if (self.prefix_failure) |err| return err;
            const available = self.pendingOutputLen();
            const n = if (limit == 0) available else @min(limit, available);
            if (n == 0) return &.{};
            if (self.finishing and !self.skippable_only) _ = try count.addLocal(self.frame_count, 1);
            return self.consumePending(n);
        }

        fn consumePending(self: *Self, n: usize) Error![]const u8 {
            const next_output = try count.addLocal(self.total_output, n);
            const next_stream_output = try count.addLocal(self.stream_output, n);
            const bytes = self.pending.items[self.pending_offset..][0..n];
            self.pending_offset += n;
            self.total_output = next_output;
            self.stream_output = next_stream_output;
            if (self.pending_offset == self.pending.items.len) {
                // Keep the borrowed bytes live even after emptying the list.
                self.pending.items.len = 0;
                self.pending_offset = 0;
            }
            return bytes;
        }
        pub fn finish(self: *Self) void {
            if (self.streamed_skippable != null) return;
            self.finishing = true;
            self.flush_requested = false;
        }
        /// End the current non-final block and make all accepted input
        /// decodable without ending the frame. Repeated calls with no new input
        /// are idempotent; the request drains through the normal tiny-output
        /// path and callers may resume input once `need_input` is returned.
        pub fn flush(self: *Self) void {
            if (!self.finishing and !self.done and self.streamed_skippable == null) self.flush_requested = true;
        }
        /// Queue a standard Zstd skippable frame at a fresh or drained boundary.
        /// Start the next data frame with `nextFrame` after this drains.
        pub fn writeSkippable(self: *Self, skippable_id: u4, payload: []const u8) Error!void {
            if (self.stable_input != null) return error.InvalidStreamState;
            if (@hasField(Codec.Options, "format")) {
                if (self.options.format == .magicless) return error.InvalidBlockPlan;
            }
            if (payload.len > std.math.maxInt(u32)) return error.IntegerOverflow;
            if ((!self.done and !prefixUsage(self.options)) or !self.setterEligible()) return error.InvalidBlockPlan;
            _ = std.math.add(usize, skippable_wire.encoded_len, payload.len) catch return error.IntegerOverflow;
            try self.validateSkippableBorrows(payload);
            _ = self.prefix_state.activate(.skippable);
            self.prefix_state.busy = true;
            errdefer self.completePrefix();
            try self.bindAllocator(self.options);
            const original_len = self.pending.items.len;
            errdefer self.pending.items.len = original_len;
            Codec.writeSkippable(self.allocator, &self.pending, skippable_id, payload) catch |err|
                return @errorCast(self.allocation.mapError(err));
            self.done = false;
            self.skippable_only = true;
        }
        /// Start a standard skippable frame at the same boundary as
        /// `writeSkippable`, with an inline header and no borrowed body.
        pub fn beginSkippable(self: *Self, skippable_id: u4, payload_len: u32) Error!void {
            if (self.stable_input != null) return error.InvalidStreamState;
            if (@hasField(Codec.Options, "format")) {
                if (self.options.format == .magicless) return error.InvalidBlockPlan;
            }
            if ((!self.done and !prefixUsage(self.options)) or !self.setterEligible()) return error.InvalidBlockPlan;
            try self.validateSkippableBorrows("");
            const wire_len = skippable_stream.wireLen(payload_len);
            _ = try count.add(self.total_output, wire_len);
            _ = try count.add(self.stream_output, wire_len);
            _ = self.prefix_state.activate(.skippable);
            self.prefix_state.busy = true;
            self.streamed_skippable = .init(skippable_id, payload_len);
            self.skippable_only = true;
            self.done = false;
        }
        /// Output the inline header and copy body bytes directly into caller
        /// output. Input progress counts only body bytes, none are retained.
        /// `.done` completes this skippable frame without advancing data count.
        pub fn stepSkippable(self: *Self, input: []const u8, output: []u8) Error!core.StepResult {
            const active = if (self.streamed_skippable) |*value| value else return error.InvalidStreamState;
            try self.validateStepBorrows(input, output);
            var progress: core.Progress = .{};
            const status = try active.step(input, output, &progress, &self.total_output, &self.stream_output, std.math.maxInt(Count));
            if (status == .done) {
                self.streamed_skippable = null;
                self.skippable_only = false;
                self.done = true;
                self.completePrefix();
            }
            return .{ .progress = progress, .status = status };
        }
        pub fn step(self: *Self, input: []const u8, output: []u8) Error!core.StepResult {
            return self.stepDetailed(input, output).unwrap();
        }
        /// Report committed input and delivered output even on an emission error.
        pub fn stepDetailed(self: *Self, input: []const u8, output: []u8) StepOutcome {
            return self.stepOutcome(false, false, input, output, null);
        }
        /// A completed frame requires explicit nextFrame before another frame.
        /// Invalid directives and stages leave the selected prefix untouched.
        pub fn stepWithDirective(self: *Self, input: []const u8, output: []u8, directive: prefix.Directive) Error!core.StepResult {
            return self.stepWithDirectiveDetailed(input, output, directive).unwrap();
        }
        pub fn stepWithDirectiveDetailed(self: *Self, input: []const u8, output: []u8, directive: prefix.Directive) StepOutcome {
            return self.stepDirectiveOutcome(false, false, input, output, directive);
        }

        /// Write a data frame's header and blocks into caller storage with no
        /// pending-wire queue. See the detailed form for recoverable progress.
        pub fn stepDirect(self: *Self, input: []const u8, output: []u8, directive: Directive) Error!core.StepResult {
            return self.stepDirectDetailed(input, output, directive).unwrap();
        }

        /// Complete output units count toward progress even if the next unit
        /// needs more space. Keep that prefix and retry with the unread input.
        /// The uncommitted tail of output may have been modified.
        pub fn stepDirectDetailed(self: *Self, input: []const u8, output: []u8, directive: Directive) StepOutcome {
            return self.stepDirectiveOutcome(false, true, input, output, directive);
        }

        fn rejected(err: Error) StepOutcome {
            return .{ .failure = .{ .err = err, .progress = .{} } };
        }

        fn stepDirectiveOutcome(self: *Self, comptime stable: bool, comptime direct: bool, input: []const u8, output: []u8, directive: Directive) StepOutcome {
            switch (directive) {
                .@"continue", .flush, .end => {},
                _ => return rejected(error.InvalidStreamState),
            }
            if ((self.done and input.len != 0) or ((self.finishing or self.flush_requested or self.skippable_only) and input.len != 0) or (self.finishing and directive == .flush))
                return rejected(error.InvalidStreamState);
            return self.stepOutcome(stable, direct, input, output, directive);
        }
        fn stepOutcome(self: *Self, comptime stable: bool, comptime direct: bool, input: []const u8, output: []u8, directive: ?prefix.Directive) StepOutcome {
            var progress: core.Progress = .{};
            const value = self.stepCommon(stable, direct, input, output, directive, &progress) catch |err|
                return .{ .failure = .{ .err = err, .progress = progress } };
            return .{ .result = value };
        }
        fn stepCommon(self: *Self, comptime stable: bool, comptime direct: bool, input: []const u8, output: []u8, directive: ?prefix.Directive, progress: *core.Progress) Error!core.StepResult {
            if (self.streamed_skippable != null or (!stable and self.stable_input != null)) return error.InvalidStreamState;
            if (direct and (self.skippable_only or self.pendingOutputLen() != 0)) return error.InvalidStreamState;
            if (!self.done or input.len != 0) {
                const reader = if (stable) self.stable_input.?.storage else input;
                try self.validateStepBorrows(reader, output);
            }
            if (self.prefix_failure) |err| return err;
            if (self.done) {
                if (input.len != 0) return error.TrailingData;
                return .{ .status = .done };
            }
            if ((self.finishing or self.flush_requested or self.skippable_only) and input.len != 0) return error.TrailingData;
            // A deterministic pledge refusal must not activate a prefix,
            // accept a partial offer, or drain already pending wire bytes.
            const offered_end = count.addLocal(self.total_input, input.len) catch |err| return self.failedPrefix(err);
            _ = count.addLocal(self.stream_input, input.len) catch |err| return self.failedPrefix(err);
            if (!self.skippable_only and !self.finishing) if (self.expected_input_len) |expected| {
                if (offered_end > expected or (directive == .end and offered_end != expected)) return error.SizeMismatch;
            };
            const activated = self.prefix_state.activate(if (self.skippable_only) .skippable else .frame);
            self.prefix_state.busy = true;
            if (activated and !self.skippable_only) if (@hasDecl(Codec, "validatePrefixMetadata")) {
                if (self.dictionary) |dictionary| Codec.validatePrefixMetadata(dictionary) catch |err| return self.failedPrefix(err);
            };
            if (self.finishing and !self.skippable_only) if (self.expected_input_len) |expected| {
                if (self.total_input != expected) return self.failedPrefix(error.SizeMismatch);
            };
            self.bindAllocator(self.options) catch |err| return self.failedPrefix(err);
            return self.stepImpl(stable, direct, input, output, directive, progress) catch |err| return self.failedPrefix(@errorCast(self.allocation.mapError(err)));
        }
        fn validateStepBorrows(self: *const Self, input: []const u8, output: []u8) Error!void {
            var admission = try step_borrows.Admission.init(input, output, self.options);
            if (self.allocation.lease) |lease| if (lease.state) |state| {
                if (state.profile) |profile| try admission.observer(std.mem.asBytes(profile));
            };
            if (self.dictionary) |dictionary| try admission.dictionary(dictionary);
            try self.validateOwnedBorrows(&admission);
        }

        /// Admit scratch as writable before a callback fills it with input.
        pub fn validateSourceScratch(self: *const Self, scratch: []u8) Error!void {
            if (self.stable_input != null) return error.InvalidStreamState;
            try self.validateStepBorrows(&.{}, scratch);
        }

        pub fn validateNextFrameSourceScratch(self: *const Self, options: Codec.Options, dictionary: ?Codec.Dictionary, scratch: []u8) Error!void {
            try self.validateNextFrameBorrows(options, dictionary, scratch);
        }

        fn validateNextFrameBorrows(self: *const Self, options: Codec.Options, dictionary: ?Codec.Dictionary, output: []u8) Error!void {
            var admission = try step_borrows.Admission.init("", output, options);
            // An exclusive lease replaces its profile before configure reports.
            // A shared lease retains its external owner's profile binding.
            if (self.allocation.shared) if (self.allocation.lease) |lease| if (lease.state) |state| {
                if (state.profile) |profile| try admission.observer(std.mem.asBytes(profile));
            };
            if (dictionary) |selected| try admission.dictionary(selected);
            try self.validateOwnedBorrows(&admission);
        }
        fn validateSetterBorrows(self: *const Self, dictionary: ?Codec.Dictionary) Error!void {
            var admission = try step_borrows.Admission.init(if (self.stable_input) |binding| binding.storage else &.{}, &.{}, self.options);
            // Setters keep the current allocator/profile binding, including an
            // exclusive lease whose next step may select another profile.
            if (self.allocation.lease) |lease| if (lease.state) |state| {
                if (state.profile) |profile| try admission.observer(std.mem.asBytes(profile));
            };
            if (dictionary) |selected| try admission.dictionary(selected);
            try self.validateOwnedBorrows(&admission);
        }
        fn validateSkippableBorrows(self: *const Self, payload: []const u8) Error!void {
            var admission = try step_borrows.Admission.init(payload, &.{}, self.options);
            if (self.allocation.lease) |lease| if (lease.state) |state| {
                if (state.profile) |profile| try admission.observer(std.mem.asBytes(profile));
            };
            // The payload is copied by this call. Skippable emission does not
            // read dictionary contents or prepared entropy state.
            try self.validateOwnedBorrows(&admission);
        }
        fn validateOwnedBorrows(self: *const Self, admission: *const step_borrows.Admission) Error!void {
            try admission.owned(std.mem.asBytes(self));
            try admission.list(self.block);
            try admission.list(self.pending);
            try admission.list(self.history.bytes);
            try admission.list(self.history.index.recent_entries);
            try admission.list(self.history.index.long_entries);
            if (comptime supports_sequence_producer) try admission.list(self.producer.sequences);
            if (self.allocation.lease) |lease| if (lease.state) |state| try admission.owned(std.mem.asBytes(state));
        }
        fn bufferedLen(self: *const Self, comptime stable: bool) usize {
            if (!stable) return self.block.items.len;
            return @as(usize, @intCast(self.total_input)) - self.stable_input.?.block_start;
        }

        fn stepImpl(self: *Self, comptime stable: bool, comptime direct: bool, input: []const u8, output: []u8, directive: ?prefix.Directive, progress: *core.Progress) Error!core.StepResult {
            // Final completion must remain representable before any of this
            // call's pending output is delivered to the caller.
            if ((self.finishing or directive == .end) and !self.skippable_only) _ = try count.addLocal(self.frame_count, 1);
            var input_read: usize = 0;
            var output_written: usize = 0;
            defer progress.* = .{ .input_read = input_read, .output_written = output_written };
            while (true) {
                if (!direct) {
                    const available = self.pendingOutputLen();
                    if (available != 0) {
                        const n = @min(output.len - output_written, available);
                        const bytes = try self.consumePending(n);
                        @memcpy(output[output_written..][0..n], bytes);
                        output_written += n;
                        if (n != available) return result(input_read, output_written, .need_output);
                        if (output_written == output.len and output.len != 0) return result(input_read, output_written, .need_output);
                    }
                    if (self.skippable_only) {
                        self.skippable_only = false;
                        self.done = true;
                        self.completePrefix();
                        return result(input_read, output_written, .done);
                    }
                }
                if (!self.header_written) {
                    if (direct) {
                        var destination = DirectOutput.init(output[output_written..]);
                        Codec.writeHeader(destination.allocator(), &destination.list, self.options, self.expected_input_len, self.dictionary_id) catch |err|
                            return @errorCast(destination.mapError(err));
                        try self.commitDirectOutput(destination.list.items.len, &output_written);
                    } else {
                        const original_len = self.pending.items.len;
                        errdefer self.pending.items.len = original_len;
                        try Codec.writeHeader(self.allocator, &self.pending, self.options, self.expected_input_len, self.dictionary_id);
                    }
                    self.header_written = true;
                    continue;
                }
                // The producer has already observed this boundary. Finish
                // the retained non-final block before accepting more input
                // or acting on an end request that abandons the offered suffix.
                if (comptime supports_sequence_producer) {
                    if (self.producer.hasPreparedNonFinal()) {
                        try self.writeDataBlock(stable, direct, false, output, &output_written);
                        continue;
                    }
                }
                const block_len = Codec.blockLen(self.options);
                const room = block_len - self.bufferedLen(stable);
                const n = @min(room, input.len - input_read);
                if (n != 0) {
                    const bytes = input[input_read..][0..n];
                    const next_input = try count.addLocal(self.total_input, n);
                    const next_stream = try count.addLocal(self.stream_input, n);
                    if (self.expected_input_len) |expected| if (next_input > expected) return error.SizeMismatch;
                    if (!stable) try self.block.appendSlice(self.allocator, bytes);
                    if (self.options.content_checksum) self.hasher.update(bytes);
                    input_read += n;
                    self.total_input = next_input;
                    self.stream_input = next_stream;
                }
                // A full block can be emitted only when another input byte proves
                // it is not final; otherwise retain it until finish.
                if (self.bufferedLen(stable) == block_len and input_read < input.len) {
                    try self.writeDataBlock(stable, direct, false, output, &output_written);
                    continue;
                }
                if (input_read == input.len) if (directive) |requested| switch (requested) {
                    .end => {
                        self.finishing = true;
                        self.flush_requested = false;
                    },
                    .flush => if (!self.finishing) {
                        self.flush_requested = true;
                    },
                    .@"continue" => {},
                    _ => unreachable,
                };
                if (self.flush_requested) {
                    if (self.bufferedLen(stable) != 0) {
                        try self.writeDataBlock(stable, direct, false, output, &output_written);
                        continue;
                    }
                    self.flush_requested = false;
                    // `need_input` is the flush-complete acknowledgement: no
                    // pending encoded bytes remain and the next call may resume
                    // normal input without a separate status enum.
                    return result(input_read, output_written, .need_input);
                }
                if (self.finishing and !self.final_written) {
                    if (self.expected_input_len) |expected| {
                        if (self.total_input != expected) return error.SizeMismatch;
                    }
                    try self.writeDataBlock(stable, direct, true, output, &output_written);
                    self.final_written = true;
                    continue;
                }
                if (self.finishing) {
                    self.frame_count = count.addLocal(self.frame_count, 1) catch unreachable;
                    self.done = true;
                    self.completePrefix();
                    if (stable) self.releaseStableInput();
                    return result(input_read, output_written, .done);
                }
                return result(input_read, output_written, .need_input);
            }
        }
        fn result(input_read: usize, output_written: usize, status: core.StepResult.Status) core.StepResult {
            return .{ .progress = .{ .input_read = input_read, .output_written = output_written }, .status = status };
        }
        fn commitDirectOutput(self: *Self, written: usize, output_written: *usize) Error!void {
            const next_output = try count.addLocal(self.total_output, written);
            const next_stream = try count.addLocal(self.stream_output, written);
            self.total_output = next_output;
            self.stream_output = next_stream;
            output_written.* += written;
        }
        fn writeDataBlock(self: *Self, comptime stable: bool, comptime direct: bool, last: bool, output: []u8, output_written: *usize) Error!void {
            const block: []const u8 = if (stable) blk: {
                const binding = self.stable_input.?;
                break :blk binding.storage[binding.block_start..@intCast(self.total_input)];
            } else self.block.items;
            std.debug.assert(last or block.len != 0);
            var destination = if (direct) DirectOutput.init(output[output_written.*..]) else {};
            const out = if (direct) &destination.list else &self.pending;
            const out_allocator = if (direct) destination.allocator() else self.allocator;
            const original_len = out.items.len;
            var next_state = self.codec_state;
            const emission = controls.EmissionTransaction.init(if (@hasField(Codec.Options, "control_profile")) self.options.control_profile else null);
            errdefer {
                out.items.len = original_len;
                emission.rollback();
            }
            const history_len = Codec.historyLen(self.options);
            const use_index = if (comptime supports_sequence_producer) self.producer.needsBuiltinHistoryIndex() else true;
            if (!last) try self.history.prepareCompletedBlockWithIndex(self.allocator, block, history_len, use_index);
            self.emitDataBlock(out_allocator, out, block, last, &next_state) catch |err|
                return if (direct) @errorCast(destination.mapError(err)) else err;
            var next_hasher: XxHash64 = undefined;
            if (last) {
                next_hasher = self.hasher;
                Codec.writeChecksum(out_allocator, out, self.options, &next_hasher) catch |err|
                    return if (direct) @errorCast(destination.mapError(err)) else err;
            }
            if (direct) try self.commitDirectOutput(out.items.len, output_written);
            if (last) {
                self.hasher = next_hasher;
            } else {
                self.history.appendCompletedBlockWithIndex(block, history_len, use_index);
            }
            self.codec_state = next_state;
            if (comptime supports_sequence_producer) self.producer.resetBlock();
            if (stable) {
                self.stable_input.?.block_start = @intCast(self.total_input);
            } else self.block.clearRetainingCapacity();
        }

        fn emitDataBlock(self: *Self, out_allocator: std.mem.Allocator, out: *std.ArrayList(u8), block: []const u8, last: bool, next_state: *Codec.State) Error!void {
            const history = self.history.view();
            const offset = self.total_input - count.fromLocal(block.len);
            if (comptime supports_sequence_producer) {
                if (self.producer.registration != null and block.len != 0) {
                    const input = try Codec.sequenceProducerInput(self.options, self.expected_input_len, block, history, offset, self.dictionary, last);
                    if (try self.producer.prepare(self.allocator, input)) |sequences|
                        return Codec.emitProducedBlock(self.allocator, out_allocator, out, input, sequences, self.dictionary, next_state);
                }
            }
            try BlockEmitter.write(self.allocator, out_allocator, out, block, last, self.options, next_state, self.dictionary, history, offset);
        }
    };
}

test {
    _ = @import("budget_tests.zig");
    _ = @import("counter_tests.zig");
}
