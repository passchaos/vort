//! Keep ranged source reads and sink acknowledgments independent of codec state.
const std = @import("std");
const source_api = @import("source.zig");
const sink_api = @import("sink.zig");
const count = @import("../core.zig").stream_count;

pub const InputRange = struct {
    offset: u64 = 0,
    /// Null admits the remaining bytes in the source.
    len: ?u64 = null,
};

pub const Input = struct {
    source: source_api.Source,
    start: u64,
    end: u64,
    next: u64,

    pub fn init(source: source_api.Source, range: InputRange) source_api.Error!Input {
        const end = if (range.len) |len| try count.add(range.offset, len) else source.len;
        if (end < range.offset or end > source.len) return error.TruncatedFrame;
        return .{ .source = source, .start = range.offset, .end = end, .next = range.offset };
    }

    pub fn matches(self: Input, candidate: Input) bool {
        return self.start == candidate.start and self.end == candidate.end and
            self.source.len == candidate.source.len and self.source.context == candidate.source.context and
            self.source.read_at == candidate.source.read_at;
    }

    /// Refill an exhausted scratch buffer. Commit only the accepted callback
    /// count so the same offset can be retried after a failed read.
    pub fn read(self: *Input, source: source_api.Source, scratch: []u8) source_api.Error!usize {
        if (source.max_read_size == 0) return error.SourceReadFailed;
        std.debug.assert(self.next < self.end and scratch.len != 0);
        const size = count.bounded(self.end - self.next, @min(scratch.len, source.max_read_size));
        const n = try source.read_at(source.context, self.next, scratch[0..size]);
        if (n == 0) return error.TruncatedFrame;
        if (n > size) return error.SourceReadFailed;
        self.next += n;
        return n;
    }
};

/// Keep the unacknowledged suffix live across short writes and errors.
pub fn drain(sink: sink_api.Sink, base: u64, limit: u64, written: *u64, pending: *[]const u8) (sink_api.Error || error{OutputLimitExceeded})!void {
    std.debug.assert(sink.max_write_size != 0);
    while (pending.len != 0) {
        const left = limit - written.*;
        if (left == 0) return error.OutputLimitExceeded;
        const offset = try count.add(base, written.*);
        const size = count.bounded(@min(left, std.math.maxInt(u64) - offset), @min(sink.max_write_size, pending.len));
        if (size == 0) return error.IntegerOverflow;
        const n = try sink.write_at(sink.context, offset, pending.*[0..size]);
        if (n == 0 or n > size) return error.SinkWriteFailed;
        written.* += n;
        pending.* = pending.*[n..];
    }
}
