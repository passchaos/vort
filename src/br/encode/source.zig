//! Drive a Brotli stream from caller-owned sources to a resumable byte sink.
const std = @import("std");
const count = @import("../../core.zig").stream_count;
const byte_source = @import("../../io/source.zig");
const byte_sink = @import("../../io/sink.zig");
const step_borrows = @import("../incremental/stored/step_borrows.zig");
const overlaps = @import("../encoder/hq_codec/alias.zig").overlaps;

const SourceRange = struct {
    offset: u64 = 0,
    /// Null admits the remaining bytes in the source.
    len: ?u64 = null,
};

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
    buffered_input: usize,
    pending_output: usize,
    done: bool,
};

const InputKind = enum { plaintext, metadata };
const ActiveInput = struct {
    kind: InputKind,
    source: byte_source.Source,
    start: u64,
    end: u64,
    next: u64,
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
        pub const InputRange = SourceRange;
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

        fn writeInput(self: *Self, kind: InputKind, source: byte_source.Source, range: InputRange, sink: byte_sink.Sink) Error!void {
            if (self.state != .ready and self.state != .input) return error.InvalidStreamState;
            const end = if (range.len) |len| try count.add(range.offset, len) else source.len;
            if (end < range.offset or end > source.len) return error.TruncatedFrame;
            try self.admit(sink);
            if (self.state == .ready) {
                const len = end - range.offset;
                switch (kind) {
                    .plaintext => {
                        const total = try count.add(self.encoder.snapshot().input_read, len);
                        if (total > self.encoder.options.max_input_len) return error.OutputLimitExceeded;
                        _ = try count.add(self.encoder.options.stream_offset, total);
                    },
                    .metadata => {
                        _ = try count.add(self.metadata_read, len);
                        try self.encoder.beginMetadata(std.math.cast(usize, len) orelse return error.InvalidBlockPlan);
                    },
                }
                self.state = .{ .input = .{ .kind = kind, .source = source, .start = range.offset, .end = end, .next = range.offset } };
            } else {
                const active = &self.state.input;
                if (active.kind != kind or active.start != range.offset or active.end != end or
                    active.source.len != source.len or active.source.context != source.context or
                    active.source.read_at != source.read_at) return error.InvalidStreamState;
            }

            try self.driveInput(kind, source, sink);
            self.state = .ready;
        }

        fn driveInput(self: *Self, kind: InputKind, source: byte_source.Source, sink: byte_sink.Sink) Error!void {
            while (true) {
                try self.publish(sink);
                if (kind == .metadata and !self.encoder.snapshot().metadata_pending) return;
                const active = &self.state.input;
                if (self.input_start == self.input_end and active.next != active.end) try self.read(source, active);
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
                                    if (active.next == active.end) return;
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

        fn read(self: *Self, source: byte_source.Source, active: *ActiveInput) Error!void {
            if (source.max_read_size == 0) return error.SourceReadFailed;
            const size = count.bounded(active.end - active.next, @min(self.scratch.len, source.max_read_size));
            const n = try source.read_at(source.context, active.next, self.scratch[0..size]);
            if (n == 0) return error.TruncatedFrame;
            if (n > size) return error.SourceReadFailed;
            active.next += n;
            self.input_start = 0;
            self.input_end = n;
        }

        fn publish(self: *Self, sink: byte_sink.Sink) Error!void {
            // A metadata span may point into input scratch. Keep it live and
            // unchanged until delivery, just like a span from the codec.
            try self.drain(sink);
            self.pending = try self.encoder.takeOutput(0);
            try self.drain(sink);
        }

        fn drain(self: *Self, sink: byte_sink.Sink) Error!void {
            while (self.pending.len != 0) {
                const left = self.max_output_len - self.output_written;
                if (left == 0) return error.OutputLimitExceeded;
                const offset = try count.add(self.output_offset, self.output_written);
                const size = count.bounded(@min(left, std.math.maxInt(u64) - offset), @min(sink.max_write_size, self.pending.len));
                if (size == 0) return error.IntegerOverflow;
                const n = try sink.write_at(sink.context, offset, self.pending[0..size]);
                if (n == 0 or n > size) return error.SinkWriteFailed;
                self.output_written += n;
                self.pending = self.pending[n..];
            }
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
