//! Check callback encoder boundaries and retries with an independent libz inflater.
const std = @import("std");
const codec = @import("codec");
const reference = @import("incremental_relaxed/reference.zig");
const C = reference.C;
const Wrapper = reference.Wrapper;
const write_params = @typeInfo(@TypeOf(codec.RawDeflateSourceEncoder.writeSource)).@"fn".params;
const Source = write_params[1].type.?;
const InputRange = write_params[2].type.?;
const Sink = write_params[3].type.?;

const block_len = 683;
const segment_len = 1024;
const first_len = 3 * segment_len;
const second_len = 173;
const input_offset: u64 = (1 << 33) + 19;
const output_offset: u64 = (1 << 34) + 27;
const read_limit = 97;
const write_limit = 79;

pub fn verify(allocator: std.mem.Allocator, out: *std.Io.Writer) !void {
    var plain: [first_len + second_len]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(0x6465_666c_6174_6521);
    prng.random().bytes(plain[0 .. 2 * segment_len]);
    // A repeated high-entropy segment exposes accidental history retention at
    // both the full flush and the start of the next stream.
    @memcpy(plain[2 * segment_len .. first_len], plain[segment_len .. 2 * segment_len]);
    @memcpy(plain[first_len..], plain[2 * segment_len ..][0..second_len]);

    try check(.raw, codec.RawDeflateSourceEncoder, allocator, &plain);
    try check(.zlib, codec.ZlibSourceEncoder, allocator, &plain);
    try check(.gzip, codec.GzipSourceEncoder, allocator, &plain);
    try out.print("deflate_source_encode_interop_ok zlib={s} wrappers=3 streams=6 " ++
        "sync_prefixes=3 full_flush_suffixes=3 dictionary_requests=1 source_retries=3 sink_retries=12\n", .{std.mem.span(C.zlibVersion())});
}

fn check(comptime wrapper: Wrapper, comptime Encoder: type, allocator: std.mem.Allocator, plain: []const u8) !void {
    errdefer std.log.err("callback source encode differential failed wrapper={s}", .{@tagName(wrapper)});
    const dictionary = if (wrapper == .gzip) &.{} else plain[0..segment_len];
    var scratch: [109]u8 = undefined;
    var encoder = try Encoder.init(allocator, .{
        .encode = switch (wrapper) {
            .raw => .{ .block_len = block_len },
            .zlib => .{ .raw = .{ .block_len = block_len }, .window_bits = 13 },
            .gzip => .{
                .raw = .{ .block_len = block_len },
                .header = .{ .filename = "source-encode.bin", .comment = "callback interop", .header_crc = true },
            },
        },
        .expected_input_len = first_len,
        .dictionary = dictionary,
        .output_offset = output_offset,
    }, &scratch);
    defer encoder.deinit();

    var input: Input = .{ .bytes = plain, .fail_at = 341 };
    var output: Output = .{};
    const source = input.source();
    const sink = output.sink();
    const first_range: InputRange = .{ .offset = input_offset, .len = segment_len };

    try expectError(error.SourceReadFailed, encoder.writeSource(source, first_range, sink));
    if (input.invalid or input.failed_at != input_offset + 341 or input.delivered != 341 or
        encoder.snapshot().input_read != input.delivered)
        return error.VortSourceRetryProgress;
    input.fail_at = null;

    output.armFailure();
    try expectError(error.SinkWriteFailed, encoder.writeSource(source, first_range, sink));
    const blocked = encoder.snapshot();
    if (blocked.input_read >= segment_len or blocked.input_read + blocked.buffered_input != input.delivered)
        return error.VortBlockedSourceRangeProgress;
    try output.checkFailure(blocked, blocked.input_read);
    try encoder.writeSource(source, first_range, sink);

    output.armFailure();
    try expectError(error.SinkWriteFailed, encoder.flush(sink));
    try output.checkFailure(encoder.snapshot(), segment_len);
    try encoder.flush(sink);
    const sync_end = output.written;
    try checkFlushMarker(output.wire());

    var oracle: Inflater = .{};
    try oracle.init(wrapper, dictionary);
    defer oracle.deinit();
    try oracle.receive(output.wire(), plain[0..segment_len], dictionary, false);

    try encoder.writeSource(source, .{ .offset = input_offset + segment_len, .len = segment_len }, sink);
    output.armFailure();
    try expectError(error.SinkWriteFailed, encoder.fullFlush(sink));
    try output.checkFailure(encoder.snapshot(), 2 * segment_len);
    try encoder.fullFlush(sink);
    const full_end = output.written;
    try checkFlushMarker(output.wire()[sync_end..]);
    try oracle.receive(output.wire()[sync_end..], plain[segment_len .. 2 * segment_len], dictionary, false);

    try encoder.writeSource(source, .{ .offset = input_offset + 2 * segment_len, .len = segment_len }, sink);
    output.armFailure();
    try expectError(error.SinkWriteFailed, encoder.finish(sink));
    try output.checkFailure(encoder.snapshot(), first_len);
    const first_result = try encoder.finish(sink);
    const first_wire_len = output.written;
    try checkCompletion(encoder.snapshot(), first_result, &input, &output, first_len, 1);
    try oracle.receive(output.wire()[full_end..], plain[2 * segment_len .. first_len], dictionary, true);
    if (oracle.dictionary_requests != @as(usize, @intFromBool(wrapper == .zlib)))
        return error.LibzDictionaryRequestMismatch;

    const trailer_len: usize = switch (wrapper) {
        .raw => 0,
        .zlib => 4,
        .gzip => 8,
    };
    var restarted: Inflater = .{};
    try restarted.init(.raw, &.{});
    defer restarted.deinit();
    try restarted.receive(output.wire()[full_end .. first_wire_len - trailer_len], plain[2 * segment_len .. first_len], &.{}, true);

    try encoder.nextStream(switch (wrapper) {
        .raw => .{ .block_len = 257 },
        .zlib => .{ .window_bits = 9 },
        .gzip => .{},
    }, second_len, &.{});
    try encoder.writeSource(source, .{ .offset = input_offset + first_len }, sink);
    const result = try encoder.finish(sink);
    try checkCompletion(encoder.snapshot(), result, &input, &output, second_len, 2);

    var next: Inflater = .{};
    try next.init(wrapper, &.{});
    defer next.deinit();
    try next.receive(output.wire()[first_wire_len..], plain[first_len..], &.{}, true);
    try sink.finish(result.next_output_offset);
    if (output.committed != output_offset + output.written or input.short_reads == 0 or output.short_writes == 0)
        return error.MissingSourceEncodeInteropCoverage;
}

fn checkFlushMarker(wire: []const u8) !void {
    if (!std.mem.endsWith(u8, wire, &.{ 0x00, 0x00, 0xff, 0xff })) return error.VortMissingFlushMarker;
}

fn checkCompletion(snapshot: anytype, result: anytype, input: *const Input, output: *const Output, stream_input: usize, streams: u64) !void {
    if (input.invalid or output.invalid or output.committed != null or !snapshot.done or
        snapshot.input_read != input.delivered or snapshot.stream_input != stream_input or
        snapshot.encoded_output != output.written or snapshot.output_written != output.written or
        snapshot.buffered_input != 0 or snapshot.pending_output != 0 or snapshot.stream_count != streams or
        result.input_read != input.delivered or result.output_written != output.written or
        result.next_output_offset != output_offset + output.written or result.stream_count != streams)
        return error.VortSourceEncodeProgressMismatch;
}

fn expectError(expected: anyerror, result: anytype) !void {
    if (result) |_| return error.MissingInjectedCallbackFailure else |err| if (err != expected) return err;
}

const Input = struct {
    bytes: []const u8,
    fail_at: ?usize,
    delivered: usize = 0,
    short_reads: usize = 0,
    failed_at: ?u64 = null,
    invalid: bool = false,

    fn source(self: *Input) Source {
        return .{ .context = self, .len = input_offset + self.bytes.len, .read_at = readAt, .max_read_size = read_limit };
    }

    fn readAt(raw: *anyopaque, offset: u64, bytes: []u8) error{SourceReadFailed}!usize {
        const self: *Input = @ptrCast(@alignCast(raw));
        if (offset != input_offset + self.delivered or bytes.len == 0 or bytes.len > read_limit or
            bytes.len > self.bytes.len - self.delivered)
        {
            self.invalid = true;
            return error.SourceReadFailed;
        }
        var size = @min(bytes.len, 23);
        if (self.fail_at) |fail_at| {
            if (self.delivered == fail_at) {
                self.failed_at = offset;
                return error.SourceReadFailed;
            }
            size = @min(size, fail_at - self.delivered);
        }
        if (size < bytes.len) self.short_reads += 1;
        @memcpy(bytes[0..size], self.bytes[self.delivered..][0..size]);
        self.delivered += size;
        return size;
    }
};

const Output = struct {
    bytes: [2 * first_len]u8 = undefined,
    written: usize = 0,
    short_writes: usize = 0,
    fail_at: ?usize = null,
    failures: usize = 0,
    planned_failures: usize = 0,
    committed: ?u64 = null,
    invalid: bool = false,

    fn sink(self: *Output) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = write_limit };
    }

    fn wire(self: *const Output) []const u8 {
        return self.bytes[0..self.written];
    }

    fn armFailure(self: *Output) void {
        self.fail_at = self.written + 3;
        self.planned_failures += 1;
    }

    fn checkFailure(self: *Output, snapshot: anytype, input_read: u64) !void {
        if (self.invalid or self.committed != null or self.failures != self.planned_failures or self.written != self.fail_at.? or
            snapshot.input_read != input_read or snapshot.stream_input != input_read or snapshot.output_written != self.written or
            snapshot.encoded_output <= self.written or snapshot.pending_output == 0 or snapshot.done)
            return error.VortSinkRetryProgress;
        self.fail_at = null;
    }

    fn writeAt(raw: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(raw));
        if (offset != output_offset + self.written or bytes.len == 0 or bytes.len > write_limit or
            bytes.len > self.bytes.len - self.written or self.committed != null)
        {
            self.invalid = true;
            return error.SinkWriteFailed;
        }
        var size = @min(bytes.len, 7);
        if (self.fail_at) |fail_at| {
            if (self.written == fail_at) {
                self.failures += 1;
                return error.SinkWriteFailed;
            }
            size = @min(size, fail_at - self.written);
        }
        if (size < bytes.len) self.short_writes += 1;
        @memcpy(self.bytes[self.written..][0..size], bytes[0..size]);
        self.written += size;
        return size;
    }

    fn setLen(raw: *anyopaque, length: u64) error{SinkWriteFailed}!void {
        const self: *Output = @ptrCast(@alignCast(raw));
        if (self.committed != null or length != output_offset + self.written) return error.SinkWriteFailed;
        self.committed = length;
    }
};

const Inflater = struct {
    stream: C.z_stream = std.mem.zeroes(C.z_stream),
    dictionary_requests: usize = 0,

    fn init(self: *Inflater, wrapper: Wrapper, dictionary: []const u8) !void {
        if (C.inflateInit2_(&self.stream, reference.bits(wrapper), C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
            return error.LibzInit;
        errdefer self.deinit();
        if (wrapper == .raw and dictionary.len != 0) try self.setDictionary(dictionary);
    }

    fn deinit(self: *Inflater) void {
        _ = C.inflateEnd(&self.stream);
    }

    fn setDictionary(self: *Inflater, dictionary: []const u8) !void {
        if (C.inflateSetDictionary(&self.stream, dictionary.ptr, @intCast(dictionary.len)) != C.Z_OK)
            return error.LibzDictionary;
    }

    fn receive(self: *Inflater, wire: []const u8, expected: []const u8, dictionary: []const u8, complete: bool) !void {
        self.stream.next_in = @constCast(wire.ptr);
        self.stream.avail_in = @intCast(wire.len);
        var decoded: usize = 0;
        while (true) {
            const before = self.stream.avail_in;
            var bytes: [73]u8 = undefined;
            self.stream.next_out = &bytes;
            self.stream.avail_out = bytes.len;
            const status = C.inflate(&self.stream, C.Z_NO_FLUSH);
            const n = bytes.len - self.stream.avail_out;
            if (n > expected.len - decoded or !std.mem.eql(u8, bytes[0..n], expected[decoded..][0..n]))
                return error.LibzPlaintextMismatch;
            decoded += n;
            if (status == C.Z_NEED_DICT) {
                if (dictionary.len == 0 or self.dictionary_requests != 0 or self.stream.adler != reference.adler(dictionary))
                    return error.LibzDictionaryRequestMismatch;
                try self.setDictionary(dictionary);
                self.dictionary_requests += 1;
                continue;
            }
            if (status == C.Z_STREAM_END) {
                if (!complete or self.stream.avail_in != 0 or decoded != expected.len) return error.LibzUnexpectedStreamEnd;
                return;
            }
            if (status != C.Z_OK and status != C.Z_BUF_ERROR) return error.LibzInflate;
            if (self.stream.avail_in == before and n == 0) {
                if (complete or self.stream.avail_in != 0 or decoded != expected.len) return error.LibzIncompletePrefix;
                return;
            }
        }
    }
};
