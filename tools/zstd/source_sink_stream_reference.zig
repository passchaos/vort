//! Buffered libzstd stream progress for the source-to-sink differential gate.
const std = @import("std");
const Runtime = @import("libzstd_runtime.zig").Runtime;

const In = extern struct { src: [*]const u8, size: usize, pos: usize = 0 };
const Out = extern struct { dst: [*]u8, size: usize, pos: usize = 0 };
const DecompressStream = *const fn (*anyopaque, *Out, *In) callconv(.c) usize;
const RefPrefix = *const fn (*anyopaque, [*]const u8, usize) callconv(.c) usize;
const GetErrorCode = *const fn (usize) callconv(.c) c_uint;
const corruption_detected = 20; // ZSTD_error_corruption_detected in zstd_errors.h.
const checksum_wrong = 22; // ZSTD_error_checksum_wrong in zstd_errors.h.

pub const Stream = struct {
    runtime: *Runtime,
    decompress: DecompressStream,
    get_error_code: GetErrorCode,
    context: *anyopaque,
    input: In,
    written: usize = 0,

    pub fn init(runtime: *Runtime, wire: []const u8) !Stream {
        return .{
            .runtime = runtime,
            .decompress = runtime.library.lookup(DecompressStream, "ZSTD_decompressStream") orelse return error.ReferenceUnavailable,
            .get_error_code = runtime.library.lookup(GetErrorCode, "ZSTD_getErrorCode") orelse return error.ReferenceUnavailable,
            .context = runtime.create_dctx() orelse return error.ReferenceUnavailable,
            .input = .{ .src = wire.ptr, .size = wire.len },
        };
    }

    pub fn deinit(self: Stream) void {
        _ = self.runtime.free_dctx(self.context);
    }

    pub fn setPrefix(self: Stream, prefix: []const u8) !void {
        const bind = self.runtime.library.lookup(RefPrefix, "ZSTD_DCtx_refPrefix") orelse return error.ReferenceUnavailable;
        if (self.runtime.is_error(bind(self.context, prefix.ptr, prefix.len)) != 0) return error.ReferenceDecodeFailed;
    }

    pub fn step(self: *Stream, output: []u8, limit: usize) !usize {
        const room = output[self.written..][0..@min(limit, output.len - self.written)];
        const before = self.input.pos;
        var out: Out = .{ .dst = room.ptr, .size = room.len };
        const status = self.decompress(self.context, &out, &self.input);
        if (self.runtime.is_error(status) != 0) {
            return switch (self.get_error_code(status)) {
                corruption_detected => error.ReferenceCorruptionDetected,
                checksum_wrong => error.ChecksumMismatch,
                else => error.ReferenceDecodeFailed,
            };
        }
        if (status != 0 and before == self.input.pos and out.pos == 0) return error.ReferenceDecodeStalled;
        self.written += out.pos;
        return status;
    }

    pub fn element(self: *Stream, output: []u8, input_end: usize, output_end: usize) !void {
        while (try self.step(output, 1021) != 0) {}
        try std.testing.expectEqual(input_end, self.input.pos);
        try std.testing.expectEqual(output_end, self.written);
    }
};
