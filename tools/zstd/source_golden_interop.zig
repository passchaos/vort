//! Compare the public Source sink decoder with the upstream golden decompression tests.
const std = @import("std");
const vort = @import("vort");
const Runtime = @import("libzstd_runtime.zig").Runtime;
const ReferenceStream = @import("source_sink_stream_reference.zig").Stream;

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectError = std.testing.expectError;
const Decoder = vort.ZstdSourceSinkDecoder;
const output_cap = 2 * 1024 * 1024;
const input_base: u64 = 0x1_0000_0042;
const output_base: u64 = 0x2_0000_0031;
const read_sizes = [_]usize{ 1, 7, 251 };
const write_size = 113;

// Complete lists of tracked .zst files in the respective directories at
// upstream commit 01b7154f1172432f8abe9b3bb9909e14a1176b7d.
const accepted = [_][]const u8{
    "golden-decompression/block-128k.zst",
    "golden-decompression/empty-block.zst",
    "golden-decompression/rle-first-block.zst",
    "golden-decompression/zeroSeq_2B.zst",
};
const rejected = [_][]const u8{
    "golden-decompression-errors/off0.bin.zst",
    "golden-decompression-errors/truncated_huff_state.zst",
    "golden-decompression-errors/zeroSeq_extraneous.zst",
};

const Source = struct {
    wire: []const u8,
    declared_len: usize,
    read_size: usize,
    short_reads: usize = 0,
    eof_reads: usize = 0,

    fn view(self: *Source) vort.ByteSource {
        return .{
            .context = self,
            .len = input_base + self.declared_len + 8,
            .read_at = readAt,
            .max_read_size = 512,
        };
    }

    fn readAt(raw: *anyopaque, absolute: u64, dest: []u8) error{SourceReadFailed}!usize {
        const self: *Source = @ptrCast(@alignCast(raw));
        if (absolute < input_base or absolute - input_base >= self.declared_len) return error.SourceReadFailed;
        const offset: usize = @intCast(absolute - input_base);
        if (dest.len > 512 or dest.len > self.declared_len - offset) return error.SourceReadFailed;
        if (offset >= self.wire.len) {
            self.eof_reads += 1;
            return 0;
        }
        const len = @min(dest.len, self.wire.len - offset, self.read_size);
        if (len < dest.len) self.short_reads += 1;
        @memcpy(dest[0..len], self.wire[offset..][0..len]);
        return len;
    }
};

const Sink = struct {
    output: []u8,
    written: usize = 0,
    short_writes: usize = 0,
    attempts: usize = 0,

    fn view(self: *Sink) vort.ByteSink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 251 };
    }

    fn writeAt(raw: *anyopaque, absolute: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Sink = @ptrCast(@alignCast(raw));
        self.attempts += 1;
        const len = @min(bytes.len, write_size);
        if (absolute != output_base + self.written or bytes.len > 251 or len > self.output.len - self.written)
            return error.SinkWriteFailed;
        if (len < bytes.len) self.short_writes += 1;
        @memcpy(self.output[self.written..][0..len], bytes[0..len]);
        self.written += len;
        return len;
    }

    fn setLen(raw: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        const self: *Sink = @ptrCast(@alignCast(raw));
        self.attempts += 1;
        return error.SinkWriteFailed;
    }
};

const Expected = union(enum) {
    complete: usize,
    truncated: struct { input: usize = 0, output: usize = 0 },
    corrupt,
};

const Audit = struct {
    workspace: vort.ZstdSourceFrameWorkspace,
    scratch: []u8,
    output: []u8,
    runs: usize = 0,
    short_reads: usize = 0,
    short_writes: usize = 0,

    fn run(self: *Audit, wire: []const u8, declared_len: usize, plain: []const u8, expected: Expected) !void {
        for (read_sizes) |read_size| {
            for ([_]bool{ false, true }) |verified| {
                errdefer std.debug.print("Source case wire={d} declared={d} read={d} verified={} expected={s}\n", .{
                    wire.len, declared_len, read_size, verified, @tagName(expected),
                });
                var source: Source = .{ .wire = wire, .declared_len = declared_len, .read_size = read_size };
                var sink: Sink = .{ .output = self.output };
                var decoder: Decoder = undefined;
                const options: Decoder.Options = .{
                    .input_offset = input_base,
                    .input_len = declared_len,
                    .output_offset = output_base,
                    .decode = .{ .max_window_size = output_cap, .frame_decoded_max = output_cap, .total_decoded_max = output_cap },
                };
                if (verified) {
                    try decoder.initVerified(source.view(), self.workspace, self.scratch, options);
                } else {
                    try decoder.init(source.view(), self.workspace, options);
                }

                const result = decoder.pump(sink.view());
                const progress = decoder.snapshot();
                try expectEqual(sink.written, progress.output_written);
                try expectEqual(output_base + sink.written, progress.next_output_offset);
                try expect(sink.written <= plain.len);
                try expectEqualSlices(u8, plain[0..sink.written], sink.output[0..sink.written]);
                try expectEqual(expected == .complete, progress.done);
                switch (expected) {
                    .complete => |frames| {
                        const done = try result;
                        try expectEqual(frames, done.data_frames);
                        try expectEqual(0, done.skippable_frames);
                        try expectEqual(wire.len, done.input_read);
                        try expectEqual(input_base + wire.len, done.next_input_offset);
                        try expectEqual(plain.len, sink.written);
                        try expectEqual(plain.len, progress.complete_output_written);
                    },
                    .truncated => |checkpoint| {
                        try expectError(error.TruncatedFrame, result);
                        try expectEqual(input_base + checkpoint.input, progress.next_input_offset);
                        try expectEqual(checkpoint.output, progress.complete_output_written);
                        if (verified) {
                            try expectEqual(checkpoint.output, sink.written);
                            try expectEqual(0, progress.pending_output);
                            if (checkpoint.output == 0) try expectEqual(0, sink.attempts);
                        }
                        if (declared_len > wire.len) try expect(source.eof_reads > 0);
                    },
                    .corrupt => {
                        if (result) |_| return error.CorruptFixtureAccepted else |err| switch (err) {
                            error.CorruptFrame, error.TruncatedFrame, error.InvalidHuffmanCode, error.InvalidMatch => {},
                            else => return err,
                        }
                        try expectEqual(0, progress.complete_output_written);
                        if (verified) {
                            try expectEqual(0, progress.pending_output);
                            try expectEqual(0, sink.attempts);
                        }
                    },
                }
                self.runs += 1;
                self.short_reads += source.short_reads;
                self.short_writes += sink.short_writes;
            }
        }
    }
};

const ReferenceResult = struct { status: enum { complete, truncated, corrupt }, frames: usize, written: usize };

fn decodeReference(runtime: *Runtime, wire: []const u8, output: []u8, read_size: usize) !ReferenceResult {
    var stream = try ReferenceStream.init(runtime, wire);
    defer stream.deinit();
    stream.input.size = @min(wire.len, read_size);
    var frames: usize = 0;
    while (true) {
        const hint = stream.step(output, write_size) catch |err| switch (err) {
            error.ReferenceCorruptionDetected => return .{ .status = .corrupt, .frames = frames, .written = stream.written },
            error.ReferenceDecodeStalled => {
                if (stream.input.pos != wire.len or stream.written == output.len) return err;
                return .{ .status = .truncated, .frames = frames, .written = stream.written };
            },
            else => return err,
        };
        if (hint == 0) {
            frames += 1;
            if (stream.input.pos == wire.len)
                return .{ .status = .complete, .frames = frames, .written = stream.written };
        }
        if (stream.input.pos == stream.input.size)
            stream.input.size += @min(wire.len - stream.input.size, read_size);
    }
}

fn verifyComplete(runtime: *Runtime, wire: []const u8, plain: []const u8, output: []u8, frames: usize) !void {
    for (read_sizes) |read_size| {
        const result = try decodeReference(runtime, wire, output, read_size);
        try expectEqual(ReferenceResult{ .status = .complete, .frames = frames, .written = plain.len }, result);
        try expectEqualSlices(u8, plain, output[0..result.written]);
    }
}

fn printFixture(out: *std.Io.Writer, path: []const u8, wire: []const u8, plain_len: usize, prefixes: usize, status: []const u8) !void {
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(wire, &digest, .{});
    try out.print("fixture={s} compressed={d} decoded={d} sha256={s} truncated_prefixes={d} status={s}\n", .{
        path, wire.len, plain_len, std.fmt.bytesToHex(digest, .lower), prefixes, status,
    });
    try out.flush();
}

pub fn verify(io: std.Io, backing_allocator: std.mem.Allocator, out: *std.Io.Writer, runtime: *Runtime, path: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(backing_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const directory = try std.Io.Dir.cwd().openDir(io, path, .{});
    defer directory.close(io);
    var literals: [17]u8 = undefined;
    var sequences: [31]u8 = undefined;
    var audit: Audit = .{
        .workspace = .{
            .history = try allocator.alloc(u8, output_cap),
            .staging = try allocator.alloc(u8, 128 * 1024),
            .literal_page = &literals,
            .sequence_page = &sequences,
        },
        .scratch = try allocator.alloc(u8, output_cap),
        .output = try allocator.alloc(u8, output_cap),
    };
    const reference_out = try allocator.alloc(u8, output_cap);
    var wires: [accepted.len][]const u8 = undefined;
    var plains: [accepted.len][]const u8 = undefined;
    var prefixes: usize = 0;
    for (accepted, &wires, &plains) |name, *wire, *plain| {
        errdefer std.debug.print("Upstream golden fixture {s}\n", .{name});
        wire.* = try directory.readFileAlloc(io, name, allocator, .limited(1 << 20));
        const len = runtime.decompress(reference_out.ptr, reference_out.len, wire.ptr, wire.len);
        if (runtime.is_error(len) != 0 or wire.len == 0) return error.ReferenceDecodeFailed;
        plain.* = try allocator.dupe(u8, reference_out[0..len]);
        try verifyComplete(runtime, wire.*, plain.*, reference_out, 1);
        try audit.run(wire.*, wire.len, plain.*, .{ .complete = 1 });
        for (1..wire.len) |cut| {
            errdefer std.debug.print("Truncated at byte {d}\n", .{cut});
            const prefix = wire.*[0..cut];
            const reference = try decodeReference(runtime, prefix, reference_out, read_sizes[2]);
            try expectEqual(.truncated, reference.status);
            try expectEqual(0, reference.frames);
            try audit.run(prefix, cut, plain.*, .{ .truncated = .{} });
        }
        const prefix = wire.*[0 .. wire.len - 1];
        try audit.run(prefix, wire.len, plain.*, .{ .truncated = .{} });
        prefixes += wire.len - 1;
        try printFixture(out, name, wire.*, plain.len, wire.len - 1, "decoded");
    }
    for (rejected) |name| {
        errdefer std.debug.print("Upstream invalid golden fixture {s}\n", .{name});
        const wire = try directory.readFileAlloc(io, name, allocator, .limited(1 << 20));
        for (read_sizes) |read_size| {
            const reference = try decodeReference(runtime, wire, reference_out, read_size);
            try expectEqual(ReferenceResult{ .status = .corrupt, .frames = 0, .written = 0 }, reference);
        }
        try audit.run(wire, wire.len, "", .corrupt);
        try printFixture(out, name, wire, 0, 0, "rejected");
    }

    const wire = try std.mem.concat(allocator, u8, &wires);
    const plain = try std.mem.concat(allocator, u8, &plains);
    const frame_boundary = wire.len - wires[wires.len - 1].len;
    const output_boundary = plain.len - plains[plains.len - 1].len;
    try verifyComplete(runtime, wire, plain, reference_out, wires.len);
    try audit.run(wire, wire.len, plain, .{ .complete = wires.len });
    try verifyComplete(runtime, wire[0..frame_boundary], plain[0..output_boundary], reference_out, wires.len - 1);
    try audit.run(wire[0..frame_boundary], frame_boundary, plain[0..output_boundary], .{ .complete = wires.len - 1 });
    const truncated = wire[0 .. wire.len - 1];
    const reference = try decodeReference(runtime, truncated, reference_out, read_sizes[1]);
    try expectEqual(.truncated, reference.status);
    try expectEqual(wires.len - 1, reference.frames);
    const interrupted: Expected = .{ .truncated = .{ .input = frame_boundary, .output = output_boundary } };
    try audit.run(truncated, truncated.len, plain, interrupted);
    try audit.run(truncated, wire.len, plain, interrupted);

    try out.print("upstream_golden accepted={d} rejected={d} truncated_prefixes={d} concatenation_cases=4 source_sink_runs={d} short_reads={d} short_writes={d} status=ok\n", .{
        accepted.len, rejected.len, prefixes, audit.runs, audit.short_reads, audit.short_writes,
    });
}
