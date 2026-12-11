const std = @import("std");
const vort = @import("vort");
const decoded_output = @import("decode_output.zig");
const controls = @import("zstd_controls.zig");
const stdio = @import("decode_stdio.zig");

const default_stdio_window: vort.StreamCount = 128 * 1024 * 1024;

const Mode = enum { hex, file, file_to, size_hex, size_file };
const modes = std.StaticStringMap(Mode).initComptime(.{
    .{ "decode-zstd-native-hex", .hex },
    .{ "decode-zstd-native-file", .file },
    .{ "decode-zstd-native-file-to", .file_to },
    .{ "size-zstd-native-hex", .size_hex },
    .{ "size-zstd-native-file", .size_file },
});

const Options = struct {
    max_output: ?vort.StreamCount = null,
    max_window_size: ?vort.StreamCount = null,
    max_block_size: ?usize = null,
    max_skippable_bytes: ?vort.StreamCount = null,
    max_total_memory: ?usize = null,

    fn parse(args: *std.process.Args.Iterator) !Options {
        var options: Options = .{};
        while (args.next()) |arg| {
            if (controls.optionValue("--max-window-size", arg, args) catch return error.InvalidZstdDecodeOption) |text| {
                try setLimit(vort.StreamCount, &options.max_window_size, text);
            } else if (controls.optionValue("--max-block-size", arg, args) catch return error.InvalidZstdDecodeOption) |text| {
                try setLimit(usize, &options.max_block_size, text);
                const size = options.max_block_size.?;
                if (size == 0 or size > std.compress.zstd.block_size_max) return error.InvalidZstdDecodeOption;
            } else if (controls.optionValue("--max-skippable-bytes", arg, args) catch return error.InvalidZstdDecodeOption) |text| {
                try setLimit(vort.StreamCount, &options.max_skippable_bytes, text);
            } else if (controls.optionValue("--max-total-memory", arg, args) catch return error.InvalidZstdDecodeOption) |text| {
                try setLimit(usize, &options.max_total_memory, text);
            } else {
                if (std.mem.startsWith(u8, arg, "--") or options.max_output != null)
                    return error.InvalidZstdDecodeOption;
                options.max_output = try controls.parseLogicalLimit(arg);
            }
        }
        return options;
    }

    fn setLimit(comptime T: type, limit: *?T, text: []const u8) !void {
        if (limit.* != null or text.len == 0) return error.InvalidZstdDecodeOption;
        for (text) |char| if (!std.ascii.isDigit(char)) return error.InvalidZstdDecodeOption;
        limit.* = try std.fmt.parseInt(T, text, 10);
    }

    fn frameOptions(self: Options) ?vort.ZstdFrameDecodeOptions {
        if (self.max_window_size == null and self.max_block_size == null and
            self.max_skippable_bytes == null and self.max_total_memory == null) return null;
        return .{
            .max_window_size = self.max_window_size orelse std.math.maxInt(vort.StreamCount),
            .max_block_size = self.max_block_size orelse std.compress.zstd.block_size_max,
            .max_skippable_bytes = self.max_skippable_bytes orelse std.math.maxInt(vort.StreamCount),
            .max_output_len = self.max_output orelse std.math.maxInt(vort.StreamCount),
            .max_total_working_memory = self.max_total_memory,
        };
    }

    fn decodedSize(self: Options, compressed: []const u8) !vort.StreamCount {
        if (self.frameOptions()) |options|
            return vort.zstdDecodedFrameSizeWithOptions(compressed, options);
        if (self.max_output) |limit|
            return vort.zstdDecodedNativeFrameSizeLimited(compressed, limit);
        return vort.zstdDecodedNativeFrameSize(compressed);
    }

    fn decodeAlloc(self: Options, allocator: std.mem.Allocator, compressed: []const u8, legacy_limit: ?usize) ![]u8 {
        if (self.frameOptions()) |options|
            return vort.zstdDecodeFrameAllocWithOptions(allocator, compressed, options);
        if (legacy_limit) |limit|
            return vort.zstdDecodeNativeFrameAllocLimited(allocator, compressed, limit);
        return vort.zstdDecodeNativeFrameAlloc(allocator, compressed);
    }

    fn reportLimit(self: Options, io: std.Io, err: anyerror) void {
        if (err != error.OutputLimitExceeded) return;
        if (self.max_window_size == null and self.max_block_size == null and self.max_skippable_bytes == null) return;
        // The library uses the same error for these limits. Report configured
        // limits rather than attributing the refusal to the wrong one.
        var buffer: [160]u8 = undefined;
        var writer = std.Io.File.stderr().writerStreaming(io, &buffer);
        writer.interface.writeAll("zstd_decode_limit_exceeded") catch return;
        if (self.max_window_size) |window| writer.interface.print(" max_window_size={d}", .{window}) catch return;
        if (self.max_block_size) |block| writer.interface.print(" max_block_size={d}", .{block}) catch return;
        if (self.max_skippable_bytes) |skip| writer.interface.print(" max_skippable_bytes={d}", .{skip}) catch return;
        if (self.max_output) |limit| writer.interface.print(" max_output={d}", .{limit}) catch return;
        writer.interface.writeAll("\n") catch return;
        writer.interface.flush() catch {};
    }
};

pub fn dispatch(command: []const u8, init: std.process.Init, args: *std.process.Args.Iterator, stdout: *std.Io.Writer) !bool {
    const mode = modes.get(command) orelse return false;
    const is_hex = mode == .hex or mode == .size_hex;
    const is_size = mode == .size_hex or mode == .size_file;
    const input = args.next() orelse return if (is_hex) error.MissingHexInput else error.MissingCorpusPath;
    const output_path = if (mode == .file_to) args.next() orelse return error.MissingCorpusPath else null;
    const options = try Options.parse(args);
    if (output_path) |path| {
        if (stdio.isStdio(input) or stdio.isStdio(path)) {
            const window = options.max_window_size orelse default_stdio_window;
            var decoder = vort.ZstdNativeIncrementalFrameDecoder.initWithOptions(init.gpa, .{
                .max_output_len = options.max_output orelse std.math.maxInt(vort.StreamCount),
                .max_window_size = window,
                .max_block_size = options.max_block_size orelse std.compress.zstd.block_size_max,
                .max_skippable_bytes = options.max_skippable_bytes orelse std.math.maxInt(vort.StreamCount),
                .max_working_memory = options.max_total_memory orelse std.math.maxInt(usize),
            });
            defer decoder.deinit();
            stdio.decode(init.io, input, path, &decoder) catch |err| {
                var pipe_options = options;
                pipe_options.max_window_size = window;
                pipe_options.reportLimit(init.io, err);
                return err;
            };
            return true;
        }
    }
    const legacy_limit = if (!is_size and options.frameOptions() == null) try controls.localLimit(options.max_output) else null;
    const compressed = if (is_hex)
        try decoded_output.hexToOwnedBytes(init.gpa, input)
    else
        try std.Io.Dir.cwd().readFileAlloc(init.io, input, init.gpa, .limited(128 * 1024 * 1024));
    defer init.gpa.free(compressed);

    if (is_size) {
        const size = options.decodedSize(compressed) catch |err| {
            options.reportLimit(init.io, err);
            return err;
        };
        try stdout.print("zstd_native_compressed_bytes={d} decoded_bytes={d}\n", .{ compressed.len, size });
    } else {
        const decoded = options.decodeAlloc(init.gpa, compressed, legacy_limit) catch |err| {
            options.reportLimit(init.io, err);
            return err;
        };
        defer init.gpa.free(decoded);
        if (output_path) |path| {
            try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = decoded });
            try stdout.print("zstd_native_compressed_bytes={d} decoded_bytes={d} path={s}\n", .{ compressed.len, decoded.len, path });
        } else try decoded_output.printDecoded(stdout, "zstd_native", compressed.len, decoded);
    }
    return true;
}
