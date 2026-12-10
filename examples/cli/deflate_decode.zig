//! Raw Deflate and zlib file and pipe commands.
const std = @import("std");
const vort = @import("vort");
const stdio = @import("decode_stdio.zig");

const Mode = enum {
    raw,
    raw_dict,
    zlib,
    zlib_dict,
    zlib_concat,
    zlib_dict_concat,

    fn usesDictionary(self: Mode) bool {
        return switch (self) {
            .raw_dict, .zlib_dict, .zlib_dict_concat => true,
            else => false,
        };
    }
};

const modes = std.StaticStringMap(Mode).initComptime(.{
    .{ "decode-raw-file", .raw },
    .{ "decode-raw-dict-file", .raw_dict },
    .{ "decode-zlib-file", .zlib },
    .{ "decode-zlib-dict-file", .zlib_dict },
    .{ "decode-zlib-concat-file", .zlib_concat },
    .{ "decode-zlib-dict-concat-file", .zlib_dict_concat },
});

pub fn commandMode(command: []const u8) ?Mode {
    return modes.get(command);
}

pub fn decodeFile(mode: Mode, init: std.process.Init, args: *std.process.Args.Iterator, stdout: *std.Io.Writer) !void {
    const input = args.next() orelse return error.MissingCorpusPath;
    const output = args.next() orelse return error.MissingCorpusPath;
    const dict_path = if (mode.usesDictionary()) args.next() orelse return error.MissingCorpusPath else null;
    const limit_text = args.next();
    const dir = std.Io.Dir.cwd();
    const file_limit: std.Io.Limit = .limited(128 * 1024 * 1024);
    if (stdio.isStdio(input) or stdio.isStdio(output)) {
        const limit = if (limit_text) |text| try std.fmt.parseInt(vort.StreamCount, text, 10) else std.math.maxInt(vort.StreamCount);
        const file = if (dict_path) |path| try dir.openFile(init.io, path, .{}) else null;
        defer if (file) |dict| dict.close(init.io);
        return decodePipe(mode, init.io, input, output, file, limit);
    }

    const limit = if (limit_text) |text| try std.fmt.parseInt(usize, text, 10) else null;
    const wire = try dir.readFileAlloc(init.io, input, init.gpa, file_limit);
    defer init.gpa.free(wire);
    const dict = if (dict_path) |path| try dir.readFileAlloc(init.io, path, init.gpa, file_limit) else null;
    defer if (dict) |bytes| init.gpa.free(bytes);
    const decoded = try decodeOwned(mode, init.gpa, wire, dict, limit);
    defer init.gpa.free(decoded);
    try dir.writeFile(init.io, .{ .sub_path = output, .data = decoded });
    try stdout.print("compressed_bytes={d}", .{wire.len});
    if (dict) |bytes| try stdout.print(" dictionary_bytes={d}", .{bytes.len});
    try stdout.print(" decoded_bytes={d} path={s}\n", .{ decoded.len, output });
}

fn readPipeDictionary(io: std.Io, file: std.Io.File, target: anytype, comptime raw: bool) !void {
    var chunk: [vort.lz77.default_window_len]u8 = undefined;
    if (raw) {
        // Raw Deflate addresses only the suffix and carries no DICTID.
        const stat = try file.stat(io);
        if (stat.kind == .file and stat.size > chunk.len) {
            if (try file.readPositionalAll(io, &chunk, stat.size - chunk.len) != chunk.len)
                return error.EndOfStream;
            return target.seedDictionary(&chunk);
        }
    }
    while (true) {
        const n = file.readStreaming(io, &.{&chunk}) catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
        if (raw) try target.appendDictionary(chunk[0..n]) else try target.update(chunk[0..n]);
    }
}

fn decodePipe(mode: Mode, io: std.Io, input: []const u8, output: []const u8, dict: ?std.Io.File, limit: vort.StreamCount) !void {
    var history: [vort.lz77.default_window_len]u8 = undefined;
    switch (mode) {
        .raw, .raw_dict => {
            const Decoder = vort.RawDeflateIncrementalFixedLiteralDecoder;
            var decoder = try Decoder.initWithHistory(.{ .max_output_len = limit }, &history);
            if (dict) |file| try readPipeDictionary(io, file, &decoder, true);
            try stdio.decode(io, input, output, &decoder);
        },
        else => {
            const Decoder = vort.ZlibIncrementalDecoder;
            const options: Decoder.Options = .{
                .allow_concatenated = mode == .zlib_concat or mode == .zlib_dict_concat,
                .max_output_len = limit,
            };
            var builder: vort.ZlibPreparedDictionary.Builder = .{};
            var decoder = if (dict) |file| prepared: {
                try readPipeDictionary(io, file, &builder, false);
                break :prepared try Decoder.initWithPreparedDictionary(options, &history, builder.finish());
            } else try Decoder.init(options, &history);
            stdio.decode(io, input, output, &decoder) catch |err| {
                // The incremental API can request another dictionary. The
                // file command has one explicit binding and uses the same
                // DICTID mismatch error as its one-shot entry point.
                if (err == error.NeedDictionary and dict != null) return error.ChecksumMismatch;
                return err;
            };
        },
    }
}

fn decodeOwned(mode: Mode, allocator: std.mem.Allocator, wire: []const u8, dict: ?[]const u8, limit: ?usize) ![]u8 {
    return switch (mode) {
        .raw => if (limit) |n|
            vort.decodeRawDeflateAllocLimited(allocator, wire, n)
        else
            vort.decodeRawDeflateAlloc(allocator, wire),
        .raw_dict => if (limit) |n|
            vort.decodeRawDeflateAllocWithDictionaryLimited(allocator, wire, dict.?, n)
        else
            vort.decodeRawDeflateAllocWithDictionary(allocator, wire, dict.?),
        .zlib => if (limit) |n|
            vort.decodeZlibAllocLimited(allocator, wire, n)
        else
            vort.decodeZlibAlloc(allocator, wire),
        .zlib_dict => if (limit) |n|
            vort.decodeZlibAllocWithDictionaryLimited(allocator, wire, dict.?, n)
        else
            vort.decodeZlibAllocWithDictionary(allocator, wire, dict.?),
        .zlib_concat => if (limit) |n|
            vort.decodeZlibConcatenatedAllocLimited(allocator, wire, n)
        else
            vort.decodeZlibConcatenatedAlloc(allocator, wire),
        .zlib_dict_concat => if (limit) |n|
            vort.decodeZlibConcatenatedAllocWithDictionaryLimited(allocator, wire, dict.?, n)
        else
            vort.decodeZlibConcatenatedAllocWithDictionary(allocator, wire, dict.?),
    };
}
