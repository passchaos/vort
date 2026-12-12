//! Source-to-sink encoding for ordinary Zstd data frames.
const std = @import("std");
const count = @import("../../core.zig").stream_count;
const byte_source = @import("../../io/source.zig");
const byte_sink = @import("../../io/sink.zig");
const transport = @import("../../io/encode_source.zig");
const TrackedAllocator = @import("../../io/requested_heap_budget/state.zig").State;
const Admission = @import("../incremental/encoder/step_borrows.zig").Admission;
const overlaps = @import("../decode/stable_output.zig").overlaps;

pub fn Encoder(comptime Incremental: type, comptime FrameOptions: type, comptime Dictionary: type) type {
    return struct {
        const Self = @This();
        pub const Error = Incremental.Error || byte_source.Error || byte_sink.Error;
        pub const InputRange = transport.InputRange;
        pub const Options = struct {
            encode: FrameOptions = .{ .include_content_size = false },
            expected_input_len: ?u64 = null,
            dictionary: ?Dictionary = null,
            output_offset: u64 = 0,
            max_output_len: u64 = std.math.maxInt(u64),
        };
        pub const Snapshot = struct {
            input_read: u64,
            frame_input: u64,
            encoded_output: u64,
            output_written: u64,
            buffered_input: usize,
            pending_output: usize,
            frame_count: u64,
            done: bool,
        };
        pub const Result = struct {
            input_read: u64,
            output_written: u64,
            next_output_offset: u64,
            frame_count: u64,
        };

        const State = union(enum) { ready, input: transport.Input, flushing, finishing, done };

        encoder: Incremental,
        scratch: []u8,
        output_offset: u64,
        max_output_len: u64,
        state: State = .ready,
        input_start: usize = 0,
        input_end: usize = 0,
        pending: []const u8 = &.{},
        output_written: u64 = 0,

        pub fn init(allocator: std.mem.Allocator, options: Options, input_scratch: []u8) Error!Self {
            if (input_scratch.len == 0) return error.OutputTooSmall;
            // Check external borrows before initialization can publish to a profile.
            var admission = try Admission.init(&.{}, input_scratch, options.encode);
            if (TrackedAllocator.fromAllocator(allocator)) |budget| {
                if (budget.profile) |profile| try admission.observer(std.mem.asBytes(profile));
                try admission.owned(std.mem.asBytes(budget));
            }
            if (options.dictionary) |dictionary| try admission.dictionary(dictionary);

            var self: Self = .{
                .encoder = if (options.dictionary) |dict|
                    if (options.expected_input_len) |size|
                        try Incremental.initExactSizeWithPresetDictionary(allocator, options.encode, size, dict)
                    else
                        try Incremental.initWithPresetDictionary(allocator, options.encode, dict)
                else if (options.expected_input_len) |size|
                    try Incremental.initExactSize(allocator, options.encode, size)
                else
                    try Incremental.init(allocator, options.encode),
                .scratch = input_scratch,
                .output_offset = options.output_offset,
                .max_output_len = options.max_output_len,
            };
            errdefer self.encoder.deinit();
            try self.validateScratch();
            return self;
        }

        pub fn deinit(self: *Self) void {
            self.encoder.deinit();
            self.* = undefined;
        }

        pub fn snapshot(self: *const Self) Snapshot {
            const frame = self.encoder.snapshot();
            return .{
                .input_read = frame.input_read,
                .frame_input = frame.frame_input,
                .encoded_output = frame.output_written,
                .output_written = self.output_written,
                .buffered_input = self.input_end - self.input_start,
                .pending_output = self.pending.len + frame.pending_output,
                .frame_count = frame.frame_count,
                .done = self.state == .done,
            };
        }

        /// Accept a range without closing the frame. On a callback error,
        /// retry the same source and range on this encoder.
        pub fn writeSource(self: *Self, source: byte_source.Source, range: InputRange, sink: byte_sink.Sink) Error!void {
            if (self.state != .ready and self.state != .input) return error.InvalidStreamState;
            const input = try transport.Input.init(source, range);
            try self.admit(sink);
            if (self.state == .ready) {
                const size = input.end - input.start;
                const frame_end = try count.add(self.encoder.total_input, size);
                if (self.encoder.expected_input_len) |expected|
                    if (frame_end > expected) return error.SizeMismatch;
                _ = try count.add(self.encoder.stream_input, size);
                self.state = .{ .input = input };
            } else if (!self.state.input.matches(input)) return error.InvalidStreamState;

            while (true) {
                try self.publish(sink);
                const active = &self.state.input;
                if (self.input_start == self.input_end and active.next != active.end) {
                    self.input_end = try active.read(source, self.scratch);
                    self.input_start = 0;
                }
                const bytes = self.scratch[self.input_start..self.input_end];
                switch (self.encoder.stepDetailed(bytes, &.{})) {
                    .failure => |failure| {
                        self.input_start += failure.progress.input_read;
                        return failure.err;
                    },
                    .result => |stepped| {
                        self.input_start += stepped.progress.input_read;
                        if (stepped.status == .need_input and self.input_start == self.input_end) {
                            if (active.next == active.end) break;
                            continue;
                        }
                        if (stepped.status != .need_output or self.encoder.pendingOutputLen() == 0)
                            return error.InvalidStreamState;
                    },
                }
            }
            self.state = .ready;
        }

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

        /// Complete a frame after all its wire bytes have been acknowledged.
        /// The caller controls final sink length separately.
        pub fn finish(self: *Self, sink: byte_sink.Sink) Error!Result {
            if (self.state != .done) {
                if (self.state != .ready and self.state != .finishing) return error.InvalidStreamState;
                try self.admit(sink);
                if (self.state == .ready) {
                    if (self.encoder.expected_input_len) |expected|
                        if (self.encoder.total_input != expected) return error.SizeMismatch;
                    self.encoder.finish();
                    self.state = .finishing;
                }
                try self.driveControl(sink);
                self.state = .done;
            }
            return .{
                .input_read = self.encoder.stream_input,
                .output_written = self.output_written,
                .next_output_offset = try count.add(self.output_offset, self.output_written),
                .frame_count = self.encoder.frame_count,
            };
        }

        /// Reuse the codec workspace after a fully delivered frame.
        pub fn nextFrame(self: *Self, options: FrameOptions, expected_input_len: ?u64, dictionary: ?Dictionary) Error!void {
            if (self.state != .done) return error.InvalidStreamState;
            if (overlaps(std.mem.asBytes(self), self.scratch)) return error.InvalidBlockPlan;
            try self.encoder.validateNextFrameSourceScratch(options, dictionary, self.scratch);
            if (dictionary) |dict| {
                if (expected_input_len) |size| {
                    try self.encoder.nextFrameExactSizeWithPresetDictionary(options, size, dict);
                } else try self.encoder.nextFrameWithPresetDictionary(options, dict);
            } else if (expected_input_len) |size| {
                try self.encoder.nextFrameExactSize(options, size);
            } else try self.encoder.nextFrame(options);
            self.state = .ready;
        }

        fn driveControl(self: *Self, sink: byte_sink.Sink) Error!void {
            while (true) {
                try self.publish(sink);
                switch ((try self.encoder.step(&.{}, &.{})).status) {
                    .need_input => if (self.state == .flushing) return else return error.InvalidStreamState,
                    .done => if (self.state == .finishing) return else return error.InvalidStreamState,
                    .need_output => if (self.encoder.pendingOutputLen() == 0) return error.InvalidStreamState,
                }
            }
        }

        fn publish(self: *Self, sink: byte_sink.Sink) Error!void {
            try transport.drain(sink, self.output_offset, self.max_output_len, &self.output_written, &self.pending);
            self.pending = try self.encoder.takeOutput(0);
            try transport.drain(sink, self.output_offset, self.max_output_len, &self.output_written, &self.pending);
        }

        fn validateScratch(self: *const Self) Error!void {
            if (overlaps(std.mem.asBytes(self), self.scratch)) return error.InvalidBlockPlan;
            try self.encoder.validateSourceScratch(self.scratch);
        }

        fn admit(self: *const Self, sink: byte_sink.Sink) Error!void {
            try self.validateScratch();
            if (sink.max_write_size == 0) return error.SinkWriteFailed;
        }
    };
}
