//! Untimed real-stream validation through the experimental public decode route.
pub const vort_internal_br_wide10_object = true;
const std = @import("std");
const vort = @import("vort");

pub fn main(init: std.process.Init) !void {
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);
    defer args.deinit();
    _ = args.next();
    const wire_path = args.next() orelse return error.MissingWire;
    const plain_path = args.next() orelse return error.MissingPlain;
    if (args.next() != null) return error.UnexpectedArgument;
    const wire = try std.Io.Dir.cwd().readFileAlloc(init.io, wire_path, init.gpa, .limited(64 * 1024 * 1024));
    defer init.gpa.free(wire);
    const plain = try std.Io.Dir.cwd().readFileAlloc(init.io, plain_path, init.gpa, .limited(64 * 1024 * 1024));
    defer init.gpa.free(plain);
    const storage = try init.gpa.alloc(u8, plain.len + 32);
    defer init.gpa.free(storage);
    @memset(storage, 0xa5);
    const written = try vort.brDecodeStreamInto(wire, storage[16..][0..plain.len]);
    if (written != plain.len or !std.mem.eql(u8, storage[16..][0..written], plain)) return error.ContentMismatch;
    if (!std.mem.allEqual(u8, storage[0..16], 0xa5) or !std.mem.allEqual(u8, storage[16 + plain.len ..], 0xa5)) return error.GuardChanged;
    var buffer: [4096]u8 = undefined;
    var out = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    try std.json.Stringify.value(.{ .schema = "vort.br.wide10-object-smoke.v1", .status = "ok", .wire_bytes = wire.len, .plain_bytes = plain.len, .written = written, .timed = false }, .{}, &out.interface);
    try out.interface.writeByte('\n');
    try out.interface.flush();
}
