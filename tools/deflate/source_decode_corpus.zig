//! Load the bounded upstream corpus prepared by prepare_source_decode_corpus.py.
const std = @import("std");
const reference = @import("incremental_relaxed/reference.zig");
const Sha256 = std.crypto.hash.sha2.Sha256;

const Spec = struct {
    name: []const u8,
    wrapper: reference.Wrapper,
    wire_len: usize,
    member_len: usize,
    plain_len: usize,
};

const specs = [_]Spec{
    .{ .name = "fixed", .wrapper = .raw, .wire_len = 2, .member_len = 2, .plain_len = 0 },
    .{ .name = "stored", .wrapper = .raw, .wire_len = 6, .member_len = 6, .plain_len = 1 },
    .{ .name = "pull 17", .wrapper = .raw, .wire_len = 14, .member_len = 14, .plain_len = 0 },
    .{ .name = "long code", .wrapper = .raw, .wire_len = 23, .member_len = 23, .plain_len = 0 },
    .{ .name = "length extra", .wrapper = .raw, .wire_len = 15, .member_len = 15, .plain_len = 516 },
    .{ .name = "long distance and extra", .wrapper = .raw, .wire_len = 24, .member_len = 24, .plain_len = 518 },
    .{ .name = "window end", .wrapper = .raw, .wire_len = 46, .member_len = 46, .plain_len = 33025 },
    .{ .name = "inflate_fast TYPE return", .wrapper = .raw, .wire_len = 7, .member_len = 7, .plain_len = 0 },
    .{ .name = "copy direct from output", .wrapper = .raw, .wire_len = 8, .member_len = 4, .plain_len = 6 },
    .{ .name = "check adler32", .wrapper = .zlib, .wire_len = 9, .member_len = 9, .plain_len = 1 },
    .{ .name = "GH-1600 git pack object", .wrapper = .zlib, .wire_len = 46, .member_len = 26, .plain_len = 18 },
    .{ .name = "check gzip length", .wrapper = .gzip, .wire_len = 22, .member_len = 22, .plain_len = 0 },
    .{ .name = "GH-979 pigz-2.6.tar.gz", .wrapper = .gzip, .wire_len = 106840, .member_len = 106840, .plain_len = 432640 },
};

pub const Fixture = struct {
    spec: Spec,
    wire: []const u8,
    plain: []const u8,
};

pub const Counts = struct {
    accepted: usize = 0,
    truncated: usize = 0,
};

pub fn verifyIfRequested(allocator: std.mem.Allocator, out: *std.Io.Writer, comptime checkFixture: anytype) !void {
    const path = std.c.getenv("VORT_DEFLATE_UPSTREAM_CORPUS") orelse return;
    const io = std.Io.Threaded.global_single_threaded.io();
    var dir = try std.Io.Dir.cwd().openDir(io, std.mem.span(path), .{});
    defer dir.close(io);

    var counts: Counts = .{};
    var corpus_digest = Sha256.init(.{});
    for (specs) |spec| {
        errdefer std.log.err("upstream Deflate fixture={s}", .{spec.name});
        var name_buf: [64]u8 = undefined;
        const wire_name = try std.fmt.bufPrint(&name_buf, "{s}.wire", .{spec.name});
        const wire = try dir.readFileAlloc(io, wire_name, allocator, .limited(spec.wire_len + 1));
        defer allocator.free(wire);
        const plain_name = try std.fmt.bufPrint(&name_buf, "{s}.plain", .{spec.name});
        const plain = try dir.readFileAlloc(io, plain_name, allocator, .limited(spec.plain_len + 1));
        defer allocator.free(plain);
        if (wire.len != spec.wire_len or plain.len != spec.plain_len) return error.UpstreamDeflateFixtureLength;

        var wire_digest: [Sha256.digest_length]u8 = undefined;
        var plain_digest: [Sha256.digest_length]u8 = undefined;
        Sha256.hash(wire, &wire_digest, .{});
        Sha256.hash(plain, &plain_digest, .{});
        corpus_digest.update(spec.name);
        corpus_digest.update(&.{0});
        corpus_digest.update(&wire_digest);
        corpus_digest.update(&plain_digest);
        try checkFixture(.{ .spec = spec, .wire = wire, .plain = plain }, &counts);
    }
    if (counts.accepted != 34 or counts.truncated != 130) return error.MissingUpstreamDeflateCoverage;
    try out.print("deflate_upstream_source_decode_interop_ok zlib={s} fixtures={d} accepted={d} truncated={d} corpus_sha256={s}\n", .{
        std.mem.span(reference.C.zlibVersion()),                 specs.len, counts.accepted, counts.truncated,
        std.fmt.bytesToHex(corpus_digest.finalResult(), .lower),
    });
}
