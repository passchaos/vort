//! Resumable raw Inflate over caller-owned source, sink and history storage.
const std = @import("std");
const core = @import("../../core.zig");
const byte_source = @import("../../io/source.zig");
const byte_sink = @import("../../io/sink.zig");
const overlaps = @import("../decoder/output_alias.zig").overlaps;
const Count = core.StreamCount;
const count = core.stream_count;
const SourceOptions = struct {
    input_offset: u64 = 0,
    /// Available source span beginning at input_offset. Null uses the source end.
    input_len: ?u64 = null,
    output_offset: u64 = 0,
    max_output_len: Count = std.math.maxInt(Count),
    expected_output_len: ?Count = null,
    /// Additional match-distance restriction within the physical format window.
    max_distance: ?usize = null,
};

const SourceResult = struct {
    input_read: Count,
    output_written: Count,
    next_input_offset: u64,
    next_output_offset: u64,
};

const SourceSnapshot = struct {
    /// Bytes accepted by Inflate, including any whole-byte lookahead.
    input_read: Count,
    decoded_output: Count,
    output_written: Count,
    buffered_input: usize,
    pending_output: usize,
    done: bool,
};

pub fn Decoder(comptime Raw: type) type {
    return struct {
        const Self = @This();
        pub const Error = Raw.Error || byte_source.Error || byte_sink.Error;
        pub const Options = SourceOptions;
        pub const Result = SourceResult;
        pub const Snapshot = SourceSnapshot;

        options: Options,
        raw: Raw,
        input_scratch: []u8,
        input_start: usize = 0,
        input_end: usize = 0,
        source_end: ?u64 = null,
        pending: []const u8 = &.{},
        written: Count = 0,
        need_input: bool = true,
        frame_bytes: ?Count = null,
        completed: ?Result = null,
        failure: ?Error = null,

        pub fn init(options: Options, history: []u8, input_scratch: []u8) Error!Self {
            return initWithDictionary(options, history, input_scratch, "");
        }

        pub fn initWithDictionary(options: Options, history: []u8, input_scratch: []u8, dictionary: []const u8) Error!Self {
            if (input_scratch.len == 0 or history.len < Raw.required_history_len) return error.OutputTooSmall;
            if (overlaps(history, input_scratch)) return error.InvalidBlockPlan;
            if (options.input_len) |len| _ = try absolute(options.input_offset, len);
            const max_distance = options.max_distance orelse Raw.required_history_len;
            if (max_distance > Raw.required_history_len) return error.InvalidBlockPlan;
            if (options.expected_output_len) |len| {
                if (len > options.max_output_len) return error.InvalidBlockPlan;
                _ = try absolute(options.output_offset, len);
            }
            const raw = try Raw.initWithDictionary(.{
                .allow_trailing_data = true,
                .max_output_len = options.max_output_len,
                .expected_output_len = options.expected_output_len,
                .max_distance = max_distance,
            }, history, dictionary);
            return .{ .options = options, .raw = raw, .input_scratch = input_scratch };
        }

        pub fn snapshot(self: *const Self) Snapshot {
            return .{
                .input_read = self.raw.total_input,
                .decoded_output = self.raw.total_output,
                .output_written = self.written,
                .buffered_input = self.input_end - self.input_start,
                .pending_output = self.pending.len,
                .done = self.completed != null,
            };
        }

        /// Decode a single raw stream. Retry source or sink failures with the
        /// same stable input and destination offsets. The returned offsets
        /// delimit the stream and its delivered output for the caller.
        pub fn pump(self: *Self, source: byte_source.Source, sink: byte_sink.Sink) Error!Result {
            if (self.completed) |result| return result;
            if (self.failure) |err| return err;
            const receiver = std.mem.asBytes(self);
            if (overlaps(receiver, self.input_scratch) or overlaps(receiver, self.raw.history))
                return error.InvalidBlockPlan;
            if (sink.max_write_size == 0) return error.SinkWriteFailed;
            if (self.source_end == null) {
                const end = if (self.options.input_len) |len|
                    try absolute(self.options.input_offset, len)
                else
                    source.len;
                if (end < self.options.input_offset or end > source.len) return error.TruncatedFrame;
                if (source.max_read_size == 0) return error.SourceReadFailed;
                self.source_end = end;
            }
            while (true) {
                if (self.pending.len != 0) try self.drain(sink);
                if (self.frame_bytes) |input_read| {
                    const result: Result = .{
                        .input_read = input_read,
                        .output_written = self.written,
                        .next_input_offset = try absolute(self.options.input_offset, input_read),
                        .next_output_offset = try absolute(self.options.output_offset, self.written),
                    };
                    self.completed = result;
                    return result;
                }
                if (self.need_input and self.input_start == self.input_end)
                    try self.read(source, self.source_end.?);
                const offered = self.input_scratch[self.input_start..self.input_end];
                const prior_input = self.raw.total_input;
                const stepped = self.raw.stepBorrowed(offered, self.raw.history.len) catch |err| {
                    self.input_start += @intCast(self.raw.total_input - prior_input);
                    return self.reject(err);
                };
                self.input_start += stepped.progress.input_read;
                self.pending = stepped.output;
                self.need_input = stepped.status == .need_input;
                if (stepped.status == .done) {
                    var suffix: [8]u8 = undefined;
                    const trailing = self.raw.copyTrailingInput(&suffix) catch |err| return self.reject(err);
                    self.frame_bytes = self.raw.total_input - count.fromLocal(trailing.len);
                } else if (stepped.progress.input_read == 0 and stepped.progress.output_written == 0 and
                    (!self.need_input or self.input_start != self.input_end))
                {
                    return self.reject(error.InvalidStreamState);
                }
            }
        }

        fn read(self: *Self, source: byte_source.Source, end: u64) Error!void {
            if (source.max_read_size == 0) return error.SourceReadFailed;
            const offset = try absolute(self.options.input_offset, self.raw.total_input);
            const limit = @min(source.len, end);
            if (offset >= limit) return self.reject(error.TruncatedFrame);
            const size = count.bounded(limit - offset, @min(self.input_scratch.len, source.max_read_size));
            const n = try source.read_at(source.context, offset, self.input_scratch[0..size]);
            if (n == 0) return self.reject(error.TruncatedFrame);
            if (n > size) return error.SourceReadFailed;
            self.input_start = 0;
            self.input_end = n;
            self.need_input = false;
        }

        fn drain(self: *Self, sink: byte_sink.Sink) Error!void {
            while (self.pending.len != 0) {
                const offset = try absolute(self.options.output_offset, self.written);
                const size = count.bounded(std.math.maxInt(u64) - offset, @min(self.pending.len, sink.max_write_size));
                if (size == 0) return self.reject(error.IntegerOverflow);
                const n = try sink.write_at(sink.context, offset, self.pending[0..size]);
                if (n == 0 or n > size) return error.SinkWriteFailed;
                self.written = try count.addLocal(self.written, n);
                self.pending = self.pending[n..];
            }
        }

        fn reject(self: *Self, err: Error) Error {
            self.failure = err;
            return err;
        }
    };
}

fn absolute(base: u64, relative: u64) error{IntegerOverflow}!u64 {
    return std.math.add(u64, base, relative) catch error.IntegerOverflow;
}
