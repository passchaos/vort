//! Drive a Brotli stream from caller-owned sources to a resumable byte sink.
const std = @import("std");
const count = @import("../../core.zig").stream_count;
const byte_source = @import("../../io/source.zig");
const byte_sink = @import("../../io/sink.zig");
const transport = @import("../../io/encode_source.zig");
const input_pledge = @import("../encoder/input_pledge.zig");
const step_borrows = @import("../incremental/stored/step_borrows.zig");
const overlaps = @import("../encoder/hq_codec/alias.zig").overlaps;

const SourceResult = struct {
    input_read: u64,
    metadata_read: u64,
    output_written: u64,
    next_output_offset: u64,
};

const SourceSnapshot = struct {
    input_read: u64,
    metadata_read: u64,
    /// Wire bytes already returned by the codec, including a pending span.
    encoded_output: u64,
    /// Bytes acknowledged by the sink.
    output_written: u64,
    /// Plaintext accepted in the current stream.
    stream_input: u64 = 0,
    /// Bytes of the current stream acknowledged by the sink.
    stream_output_written: u64 = 0,
    /// Streams whose final wire bytes have been acknowledged by the sink.
    stream_count: u64 = 0,
    buffered_input: usize,
    pending_output: usize,
    done: bool,
};

const InputKind = enum { plaintext, metadata };
const ActiveInput = struct {
    kind: InputKind,
    cursor: transport.Input,
};

pub fn Encoder(comptime Incremental: type) type {
    return struct {
        const Self = @This();
        pub const Error = Incremental.Error || byte_source.Error || byte_sink.Error;
        pub const Options = struct {
            encode: Incremental.Options = .{},
            output_offset: u64 = 0,
            max_output_len: u64 = std.math.maxInt(u64),
        };
        pub const InputRange = transport.InputRange;
        pub const Snapshot = SourceSnapshot;
        pub const Result = SourceResult;

        const State = union(enum) { ready, input: ActiveInput, flushing, finishing, done };

        encoder: Incremental,
        scratch: []u8,
        output_offset: u64,
        max_output_len: u64,
        state: State = .ready,
        input_start: usize = 0,
        input_end: usize = 0,
        pending: []const u8 = &.{},
        metadata_read: u64 = 0,
        output_written: u64 = 0,

        pub fn init(allocator: std.mem.Allocator, options: Options, input_scratch: []u8) Error!Self {
            if (input_scratch.len == 0) return error.OutputTooSmall;
            try input_pledge.validateOptions(options.encode);
            const self: Self = .{
                .encoder = Incremental.initWithOptions(allocator, options.encode),
                .scratch = input_scratch,
                .output_offset = options.output_offset,
                .max_output_len = options.max_output_len,
            };
            try self.validateScratch();
            return self;
        }

        pub fn deinit(self: *Self) void {
            self.encoder.deinit();
            self.* = undefined;
        }

        pub fn snapshot(self: *const Self) Snapshot {
            const encoded = self.encoder.snapshot();
            return .{
                .input_read = encoded.input_read,
                .metadata_read = self.metadata_read,
                .encoded_output = encoded.output_written,
                .output_written = self.output_written,
                .stream_input = encoded.stream_input,
                .stream_output_written = encoded.stream_output - self.pending.len,
                .stream_count = if (encoded.done and self.state != .done) encoded.stream_index else encoded.stream_count,
                .buffered_input = self.input_end - self.input_start,
                .pending_output = self.pending.len + encoded.pending_output,
                .done = self.state == .done,
            };
        }

        /// Accept one plaintext range without ending the wire stream.
        pub fn writeSource(self: *Self, source: byte_source.Source, range: InputRange, sink: byte_sink.Sink) Error!void {
            try self.writeInput(.plaintext, source, range, sink);
        }

        /// Encode the range as one metadata block, borrowing its body from
        /// input scratch until the sink acknowledges all of the offered bytes.
        pub fn writeMetadata(self: *Self, source: byte_source.Source, range: InputRange, sink: byte_sink.Sink) Error!void {
            try self.writeInput(.metadata, source, range, sink);
        }

        /// Publish every accepted plaintext byte at a decodable boundary.
        pub fn flush(self: *Self, sink: byte_sink.Sink) Error!void {
            if (self.state != .ready and self.state != .flushing) return error.InvalidStreamState;
            try self.admit(sink);
            if (self.state == .ready) {
                self.encoder.flush();
                self.state = .flushing;
            }
            try self.driveControl(sink);
            self.state = .ready;
        }

        /// Deliver the final wire bytes. The caller commits the sink length.
        pub fn finish(self: *Self, sink: byte_sink.Sink) Error!Result {
            if (self.state != .done) {
                if (self.state != .ready and self.state != .finishing) return error.InvalidStreamState;
                try self.admit(sink);
                if (self.state == .ready) {
                    try self.encoder.finish();
                    self.state = .finishing;
                }
                try self.driveControl(sink);
                self.state = .done;
            }
            return .{
                .input_read = self.encoder.snapshot().input_read,
                .metadata_read = self.metadata_read,
                .output_written = self.output_written,
                .next_output_offset = try count.add(self.output_offset, self.output_written),
            };
        }

        /// Start another stream with retained buffers after the sink has
        /// acknowledged all of the preceding stream's final wire bytes.
        /// Plaintext pledges and codec options are scoped to the new stream.
        pub fn nextStream(self: *Self, options: Incremental.Options) Error!void {
            if (self.state != .done) return error.InvalidStreamState;
            const receiver = std.mem.asBytes(self);
            if (overlaps(receiver, self.scratch)) return error.InvalidBlockPlan;
            try self.encoder.nextStreamWithStorage(options, &.{ receiver, self.scratch });
            self.input_start = 0;
            self.input_end = 0;
            self.state = .ready;
        }

        fn writeInput(self: *Self, kind: InputKind, source: byte_source.Source, range: InputRange, sink: byte_sink.Sink) Error!void {
            if (self.state != .ready and self.state != .input) return error.InvalidStreamState;
            const input = try transport.Input.init(source, range);
            try self.admit(sink);
            if (self.state == .ready) {
                const len = input.end - input.start;
                switch (kind) {
                    .plaintext => try self.encoder.admitInputOffer(len),
                    .metadata => {
                        _ = try count.add(self.metadata_read, len);
                        try self.encoder.beginMetadata(std.math.cast(usize, len) orelse return error.InvalidBlockPlan);
                    },
                }
                self.state = .{ .input = .{ .kind = kind, .cursor = input } };
            } else {
                const active = &self.state.input;
                if (active.kind != kind or !active.cursor.matches(input)) return error.InvalidStreamState;
            }

            try self.driveInput(kind, source, sink);
            self.state = .ready;
        }

        fn driveInput(self: *Self, kind: InputKind, source: byte_source.Source, sink: byte_sink.Sink) Error!void {
            while (true) {
                try self.publish(sink);
                if (kind == .metadata and !self.encoder.snapshot().metadata_pending) return;
                const cursor = &self.state.input.cursor;
                if (self.input_start == self.input_end and cursor.next != cursor.end) {
                    self.input_end = try cursor.read(source, self.scratch);
                    self.input_start = 0;
                }
                const input = self.scratch[self.input_start..self.input_end];
                switch (kind) {
                    .plaintext => {
                        switch (self.encoder.stepDetailed(input, &.{})) {
                            .failure => |failure| {
                                self.input_start += failure.progress.input_read;
                                return failure.err;
                            },
                            .result => |stepped| {
                                self.input_start += stepped.progress.input_read;
                                if (stepped.status == .need_input and self.input_start == self.input_end) {
                                    if (cursor.next == cursor.end) return;
                                    continue;
                                }
                                if (stepped.status != .need_output or self.encoder.pendingOutputLen() == 0)
                                    return error.InvalidStreamState;
                            },
                        }
                    },
                    .metadata => {
                        const stepped = try self.encoder.stepMetadataBorrowed(input, std.math.maxInt(usize));
                        self.input_start += stepped.progress.input_read;
                        self.metadata_read += stepped.progress.input_read;
                        self.pending = stepped.output;
                        if (self.pending.len == 0 and self.encoder.snapshot().metadata_pending)
                            return error.InvalidStreamState;
                    },
                }
            }
        }

        fn driveControl(self: *Self, sink: byte_sink.Sink) Error!void {
            while (true) {
                try self.publish(sink);
                const state = self.encoder.snapshot();
                if (if (self.state == .finishing) state.done else !state.flush_requested) return;
                const stepped = try self.encoder.step(&.{}, &.{});
                if (stepped.status == .need_output and self.encoder.pendingOutputLen() == 0)
                    return error.InvalidStreamState;
            }
        }

        fn publish(self: *Self, sink: byte_sink.Sink) Error!void {
            // A metadata span may point into input scratch. Keep it live and
            // unchanged until delivery, just like a span from the codec.
            try self.drain(sink);
            self.pending = try self.encoder.takeOutput(0);
            try self.drain(sink);
        }

        fn drain(self: *Self, sink: byte_sink.Sink) Error!void {
            try transport.drain(sink, self.output_offset, self.max_output_len, &self.output_written, &self.pending);
        }

        fn validateScratch(self: *const Self) Error!void {
            if (overlaps(std.mem.asBytes(self), self.scratch)) return error.InvalidBlockPlan;
            // The source callback writes this span before the encoder reads it.
            try step_borrows.validate(&self.encoder, &.{}, self.scratch);
        }

        fn admit(self: *const Self, sink: byte_sink.Sink) Error!void {
            try self.validateScratch();
            if (sink.max_write_size == 0) return error.SinkWriteFailed;
        }
    };
}
