//! Shared callback schedules and independent Brotli streaming oracle.
const std = @import("std");
const vort = @import("vort");
const br = vort.br;
const libbrotli = @import("libbrotli_runtime.zig");

pub const TakeOutput = *const fn (*anyopaque, *usize) callconv(.c) ?[*]const u8;
const ReferenceStatus = enum(c_int) { failure = 0, success = 1, needs_input = 2, needs_output = 3, _ };

pub const input_offset: u64 = (1 << 32) + 17;
pub const output_offset: u64 = (1 << 33) + 19;
const source_max = 191;
const sink_max = 61;

pub const Schedule = enum {
    bytewise,
    uneven,

    fn readGrant(self: Schedule, index: usize) usize {
        const chunks = [_]usize{ 113, 19, 71, 5, 1, 163, 41 };
        return switch (self) {
            .bytewise => 1,
            .uneven => chunks[index % chunks.len],
        };
    }

    fn writeGrant(self: Schedule, index: usize) usize {
        const chunks = [_]usize{ 17, 1, 29, 7, 3, 37 };
        return switch (self) {
            .bytewise => 1,
            .uneven => chunks[index % chunks.len],
        };
    }
};

pub const Input = struct {
    bytes: []const u8,
    schedule: Schedule,
    fail_at: ?usize,
    failed: bool = false,
    delivered: usize = 0,
    calls: usize = 0,
    attempts: usize = 0,
    short_reads: usize = 0,

    pub fn source(self: *Input) vort.ByteSource {
        return .{
            .context = self,
            .len = input_offset + self.bytes.len,
            .max_read_size = source_max,
            .read_at = readAt,
        };
    }

    fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *Input = @ptrCast(@alignCast(raw));
        self.attempts += 1;
        if (offset != input_offset + self.delivered or output.len == 0 or
            output.len > @min(source_max, self.bytes.len - self.delivered)) return error.SourceReadFailed;
        var count = @min(output.len, self.schedule.readGrant(self.calls));
        if (self.fail_at) |at| {
            if (self.delivered == at) {
                self.failed = true;
                return error.SourceReadFailed;
            }
            count = @min(count, at - self.delivered);
        }
        @memcpy(output[0..count], self.bytes[self.delivered..][0..count]);
        self.delivered += count;
        self.calls += 1;
        self.short_reads += @intFromBool(count < output.len);
        return count;
    }
};

pub const Output = struct {
    expected: []const u8,
    schedule: Schedule,
    fail_at: ?usize,
    input_boundary: ?struct { source: *const Input, len: usize } = null,
    reads_at_first_write: ?usize = null,
    failed: bool = false,
    written: usize = 0,
    calls: usize = 0,
    attempts: usize = 0,
    short_writes: usize = 0,

    pub fn sink(self: *Output) vort.ByteSink {
        return .{
            .context = self,
            .max_write_size = sink_max,
            .write_at = writeAt,
            .set_len = setLen,
        };
    }

    fn writeAt(raw: *anyopaque, offset: u64, input: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(raw));
        self.attempts += 1;
        if (self.input_boundary) |boundary| {
            if (boundary.source.delivered < boundary.len) return error.SinkWriteFailed;
            if (self.reads_at_first_write) |reads| {
                if (boundary.source.attempts != reads) return error.SinkWriteFailed;
            } else {
                self.reads_at_first_write = boundary.source.attempts;
            }
        }
        if (offset != output_offset + self.written or input.len == 0 or
            input.len > @min(sink_max, self.expected.len - self.written)) return error.SinkWriteFailed;
        var count = @min(input.len, self.schedule.writeGrant(self.calls));
        if (self.fail_at) |at| {
            if (self.written == at) {
                self.failed = true;
                return error.SinkWriteFailed;
            }
            count = @min(count, at - self.written);
        }
        if (!std.mem.eql(u8, input[0..count], self.expected[self.written..][0..count]))
            return error.SinkWriteFailed;
        self.written += count;
        self.calls += 1;
        self.short_writes += @intFromBool(count < input.len);
        return count;
    }

    fn setLen(raw: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        const self: *Output = @ptrCast(@alignCast(raw));
        self.attempts += 1;
        return error.SinkWriteFailed;
    }
};

pub const ReferenceResult = struct {
    input_read: usize,
    fetched_suffix: bool,
    output_spans: usize,
};

pub fn decodeReference(
    reference: *const libbrotli.Runtime,
    take_output: TakeOutput,
    bytes: []const u8,
    plain: []const u8,
    schedule: Schedule,
) !ReferenceResult {
    const state = reference.create_decoder(null, null, null) orelse return error.ReferenceDecodeFailed;
    defer reference.destroy_decoder(state);

    var delivered: usize = 0;
    var read_calls: usize = 0;
    var written: usize = 0;
    var output_spans: usize = 0;
    var available_in: usize = 0;
    var next_in = bytes.ptr;
    var status: ReferenceStatus = .needs_input;
    while (true) {
        if (status == .needs_input) {
            if (available_in != 0) return error.ReferenceDecodeProgress;
            if (delivered == bytes.len) return error.ReferenceDecodeTruncated;
            available_in = @min(bytes.len - delivered, schedule.readGrant(read_calls));
            delivered += available_in;
            read_calls += 1;
        }

        const offered = available_in;
        var available_out: usize = 0;
        var unused_output: [1]u8 = undefined;
        var next_out: [*]u8 = &unused_output;
        status = @enumFromInt(reference.decompress_stream(state, &available_in, &next_in, &available_out, &next_out, null));
        if (available_in > offered or next_in != bytes.ptr + (delivered - available_in))
            return error.ReferenceDecodeProgress;

        const prior_written = written;
        while (true) {
            var count: usize = if (schedule == .bytewise) 1 else 0;
            const span = take_output(state, &count);
            if (count == 0) break;
            if ((schedule == .bytewise and count > 1) or count > plain.len - written or span == null)
                return error.ReferenceDecodeOutput;
            if (!std.mem.eql(u8, span.?[0..count], plain[written..][0..count]))
                return error.ReferenceDecodeOutput;
            written += count;
            output_spans += 1;
        }

        switch (status) {
            .success => {
                if (written != plain.len) return error.ReferenceDecodeOutput;
                return .{
                    .input_read = delivered - available_in,
                    .fetched_suffix = available_in != 0,
                    .output_spans = output_spans,
                };
            },
            .needs_input => {},
            .needs_output => if (offered == available_in and prior_written == written)
                return error.ReferenceDecodeProgress,
            else => return error.ReferenceDecodeFailed,
        }
    }
}
