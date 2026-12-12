//! Replay Brotli's checked-in compatibility inputs through the callback decoders.
const std = @import("std");
const vort = @import("vort");
const fixture = @import("source_decode_fixture.zig");
const libbrotli = @import("libbrotli_runtime.zig");
const Sha256 = std.crypto.hash.sha2.Sha256;

const file_limit: std.Io.Limit = .limited(1024 * 1024);

const Coverage = struct {
    files: usize = 0,
    cuts: usize = 0,
    reference_full: usize = 0,
    reference_truncated: usize = 0,
    progressive_full: usize = 0,
    progressive_truncated: usize = 0,
    verified_full: usize = 0,
    verified_truncated: usize = 0,
    short_reads: usize = 0,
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
            reference.decoder_version(),  coverage.files,            coverage.cuts,                  coverage.reference_full,
            coverage.reference_truncated, coverage.progressive_full, coverage.progressive_truncated, coverage.verified_full,
            coverage.verified_truncated,  coverage.short_reads,      &hexadecimal,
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
        try checkDecoders(allocator, history, stage, wire, wire.len, plain, schedule, coverage);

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
            try checkDecoders(allocator, history, stage, wire, cut, plain, schedule, coverage);
        }
    }
}

fn checkDecoders(
    allocator: std.mem.Allocator,
    history: []u8,
    stage: []u8,
    wire: []const u8,
    offered: usize,
    plain: []const u8,
    schedule: fixture.Schedule,
    coverage: *Coverage,
) !void {
    inline for (.{ vort.BrotliSourceDecoder, vort.BrotliCopySourceDecoder }) |Decoder| {
        const owned = Decoder == vort.BrotliSourceDecoder;
        inline for (.{ false, true }) |verified| {
            errdefer std.log.err("Brotli upstream owned_history={} verified={}", .{ owned, verified });
            const storage = if (owned) allocator else history;
            var scratch: [257]u8 = undefined;
            var input: fixture.Input = .{ .bytes = wire[0..offered], .schedule = schedule, .fail_at = null };
            var source = input.source();
            // The logical source still has the suffix. Reads past the declared
            // range fail even when the decoder would only take a short read.
            source.len = fixture.input_offset + wire.len;
            var output: fixture.Output = .{ .expected = plain, .schedule = schedule, .fail_at = null };
            if (verified) output.input_boundary = .{ .source = &input, .len = wire.len };
            const options: Decoder.Options = .{
                .input_offset = fixture.input_offset,
                .input_len = offered,
                .output_offset = fixture.output_offset,
                .decode = .{ .max_output_len = plain.len },
            };
            var decoder = if (verified)
                try Decoder.initVerified(options, storage, &scratch, stage)
            else
                try Decoder.init(options, storage, &scratch);
            defer decoder.deinit();

            const result = decoder.pump(source, output.sink());
            const snapshot = decoder.snapshot();
            if (input.delivered != offered or snapshot.input_read != offered or snapshot.output_written != output.written)
                return error.SourceCorpusProgress;
            if (offered == wire.len) {
                const done = try result;
                if (done.input_read != wire.len or done.next_input_offset != fixture.input_offset + wire.len or
                    done.output_written != plain.len or done.next_output_offset != fixture.output_offset + plain.len or
                    output.written != plain.len or !snapshot.done or snapshot.pending_output != 0)
                    return error.SourceCorpusBoundary;
                if (verified) coverage.verified_full += 1 else coverage.progressive_full += 1;
            } else {
                if (result) |_| {
                    return error.SourceAcceptedTruncation;
                } else |err| {
                    if (err != error.TruncatedFrame) return err;
                }
                if (snapshot.done or (verified and (output.attempts != 0 or snapshot.pending_output != 0)))
                    return error.SourceCorpusTruncatedOutput;
                const reads = input.attempts;
                const writes = output.attempts;
                if (decoder.pump(source, output.sink())) |_| {
                    return error.SourceAcceptedTruncation;
                } else |err| {
                    if (err != error.TruncatedFrame) return err;
                }
                if (input.attempts != reads or output.attempts != writes or !std.meta.eql(snapshot, decoder.snapshot()))
                    return error.SourceCorpusTruncatedProgress;
                if (verified) coverage.verified_truncated += 1 else coverage.progressive_truncated += 1;
            }
            coverage.short_reads += input.short_reads;
        }
    }
}
