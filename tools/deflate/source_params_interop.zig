//! Compare callback encoder parameter boundaries with libz under short writes.
const std = @import("std");
const codec = @import("codec");
const reference = @import("incremental_relaxed/reference.zig");
const C = reference.C;
const Wrapper = reference.Wrapper;
const write_params = @typeInfo(@TypeOf(codec.RawDeflateSourceEncoder.writeSource)).@"fn".params;
const Source = write_params[1].type.?;
const Sink = write_params[3].type.?;

const old_params: codec.DeflateParams = .{ .level = 0 };
const new_params: codec.DeflateParams = .{ .level = 6, .strategy = .fixed };
const prefix = "old parameters store this record\n" ** 8;
const suffix = "new parameters compress this record\n" ** 11;
const plain = prefix ++ suffix;
const source_offset: u64 = (1 << 33) + 37;
const sink_offset: u64 = (1 << 34) + 41;
const read_limit = 19;
const write_limit = 17;
const retry_count = 3;

pub fn verify(allocator: std.mem.Allocator, out: *std.Io.Writer) !void {
    var buf_errors: usize = 0;
    inline for (.{ Wrapper.raw, Wrapper.zlib, Wrapper.gzip }, .{
        codec.RawDeflateSourceEncoder,
        codec.ZlibSourceEncoder,
        codec.GzipSourceEncoder,
    }) |wrapper, Encoder| {
        errdefer std.log.err("source parameter differential failed wrapper={s}", .{@tagName(wrapper)});
        try verifySource(Encoder, allocator, wrapper);
        buf_errors += try verifyLibz(allocator, wrapper);
    }
    try out.print("deflate_source_params_interop_ok zlib={s} wrappers=3 streams=6 sink_retries={d} z_buf_errors={d}\n", .{
        std.mem.span(C.zlibVersion()), 3 * retry_count, buf_errors,
    });
}

fn verifySource(comptime Encoder: type, allocator: std.mem.Allocator, comptime wrapper: Wrapper) !void {
    const block_len = plain.len + 1;
    var scratch: [29]u8 = undefined;
    var encoder = try Encoder.init(allocator, .{
        .encode = if (wrapper == .raw) .{ .block_len = block_len } else .{ .raw = .{ .block_len = block_len } },
        .expected_input_len = plain.len,
        .output_offset = sink_offset,
    }, &scratch);
    defer encoder.deinit();

    var input: Input = .{};
    var output: Output(Encoder) = .{ .encoder = &encoder };
    const source = input.source();
    const sink = output.sink();
    try encoder.setParams(old_params, sink);
    const initial = encoder.snapshot();
    if (!std.meta.eql(initial.active_params, @as(?codec.DeflateParams, old_params)) or
        initial.pending_params != null or initial.output_written != 0 or output.wire.len != 0)
        return error.VortSourceInitialParams;

    try encoder.writeSource(source, .{ .offset = source_offset, .len = prefix.len }, sink);
    if (input.delivered != prefix.len or output.wire.len != headerLen(wrapper))
        return error.VortSourcePrefixProgress;

    const boundary_end = headerLen(wrapper) + 5 + prefix.len;
    output.transition = true;
    const next = Encoder.InputRange{ .offset = source_offset + prefix.len };
    for ([_]usize{ output.wire.len, output.wire.len + 7, boundary_end - 1 }, 1..) |fail_at, failure_index| {
        output.fail_at = fail_at;
        try expectError(error.SinkWriteFailed, encoder.setParams(new_params, sink));
        const blocked = encoder.snapshot();
        if (output.failures != failure_index or output.wire.len != fail_at or input.delivered != prefix.len or
            !isTransition(blocked, fail_at) or blocked.pending_output != boundary_end - fail_at or
            blocked.encoded_output != boundary_end)
            return error.VortSourceBlockedParams;
        try expectError(error.InvalidStreamState, encoder.setParams(.{ .level = 1 }, sink));
        try expectError(error.InvalidStreamState, encoder.writeSource(source, next, sink));
        if (!std.meta.eql(blocked, encoder.snapshot()) or output.wire.len != fail_at or input.delivered != prefix.len)
            return error.VortSourceBlockedParamsProgress;
    }
    output.fail_at = null;
    try encoder.setParams(new_params, sink);
    output.transition = false;
    const changed = encoder.snapshot();
    if (!std.meta.eql(changed.active_params, @as(?codec.DeflateParams, new_params)) or
        changed.pending_params != null or changed.pending_output != 0 or
        changed.input_read != prefix.len or changed.stream_input != prefix.len or changed.buffered_input != 0 or
        changed.encoded_output != boundary_end or changed.output_written != boundary_end or
        input.delivered != prefix.len or output.wire.len != boundary_end or output.short_writes == 0)
        return error.VortSourceParamsNotCommitted;
    try encoder.setParams(new_params, sink);
    if (!std.meta.eql(changed, encoder.snapshot()) or output.wire.len != boundary_end)
        return error.VortSourceParamsRepeatedOutput;

    try encoder.writeSource(source, next, sink);
    const result = try encoder.finish(sink);
    const completed = encoder.snapshot();
    if (!completed.done or completed.input_read != plain.len or completed.stream_input != plain.len or
        completed.encoded_output != output.wire.len or completed.output_written != output.wire.len or
        completed.pending_output != 0 or completed.buffered_input != 0 or completed.stream_count != 1 or
        !std.meta.eql(completed.active_params, @as(?codec.DeflateParams, new_params)) or completed.pending_params != null or
        result.input_read != plain.len or result.output_written != output.wire.len or result.stream_count != 1 or
        result.next_output_offset != sink_offset + output.wire.len or input.delivered != plain.len or
        input.short_reads == 0 or output.committed != null)
        return error.VortSourceParamsCompletion;
    try sink.finish(result.next_output_offset);
    if (output.committed != result.next_output_offset) return error.VortSourceParamsSinkLength;

    const wire = output.wire.slice();
    try checkBlocksAndTrailer(wrapper, wire);
    try inflateLibz(wrapper, wire);
}

fn isTransition(snapshot: anytype, written: usize) bool {
    return std.meta.eql(snapshot.active_params, @as(?codec.DeflateParams, old_params)) and
        std.meta.eql(snapshot.pending_params, @as(?codec.DeflateParams, new_params)) and
        snapshot.input_read == prefix.len and snapshot.stream_input == prefix.len and
        snapshot.output_written == written and snapshot.buffered_input == 0 and !snapshot.done;
}

fn expectError(expected: anyerror, result: anytype) !void {
    if (result) |_| return error.MissingSourceParamsFailure else |err| if (err != expected) return err;
}

const Input = struct {
    delivered: usize = 0,
    short_reads: usize = 0,

    fn source(self: *Input) Source {
        return .{ .context = self, .len = source_offset + plain.len, .read_at = readAt, .max_read_size = read_limit };
    }

    fn readAt(raw: *anyopaque, offset: u64, bytes: []u8) error{SourceReadFailed}!usize {
        const self: *Input = @ptrCast(@alignCast(raw));
        if (offset != source_offset + self.delivered or bytes.len == 0 or
            bytes.len > @min(read_limit, plain.len - self.delivered)) return error.SourceReadFailed;
        const size = @min(bytes.len, 5);
        if (size < bytes.len) self.short_reads += 1;
        @memcpy(bytes[0..size], plain[self.delivered..][0..size]);
        self.delivered += size;
        return size;
    }
};

const Wire = struct {
    bytes: [2 * plain.len]u8 = undefined,
    len: usize = 0,

    fn slice(self: *const Wire) []const u8 {
        return self.bytes[0..self.len];
    }
};

fn Output(comptime Encoder: type) type {
    return struct {
        const Self = @This();
        encoder: *const Encoder,
        wire: Wire = .{},
        short_writes: usize = 0,
        transition: bool = false,
        fail_at: ?usize = null,
        failures: usize = 0,
        committed: ?u64 = null,

        fn sink(self: *Self) Sink {
            return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = write_limit };
        }

        fn writeAt(raw: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
            const self: *Self = @ptrCast(@alignCast(raw));
            if (offset != sink_offset + self.wire.len or bytes.len == 0 or
                bytes.len > @min(write_limit, self.wire.bytes.len - self.wire.len) or self.committed != null)
                return error.SinkWriteFailed;
            if (self.transition and !isTransition(self.encoder.snapshot(), self.wire.len)) return error.SinkWriteFailed;

            var size = @min(bytes.len, 3);
            if (self.fail_at) |fail_at| {
                if (self.wire.len == fail_at) {
                    self.failures += 1;
                    return error.SinkWriteFailed;
                }
                size = @min(size, fail_at - self.wire.len);
            }
            if (size < bytes.len and self.transition) self.short_writes += 1;
            @memcpy(self.wire.bytes[self.wire.len..][0..size], bytes[0..size]);
            self.wire.len += size;
            return size;
        }

        fn setLen(raw: *anyopaque, len: u64) error{SinkWriteFailed}!void {
            const self: *Self = @ptrCast(@alignCast(raw));
            if (self.committed != null or len != sink_offset + self.wire.len) return error.SinkWriteFailed;
            self.committed = len;
        }
    };
}

fn verifyLibz(allocator: std.mem.Allocator, wrapper: Wrapper) !usize {
    var stream = std.mem.zeroes(C.z_stream);
    if (C.deflateInit2_(&stream, old_params.level, C.Z_DEFLATED, reference.bits(wrapper), 8, C.Z_DEFAULT_STRATEGY, C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
        return error.LibzParamsInit;
    defer _ = C.deflateEnd(&stream);
    var wire: Wire = .{};
    try feedLibz(&stream, &wire, prefix);
    if (stream.total_in != prefix.len or wire.len != headerLen(wrapper)) return error.LibzParamsPrefixProgress;

    var buf_errors: usize = 0;
    for (0..2) |_| {
        if (try callLibz(&stream, &wire, .params, 0) != C.Z_BUF_ERROR or
            stream.total_in != prefix.len or wire.len != headerLen(wrapper))
            return error.LibzParamsMissingBackpressure;
        buf_errors += 1;
    }
    for (0..wire.bytes.len) |_| {
        const before = wire.len;
        const status = try callLibz(&stream, &wire, .params, 3);
        if (stream.total_in != prefix.len or stream.avail_in != 0) return error.LibzParamsInputProgress;
        if (status == C.Z_OK) break;
        if (status != C.Z_BUF_ERROR or wire.len == before) return error.LibzParamsRetry;
        buf_errors += 1;
    } else return error.LibzParamsNoProgress;

    // Some libz versions commit the new parameters while part of the old
    // stored block remains pending in the encoder.
    var pending: c_uint = undefined;
    var bits: c_int = undefined;
    if (C.deflatePending(&stream, &pending, &bits) != C.Z_OK or bits != 0 or
        wire.len + pending != headerLen(wrapper) + 5 + prefix.len)
        return error.LibzParamsBoundaryProgress;
    try feedLibz(&stream, &wire, suffix);
    for (0..wire.bytes.len) |_| {
        const before = wire.len;
        const status = try callLibz(&stream, &wire, .finish, 3);
        if (status == C.Z_STREAM_END) break;
        if (status != C.Z_OK or wire.len == before) return error.LibzParamsFinish;
    } else return error.LibzParamsNoProgress;
    if (stream.total_in != plain.len) return error.LibzParamsInputProgress;

    try checkBlocksAndTrailer(wrapper, wire.slice());
    const decoded = try switch (wrapper) {
        .raw => codec.decodeRawAutoAllocExactSize(allocator, wire.slice(), plain.len),
        .zlib => codec.decodeZlibAllocExactSize(allocator, wire.slice(), plain.len),
        .gzip => codec.decodeGzipAllocExactSize(allocator, wire.slice(), plain.len),
    };
    defer allocator.free(decoded);
    if (!std.mem.eql(u8, decoded, plain)) return error.VortParamsInflateLibz;
    return buf_errors;
}

fn feedLibz(stream: *C.z_stream, wire: *Wire, bytes: []const u8) !void {
    stream.next_in = @constCast(bytes.ptr);
    stream.avail_in = @intCast(bytes.len);
    while (stream.avail_in != 0) {
        const before_in = stream.avail_in;
        const before_out = wire.len;
        if (try callLibz(stream, wire, .feed, 3) != C.Z_OK or
            (stream.avail_in == before_in and wire.len == before_out)) return error.LibzParamsFeed;
    }
}

fn callLibz(stream: *C.z_stream, wire: *Wire, comptime operation: enum { feed, params, finish }, capacity: usize) !c_int {
    if (wire.bytes.len - wire.len <= capacity) return error.LibzParamsOutputLimit;
    stream.next_out = wire.bytes[wire.len..].ptr;
    stream.avail_out = @intCast(capacity);
    const status = switch (operation) {
        .feed => C.deflate(stream, C.Z_NO_FLUSH),
        .params => C.deflateParams(stream, new_params.level, C.Z_FIXED),
        .finish => C.deflate(stream, C.Z_FINISH),
    };
    wire.len += capacity - stream.avail_out;
    if (stream.total_out != wire.len) return error.LibzParamsOutputProgress;
    return status;
}

fn headerLen(wrapper: Wrapper) usize {
    return switch (wrapper) {
        .raw => 0,
        .zlib => 2,
        .gzip => 10,
    };
}

fn checkBlocksAndTrailer(wrapper: Wrapper, wire: []const u8) !void {
    const header = headerLen(wrapper);
    const trailer: usize = switch (wrapper) {
        .raw => 0,
        .zlib => 4,
        .gzip => 8,
    };
    const second = header + 5 + prefix.len;
    if (wire.len <= second + trailer or wire.len - second - trailer >= suffix.len or wire[header] & 7 != 0 or
        std.mem.readInt(u16, wire[header + 1 ..][0..2], .little) != prefix.len or
        std.mem.readInt(u16, wire[header + 3 ..][0..2], .little) != ~@as(u16, prefix.len) or
        !std.mem.eql(u8, wire[header + 5 .. second], prefix) or (wire[second] >> 1) & 3 != 1)
        return error.SourceParamsBlockTypes;
    switch (wrapper) {
        .raw => {},
        .zlib => if (std.mem.readInt(u32, wire[wire.len - 4 ..][0..4], .big) != reference.adler(plain))
            return error.SourceParamsAdler,
        .gzip => if (std.mem.readInt(u32, wire[wire.len - 8 ..][0..4], .little) != reference.crc(plain) or
            std.mem.readInt(u32, wire[wire.len - 4 ..][0..4], .little) != plain.len)
            return error.SourceParamsGzipTrailer,
    }
}

fn inflateLibz(wrapper: Wrapper, wire: []const u8) !void {
    var stream = std.mem.zeroes(C.z_stream);
    if (C.inflateInit2_(&stream, reference.bits(wrapper), C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
        return error.LibzParamsInflateInit;
    defer _ = C.inflateEnd(&stream);
    var decoded: [plain.len + 1]u8 = undefined;
    stream.next_in = @constCast(wire.ptr);
    stream.avail_in = @intCast(wire.len);
    stream.next_out = &decoded;
    stream.avail_out = decoded.len;
    if (C.inflate(&stream, C.Z_FINISH) != C.Z_STREAM_END or stream.total_in != wire.len or stream.avail_in != 0 or
        stream.total_out != plain.len or !std.mem.eql(u8, decoded[0..plain.len], plain))
        return error.LibzParamsInflateVort;
}
