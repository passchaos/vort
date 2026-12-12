//! Compare source-backed gzip header observations with system libz.
const std = @import("std");
const codec = @import("codec");
const reference = @import("incremental_relaxed/reference.zig");
const C = reference.C;
const HeaderEvent = codec.GzipIncrementalDecoder.HeaderEvent;

const auto_window_bits: c_int = 47;
const input_offset: u64 = (1 << 32) + 137;
const output_offset: u64 = (1 << 33) + 891;
const read_chunks = [_]usize{ 1, 7 };

// The RFC 1952 fixture shared by the incremental header-event tests.
const rich_header = "\x1f\x8b\x08\x1f\x04\x03\x02\x01\x02\x03" ++
    "\x06\x00VX\x02\x00\x00\xff" ++ "a.txt\x00hi\x00\xc3\xc9";
const rich = rich_header ++ "\x73\x04\x00\x8b\x9e\xd9\xd3\x01\x00\x00\x00"; // A

pub fn verify(allocator: std.mem.Allocator, out: *std.Io.Writer) !void {
    var bad_fhcrc = rich.*;
    bad_fhcrc[rich_header.len - 1] ^= 1;
    const zlib = try reference.deflate(allocator, .zlib, "A", null);
    defer allocator.free(zlib);

    for (read_chunks) |chunk_size| {
        errdefer std.log.err("source header events read_chunk={d}", .{chunk_size});
        inline for (.{
            .{ codec.GzipSourceDecoder, reference.bits(.gzip) },
            .{ codec.ZlibOrGzipSourceDecoder, auto_window_bits },
        }) |mode| {
            errdefer std.log.err("source header events window_bits={d}", .{mode[1]});
            var good: Oracle = .{};
            const accepted = try good.probe(mode[1], rich, chunk_size);
            if (accepted.format != .gzip or accepted.offset != rich_header.len)
                return error.LibzGzipHeaderBoundary;
            const events = try good.events(accepted.offset);
            try checkVort(mode[0], rich, "A", &events, null, chunk_size);

            var bad: Oracle = .{};
            const rejected = try bad.probe(mode[1], &bad_fhcrc, chunk_size);
            if (rejected.format != .rejected or rejected.offset != accepted.offset)
                return error.LibzAcceptedBadFhcrc;
            try checkVort(mode[0], &bad_fhcrc, "A", events[0 .. events.len - 1], rejected.offset, chunk_size);
        }

        var auto_zlib: Oracle = .{};
        const detected = try auto_zlib.probe(auto_window_bits, zlib, chunk_size);
        if (detected.format != .zlib or detected.offset != 2) return error.LibzZlibHeaderBoundary;
        try checkVort(codec.ZlibOrGzipSourceDecoder, zlib, "A", &.{}, null, chunk_size);
    }

    try out.print(
        "deflate_source_header_events_interop_ok zlib={s} read_schedules={d} gzip_headers={d} bad_fhcrc={d} auto_zlib={d}\n",
        .{ std.mem.span(C.zlibVersion()), read_chunks.len, read_chunks.len * 2, read_chunks.len * 2, read_chunks.len },
    );
}

const Boundary = struct {
    format: enum { gzip, zlib, rejected },
    offset: usize,
};

const Oracle = struct {
    header: C.gz_header = std.mem.zeroes(C.gz_header),
    extra: [16]u8 = @splat(0xa5),
    name: [16]u8 = @splat(0xa5),
    comment: [16]u8 = @splat(0xa5),

    fn probe(self: *Oracle, window_bits: c_int, wire: []const u8, chunk_size: usize) !Boundary {
        var stream: C.z_stream = std.mem.zeroes(C.z_stream);
        if (C.inflateInit2_(&stream, window_bits, C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
            return error.LibzInflateInit;
        defer _ = C.inflateEnd(&stream);
        self.header.extra = &self.extra;
        self.header.extra_max = self.extra.len;
        self.header.name = &self.name;
        self.header.name_max = self.name.len;
        self.header.comment = &self.comment;
        self.header.comm_max = self.comment.len;
        if (C.inflateGetHeader(&stream, &self.header) != C.Z_OK) return error.LibzInflateGetHeader;

        var supplied: usize = 0;
        var output: [1]u8 = undefined;
        while (true) {
            if (stream.avail_in == 0 and supplied < wire.len) {
                const amount = @min(wire.len - supplied, chunk_size);
                stream.next_in = @constCast(wire[supplied..].ptr);
                stream.avail_in = @intCast(amount);
                supplied += amount;
            }
            const before = stream.total_in;
            stream.next_out = &output;
            stream.avail_out = output.len;
            const status = C.inflate(&stream, C.Z_BLOCK);
            if (stream.total_out != 0) return error.LibzOutputBeforeHeaderBoundary;
            const offset = supplied - stream.avail_in;
            if (stream.total_in != offset) return error.LibzHeaderInputProgress;
            if (status == C.Z_DATA_ERROR and self.header.done == 0)
                return .{ .format = .rejected, .offset = offset };
            if (status != C.Z_OK) return error.LibzInflateHeader;
            // Z_BLOCK reports bit 7 when it stops after the byte-aligned wrapper.
            if (stream.data_type == 128) return .{
                .format = switch (self.header.done) {
                    1 => .gzip,
                    -1 => .zlib,
                    else => return error.LibzHeaderNotComplete,
                },
                .offset = offset,
            };
            if (stream.total_in == before) return error.LibzHeaderInputProgress;
        }
    }

    fn events(self: *const Oracle, offset: usize) ![5]HeaderEvent {
        const header = self.header;
        if (header.hcrc != 1 or header.extra == null or header.name == null or header.comment == null or
            header.extra_len == 0 or header.extra_len > self.extra.len)
            return error.LibzRichGzipMetadata;
        const name_end = std.mem.indexOfScalar(u8, &self.name, 0) orelse return error.LibzRichGzipMetadata;
        const comment_end = std.mem.indexOfScalar(u8, &self.comment, 0) orelse return error.LibzRichGzipMetadata;
        if (name_end == 0 or comment_end == 0) return error.LibzRichGzipMetadata;
        return .{
            .{ .start = .{
                .member_index = 0,
                .member_offset = 0,
                .text = header.text != 0,
                .mtime = @intCast(header.time),
                .extra_flags = @intCast(header.xflags),
                .os = @intCast(header.os),
                .has_extra = true,
                .has_filename = true,
                .has_comment = true,
                .has_header_crc = true,
            } },
            .{ .field = .{ .member_index = 0, .field = .extra, .offset = 0, .bytes = self.extra[0..header.extra_len] } },
            .{ .field = .{ .member_index = 0, .field = .filename, .offset = 0, .bytes = self.name[0..name_end] } },
            .{ .field = .{ .member_index = 0, .field = .comment, .offset = 0, .bytes = self.comment[0..comment_end] } },
            .{ .complete = .{ .member_index = 0, .header_end_offset = offset } },
        };
    }
};

const Callbacks = struct {
    wire: []const u8,
    plain: []const u8,
    chunk_size: usize,
    expected_events: []const HeaderEvent,
    delivered: usize = 0,
    short_read: bool = false,
    written: usize = 0,
    event_index: usize = 0,
    field_read: usize = 0,
    event_error: ?anyerror = null,

    fn readAt(context: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *Callbacks = @ptrCast(@alignCast(context));
        if (offset != input_offset + self.delivered or output.len == 0 or output.len > self.wire.len - self.delivered)
            return error.SourceReadFailed;
        const amount = @min(output.len, self.chunk_size);
        @memcpy(output[0..amount], self.wire[self.delivered..][0..amount]);
        self.delivered += amount;
        self.short_read = self.short_read or amount < output.len;
        return amount;
    }

    fn writeAt(context: *anyopaque, offset: u64, input: []const u8) error{SinkWriteFailed}!usize {
        const self: *Callbacks = @ptrCast(@alignCast(context));
        if (offset != output_offset + self.written or input.len == 0 or input.len > self.plain.len - self.written or
            !std.mem.eql(u8, input, self.plain[self.written..][0..input.len])) return error.SinkWriteFailed;
        self.written += input.len;
        return input.len;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }

    fn onEvent(context: ?*anyopaque, event: HeaderEvent) void {
        const self: *Callbacks = @ptrCast(@alignCast(context.?));
        if (self.event_error != null) return;
        self.match(event) catch |err| {
            self.event_error = err;
        };
    }

    fn match(self: *Callbacks, event: HeaderEvent) !void {
        if (self.event_index == self.expected_events.len or self.written != 0) return error.UnexpectedGzipHeaderEvent;
        const expected = self.expected_events[self.event_index];
        if (std.meta.activeTag(expected) != std.meta.activeTag(event)) return error.UnexpectedGzipHeaderEvent;
        switch (event) {
            .start => |start| if (!std.meta.eql(start, expected.start)) return error.GzipHeaderStartMismatch,
            .field => |field| {
                const remaining = expected.field.bytes[self.field_read..];
                if (field.field != expected.field.field or field.member_index != expected.field.member_index or
                    field.offset != self.field_read or field.bytes.len == 0 or field.bytes.len > remaining.len or
                    !std.mem.eql(u8, field.bytes, remaining[0..field.bytes.len])) return error.GzipHeaderFieldMismatch;
                self.field_read += field.bytes.len;
                if (self.field_read < expected.field.bytes.len) return;
                self.field_read = 0;
            },
            .complete => |complete| {
                if (!std.meta.eql(complete, expected.complete) or complete.header_end_offset > self.delivered)
                    return error.GzipHeaderCompletionMismatch;
            },
        }
        self.event_index += 1;
    }
};

fn checkVort(comptime Decoder: type, wire: []const u8, plain: []const u8, events: []const HeaderEvent, failure_offset: ?usize, chunk_size: usize) !void {
    var history: [32 * 1024]u8 = undefined;
    var scratch: [16]u8 = undefined;
    var callbacks: Callbacks = .{
        .wire = wire,
        .plain = plain,
        .chunk_size = chunk_size,
        .expected_events = events,
    };
    var decoder = try Decoder.init(.{
        .input_offset = input_offset,
        .input_len = wire.len,
        .output_offset = output_offset,
        .decode = .{ .max_output_len = plain.len, .expected_output_len = plain.len },
    }, &history, &scratch);
    const result = decoder.pumpWithHeaderEvents(.{
        .context = &callbacks,
        .len = input_offset + wire.len + 11,
        .read_at = Callbacks.readAt,
    }, .{
        .context = &callbacks,
        .write_at = Callbacks.writeAt,
        .set_len = Callbacks.setLen,
    }, .{ .context = &callbacks, .on_event = Callbacks.onEvent });

    if (callbacks.event_error) |err| return err;
    if (callbacks.event_index != events.len) return error.MissingGzipHeaderEvent;
    if (!callbacks.short_read) return error.MissingGzipHeaderShortRead;
    const snapshot = decoder.snapshot();
    if (failure_offset) |offset| {
        if (result) |_| return error.VortAcceptedBadFhcrc else |err| if (err != error.BadGzipHeader) return err;
        if (snapshot.done or snapshot.input_read != offset or snapshot.decoded_output != 0 or callbacks.written != 0)
            return error.VortBadFhcrcProgress;
    } else {
        const done = try result;
        if (!snapshot.done or done.input_read != wire.len or done.next_input_offset != input_offset + wire.len or
            done.output_written != plain.len or done.next_output_offset != output_offset + plain.len or callbacks.written != plain.len)
            return error.VortSourceHeaderDecodeProgress;
    }
}
