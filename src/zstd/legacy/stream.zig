//! Resumable decoding of one frame of a legacy Zstd format.
//!
//! The caller feeds the compressed bytes and takes the decoded bytes in
//! pieces of any size. The decoder keeps the header of the frame and of a
//! block, gathers the compressed bytes of one block in a buffer the caller
//! provides, decodes the block into another, and takes the bytes before a
//! match from a `History`. It allocates nothing. The reference library
//! streams the frames of 0.4 to 0.7 the same way and decodes the frames of
//! 0.1 to 0.3 only as a whole.

const std = @import("std");
const decoder = @import("decoder.zig");
const count = @import("../../io/stream_count.zig");

pub const Error = decoder.Error || std.mem.Allocator.Error || error{OutputLimitExceeded};
pub const Version = decoder.Version;
pub const block_size_max = decoder.block_size_max;

/// Where a stream keeps the output it has handed out, and from where it
/// takes the bytes before a match.
pub const History = struct {
    context: *const anyopaque,
    /// Records bytes handed to the caller, in order.
    append: *const fn (context: *const anyopaque, bytes: []const u8) Error!void,
    /// Copies a match as `decoder.MatchSource.copy` describes it.
    copy: decoder.MatchSource,
};

/// What one call to `step` achieved.
pub const Step = struct {
    input_read: usize,
    output_written: usize,
    /// The end mark of the frame was read, and no byte after it.
    finished: bool,
};

/// The decoder of one frame of format `version`.
pub fn StreamOf(comptime version: Version) type {
    return struct {
        const Self = @This();

        const Stage = enum { header, block_header, payload, flush, raw, repeated_byte, repeated, done };

        decoder: decoder.DecoderOf(version) = .{},
        stage: Stage = .header,
        /// The frame header as it arrives.
        header: [decoder.frame_header_max]u8 = undefined,
        header_len: usize = 0,
        header_size: usize = decoder.frame_header_max,
        /// The header of the current block as it arrives.
        block_header: [3]u8 = undefined,
        block_header_len: usize = 0,
        block: decoder.BlockHeader = undefined,
        /// Compressed bytes of the current block gathered so far.
        payload_len: usize = 0,
        /// Output of the current block, and how much of it was handed out.
        decoded_len: usize = 0,
        decoded_pos: usize = 0,
        /// Output of the current raw or repeated block still to produce.
        remaining: usize = 0,
        repeated_byte: u8 = 0,
        /// Output of the frame handed out so far.
        produced: decoder.Count = 0,
        last_step: Step = .{ .input_read = 0, .output_written = 0, .finished = false },
        /// Largest block the caller admits, serialized or regenerated.
        max_block_size: usize = block_size_max,
        /// The 22 bits of XXH64 of the output that the end mark of a frame
        /// of 0.7 carries, once it was read.
        expected_checksum: ?u32 = null,

        /// Start a frame whose header the caller parsed and consumed
        /// already, so that `step` reads block headers from its first call.
        pub fn startAfterHeader(self: *Self, header: decoder.FrameHeader) Error!void {
            try self.decoder.beginFrame(header);
            self.stage = .block_header;
        }

        /// Load `dictionary` as the content that precedes the frame, as
        /// `DecoderOf.loadDictionary` does.
        pub fn loadDictionary(self: *Self, dictionary: []const u8) Error!void {
            try self.decoder.loadDictionary(dictionary);
        }

        /// Decode from `input` into `output` until the input is exhausted,
        /// the output is full or the frame ends. `payload` receives the
        /// compressed bytes of one block and `decoded` the output of one;
        /// each needs `block_size_max` bytes. `history` receives the output
        /// handed out and provides the bytes before a match.
        pub fn step(
            self: *Self,
            input: []const u8,
            output: []u8,
            payload: []u8,
            decoded: []u8,
            history: History,
        ) Error!Step {
            self.last_step = .{ .input_read = 0, .output_written = 0, .finished = false };
            if (payload.len < block_size_max or decoded.len < block_size_max) return error.OutputTooSmall;
            self.decoder.capacity = decoded.len;
            self.decoder.match_source = history.copy;
            var input_pos: usize = 0;
            var output_pos: usize = 0;
            defer self.last_step = .{ .input_read = input_pos, .output_written = output_pos, .finished = self.stage == .done };
            while (true) {
                switch (self.stage) {
                    .header => {
                        // Five bytes name the format and describe the rest
                        // of the header, which the frames of 0.1 to 0.3
                        // reduce to the magic number.
                        const prefix: usize = if (version == .v01 or version == .v02 or version == .v03) 4 else 5;
                        if (self.header_len < prefix) {
                            const n = @min(prefix - self.header_len, input.len - input_pos);
                            @memcpy(self.header[self.header_len..][0..n], input[input_pos..][0..n]);
                            self.header_len += n;
                            input_pos += n;
                            if (self.header_len < prefix) break;
                        }
                        self.header_size = try decoder.frameHeaderSize(version, self.header[0..self.header_len]);
                        const n = @min(self.header_size - self.header_len, input.len - input_pos);
                        @memcpy(self.header[self.header_len..][0..n], input[input_pos..][0..n]);
                        self.header_len += n;
                        input_pos += n;
                        if (self.header_len < self.header_size) break;
                        const frame_header = try decoder.frameHeaderOf(version, self.header[0..self.header_size]);
                        try self.decoder.beginFrame(frame_header);
                        self.stage = .block_header;
                    },
                    .block_header => {
                        const n = @min(3 - self.block_header_len, input.len - input_pos);
                        @memcpy(self.block_header[self.block_header_len..][0..n], input[input_pos..][0..n]);
                        self.block_header_len += n;
                        input_pos += n;
                        if (self.block_header_len < 3) break;
                        self.block_header_len = 0;
                        self.block = try decoder.parseBlockHeader(version, &self.block_header);
                        // The size field of an end mark holds a checksum.
                        if (self.block.kind != .end and self.block.size > self.max_block_size) return error.OutputLimitExceeded;
                        switch (self.block.kind) {
                            .end => {
                                if (version == .v07 and self.decoder.frame_checksum) self.expected_checksum = @intCast(self.block.size);
                                try self.decoder.endFrame(self.produced, null, @intCast(self.block.size));
                                self.stage = .done;
                                return .{ .input_read = input_pos, .output_written = output_pos, .finished = true };
                            },
                            .compressed => {
                                self.payload_len = 0;
                                self.stage = .payload;
                            },
                            .raw => {
                                self.remaining = self.block.size;
                                self.stage = .raw;
                            },
                            .repeated => {
                                self.stage = .repeated_byte;
                            },
                        }
                    },
                    .repeated_byte => {
                        if (input_pos == input.len) break;
                        self.repeated_byte = input[input_pos];
                        input_pos += 1;
                        self.remaining = self.block.size;
                        self.stage = .repeated;
                    },
                    .payload => {
                        const n = @min(self.block.size - self.payload_len, input.len - input_pos);
                        @memcpy(payload[self.payload_len..][0..n], input[input_pos..][0..n]);
                        self.payload_len += n;
                        input_pos += n;
                        if (self.payload_len < self.block.size) break;
                        self.decoder.committed = self.produced;
                        self.decoded_len = self.decoder.decodeBlockInto(payload[0..self.block.size], decoded, 0) catch |err| {
                            // The buffer holds the largest block a frame may hold.
                            return if (err == error.OutputTooSmall) error.CorruptFrame else err;
                        };
                        if (self.decoded_len > self.max_block_size) return error.OutputLimitExceeded;
                        self.decoded_pos = 0;
                        self.stage = .flush;
                    },
                    .flush => {
                        if (self.decoded_pos == self.decoded_len) {
                            // The block has been handed out and becomes history.
                            self.stage = .block_header;
                            continue;
                        }
                        if (output_pos == output.len) break;
                        const n = @min(self.decoded_len - self.decoded_pos, output.len - output_pos);
                        const next_produced = try count.addLocal(self.produced, n);
                        @memcpy(output[output_pos..][0..n], decoded[self.decoded_pos..][0..n]);
                        try history.append(history.context, output[output_pos..][0..n]);
                        self.decoded_pos += n;
                        output_pos += n;
                        self.produced = next_produced;
                    },
                    .raw => {
                        if (self.remaining == 0) {
                            self.stage = .block_header;
                            continue;
                        }
                        if (input_pos == input.len or output_pos == output.len) break;
                        const n = @min(@min(self.remaining, input.len - input_pos), output.len - output_pos);
                        const next_produced = try count.addLocal(self.produced, n);
                        @memcpy(output[output_pos..][0..n], input[input_pos..][0..n]);
                        try history.append(history.context, output[output_pos..][0..n]);
                        self.remaining -= n;
                        input_pos += n;
                        output_pos += n;
                        self.produced = next_produced;
                    },
                    .repeated => {
                        if (self.remaining == 0) {
                            self.stage = .block_header;
                            continue;
                        }
                        if (output_pos == output.len) break;
                        const n = @min(self.remaining, output.len - output_pos);
                        const next_produced = try count.addLocal(self.produced, n);
                        @memset(output[output_pos..][0..n], self.repeated_byte);
                        try history.append(history.context, output[output_pos..][0..n]);
                        self.remaining -= n;
                        output_pos += n;
                        self.produced = next_produced;
                    },
                    .done => break,
                }
            }
            return .{ .input_read = input_pos, .output_written = output_pos, .finished = false };
        }

        pub fn hasPendingOutput(self: *const Self) bool {
            return switch (self.stage) {
                .flush => self.decoded_pos < self.decoded_len,
                .repeated => self.remaining != 0,
                else => false,
            };
        }

        /// Compare the 22 bits of XXH64 of the output that the caller
        /// hashed with the end mark of the frame. Nothing to do when the
        /// frame of 0.7 carries no checksum or the frame is of an earlier
        /// format.
        pub fn verifyChecksum(self: *Self, actual: u32) Error!void {
            const expected = self.expected_checksum orelse return;
            self.expected_checksum = null;
            try self.decoder.endFrame(self.produced, actual, expected);
        }
    };
}

/// The format of the legacy frame at the start of `frame`, or null when
/// its magic number is not one of the earlier formats.
pub fn versionOf(frame: []const u8) ?Version {
    if (frame.len < 4) return null;
    const magic = std.mem.readInt(u32, frame[0..4], .little);
    inline for (std.meta.fields(Version)) |field| {
        const version: Version = @enumFromInt(field.value);
        if (magic == version.magic()) return version;
    }
    return null;
}

/// A decoder of any earlier format. The workspaces are large, so allocate
/// this rather than placing it on the stack.
pub const Stream = union(enum) {
    v01: StreamOf(.v01),
    v02: StreamOf(.v02),
    v03: StreamOf(.v03),
    v04: StreamOf(.v04),
    v05: StreamOf(.v05),
    v06: StreamOf(.v06),
    v07: StreamOf(.v07),

    pub fn init(version: Version) Stream {
        return switch (version) {
            .v01 => .{ .v01 = .{} },
            .v02 => .{ .v02 = .{} },
            .v03 => .{ .v03 = .{} },
            .v04 => .{ .v04 = .{} },
            .v05 => .{ .v05 = .{} },
            .v06 => .{ .v06 = .{} },
            .v07 => .{ .v07 = .{} },
        };
    }

    pub fn startAfterHeader(self: *Stream, header: decoder.FrameHeader) Error!void {
        switch (self.*) {
            inline else => |*stream| try stream.startAfterHeader(header),
        }
    }

    /// Admit no block larger than `limit` bytes, serialized or regenerated.
    pub fn maxBlockSize(self: *Stream, limit: usize) void {
        switch (self.*) {
            inline else => |*stream| stream.max_block_size = limit,
        }
    }

    pub fn loadDictionary(self: *Stream, dictionary: []const u8) Error!void {
        switch (self.*) {
            inline else => |*stream| try stream.loadDictionary(dictionary),
        }
    }

    pub fn step(self: *Stream, input: []const u8, output: []u8, payload: []u8, decoded: []u8, history: History) Error!Step {
        return switch (self.*) {
            inline else => |*stream| stream.step(input, output, payload, decoded, history),
        };
    }

    pub fn verifyChecksum(self: *Stream, actual: u32) Error!void {
        switch (self.*) {
            inline else => |*stream| try stream.verifyChecksum(actual),
        }
    }

    pub fn hasPendingOutput(self: *const Stream) bool {
        return switch (self.*) {
            inline else => |*stream| stream.hasPendingOutput(),
        };
    }

    pub fn lastStep(self: *const Stream) Step {
        return switch (self.*) {
            inline else => |*stream| stream.last_step,
        };
    }
};

test "Zstd legacy streams decode frames fed in pieces of any size" {
    const support = @import("test_support.zig");
    const v04_tests = @import("v04_tests.zig");
    const v05_tests = @import("v05_tests.zig");
    const v06_tests = @import("v06_tests.zig");
    const v07_tests = @import("v07_tests.zig");
    const allocator = support.allocator;

    // A history that keeps everything handed out, as a ring larger than
    // any window would.
    const Keep = struct {
        a: std.mem.Allocator,
        bytes: std.ArrayList(u8) = .empty,
        fn append(context: *const anyopaque, bytes: []const u8) Error!void {
            const self: *const @This() = @ptrCast(@alignCast(context));
            @constCast(self).bytes.appendSlice(self.a, bytes) catch return error.OutputTooSmall;
        }
        fn copy(context: *const anyopaque, history: []const u8, output: []u8, written: *usize, block_start: usize, position: decoder.Count, distance: usize, length: usize) decoder.Error!void {
            _ = position;
            const self: *const @This() = @ptrCast(@alignCast(context));
            if (block_start > written.* or distance == 0) return error.CorruptFrame;
            const current = written.* - block_start;
            if (distance > self.bytes.items.len + history.len + current) return error.CorruptFrame;
            if (output.len - written.* < length) return error.OutputTooSmall;
            for (0..length) |i| {
                if (distance <= current + i) {
                    output[written.* + i] = output[written.* + i - distance];
                    continue;
                }
                const back = distance - current - i;
                if (back <= self.bytes.items.len) {
                    output[written.* + i] = self.bytes.items[self.bytes.items.len - back];
                } else {
                    output[written.* + i] = history[history.len - (back - self.bytes.items.len)];
                }
            }
            written.* += length;
        }
    };

    const payload = try allocator.alloc(u8, block_size_max);
    defer allocator.free(payload);
    const decoded = try allocator.alloc(u8, block_size_max);
    defer allocator.free(decoded);
    const expected = try allocator.alloc(u8, 70000);
    defer allocator.free(expected);
    const output = try allocator.alloc(u8, 70000);
    defer allocator.free(output);

    inline for (.{ v04_tests.fixtures, v05_tests.fixtures, v06_tests.fixtures, v07_tests.fixtures }) |fixtures| {
        inline for (fixtures) |fixture| {
            const wire = try support.decodeHex(fixture.name ++ ".frame.hex");
            defer allocator.free(wire);
            var prng = std.Random.DefaultPrng.init(fixture.output_hash);
            const random = prng.random();
            for (0..3) |_| {
                var keep: Keep = .{ .a = allocator };
                defer keep.bytes.deinit(allocator);
                var stream = Stream.init(versionOf(wire).?);
                const history = History{ .context = &keep, .append = Keep.append, .copy = .{ .context = &keep, .copy = Keep.copy } };
                var input_pos: usize = 0;
                var output_pos: usize = 0;
                var finished = false;
                while (!finished) {
                    const in = @min(random.intRangeAtMost(usize, 1, 400), wire.len - input_pos);
                    const out = @min(random.intRangeAtMost(usize, 0, 300), fixture.output_len - output_pos);
                    const result = try stream.step(wire[input_pos..][0..in], output[output_pos..][0..out], payload, decoded, history);
                    input_pos += result.input_read;
                    output_pos += result.output_written;
                    finished = result.finished;
                }
                try std.testing.expectEqual(wire.len, input_pos);
                try std.testing.expectEqual(fixture.output_len, output_pos);
                try support.expectHash(fixture.output_hash, output[0..output_pos]);
            }
        }
    }
}
