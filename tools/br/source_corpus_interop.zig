//! Replay Brotli's checked-in compatibility inputs through the callback decoders.
const std = @import("std");
const fixture = @import("source_decode_fixture.zig");
const libbrotli = @import("libbrotli_runtime.zig");
const source_replay = @import("source_replay.zig");
const Sha256 = std.crypto.hash.sha2.Sha256;

const file_limit: std.Io.Limit = .limited(1024 * 1024);

const Coverage = struct {
    files: usize = 0,
    cuts: usize = 0,
    reference_full: usize = 0,
    reference_truncated: usize = 0,
    source: source_replay.Coverage = .{},
};

pub fn verify(
    io: std.Io,
    allocator: std.mem.Allocator,
    out: *std.Io.Writer,
    path: []const u8,
    reference: *const libbrotli.Runtime,
    take_output: fixture.TakeOutput,
) !void {
    var dir = try std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    defer {
        for (names.items) |name| allocator.free(name);
        names.deinit(allocator);
    }
    var iterator = dir.iterate();
    while (try iterator.next(io)) |entry| {
        if (entry.kind != .file or plaintextName(entry.name) == null) continue;
        const name = try allocator.dupe(u8, entry.name);
        errdefer allocator.free(name);
        try names.append(allocator, name);
    }
    if (names.items.len == 0) return error.MissingBrotliCompatibilityFiles;
    std.mem.sort([]const u8, names.items, {}, nameLessThan);

    var digest = Sha256.init(.{});
    var coverage: Coverage = .{};
    for (names.items) |name| {
        errdefer std.log.err("Brotli upstream fixture {s}", .{name});
        const wire = try dir.readFileAlloc(io, name, allocator, file_limit);
        defer allocator.free(wire);
        const plain = try dir.readFileAlloc(io, plaintextName(name).?, allocator, file_limit);
        defer allocator.free(plain);
        if (wire.len == 0) return error.EmptyBrotliCompatibilityWire;
        recordFixture(&digest, name, wire, plain);
        try checkFixture(allocator, reference, take_output, wire, plain, &coverage);
        coverage.files += 1;
    }
    const hexadecimal = std.fmt.bytesToHex(digest.finalResult(), .lower);
    try out.print(
        "br_source_upstream_testdata=ok libbrotli={x} files={d} cuts={d} reference_full={d} reference_truncated={d} " ++
            "progressive_full={d} progressive_truncated={d} verified_full={d} verified_truncated={d} short_reads={d} corpus_sha256={s}\n",
        .{
            reference.decoder_version(),        coverage.files,                   coverage.cuts,                         coverage.reference_full,
            coverage.reference_truncated,       coverage.source.progressive_full, coverage.source.progressive_truncated, coverage.source.verified_full,
            coverage.source.verified_truncated, coverage.source.short_reads,      &hexadecimal,
        },
    );
}

fn plaintextName(name: []const u8) ?[]const u8 {
    const marker = ".compressed";
    const start = std.mem.lastIndexOf(u8, name, marker) orelse return null;
    if (start == 0) return null;
    const suffix = name[start + marker.len ..];
    if (suffix.len != 0) {
        if (suffix.len < 2 or suffix[0] != '.') return null;
        for (suffix[1..]) |byte| if (!std.ascii.isDigit(byte)) return null;
    }
    return name[0..start];
}

fn nameLessThan(_: void, lhs: []const u8, rhs: []const u8) bool {
    return std.mem.lessThan(u8, lhs, rhs);
}

fn recordFixture(corpus: *Sha256, name: []const u8, wire: []const u8, plain: []const u8) void {
    var wire_digest: [Sha256.digest_length]u8 = undefined;
    var plain_digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(wire, &wire_digest, .{});
    Sha256.hash(plain, &plain_digest, .{});
    corpus.update(name);
    corpus.update(&.{0});
    corpus.update(&wire_digest);
    corpus.update(&plain_digest);
}

fn checkFixture(
    allocator: std.mem.Allocator,
    reference: *const libbrotli.Runtime,
    take_output: fixture.TakeOutput,
    wire: []const u8,
    plain: []const u8,
    coverage: *Coverage,
) !void {
    const history = try allocator.alloc(u8, plain.len);
    defer allocator.free(history);
    const stage = try allocator.alloc(u8, plain.len);
    defer allocator.free(stage);

    for (std.enums.values(fixture.Schedule)) |schedule| {
        errdefer std.log.err("Brotli upstream schedule {s}", .{@tagName(schedule)});
        const result = try fixture.decodeReference(reference, take_output, wire, plain, schedule);
        if (result.input_read != wire.len) return error.ReferenceDecodeBoundary;
        coverage.reference_full += 1;
        try source_replay.check(allocator, history, stage, .{ .wire = wire, .plain = plain }, schedule, &coverage.source);

        var previous: ?usize = null;
        for ([_]usize{ 0, wire.len / 2, wire.len - 1 }) |cut| {
            if (previous == cut) continue;
            previous = cut;
            errdefer std.log.err("Brotli upstream cut {d}/{d}", .{ cut, wire.len });
            if (fixture.decodeReference(reference, take_output, wire[0..cut], plain, schedule)) |_| {
                return error.ReferenceAcceptedTruncation;
            } else |err| {
                if (err != error.ReferenceDecodeTruncated) return err;
            }
            coverage.reference_truncated += 1;
            coverage.cuts += @intFromBool(schedule == .bytewise);
            try source_replay.check(allocator, history, stage, .{ .wire = wire, .plain = plain, .end = .{ .truncated = cut } }, schedule, &coverage.source);
        }
    }
}
