//! Resumable Inflate over caller-owned source, sink and history storage.
const std = @import("std");
const core = @import("../../core.zig");
const byte_source = @import("../../io/source.zig");
const byte_sink = @import("../../io/sink.zig");
const overlaps = @import("../decoder/output_alias.zig").overlaps;
const Count = core.StreamCount;
const count = core.stream_count;
const PumpError = core.Error || byte_source.Error || byte_sink.Error;

/// Compressed source range and destination position for one decode operation.
pub const RangeOptions = struct {
    input_offset: u64 = 0,
    input_len: ?u64 = null,
    output_offset: u64 = 0,
};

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
        transport: Transport = .{},

        pub fn init(options: Options, history: []u8, input_scratch: []u8) Error!Self {
            return initWithDictionary(options, history, input_scratch, "");
        }

        pub fn initWithDictionary(options: Options, history: []u8, input_scratch: []u8, dictionary: []const u8) Error!Self {
            if (history.len < Raw.required_history_len) return error.OutputTooSmall;
            try validateStorage(rangeOptions(options), history, input_scratch, options.expected_output_len, options.max_output_len);
            const max_distance = options.max_distance orelse Raw.required_history_len;
            if (max_distance > Raw.required_history_len) return error.InvalidBlockPlan;
            const raw = try Raw.initWithDictionary(.{
                .allow_trailing_data = true,
                .max_output_len = options.max_output_len,
                .expected_output_len = options.expected_output_len,
                .max_distance = max_distance,
            }, history, dictionary);
            return .{ .options = options, .raw = raw, .input_scratch = input_scratch };
        }

        pub fn snapshot(self: *const Self) Snapshot {
            return self.transport.snapshot(&self.raw);
        }

        /// Decode a single raw stream. Retry source or sink failures with the
        /// same stable input and destination offsets. The returned offsets
        /// delimit the stream and its delivered output for the caller.
        pub fn pump(self: *Self, source: byte_source.Source, sink: byte_sink.Sink) Error!Result {
            return self.transport.pump(false, &self.raw, std.mem.asBytes(self), rangeOptions(self.options), self.input_scratch, self.raw.history, source, sink);
        }
    };
}

pub fn WrappedDecoder(comptime Wrapped: type) type {
    const WrappedOptions = struct {
        input_offset: u64 = 0,
        input_len: ?u64 = null,
        output_offset: u64 = 0,
        decode: Wrapped.Options = .{ .allow_trailing_data = true },
    };
    return struct {
        const Self = @This();
        pub const Error = Wrapped.Error || byte_source.Error || byte_sink.Error;
        pub const Options = WrappedOptions;
        pub const Result = SourceResult;
        pub const Snapshot = SourceSnapshot;

        decoder: Wrapped,
        range: RangeOptions,
        input_scratch: []u8,
        transport: Transport = .{},

        pub fn init(options: Options, history: []u8, input_scratch: []u8) Error!Self {
            const decoder = try Wrapped.init(options.decode, history);
            return initFromDecoder(rangeOptions(options), decoder, input_scratch);
        }

        /// Adopt a fresh wrapper, including its borrowed dictionary settings.
        pub fn initFromDecoder(options: RangeOptions, decoder: Wrapped, input_scratch: []u8) Error!Self {
            if (decoder.phase != .header or decoder.total_input != 0 or decoder.total_output != 0 or decoder.input_finished)
                return error.InvalidStreamState;
            if (decoder.raw.history.len == 0) return error.OutputTooSmall;
            try validateStorage(options, decoder.raw.history, input_scratch, decoder.options.expected_output_len, decoder.options.max_output_len);
            if (@hasDecl(Wrapped, "validateSourceBorrows")) try decoder.validateSourceBorrows("", input_scratch);
            return .{ .decoder = decoder, .range = options, .input_scratch = input_scratch };
        }

        pub fn snapshot(self: *const Self) Snapshot {
            return self.transport.snapshot(&self.decoder);
        }

        pub fn requiredDictionaryId(self: *const Self) ?u32 {
            if (self.transport.failure != null) return null;
            return if (@hasDecl(Wrapped, "requiredDictionaryId")) self.decoder.requiredDictionaryId() else null;
        }

        /// Resolve a pending zlib dictionary request. A mismatched dictionary
        /// leaves that request pending and preserves the buffered input.
        pub fn provideDictionary(self: *Self, dictionary: []const u8) Error!void {
            if (comptime !@hasDecl(Wrapped, "provideDictionary")) return error.InvalidStreamState;
            if (self.transport.failure) |err| return err;
            if (overlaps(std.mem.asBytes(self), dictionary)) return error.InvalidBlockPlan;
            try self.decoder.provideDictionary(dictionary);
        }

        pub fn pump(self: *Self, source: byte_source.Source, sink: byte_sink.Sink) Error!Result {
            return self.transport.pump(true, &self.decoder, std.mem.asBytes(self), self.range, self.input_scratch, self.decoder.raw.history, source, sink);
        }
    };
}

const Transport = struct {
    input_start: usize = 0,
    input_end: usize = 0,
    source_end: ?u64 = null,
    pending: []const u8 = &.{},
    written: Count = 0,
    need_input: bool = true,
    frame_bytes: ?Count = null,
    completed: ?SourceResult = null,
    failure: ?PumpError = null,

    fn snapshot(self: *const Transport, decoder: anytype) SourceSnapshot {
        return .{
            .input_read = decoder.total_input,
            .decoded_output = decoder.total_output,
            .output_written = self.written,
            .buffered_input = self.input_end - self.input_start,
            .pending_output = self.pending.len,
            .done = self.completed != null,
        };
    }

    fn pump(self: *Transport, comptime wrapped: bool, decoder: anytype, receiver: []const u8, range: RangeOptions, scratch: []u8, history: []u8, source: byte_source.Source, sink: byte_sink.Sink) PumpError!SourceResult {
        if (self.completed) |result| return result;
        if (self.failure) |err| return err;
        if (overlaps(receiver, scratch) or overlaps(receiver, history)) return error.InvalidBlockPlan;
        if (@hasDecl(@TypeOf(decoder.*), "validateSourceBorrows")) try decoder.validateSourceBorrows(receiver, scratch);
        if (sink.max_write_size == 0) return error.SinkWriteFailed;
        if (self.source_end == null) {
            const end = if (range.input_len) |len| try absolute(range.input_offset, len) else source.len;
            if (end < range.input_offset or end > source.len) return error.TruncatedFrame;
            if (source.max_read_size == 0) return error.SourceReadFailed;
            self.source_end = end;
        }
        const end = self.source_end.?;
        while (true) {
            if (self.pending.len != 0) try self.drain(sink, range.output_offset);
            if (self.frame_bytes) |input_read| {
                const result: SourceResult = .{
                    .input_read = input_read,
                    .output_written = self.written,
                    .next_input_offset = try absolute(range.input_offset, input_read),
                    .next_output_offset = try absolute(range.output_offset, self.written),
                };
                self.completed = result;
                return result;
            }
            if (self.need_input and self.input_start == self.input_end) {
                const offset = try absolute(range.input_offset, decoder.total_input);
                if (offset == end) {
                    if (comptime !wrapped) return self.reject(error.TruncatedFrame);
                    decoder.finish() catch |err| return self.rejectDecode(err);
                    try self.finishFrame(wrapped, decoder, range.input_offset);
                    continue;
                }
                try self.read(source, scratch, offset, end);
            }

            const prior_input = decoder.total_input;
            const stepped = decoder.stepBorrowed(scratch[self.input_start..self.input_end], history.len) catch |err| {
                self.input_start += @intCast(decoder.total_input - prior_input);
                return self.rejectDecode(err);
            };
            self.input_start += stepped.progress.input_read;
            self.need_input = stepped.status == .need_input;
            if (stepped.status == .done) {
                try self.finishFrame(wrapped, decoder, range.input_offset);
            } else if (stepped.progress.input_read == 0 and stepped.progress.output_written == 0 and
                (!self.need_input or self.input_start != self.input_end))
            {
                return self.reject(error.InvalidStreamState);
            }
            self.pending = stepped.output;
        }
    }

    fn finishFrame(self: *Transport, comptime wrapped: bool, decoder: anytype, input_offset: u64) PumpError!void {
        var suffix: [8]u8 = undefined;
        const trailing = if (wrapped) decoder.trailingPrefix() else decoder.copyTrailingInput(&suffix) catch |err| return self.reject(err);
        const frame_bytes = decoder.total_input - count.fromLocal(trailing.len);
        if (wrapped and !decoder.options.allow_trailing_data and
            try absolute(input_offset, frame_bytes) != self.source_end.?)
            return self.reject(error.TrailingData);
        self.frame_bytes = frame_bytes;
    }

    fn read(self: *Transport, source: byte_source.Source, scratch: []u8, offset: u64, end: u64) PumpError!void {
        if (source.max_read_size == 0) return error.SourceReadFailed;
        const limit = @min(source.len, end);
        if (offset >= limit) return self.reject(error.TruncatedFrame);
        const size = count.bounded(limit - offset, @min(scratch.len, source.max_read_size));
        const n = try source.read_at(source.context, offset, scratch[0..size]);
        if (n == 0) return self.reject(error.TruncatedFrame);
        if (n > size) return error.SourceReadFailed;
        self.input_start = 0;
        self.input_end = n;
        self.need_input = false;
    }

    fn drain(self: *Transport, sink: byte_sink.Sink, output_offset: u64) PumpError!void {
        while (self.pending.len != 0) {
            const offset = try absolute(output_offset, self.written);
            const size = count.bounded(std.math.maxInt(u64) - offset, @min(self.pending.len, sink.max_write_size));
            if (size == 0) return self.reject(error.IntegerOverflow);
            const n = try sink.write_at(sink.context, offset, self.pending[0..size]);
            if (n == 0 or n > size) return error.SinkWriteFailed;
            self.written = try count.addLocal(self.written, n);
            self.pending = self.pending[n..];
        }
    }

    fn rejectDecode(self: *Transport, err: PumpError) PumpError {
        if (err == error.NeedDictionary) return err;
        return self.reject(err);
    }

    fn reject(self: *Transport, err: PumpError) PumpError {
        self.failure = err;
        return err;
    }
};

fn rangeOptions(options: anytype) RangeOptions {
    return .{ .input_offset = options.input_offset, .input_len = options.input_len, .output_offset = options.output_offset };
}

fn validateStorage(options: RangeOptions, history: []u8, input_scratch: []u8, expected_output_len: ?Count, max_output_len: Count) PumpError!void {
    if (input_scratch.len == 0) return error.OutputTooSmall;
    if (overlaps(history, input_scratch)) return error.InvalidBlockPlan;
    if (options.input_len) |len| _ = try absolute(options.input_offset, len);
    if (expected_output_len) |len| {
        if (len > max_output_len) return error.InvalidBlockPlan;
        _ = try absolute(options.output_offset, len);
    }
}

fn absolute(base: u64, relative: u64) error{IntegerOverflow}!u64 {
    return std.math.add(u64, base, relative) catch error.IntegerOverflow;
}
