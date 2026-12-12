const std = @import("std");
const core = @import("../../../core.zig");
const count = core.stream_count;
const input_pledge = @import("../../encoder/input_pledge.zig");
const memory = @import("allocator_adapter.zig");
const PendingCheckpoint = @import("pending_checkpoint.zig").Checkpoint;
const step_borrows = @import("step_borrows.zig");

/// Build an incremental encoder for Brotli stored/uncompressed streams. Input
/// is bounded to one format meta-block, while encoded bytes are drained through
/// arbitrary caller output without rebuilding previous blocks.
pub fn Encoder(comptime Codec: type) type {
    return struct {
        allocator: std.mem.Allocator,
        options: Options,
        memory_binding: memory.Binding = .{},
        codec_state: Codec.State = .{},
        plain: std.ArrayList(u8) = .empty,
        pending: std.ArrayList(u8) = .empty,
        pending_offset: usize = 0,
        pending_metadata: []const u8 = &.{},
        metadata_requested: bool = false,
        metadata_stream: ?MetadataStream = null,
        prefix_written: bool = false,
        active_stream_offset: Counter = 0,
        flush_requested: bool = false,
        seal_flush_tail: bool = false,
        finishing: bool = false,
        final_written: bool = false,
        done: bool = false,
        total_input: Counter = 0,
        total_output: Counter = 0,
        stream_input: Counter = 0,
        stream_output: Counter = 0,
        stream_count: Counter = 0,

        const Self = @This();
        const byte_aligned_flush = @hasDecl(Codec, "byte_aligned_flush") and Codec.byte_aligned_flush;
        /// Byte counts span complete streams, independently of address space.
        /// Keep the established public type on targets with 64-bit `usize`.
        pub const Counter = core.StreamCount;
        pub const Error = Codec.Error || memory.Error || error{ InvalidStreamState, SizeMismatch };
        pub const StepOutcome = core.StepOutcome(Error);
        pub const BorrowedStepResult = @import("../borrowed_output.zig").Result;
        const MetadataStream = struct {
            remaining: usize,
            header_written: bool = false,
        };
        pub const Options = struct {
            stream: Codec.StreamOptions = .{},
            /// Plaintext bytes preceding this independently encoded part. A
            /// nonzero offset starts at a byte-aligned boundary with no WBITS
            /// header. Drain the preceding part's flush before joining the wires.
            stream_offset: Counter = 0,
            max_input_len: Counter = std.math.maxInt(Counter),
            /// Exact plaintext size for this stream part, excluding metadata
            /// and preceding bytes represented by `stream_offset`.
            expected_input_len: ?Counter = null,
            block_len: usize = if (@hasDecl(Codec, "default_block_len")) Codec.default_block_len else 64 * 1024,
        };
        pub const Snapshot = struct {
            /// Cumulative source bytes accepted across all continued streams.
            input_read: Counter,
            /// Cumulative encoded bytes returned across all continued streams.
            output_written: Counter,
            /// Source bytes accepted for the current stream.
            stream_input: Counter,
            /// Encoded bytes returned for the current stream.
            stream_output: Counter,
            buffered_input: usize,
            pending_output: usize,
            stream_count: Counter,
            stream_index: Counter,
            metadata_pending: bool,
            /// The body still to be supplied for an active streamed request;
            /// the original borrowed length for a legacy metadata request.
            metadata_bytes: usize,
            metadata_streaming: bool = false,
            flush_requested: bool,
            finishing: bool,
            done: bool,
        };

        pub fn init(allocator: std.mem.Allocator) Self {
            return initWithOptions(allocator, .{});
        }
        pub fn initWithOptions(allocator: std.mem.Allocator, options: Options) Self {
            return .{ .allocator = allocator, .options = options };
        }
        /// Internal composition surface for complete-frame operations whose
        /// sibling encoders and retained wires share one total-memory policy.
        pub fn initWithSharedLease(allocator: std.mem.Allocator, options: Options, lease: @import("../../encoder/total_budget.zig").Lease) Error!Self {
            _ = try resolveBlockLen(options);
            return .{ .allocator = allocator, .options = options, .memory_binding = try memory.Binding.initShared(allocator, lease) };
        }
        pub fn deinit(self: *Self) void {
            const allocator = self.memory_binding.current(self.allocator);
            if (@hasDecl(Codec, "deinitState")) Codec.deinitState(&self.codec_state, allocator);
            self.plain.deinit(allocator);
            self.pending.deinit(allocator);
            self.memory_binding.deinit();
            self.* = undefined;
        }
        pub fn reset(self: *Self) void {
            self.stream_input = 0;
            self.stream_output = 0;
            self.stream_count = 0;
            self.resetStream(self.options);
        }
        fn resetStream(self: *Self, options: Options) void {
            self.options = options;
            self.plain.clearRetainingCapacity();
            self.pending.clearRetainingCapacity();
            if (@hasDecl(Codec, "resetState")) {
                Codec.resetState(&self.codec_state);
            } else self.codec_state = .{};
            self.pending_offset = 0;
            self.pending_metadata = &.{};
            self.metadata_requested = false;
            self.metadata_stream = null;
            self.prefix_written = false;
            self.active_stream_offset = 0;
            self.flush_requested = false;
            self.seal_flush_tail = false;
            self.finishing = false;
            self.final_written = false;
            self.done = false;
            self.total_input = 0;
            self.total_output = 0;
        }
        pub fn nextStream(self: *Self, options: Options) Error!void {
            return self.nextStreamWithStorage(options, &.{});
        }

        /// Internal transport entry that admits the next borrow set before
        /// activation can write to profiles or release retained workspace.
        pub fn nextStreamWithStorage(self: *Self, options: Options, transport_storage: []const []const u8) Error!void {
            if (!self.done or self.pending_offset != self.pending.items.len) return error.InvalidBlockPlan;
            _ = try resolveBlockLen(options);
            try step_borrows.validateNextStream(self, options, transport_storage);
            _ = self.memory_binding.activate(Codec, self.allocator, &self.codec_state, options.stream, self.plain.capacity, self.pending.capacity) catch |err|
                return @errorCast(self.memory_binding.mapError(err));
            self.resetStream(options);
        }
        pub fn snapshot(self: *const Self) Snapshot {
            return .{
                .input_read = self.stream_input,
                .output_written = self.stream_output,
                .stream_input = self.total_input,
                .stream_output = self.total_output,
                .buffered_input = self.plain.items.len,
                .pending_output = self.pendingOutputLen(),
                .stream_count = self.stream_count,
                .stream_index = if (self.done and self.stream_count != 0) self.stream_count - 1 else self.stream_count,
                .metadata_pending = self.metadata_requested or self.metadata_stream != null,
                .metadata_bytes = if (self.metadata_stream) |active| active.remaining else if (self.metadata_requested) self.pending_metadata.len else 0,
                .metadata_streaming = self.metadata_stream != null,
                .flush_requested = self.flush_requested,
                .finishing = self.finishing,
                .done = self.done,
            };
        }

        /// Bytes that can be consumed without driving the encoder. A mutable
        /// bit-reservoir tail and a streamed metadata body are excluded.
        pub fn pendingOutputLen(self: *const Self) usize {
            return self.readyOutputEnd() - self.pending_offset;
        }

        /// Consume a contiguous slice of already encoded bytes without copying
        /// or allocating. A zero limit takes all ready bytes. Use the returned
        /// slice before the next mutating encoder call. An empty result can
        /// require another step to produce wire or advance an operation.
        pub fn takeOutput(self: *Self, limit: usize) Error![]const u8 {
            const available = self.pendingOutputLen();
            const n = if (limit == 0) available else @min(limit, available);
            if (n == 0) return &.{};

            const last_wire = self.final_written and n == self.pending.items.len - self.pending_offset;
            const completed = if (last_wire) try core.stream_count.addLocal(self.stream_count, 1) else self.stream_count;
            const output = try self.consumePending(n);
            if (last_wire) {
                self.stream_count = completed;
                self.done = true;
            } else if (n == available and self.flush_requested and !self.finishing and
                self.prefix_written and self.plain.items.len == 0 and
                !self.metadata_requested and self.metadata_stream == null and
                (!byte_aligned_flush or !self.seal_flush_tail or self.pending.items.len == 0))
            {
                self.acknowledgeFlush();
            }
            return output;
        }

        fn readyOutputEnd(self: *const Self) usize {
            return Codec.readyOutputLen(&self.codec_state, self.pending.items.len, self.final_written);
        }

        fn consumePending(self: *Self, n: usize) Error![]const u8 {
            const total = try core.stream_count.addLocal(self.total_output, n);
            const cumulative = try core.stream_count.addLocal(self.stream_output, n);
            const output = self.pending.items[self.pending_offset..][0..n];
            self.pending_offset += n;
            self.total_output = total;
            self.stream_output = cumulative;
            if (self.pending_offset == self.pending.items.len) {
                // clearRetainingCapacity poisons discarded bytes in safety
                // builds. Preserve the returned slice until the next mutation.
                self.pending.items.len = 0;
                self.pending_offset = 0;
            }
            return output;
        }

        fn acknowledgeFlush(self: *Self) void {
            self.flush_requested = false;
            self.seal_flush_tail = false;
        }

        pub fn memorySnapshot(self: *const Self) @import("../../encoder/total_budget.zig").Snapshot {
            return self.memory_binding.snapshot();
        }

        pub fn retainedCapacity(self: *const Self) usize {
            const maximum = std.math.maxInt(usize);
            var retained = std.math.add(usize, self.plain.capacity, self.pending.capacity) catch return maximum;
            if (@hasDecl(Codec, "stateRetainedCapacity")) {
                retained = std.math.add(usize, retained, Codec.stateRetainedCapacity(&self.codec_state)) catch return maximum;
            }
            if (!self.memory_binding.shared) {
                if (self.memory_binding.lease) |lease| {
                    const budget = lease.snapshot();
                    if (budget.available)
                        retained = std.math.add(usize, retained, budget.control_bytes) catch return maximum;
                }
            }
            return retained;
        }
        pub fn finish(self: *Self) Error!void {
            if (self.metadata_stream != null) return error.InvalidStreamState;
            try input_pledge.validateOptions(self.options);
            try input_pledge.checkComplete(self.options, self.total_input);
            self.finishing = true;
            // Accepted metadata follows any buffered plaintext before the
            // final marker. A plain flush alone still uses the final block.
            self.flush_requested = self.metadata_requested;
            self.seal_flush_tail = false;
        }
        /// Publish all accepted plaintext without ending the stream. After
        /// `step` acknowledges the flush with `need_input`, a decoder can
        /// reproduce that plaintext without waiting for a later input chunk.
        pub fn flush(self: *Self) void {
            if (self.finishing or self.done) return;
            self.flush_requested = true;
            self.seal_flush_tail = true;
        }
        /// Internal complete-wire chunk boundary: preserve block segmentation
        /// without requiring the unfinished prefix to be independently decodable.
        pub fn endChunk(self: *Self) void {
            if (!self.finishing and !self.done) self.flush_requested = true;
        }
        /// Insert a metadata meta-block after all previously accepted content.
        /// The caller must keep `metadata` alive until the encoder returns
        /// `need_input`, or `done` when finish follows this request; content can
        /// otherwise continue in the same Brotli stream.
        pub fn writeMetadata(self: *Self, metadata: []const u8) Error!void {
            if (self.finishing or self.done or self.metadata_requested or self.metadata_stream != null) return error.InvalidBlockPlan;
            try input_pledge.validateOptions(self.options);
            if (@hasDecl(Codec, "validateMetadata")) try Codec.validateMetadata(metadata.len);
            try step_borrows.validateMetadata(self, metadata);
            self.pending_metadata = metadata;
            self.metadata_requested = true;
            self.flush_requested = true;
        }

        /// Reserve one metadata block after the accepted plaintext. No body
        /// is borrowed or allocated here. Drive it through `stepMetadata`.
        pub fn beginMetadata(self: *Self, len: usize) Error!void {
            if (comptime !@hasDecl(Codec, "writeMetadataHeader")) return error.InvalidStreamState;
            if (self.finishing or self.done or self.metadata_requested or self.metadata_stream != null)
                return error.InvalidStreamState;
            try input_pledge.validateOptions(self.options);
            try Codec.validateMetadata(len);
            self.metadata_stream = .{ .remaining = len };
            self.flush_requested = true;
        }

        /// Drain preceding wire and the metadata header, then copy body bytes
        /// directly from input to output. Only the consumed body prefix counts
        /// in `progress.input_read`; no offered slice survives the call.
        /// The request completes when `metadata_pending` clears, including a
        /// zero-length request. Plaintext steps and finish can then resume.
        pub fn stepMetadata(self: *Self, input: []const u8, output: []u8) Error!core.StepResult {
            return self.stepMetadataDetailed(input, output).unwrap();
        }

        /// Drive an active metadata request and deliver one read-only wire
        /// span. It first borrows preceding wire or the header from the
        /// encoder, then body bytes directly from `input`. Keep both live and
        /// unchanged while reading the span, before the next mutating call.
        /// A zero limit prepares wire without accepting body or delivering bytes.
        pub fn stepMetadataBorrowed(self: *Self, input: []const u8, limit: usize) Error!BorrowedStepResult {
            // With no caller output the shared step can prepare wire, but
            // neither consume metadata nor advance the output counters.
            const prepared = try self.stepMetadata(input, &.{});
            if (limit == 0 or prepared.status != .need_output)
                return .{ .progress = prepared.progress, .status = prepared.status, .output = &.{} };

            const wire = try self.takeOutput(limit);
            if (wire.len != 0)
                return .{ .progress = .{ .output_written = wire.len }, .status = .need_output, .output = wire };

            const n = @min(input.len, limit);
            const delivered = try self.consumeMetadataBody(input.len, n);
            return .{ .progress = delivered.progress, .status = delivered.status, .output = input[0..n] };
        }

        /// Report delivered wire and consumed metadata body bytes on failure.
        pub fn stepMetadataDetailed(self: *Self, input: []const u8, output: []u8) StepOutcome {
            if (comptime !@hasDecl(Codec, "writeMetadataHeader"))
                return .{ .failure = .{ .err = error.InvalidStreamState, .progress = .{} } };
            const active = self.metadata_stream orelse
                return .{ .failure = .{ .err = error.InvalidStreamState, .progress = .{} } };
            if (input.len > active.remaining) return .{ .failure = .{ .err = error.SizeMismatch, .progress = .{} } };
            return self.stepOutcome(input, output, true);
        }

        pub fn step(self: *Self, input: []const u8, output: []u8) Error!core.StepResult {
            return self.stepDetailed(input, output).unwrap();
        }

        /// Preflight a whole plaintext offer before an adapter fetches bytes.
        pub fn admitInputOffer(self: *const Self, len: Counter) Error!void {
            const offered = try count.add(self.total_input, len);
            try input_pledge.admit(self.options, offered);
            _ = try count.add(self.stream_input, len);
            _ = try count.add(self.options.stream_offset, offered);
        }

        /// Report delivered wire and accepted plaintext on failure so callers
        /// can retain those bytes and retry the unconsumed input suffix.
        pub fn stepDetailed(self: *Self, input: []const u8, output: []u8) StepOutcome {
            if (self.metadata_stream != null) return .{ .failure = .{ .err = error.InvalidStreamState, .progress = .{} } };
            return self.stepOutcome(input, output, false);
        }

        fn stepOutcome(self: *Self, input: []const u8, output: []u8, comptime metadata_input: bool) StepOutcome {
            var progress: core.Progress = .{};
            const value = self.stepInner(input, output, metadata_input, &progress) catch |err|
                return .{ .failure = .{ .err = @errorCast(self.memory_binding.mapError(err)), .progress = progress } };
            return .{ .result = value };
        }

        fn stepInner(self: *Self, input: []const u8, output: []u8, comptime metadata_input: bool, progress: *core.Progress) Error!core.StepResult {
            const plaintext: []const u8 = if (metadata_input) &.{} else input;
            const block_len = try resolveBlockLen(self.options);
            if (self.prefix_written and self.options.stream_offset != self.active_stream_offset)
                return error.InvalidStreamState;
            if (self.plain.items.len > block_len) return error.InvalidBlockPlan;
            if (self.done) {
                if (input.len != 0) return error.TrailingData;
                return .{ .status = .done };
            }
            try step_borrows.validate(self, input, output);
            if (!metadata_input) {
                if ((self.finishing or self.flush_requested) and plaintext.len != 0) return error.TrailingData;
                // Validate the whole offer before draining prefix/pending
                // output so backpressure cannot conceal an input-limit error.
                try self.admitInputOffer(plaintext.len);
            }
            const allocator = try self.memory_binding.activate(Codec, self.allocator, &self.codec_state, self.options.stream, self.plain.capacity, self.pending.capacity);
            var input_read: usize = 0;
            var output_written: usize = 0;
            defer progress.* = .{ .input_read = input_read, .output_written = output_written };
            while (true) {
                const ready_end = self.readyOutputEnd();
                if (comptime !metadata_input and byte_aligned_flush) {
                    if (self.seal_flush_tail and !self.metadata_requested and self.plain.items.len == 0 and ready_end != self.pending.items.len) {
                        // An empty metadata block seals the mutable tail without
                        // ending the stream or changing its plaintext history.
                        // Do it before exposing more pending bytes in this step.
                        try self.writeMetadataBlock(allocator, "");
                        continue;
                    }
                }
                if (self.pending_offset != ready_end) {
                    const available = ready_end - self.pending_offset;
                    const n = @min(output.len - output_written, available);
                    const wire = try self.consumePending(n);
                    @memcpy(output[output_written..][0..n], wire);
                    output_written += n;
                    if (n != available) return result(input_read, output_written, .need_output);
                    // Return all published progress before the streamed path
                    // can attempt another header/block allocation or body copy.
                    if (metadata_input and output_written != 0)
                        return result(0, output_written, .need_output);
                    if (output_written == output.len and output.len != 0) return result(input_read, output_written, .need_output);
                }
                if (metadata_input and self.metadata_stream.?.header_written) {
                    std.debug.assert(self.pending.items.len == 0);
                    return self.copyMetadataBody(input, output);
                }
                if (!self.prefix_written) {
                    try self.writePrefix(allocator, block_len);
                    self.prefix_written = true;
                    self.active_stream_offset = self.options.stream_offset;
                    continue;
                }
                // Two stored literals establish the Brotli context without
                // knowing any plaintext from the preceding encoder instance.
                const literal_prefix: Counter = if (@hasDecl(Codec, "writeContinuationLiterals") and self.active_stream_offset != 0)
                    2 -| (self.total_input - self.plain.items.len)
                else
                    0;
                const target = if (literal_prefix == 0) block_len else @min(block_len, @as(usize, @intCast(literal_prefix)));
                const room = target - self.plain.items.len;
                const n = @min(room, plaintext.len - input_read);
                if (n != 0) {
                    const total = std.math.add(Counter, self.total_input, @as(Counter, n)) catch return error.IntegerOverflow;
                    const cumulative = std.math.add(Counter, self.stream_input, @as(Counter, n)) catch return error.IntegerOverflow;
                    try self.plain.appendSlice(allocator, plaintext[input_read..][0..n]);
                    input_read += n;
                    self.total_input = total;
                    self.stream_input = cumulative;
                }
                // A codec can retain an exact full block until more input or
                // finish determines whether its meta-block header is final.
                const defer_full_block = if (@hasDecl(Codec, "deferFullBlock"))
                    Codec.deferFullBlock(self.options.stream)
                else if (@hasDecl(Codec, "defer_full_block_until_more_input"))
                    Codec.defer_full_block_until_more_input
                else
                    false;
                const full_block_ready = self.plain.items.len == target and
                    (literal_prefix != 0 or !defer_full_block or self.finishing or self.flush_requested or
                        input_read != plaintext.len);
                if (full_block_ready or
                    ((self.finishing or self.flush_requested) and self.plain.items.len != 0))
                {
                    if (self.finishing and !self.metadata_requested and literal_prefix == 0) {
                        if (comptime @hasDecl(Codec, "writeFinalBlock")) {
                            try self.writeFinalBlock(allocator);
                            self.plain.clearRetainingCapacity();
                            self.final_written = true;
                            continue;
                        }
                    }
                    try self.writeBlock(allocator, literal_prefix != 0);
                    continue;
                }
                if (metadata_input) {
                    try self.writeStreamedMetadataHeader(allocator);
                    continue;
                }
                if (self.flush_requested) {
                    if (self.metadata_requested) {
                        try self.writeMetadataBlock(allocator, self.pending_metadata);
                        self.pending_metadata = &.{};
                        self.metadata_requested = false;
                        continue;
                    }
                    self.acknowledgeFlush();
                    if (!self.finishing) return result(input_read, output_written, .need_input);
                }
                if (self.finishing and !self.final_written) {
                    try self.writeFinal(allocator);
                    self.final_written = true;
                    continue;
                }
                if (self.finishing) {
                    self.stream_count = try core.stream_count.addLocal(self.stream_count, 1);
                    self.done = true;
                    return result(input_read, output_written, .done);
                }
                return result(input_read, output_written, .need_input);
            }
        }

        fn result(input_read: usize, output_written: usize, status: core.StepResult.Status) core.StepResult {
            return .{ .progress = .{ .input_read = input_read, .output_written = output_written }, .status = status };
        }
        fn resolveBlockLen(options: Options) Error!usize {
            try input_pledge.validateOptions(options);
            if (options.stream_offset != 0 and !@hasDecl(Codec, "writePrefixAtStreamOffset"))
                return error.InvalidBlockPlan;
            if (@hasDecl(Codec, "validateStreamOptions")) try Codec.validateStreamOptions(options.stream);
            const block_len = if (@hasDecl(Codec, "resolveBlockLen"))
                try Codec.resolveBlockLen(options.stream, options.block_len)
            else
                options.block_len;
            if (block_len == 0 or block_len > Codec.max_block_len) return error.InvalidBlockPlan;
            return block_len;
        }

        fn writePrefix(self: *Self, allocator: std.mem.Allocator, block_len: usize) Error!void {
            const checkpoint = PendingCheckpoint.init(&self.pending);
            errdefer checkpoint.restore(&self.pending);
            if (comptime @hasDecl(Codec, "writePrefixAtStreamOffset")) {
                if (self.options.stream_offset != 0)
                    return Codec.writePrefixAtStreamOffset(allocator, &self.pending, &self.codec_state, self.options.stream, block_len, self.options.stream_offset);
            }
            if (@hasDecl(Codec, "writePrefixWithBlockLen")) {
                try Codec.writePrefixWithBlockLen(allocator, &self.pending, &self.codec_state, self.options.stream, block_len);
            } else {
                try Codec.writePrefix(allocator, &self.pending, &self.codec_state, self.options.stream);
            }
        }

        fn writeMetadataBlock(self: *Self, allocator: std.mem.Allocator, body: []const u8) Error!void {
            const checkpoint = PendingCheckpoint.init(&self.pending);
            errdefer checkpoint.restore(&self.pending);
            try Codec.writeMetadata(allocator, &self.pending, &self.codec_state, body);
        }

        fn writeStreamedMetadataHeader(self: *Self, allocator: std.mem.Allocator) Error!void {
            const active = &self.metadata_stream.?;
            const checkpoint = PendingCheckpoint.init(&self.pending);
            errdefer checkpoint.restore(&self.pending);
            try Codec.writeMetadataHeader(allocator, &self.pending, &self.codec_state, active.remaining);
            active.header_written = true;
        }

        fn copyMetadataBody(self: *Self, input: []const u8, output: []u8) Error!core.StepResult {
            const n = @min(input.len, output.len);
            const delivered = try self.consumeMetadataBody(input.len, n);
            @memcpy(output[0..n], input[0..n]);
            return delivered;
        }

        fn consumeMetadataBody(self: *Self, offered: usize, n: usize) Error!core.StepResult {
            const active = &self.metadata_stream.?;
            const total = try core.stream_count.addLocal(self.total_output, n);
            const cumulative = try core.stream_count.addLocal(self.stream_output, n);
            self.total_output = total;
            self.stream_output = cumulative;
            active.remaining -= n;
            if (active.remaining == 0) {
                self.metadata_stream = null;
                self.flush_requested = false;
                self.seal_flush_tail = false;
            }
            return result(n, n, if (n != offered) .need_output else .need_input);
        }

        fn writeFinal(self: *Self, allocator: std.mem.Allocator) Error!void {
            const checkpoint = PendingCheckpoint.init(&self.pending);
            errdefer checkpoint.restore(&self.pending);
            try Codec.writeFinal(allocator, &self.pending, &self.codec_state);
        }

        fn writeFinalBlock(self: *Self, allocator: std.mem.Allocator) Error!void {
            const checkpoint = PendingCheckpoint.init(&self.pending);
            errdefer checkpoint.restore(&self.pending);
            try Codec.writeFinalBlock(allocator, &self.pending, &self.codec_state, self.plain.items);
        }

        fn writeBlock(self: *Self, allocator: std.mem.Allocator, literal_prefix: bool) Error!void {
            const checkpoint = PendingCheckpoint.init(&self.pending);
            errdefer checkpoint.restore(&self.pending);
            std.debug.assert(self.plain.items.len != 0);
            if (@hasDecl(Codec, "writeContinuationLiterals") and literal_prefix) {
                try Codec.writeContinuationLiterals(allocator, &self.pending, &self.codec_state, self.plain.items);
            } else {
                try Codec.writeBlock(allocator, &self.pending, &self.codec_state, self.plain.items);
            }
            self.plain.clearRetainingCapacity();
        }
    };
}

test {
    _ = @import("lifecycle_borrows_tests.zig");
    _ = @import("finish_metadata_tests.zig");
    _ = @import("metadata_stream_tests.zig");
    _ = @import("metadata_borrowed_tests.zig");
    _ = @import("step_borrows_tests.zig");
    _ = @import("encoder_take_output_tests.zig");
    _ = @import("encoder_failure_progress_tests.zig");
    _ = @import("encoder_tests.zig");
    _ = @import("encoder_counter_tests.zig");
    _ = @import("encoder_block_options_tests.zig");
    _ = @import("encoder_memory_tests.zig");
    _ = @import("stored_resource_tests.zig");
}
