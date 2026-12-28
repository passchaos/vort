//! Frequency probe for the deflate ladder's `fastest` static table.
//!
//! The `fastest` rung ships one trained Huffman table instead of rebuilding a
//! dynamic tree per block. This probe records the symbol distribution the
//! greedy hash parse actually produces on a declared training corpus, so the
//! table is reproducible from the corpus fingerprints in
//! `docs/performance/deflate-level-ladder-*`.
//!
//! Usage:
//!   deflate-fastest-table-probe --input PATH [--input PATH]... [--block-bytes N]
//!
//! Output is one JSON object with `literal_frequencies` (286 entries),
//! `distance_frequencies` (30 entries), per-input byte counts and SHA-256
//! digests.
const std = @import("std");
const vort = @import("vort");

pub fn main(init: std.process.Init) !void {
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);
    defer args.deinit();
    _ = args.next();

    var inputs: std.ArrayList([]const u8) = .empty;
    defer inputs.deinit(init.gpa);
    var block_bytes: usize = 32 * 1024;

    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--input")) {
            try inputs.append(init.gpa, args.next() orelse return error.MissingInputPath);
            continue;
        }
        if (std.mem.eql(u8, arg, "--block-bytes")) {
            block_bytes = try std.fmt.parseInt(usize, args.next() orelse return error.MissingBlockBytes, 10);
            continue;
        }
        return error.UnknownArgument;
    }
    if (inputs.items.len == 0) return error.MissingInputPath;

    const compression = try vort.optionsForDeflateLadderLevel(.level_1);
    var matcher = vort.deflate.IncrementalDeflateMatcher{};
    defer matcher.deinit(init.gpa);
    var tokens: std.ArrayList(vort.lz77.Token) = .empty;
    defer tokens.deinit(init.gpa);

    var literal_frequencies: [286]u64 = @splat(0);
    var distance_frequencies: [30]u64 = @splat(0);
    var blocks: usize = 0;

    var output = std.Io.Writer.Allocating.init(init.gpa);
    defer output.deinit();
    try output.writer.writeAll("{\"inputs\":[");
    for (inputs.items, 0..) |path, index| {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, path, init.gpa, .limited(256 * 1024 * 1024));
        defer init.gpa.free(bytes);
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
        var offset: usize = 0;
        while (offset < bytes.len) {
            const len = @min(block_bytes, bytes.len - offset);
            const window = @min(offset, vort.lz77.default_window_len);
            const history = bytes[offset - window .. offset];
            const plan = try matcher.plan(init.gpa, &tokens, bytes[offset..][0..len], history, compression.lz77_options, false);
            for (plan.dynamic.literal_frequencies, 0..) |frequency, symbol| {
                literal_frequencies[symbol] += frequency;
            }
            for (plan.dynamic.distance_frequencies, 0..) |frequency, symbol| {
                distance_frequencies[symbol] += frequency;
            }
            blocks += 1;
            offset += len;
        }
        if (index != 0) try output.writer.writeAll(",");
        try output.writer.print(
            "{{\"path\":\"{s}\",\"bytes\":{d},\"sha256\":\"{x}\"}}",
            .{ path, bytes.len, &digest },
        );
    }
    try output.writer.writeAll("],");
    // Every block ends with EOB, which the matcher's token histogram does not
    // count.
    literal_frequencies[256] += blocks;
    try output.writer.print("\"blocks\":{d},\"literal_frequencies\":[", .{blocks});
    for (literal_frequencies, 0..) |frequency, symbol| {
        if (symbol != 0) try output.writer.writeAll(",");
        try output.writer.print("{d}", .{frequency});
    }
    try output.writer.writeAll("],\"distance_frequencies\":[");
    for (distance_frequencies, 0..) |frequency, symbol| {
        if (symbol != 0) try output.writer.writeAll(",");
        try output.writer.print("{d}", .{frequency});
    }
    try output.writer.writeAll("]}\n");

    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writerStreaming(init.io, &stdout_buffer);
    const stdout = &stdout_writer.interface;
    try stdout.writeAll(output.written());
    try stdout.flush();
}
