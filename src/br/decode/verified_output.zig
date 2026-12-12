//! Stage one Brotli stream until its final structure and extent are verified.
const std = @import("std");
const core = @import("../../core.zig");
const byte_sink = @import("../../io/sink.zig");

pub const VerifiedOutput = struct {
    scratch: []u8,
    staged_len: usize = 0,
    published_len: usize = 0,
    required_len: ?core.StreamCount = null,

    /// Keep the staged prefix while the transport holds any oversized span.
    /// The replacement may overlap the old scratch.
    pub fn replace(self: *VerifiedOutput, scratch: []u8) error{OutputTooSmall}!void {
        if (scratch.len < self.staged_len) return error.OutputTooSmall;
        @memmove(scratch[0..self.staged_len], self.scratch[0..self.staged_len]);
        self.scratch = scratch;
        if (self.required_len) |needed| {
            if (scratch.len >= needed) self.required_len = null;
        }
    }

    pub fn publish(self: *VerifiedOutput, sink: byte_sink.Sink, output_offset: u64) error{SinkWriteFailed}!void {
        // The transport has already checked output_offset + staged_len.
        while (self.published_len < self.staged_len) {
            const remaining = self.scratch[self.published_len..self.staged_len];
            const size = @min(remaining.len, sink.max_write_size);
            if (size == 0) return error.SinkWriteFailed;
            const written = try sink.write_at(sink.context, output_offset + self.published_len, remaining[0..size]);
            if (written == 0 or written > size) return error.SinkWriteFailed;
            self.published_len += written;
        }
    }
};

pub const StagingSink = struct {
    output: *VerifiedOutput,
    output_offset: u64,

    pub fn sink(self: *StagingSink) byte_sink.Sink {
        return .{
            .context = self,
            .write_at = writeAt,
            .set_len = setLen,
            .max_write_size = std.math.maxInt(usize),
        };
    }

    fn writeAt(raw: *anyopaque, offset: u64, input: []const u8) error{SinkWriteFailed}!usize {
        const self: *StagingSink = @ptrCast(@alignCast(raw));
        const start = self.output.staged_len;
        std.debug.assert(offset == self.output_offset + start);
        if (input.len > self.output.scratch.len - start) {
            // Transport bounds the span by the remaining u64 output address.
            self.output.required_len = core.stream_count.fromLocal(start) + core.stream_count.fromLocal(input.len);
            return error.SinkWriteFailed;
        }
        @memcpy(self.output.scratch[start..][0..input.len], input);
        self.output.staged_len += input.len;
        return input.len;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }
};
