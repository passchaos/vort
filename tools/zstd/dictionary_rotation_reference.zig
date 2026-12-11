//! libzstd's incremental end-of-element positions for a multi-DDict stream.
const std = @import("std");
const Runtime = @import("libzstd_runtime.zig").Runtime;

pub const Boundary = struct { input_end: usize, output_end: usize };
const In = extern struct { src: ?*const anyopaque, size: usize, pos: usize = 0 };
const Out = extern struct { dst: ?*anyopaque, size: usize, pos: usize = 0 };
const SetParameter = *const fn (*anyopaque, c_int, c_int) callconv(.c) usize;
const CreateDDict = *const fn ([*]const u8, usize) callconv(.c) ?*anyopaque;
const FreeDDict = *const fn (?*anyopaque) callconv(.c) usize;
const RefDDict = *const fn (*anyopaque, *const anyopaque) callconv(.c) usize;
const DecompressStream = *const fn (*anyopaque, *Out, *In) callconv(.c) usize;
// ZSTD_d_refMultipleDDicts uses ZSTD_d_experimentalParam4 in zstd.h.
const ref_multiple_ddicts = 1003;

pub fn verify(runtime: Runtime, serialized: [2][]const u8, wire: []const u8, plain: []const u8, boundaries: []const Boundary) !usize {
    var library = runtime.library;
    const set = library.lookup(SetParameter, "ZSTD_DCtx_setParameter") orelse return 0;
    const create = library.lookup(CreateDDict, "ZSTD_createDDict") orelse return 0;
    const free = library.lookup(FreeDDict, "ZSTD_freeDDict") orelse return 0;
    const attach = library.lookup(RefDDict, "ZSTD_DCtx_refDDict") orelse return 0;
    const decode = library.lookup(DecompressStream, "ZSTD_decompressStream") orelse return 0;

    var dictionaries: [serialized.len]?*anyopaque = @splat(null);
    defer for (dictionaries) |dictionary| {
        if (dictionary) |ddict| _ = free(ddict);
    };
    for (serialized, &dictionaries) |bytes, *dictionary|
        dictionary.* = create(bytes.ptr, bytes.len) orelse return error.ReferenceDecodeFailed;

    var verified: usize = 0;
    for ([_]usize{ 1, 23 }) |fragment| {
        const context = runtime.create_dctx() orelse return error.ReferenceDecodeFailed;
        defer _ = runtime.free_dctx(context);
        if (runtime.is_error(set(context, ref_multiple_ddicts, 1)) != 0) return 0;
        for (dictionaries) |dictionary| {
            if (runtime.is_error(attach(context, dictionary.?)) != 0) return error.ReferenceDecodeFailed;
        }
        var read: usize = 0;
        var written: usize = 0;
        for (boundaries) |boundary| {
            while (true) {
                var scratch: [113]u8 = undefined;
                const bytes = wire[read..][0..@min(fragment, wire.len - read)];
                var input: In = .{ .src = bytes.ptr, .size = bytes.len };
                var output: Out = .{ .dst = &scratch, .size = scratch.len };
                const status = decode(context, &output, &input);
                if (runtime.is_error(status) != 0 or input.pos > bytes.len or output.pos > scratch.len)
                    return error.ReferenceDecodeFailed;
                if (output.pos > plain.len - written or
                    !std.mem.eql(u8, scratch[0..output.pos], plain[written..][0..output.pos]))
                    return error.ReferenceStreamMismatch;
                read += input.pos;
                written += output.pos;
                if (status == 0) break;
                if (input.pos == 0 and output.pos == 0) return error.ReferenceDecodeStalled;
            }
            if (read != boundary.input_end or written != boundary.output_end)
                return error.ReferenceStreamMismatch;
            verified += 1;
        }
        if (read != wire.len or written != plain.len) return error.ReferenceStreamMismatch;
    }
    return verified;
}
