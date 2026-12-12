//! Compare Source recovery with a captured zlib inflateSync result.
const std = @import("std");
const vort = @import("vort");

const input_offset: u64 = (1 << 32) + 17;
const output_offset: u64 = (1 << 33) + 19;

pub const Reference = struct {
    plain: []const u8,
    marker_end_offset: usize,
    output_before_sync: usize,
    input_read: usize,
};

pub fn verify(
    comptime Decoder: type,
    options: Decoder.Options,
    wire: []const u8,
    reference: Reference,
    expected_error: anyerror,
) !usize {
    var history: [32 * 1024]u8 = undefined;
    var scratch: [257]u8 = undefined;
    var configured = options;
    configured.input_offset = input_offset;
    configured.input_len = wire.len;
    configured.output_offset = output_offset;
    const read_sizes = .{ 1, scratch.len };
    inline for (read_sizes) |read_size| {
        errdefer std.log.err("Source inflateSync comparison decoder={s} read_size={d}", .{ @typeName(Decoder), read_size });
        var input: Input = .{ .wire = wire };
        var output: Output = .{ .plain = reference.plain };
        const source: vort.ByteSource = .{
            .context = &input,
            .len = input_offset + wire.len,
            .read_at = Input.readAt,
            .max_read_size = read_size,
        };
        const sink: vort.ByteSink = .{ .context = &output, .write_at = Output.writeAt, .set_len = Output.setLen };
        var decoder = try Decoder.init(configured, &history, &scratch);
        if (decoder.pump(source, sink)) |_| return error.MissingSourcePayloadError else |err| {
            if (err != expected_error) return err;
        }

        const recovered = try decoder.syncToFullFlush(source, sink);
        if (recovered.marker_end_offset != input_offset + reference.marker_end_offset or
            recovered.next_output_offset != output_offset + reference.output_before_sync or
            output.written != reference.output_before_sync)
        {
            std.log.err("Source recovery marker_end={d}/{d} next_output={d}/{d} written={d}", .{
                recovered.marker_end_offset,  input_offset + reference.marker_end_offset,
                recovered.next_output_offset, output_offset + reference.output_before_sync,
                output.written,
            });
            return error.SourceRecoveryOffsetMismatch;
        }

        const done = try decoder.pump(source, sink);
        if (done.input_read != reference.input_read or done.next_input_offset != input_offset + reference.input_read or
            done.output_written != reference.plain.len or done.next_output_offset != output_offset + reference.plain.len or
            output.written != reference.plain.len)
            return error.SourceRecoveryCompletionMismatch;
        if (read_size != 1 and wire.len > reference.input_read and input.delivered <= reference.input_read)
            return error.MissingSourceRecoveryPrefetch;
    }
    return read_sizes.len;
}

const Input = struct {
    wire: []const u8,
    delivered: usize = 0,

    fn readAt(raw: *anyopaque, offset: u64, buffer: []u8) error{SourceReadFailed}!usize {
        const self: *Input = @ptrCast(@alignCast(raw));
        if (offset != input_offset + self.delivered or buffer.len > self.wire.len - self.delivered)
            return error.SourceReadFailed;
        @memcpy(buffer, self.wire[self.delivered..][0..buffer.len]);
        self.delivered += buffer.len;
        return buffer.len;
    }
};

const Output = struct {
    plain: []const u8,
    written: usize = 0,

    fn writeAt(raw: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(raw));
        if (offset != output_offset + self.written or bytes.len > self.plain.len - self.written)
            return error.SinkWriteFailed;
        const count = @min(bytes.len, 13);
        if (!std.mem.eql(u8, bytes[0..count], self.plain[self.written..][0..count]))
            return error.SinkWriteFailed;
        self.written += count;
        return count;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }
};
