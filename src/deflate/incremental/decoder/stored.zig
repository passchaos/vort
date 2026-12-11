const std = @import("std");
const core = @import("../../../core.zig");
const clone_storage = @import("../clone_storage.zig");
const block_position = @import("../block_boundary_position.zig");
const DecodeMark = @import("../decode_mark.zig").DecodeMark;
const step_borrows = @import("step_borrows.zig");
const count = core.stream_count;
const Count = core.StreamCount;

/// Byte-progressive raw-DEFLATE decoder for stored blocks. Headers may be split
/// at any byte, payload bytes copy directly caller-to-caller, and no complete
/// frame or output buffer is retained.
pub const Decoder = struct {
    options: Options,
    phase: Phase = .header,
    requested_stop: block_position.StepStop = .none,
    header: [5]u8 = undefined,
    header_received: usize = 0,
    payload_remaining: usize = 0,
    final_block: bool = false,
    input_finished: bool = false,
    total_input: Count = 0,
    total_output: Count = 0,
    last_error_name: []const u8 = "",
    last_error_phase: Phase = .header,

    pub const Error = core.Error;
    pub const CloneError = clone_storage.Error;
    pub const Options = struct {
        max_output_len: Count = std.math.maxInt(Count),
        expected_output_len: ?Count = null,
        track_symbol_positions: bool = false,
    };
    pub const Phase = enum { header, payload, done, header_end };
    pub const Snapshot = struct {
        phase: Phase,
        input_read: Count,
        output_written: Count,
        header_received: usize,
        payload_remaining: usize,
        final_block: bool,
        last_error_name: []const u8,
        last_error_phase: Phase,
    };

    pub fn init() Decoder {
        return initWithOptions(.{});
    }
    pub fn initWithOptions(options: Options) Decoder {
        return .{ .options = options };
    }
    /// This decoder retains only inline state and needs no external storage.
    pub fn cloneInto(self: *const Decoder, destination: *Decoder) CloneError!void {
        try clone_storage.disjoint(std.mem.asBytes(self), std.mem.asBytes(destination));
        destination.* = self.*;
    }
    pub fn reset(self: *Decoder) void {
        self.* = .{ .options = self.options };
    }
    pub fn snapshot(self: *const Decoder) Snapshot {
        return .{
            .phase = self.phase,
            .input_read = self.total_input,
            .output_written = self.total_output,
            .header_received = self.header_received,
            .payload_remaining = self.payload_remaining,
            .final_block = self.final_block,
            .last_error_name = self.last_error_name,
            .last_error_phase = self.last_error_phase,
        };
    }
    pub fn diagnostics(self: *const Decoder) core.StreamingDiagnostics {
        return .{
            .phase_name = @tagName(self.phase),
            .header_received = self.header_received,
            .frame_input_read = self.total_input,
            .output_written = self.total_output,
            .expected_output_len = self.options.expected_output_len,
            .payload_remaining = self.payload_remaining,
            .last_error_name = self.last_error_name,
            .last_error_phase_name = if (self.last_error_name.len == 0) "" else @tagName(self.last_error_phase),
            .recoverability_hint_name = if (std.mem.eql(u8, self.last_error_name, @errorName(error.TruncatedFrame))) "truncated_input" else if (self.last_error_name.len == 0) "none" else "payload_corrupt",
        };
    }
    pub fn finish(self: *Decoder) Error!void {
        self.input_finished = true;
        if (self.phase != .done) return self.fail(self.phase, error.TruncatedFrame);
        if (self.options.expected_output_len) |expected| {
            if (self.total_output != expected) return self.fail(.done, error.SizeMismatch);
        }
    }

    pub fn step(self: *Decoder, input: []const u8, output: []u8) Error!core.StepResult {
        return self.stepInternal(input, output, .none);
    }

    fn stepInternal(self: *Decoder, input: []const u8, output: []u8, stop: block_position.StepStop) Error!core.StepResult {
        try self.admitStep(input, output);
        if (stop != .none) self.requested_stop = stop;
        defer if (stop != .none) {
            self.requested_stop = .none;
        };
        if (self.input_finished) {
            if (input.len != 0) return self.fail(self.phase, error.TrailingData);
            return .{ .status = if (self.phase == .done) .done else .need_input };
        }
        var input_read: usize = 0;
        var output_written: usize = 0;
        while (true) {
            if (self.requested_stop == .block and self.phase == .header and
                (input_read != 0 or output_written != 0))
            {
                var paused = result(input_read, output_written, .need_input);
                paused.block_boundary = true;
                return paused;
            }
            switch (self.phase) {
                .header => {
                    if (stop == .sync_point) {
                        try self.receiveHeader(input, &input_read, 1);
                        if (self.atSyncPoint()) return result(input_read, output_written, .need_input);
                    }
                    try self.receiveHeader(input, &input_read, self.header.len);
                    if (self.header_received != self.header.len) return result(input_read, output_written, .need_input);
                    try self.parseHeader();
                    if (stop == .block_header) {
                        self.phase = .header_end;
                        return result(input_read, output_written, .need_input);
                    }
                    if (self.payload_remaining == 0) {
                        self.completeBlock();
                        continue;
                    }
                    self.phase = .payload;
                },
                .header_end => {
                    if (self.payload_remaining == 0) {
                        self.completeBlock();
                        if (self.requested_stop == .block and !self.final_block)
                            return .{ .status = .need_input, .block_boundary = true };
                    } else {
                        self.phase = .payload;
                    }
                },
                .payload => {
                    if (output_written == output.len) return result(input_read, output_written, .need_output);
                    if (input_read == input.len) return result(input_read, output_written, .need_input);
                    const n = @min(self.payload_remaining, @min(input.len - input_read, output.len - output_written));
                    const next_input = count.addLocal(self.total_input, n) catch |err| return self.fail(.payload, err);
                    const next_output = count.addLocal(self.total_output, n) catch |err| return self.fail(.payload, err);
                    @memcpy(output[output_written..][0..n], input[input_read..][0..n]);
                    input_read += n;
                    output_written += n;
                    self.total_input = next_input;
                    self.total_output = next_output;
                    self.payload_remaining -= n;
                    if (self.payload_remaining == 0) self.completeBlock();
                },
                .done => {
                    if (input_read != input.len) return self.fail(.done, error.TrailingData);
                    if (self.options.expected_output_len) |expected| {
                        if (self.total_output != expected) return self.fail(.done, error.SizeMismatch);
                    }
                    return result(input_read, output_written, .done);
                },
            }
        }
    }

    /// Advance until the next stored-block boundary, an input/output wait, or
    /// completion. `block_boundary` reports a stop between blocks.
    pub fn stepToBlockBoundary(self: *Decoder, input: []const u8, output: []u8) Error!core.StepResult {
        return self.stepInternal(input, output, .block);
    }
    pub fn atBlockBoundary(self: *const Decoder) bool {
        return self.phase == .header or self.phase == .done;
    }

    /// A partly buffered header still starts at its original byte offset.
    pub fn blockBoundaryPosition(self: *const Decoder) ?block_position.Position {
        if (self.last_error_name.len != 0) return null;
        return switch (self.phase) {
            .header => block_position.atByte(self.total_input - count.fromLocal(self.header_received), self.total_output),
            .done => block_position.atByte(self.total_input, self.total_output),
            .payload, .header_end => null,
        };
    }

    /// Stop after validating the next five-byte header, before copying payload.
    pub fn stepToBlockHeaderEnd(self: *Decoder, input: []const u8, output: []u8) Error!core.StepResult {
        return self.stepInternal(input, output, .block_header);
    }

    pub fn atBlockHeaderEnd(self: *const Decoder) bool {
        return !self.input_finished and self.last_error_name.len == 0 and self.phase == .header_end;
    }

    pub fn blockHeaderEndPosition(self: *const Decoder) ?block_position.Position {
        if (!self.atBlockHeaderEnd()) return null;
        return block_position.atByte(self.total_input, self.total_output);
    }

    /// Position of the next stored byte and the remaining payload length.
    pub fn decodeMark(self: *const Decoder) ?DecodeMark {
        if (!self.options.track_symbol_positions or self.input_finished or self.last_error_name.len != 0) return null;
        if (self.payload_remaining == 0 or (self.phase != .payload and self.phase != .header_end)) return null;
        return .{ .stored = .{
            .next = block_position.atByte(self.total_input, self.total_output),
            .remaining = self.payload_remaining,
        } };
    }

    /// The stored block's header byte has been read and LEN/NLEN is next.
    pub fn atSyncPoint(self: *const Decoder) bool {
        return !self.input_finished and self.last_error_name.len == 0 and self.phase == .header and
            self.header_received == 1 and (self.header[0] & 0x06) == 0;
    }

    pub fn syncPointPosition(self: *const Decoder) ?block_position.Position {
        if (!self.atSyncPoint()) return null;
        return block_position.atByte(self.total_input, self.total_output);
    }

    /// Stop before the next LEN/NLEN, or at an ordinary wait or completion.
    pub fn stepToSyncPoint(self: *Decoder, input: []const u8, output: []u8) Error!core.StepResult {
        return self.stepInternal(input, output, .sync_point);
    }

    fn receiveHeader(self: *Decoder, input: []const u8, input_read: *usize, target_len: usize) Error!void {
        const n = @min(target_len -| self.header_received, input.len - input_read.*);
        if (n == 0) return;
        const next_input = count.addLocal(self.total_input, n) catch |err| return self.fail(.header, err);
        @memcpy(self.header[self.header_received..][0..n], input[input_read.*..][0..n]);
        self.header_received += n;
        input_read.* += n;
        self.total_input = next_input;
    }

    fn admitStep(self: *const Decoder, input: []const u8, output: []u8) Error!void {
        const writers = if (self.input_finished or self.phase == .done)
            output[0..0]
        else
            step_borrows.outputPrefix(self.options, self.total_output, output);
        try step_borrows.validate(std.mem.asBytes(self), input, writers, "");
    }

    fn parseHeader(self: *Decoder) Error!void {
        if ((self.header[0] & 0x06) != 0) return self.fail(.header, error.InvalidDeflateBlockType);
        const len = std.mem.readInt(u16, self.header[1..3], .little);
        const nlen = std.mem.readInt(u16, self.header[3..5], .little);
        if (nlen != ~len) return self.fail(.header, error.StoredLengthMismatch);
        const end_output = count.addLocal(self.total_output, len) catch |err| return self.fail(.header, err);
        if (end_output > self.options.max_output_len) return self.fail(.header, error.OutputLimitExceeded);
        if (self.options.expected_output_len) |expected| {
            if (end_output > expected) return self.fail(.header, error.SizeMismatch);
        }
        self.final_block = (self.header[0] & 1) != 0;
        self.payload_remaining = len;
    }
    fn completeBlock(self: *Decoder) void {
        self.header_received = 0;
        self.phase = if (self.final_block) .done else .header;
    }
    fn fail(self: *Decoder, phase: Phase, err: Error) Error {
        self.last_error_name = @errorName(err);
        self.last_error_phase = phase;
        return err;
    }
    fn result(input_read: usize, output_written: usize, status: core.StepResult.Status) core.StepResult {
        return .{ .progress = .{ .input_read = input_read, .output_written = output_written }, .status = status };
    }
};
