//! Drive one incremental decoder that publishes borrowed output spans.
const std = @import("std");
const core = @import("../core.zig");
const byte_source = @import("source.zig");
const byte_sink = @import("sink.zig");
const Count = core.StreamCount;
const count = core.stream_count;

pub const RangeOptions = struct {
    input_offset: u64 = 0,
    input_len: ?u64 = null,
    output_offset: u64 = 0,
};

pub const Result = struct {
    /// Compressed bytes belonging to the completed stream or member sequence.
    input_read: Count,
    output_written: Count,
    next_input_offset: u64,
    next_output_offset: u64,
};

pub const Snapshot = struct {
    /// Bytes accepted by the codec, including any whole-byte lookahead.
    input_read: Count,
    decoded_output: Count,
    output_written: Count,
    buffered_input: usize,
    pending_output: usize,
    done: bool,
};

pub fn Transport(comptime Driver: type) type {
    const tail_capacity = if (@hasDecl(Driver, "tail_capacity")) Driver.tail_capacity else 0;
    const CarriedInput = if (tail_capacity == 0) void else struct {
        bytes: [tail_capacity]u8 = undefined,
        start: usize = 0,
        end: usize = 0,
    };
    return struct {
        const Self = @This();
        pub const Error = Driver.Decoder.Error || byte_source.Error || byte_sink.Error;
        pub const Boundary = if (@hasDecl(Driver, "Boundary")) Driver.Boundary else enum { next };

        input_start: usize = 0,
        input_end: usize = 0,
        carried: CarriedInput = if (tail_capacity == 0) {} else .{},
        source_end: ?u64 = null,
        pending: []const u8 = &.{},
        written: Count = 0,
        need_input: bool = true,
        boundary_pending: ?Boundary = null,
        frame_bytes: ?Count = null,
        completed: ?Result = null,
        failure: ?Error = null,

        pub fn snapshot(self: *const Self, decoder: *const Driver.Decoder) Snapshot {
            return .{
                .input_read = Driver.inputRead(decoder),
                .decoded_output = Driver.decodedOutput(decoder),
                .output_written = self.written,
                .buffered_input = self.bufferedLen(),
                .pending_output = self.pending.len,
                .done = self.completed != null,
            };
        }

        /// Retain bytes read beyond a completed frame. The decoder's returned
        /// tail precedes the unconsumed carried bytes and the scratch suffix.
        pub fn continueInput(self: *const Self, tail: []const u8) Error!Self {
            if (comptime tail_capacity == 0) @compileError("the driver does not support input handoff");
            if (self.completed == null) return error.InvalidStreamState;
            const remaining = self.carried.bytes[self.carried.start..self.carried.end];
            // While carried input remains, the decoder could only have
            // accepted bytes from that same bounded prefix.
            if (tail.len > tail_capacity - remaining.len) return error.InvalidStreamState;
            var next: Self = .{ .input_start = self.input_start, .input_end = self.input_end };
            @memcpy(next.carried.bytes[0..tail.len], tail);
            @memcpy(next.carried.bytes[tail.len..][0..remaining.len], remaining);
            next.carried.end = tail.len + remaining.len;
            return next;
        }

        fn carriedLen(self: *const Self) usize {
            return if (tail_capacity == 0) 0 else self.carried.end - self.carried.start;
        }

        fn bufferedLen(self: *const Self) usize {
            return self.carriedLen() + (self.input_end - self.input_start);
        }

        fn consumeInput(self: *Self, from_carry: bool, amount: usize) void {
            if (tail_capacity != 0 and from_carry) {
                self.carried.start += amount;
            } else self.input_start += amount;
        }

        /// Pending output is always drained before the codec or input changes.
        pub fn pump(self: *Self, decoder: *Driver.Decoder, receiver: []const u8, range: RangeOptions, scratch: []u8, allow_trailing_data: bool, source: byte_source.Source, sink: byte_sink.Sink, step_context: anytype) Error!Result {
            return (try self.pumpUntil(decoder, receiver, range, scratch, allow_trailing_data, source, sink, step_context, null, null)).?;
        }

        /// Return null after delivering output through a codec boundary. A sink
        /// failure keeps the boundary pending for a pump of the same kind.
        pub fn pumpUntil(self: *Self, decoder: *Driver.Decoder, receiver: []const u8, range: RangeOptions, scratch: []u8, allow_trailing_data: bool, source: byte_source.Source, sink: byte_sink.Sink, step_context: anytype, comptime boundary: ?Boundary, comptime reached_boundary: anytype) Error!?Result {
            if (self.completed) |result| return result;
            if (self.failure) |err| return err;
            if (self.boundary_pending != null and self.boundary_pending != boundary) return error.InvalidStreamState;
            try Driver.admit(decoder, receiver, scratch);
            if (sink.max_write_size == 0) return error.SinkWriteFailed;
            if (self.source_end == null) {
                const end = if (range.input_len) |len| try absolute(range.input_offset, len) else source.len;
                if (end < range.input_offset or end > source.len) return error.TruncatedFrame;
                if (Driver.inputRead(decoder) > end - range.input_offset) return error.TruncatedFrame;
                if (source.max_read_size == 0) return error.SourceReadFailed;
                self.source_end = end;
            }
            const end = self.source_end.?;
            while (true) {
                if (self.pending.len != 0) try self.drain(sink, range.output_offset);
                if (self.boundary_pending != null) {
                    self.boundary_pending = null;
                    return null;
                }
                if (self.frame_bytes) |input_read| {
                    const next_input_offset = try absolute(range.input_offset, input_read);
                    if (!allow_trailing_data and next_input_offset != end) return self.reject(error.TrailingData);
                    const result: Result = .{
                        .input_read = input_read,
                        .output_written = self.written,
                        .next_input_offset = next_input_offset,
                        .next_output_offset = try absolute(range.output_offset, self.written),
                    };
                    self.completed = result;
                    return result;
                }
                const prior_input = Driver.inputRead(decoder);
                if (self.need_input and self.bufferedLen() == 0) {
                    const offset = try absolute(range.input_offset, prior_input);
                    if (offset == end) {
                        Driver.finishAtEnd(decoder) catch |err| return self.rejectDecode(decoder, err);
                        try self.finishFrame(decoder);
                        continue;
                    }
                    try self.read(source, scratch, offset, end);
                }

                const from_carry = self.carriedLen() != 0;
                const input = if (tail_capacity != 0 and from_carry)
                    self.carried.bytes[self.carried.start..self.carried.end]
                else
                    scratch[self.input_start..self.input_end];
                const stepped = Driver.step(decoder, input, step_context) catch |err| {
                    self.consumeInput(from_carry, @intCast(Driver.inputRead(decoder) - prior_input));
                    return self.rejectDecode(decoder, err);
                };
                self.consumeInput(from_carry, stepped.progress.input_read);
                self.pending = stepped.output;
                self.need_input = stepped.status == .need_input;
                if (boundary != null) {
                    if (reached_boundary(decoder, prior_input, stepped)) {
                        self.boundary_pending = boundary;
                        continue;
                    }
                }
                if (stepped.status == .done) {
                    try self.finishFrame(decoder);
                } else if (stepped.progress.input_read == 0 and stepped.progress.output_written == 0 and
                    (!self.need_input or self.bufferedLen() != 0))
                {
                    return self.reject(error.InvalidStreamState);
                }
            }
        }

        fn finishFrame(self: *Self, decoder: *const Driver.Decoder) Error!void {
            const trailing = Driver.trailingLen(decoder) catch |err| return self.reject(err);
            self.frame_bytes = std.math.sub(Count, Driver.inputRead(decoder), count.fromLocal(trailing)) catch
                return self.reject(error.InvalidStreamState);
        }

        pub fn read(self: *Self, source: byte_source.Source, scratch: []u8, offset: u64, end: u64) Error!void {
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

        pub fn drain(self: *Self, sink: byte_sink.Sink, output_offset: u64) Error!void {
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

        fn rejectDecode(self: *Self, decoder: *const Driver.Decoder, err: Driver.Decoder.Error) Error {
            if (Driver.canRetry(decoder, err)) return err;
            return self.reject(err);
        }

        fn reject(self: *Self, err: Error) Error {
            self.failure = err;
            return err;
        }
    };
}

pub fn rangeOptions(options: anytype) RangeOptions {
    return .{ .input_offset = options.input_offset, .input_len = options.input_len, .output_offset = options.output_offset };
}

pub fn absolute(base: u64, relative: u64) error{IntegerOverflow}!u64 {
    return std.math.add(u64, base, relative) catch error.IntegerOverflow;
}
