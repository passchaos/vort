//! Vort-only deflate ladder harness.
//!
//! It drives exactly the incremental "best" encoder that a PNG row writer
//! uses (`ZlibIncrementalBestEncoder` with a fixed block length, adaptive
//! block sizing and boundary lookahead disabled) for zlib levels 1...9 and
//! reports, per (input, level):
//!
//!   * encoded bytes,
//!   * output SHA-256,
//!   * per-encode wall time (min/median/max over repeats),
//!   * whether every repeat produced byte-identical output,
//!   * whether the `fresh` (new encoder per repeat) and `reuse`
//!     (`nextStreamExactSize` on one encoder) lifecycles agree byte for byte.
//!
//! The last column is the state-reset contract: a reused encoder must emit
//! the same independent RFC 1950 stream as a freshly constructed one.
//!
//! Usage:
//!   bench [--input PATH]... [--levels 0,1,...,9] [--repeat N] [--warmup N]
//!         [--block-bytes N] [--chunk-bytes N] [--csv PATH] [--no-decode]
//!         [--dump DIR] [--mode fresh|reuse|both]
//!
//! Level zero is the ladder's own `fastest` rung (single-slot match probe,
//! fixed Huffman codes, stored fallback); levels 1...9 stay zlib-compatible
//! and resolve through `vort.zlibIncrementalBestLadderOptions`.
//!
//! Without `--input` the harness uses three built-in synthetic cases so it
//! always has a self-contained signal.
const std = @import("std");
const vort = @import("vort");

const max_level = 9;
const level_count = max_level + 1;

const Options = struct {
    block_bytes: usize = 32 * 1024,
    chunk_bytes: usize = 0,
    repeat: usize = 3,
    warmup: usize = 1,
    levels: [level_count]bool = @splat(true),
    mode: Mode = .both,
    decode_check: bool = true,
    csv_path: ?[]const u8 = null,
    /// Directory that receives one `<case>-l<level>.zlib` stream per fresh
    /// lifecycle row, so an independent decoder can verify the exact wire.
    dump_dir: ?[]const u8 = null,
    /// Diagnostic lz77 overrides applied on top of the resolved level options.
    patch: Patch = .{},

    const Mode = enum { fresh, reuse, both };
};

/// Level-diagnostic overrides. Every field is optional so the harness can
/// attribute a ladder inversion to one knob at a time instead of guessing.
const Patch = struct {
    parser: ?enum { hash, lazy, optimal } = null,
    min_savings_bits: ?usize = null,
    min_match: ?usize = null,
    max_match: ?usize = null,
    nice_len: ?usize = null,
    max_chain: ?usize = null,
    max_candidates: ?usize = null,
    lazy_min_gain: ?usize = null,
    window_len: ?usize = null,
    selection: ?enum { stored_fixed, stored_fixed_dynamic } = null,
    label: ?[]const u8 = null,
};

const Row = struct {
    name: []const u8,
    variant: []const u8,
    input_bytes: usize,
    level: u8,
    lifecycle: []const u8,
    encoded_bytes: usize,
    digest: [32]u8,
    repeats: usize,
    distinct_outputs: usize,
    min_ns: u64,
    median_ns: u64,
    max_ns: u64,
    decoded_ok: bool,
    reference_digest: [32]u8,
    matches_reference: bool,
};

const Case = struct {
    name: []const u8,
    bytes: []const u8,
    owned: bool = false,
};

const builtin = [_]Case{
    .{ .name = "text", .bytes = ("the quick brown fox jumps over the lazy dog, " ++
        "and the lazy dog does not mind at all. ") ** 400 },
    .{ .name = "structured", .bytes = ("abcabcabcabc xyz xyz xyz lorem ipsum lorem ipsum " ++
        "00010203040506070809 ") ** 400 },
    .{ .name = "rle", .bytes = ("aaaaaaaaaaaaaaaa" ++
        "0123456789abcdef") ** 800 },
};

pub fn main(init: std.process.Init) !void {
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);
    defer args.deinit();
    _ = args.next();

    var options: Options = .{};
    var cases: std.ArrayList(Case) = .empty;
    defer {
        for (cases.items) |case| if (case.owned) init.gpa.free(case.bytes);
        cases.deinit(init.gpa);
    }

    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--input")) {
            const path = args.next() orelse return error.MissingInputPath;
            const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, path, init.gpa, .limited(128 * 1024 * 1024));
            try cases.append(init.gpa, .{ .name = path, .bytes = bytes, .owned = true });
            continue;
        }
        if (std.mem.eql(u8, arg, "--levels")) {
            const spec = args.next() orelse return error.MissingLevels;
            options.levels = @splat(false);
            var it = std.mem.tokenizeScalar(u8, spec, ',');
            while (it.next()) |item| {
                const level = std.fmt.parseInt(u8, item, 10) catch return error.InvalidLevels;
                if (level > max_level) return error.InvalidLevels;
                options.levels[level] = true;
            }
            continue;
        }
        if (std.mem.eql(u8, arg, "--repeat")) {
            options.repeat = try std.fmt.parseInt(usize, args.next() orelse return error.MissingRepeat, 10);
            continue;
        }
        if (std.mem.eql(u8, arg, "--warmup")) {
            options.warmup = try std.fmt.parseInt(usize, args.next() orelse return error.MissingWarmup, 10);
            continue;
        }
        if (std.mem.eql(u8, arg, "--block-bytes")) {
            options.block_bytes = try std.fmt.parseInt(usize, args.next() orelse return error.MissingBlockBytes, 10);
            continue;
        }
        if (std.mem.eql(u8, arg, "--chunk-bytes")) {
            options.chunk_bytes = try std.fmt.parseInt(usize, args.next() orelse return error.MissingChunkBytes, 10);
            continue;
        }
        if (std.mem.eql(u8, arg, "--csv")) {
            options.csv_path = args.next() orelse return error.MissingCsvPath;
            continue;
        }
        if (std.mem.eql(u8, arg, "--dump")) {
            options.dump_dir = args.next() orelse return error.MissingDumpPath;
            continue;
        }
        if (std.mem.eql(u8, arg, "--mode")) {
            const value = args.next() orelse return error.MissingMode;
            options.mode = if (std.mem.eql(u8, value, "fresh"))
                .fresh
            else if (std.mem.eql(u8, value, "reuse"))
                .reuse
            else if (std.mem.eql(u8, value, "both"))
                .both
            else
                return error.InvalidMode;
            continue;
        }
        if (std.mem.eql(u8, arg, "--no-decode")) {
            options.decode_check = false;
            continue;
        }
        if (std.mem.eql(u8, arg, "--patch")) {
            try applyPatch(&options.patch, args.next() orelse return error.MissingPatch);
            continue;
        }
        return error.UnknownArgument;
    }
    if (options.repeat == 0) return error.InvalidRepeat;
    if (cases.items.len == 0)
        for (builtin) |case| try cases.append(init.gpa, case);

    var output = std.Io.Writer.Allocating.init(init.gpa);
    defer output.deinit();
    try writeCsvHeader(&output.writer);

    var rows: std.ArrayList(Row) = .empty;
    defer rows.deinit(init.gpa);

    for (cases.items) |case| {
        for (options.levels, 0..) |enabled, level_index| {
            if (!enabled) continue;
            const level: u8 = @intCast(level_index);

            var reference_digest: [32]u8 = undefined;
            var have_reference = false;
            var lifecycles: [2]bool = undefined;
            const lifecycle_len: usize = switch (options.mode) {
                .fresh => blk: {
                    lifecycles[0] = false;
                    break :blk 1;
                },
                .reuse => blk: {
                    lifecycles[0] = true;
                    break :blk 1;
                },
                .both => blk: {
                    lifecycles[0] = true;
                    lifecycles[1] = false;
                    break :blk 2;
                },
            };
            for (lifecycles[0..lifecycle_len]) |reuse| {
                const row = try measureCase(init, init.gpa, case, level, reuse, options, &have_reference, &reference_digest);
                try rows.append(init.gpa, row);
                try writeCsvRow(&output.writer, row);
            }
        }
    }

    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writerStreaming(init.io, &stdout_buffer);
    const stdout = &stdout_writer.interface;
    try stdout.writeAll(output.written());
    try stdout.flush();

    if (options.csv_path) |path|
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = output.written() });

    for (rows.items) |row| {
        if (row.distinct_outputs != 1) {
            std.debug.print("NON-DETERMINISTIC {s} level={d} lifecycle={s}: {d} distinct outputs over {d} repeats\n", .{
                row.name, row.level, row.lifecycle, row.distinct_outputs, row.repeats,
            });
            return error.NonDeterministicEncoder;
        }
        if (!row.matches_reference) {
            std.debug.print("LIFECYCLE MISMATCH {s} level={d}: {s} differs from the reference lifecycle\n", .{
                row.name, row.level, row.lifecycle,
            });
            return error.LifecycleMismatch;
        }
        if (!row.decoded_ok) {
            std.debug.print("ROUNDTRIP MISMATCH {s} level={d} lifecycle={s}\n", .{ row.name, row.level, row.lifecycle });
            return error.RoundTripMismatch;
        }
    }
}

fn measureCase(
    init: std.process.Init,
    allocator: std.mem.Allocator,
    case: Case,
    level: u8,
    reuse: bool,
    options: Options,
    have_reference: *bool,
    reference_digest: *[32]u8,
) !Row {
    const expected_output = case.bytes.len + case.bytes.len / 8 + 4096;
    const encoded = try allocator.alloc(u8, expected_output);
    defer allocator.free(encoded);

    var reused_encoder: Encoder = undefined;
    var have_reused = false;
    defer if (have_reused) reused_encoder.deinit();

    var timings = try allocator.alloc(u64, options.repeat);
    defer allocator.free(timings);
    var digests = try allocator.alloc([32]u8, options.repeat);
    defer allocator.free(digests);
    var sizes = try allocator.alloc(usize, options.repeat);
    defer allocator.free(sizes);
    var decoded_ok = true;

    var first = true;
    for (0..options.repeat + options.warmup) |index| {
        var fresh_encoder: Encoder = undefined;
        defer if (!reuse) fresh_encoder.deinit();
        const current: *Encoder = if (reuse) blk: {
            if (!have_reused) {
                reused_encoder = try makeEncoder(allocator, level, case.bytes.len, options);
                have_reused = true;
            } else if (!first) {
                var next_options = reused_encoder.options;
                next_options.raw.max_input_len = case.bytes.len;
                try reused_encoder.nextStreamExactSize(next_options, &.{}, case.bytes.len);
            }
            break :blk &reused_encoder;
        } else blk: {
            fresh_encoder = try makeEncoder(allocator, level, case.bytes.len, options);
            break :blk &fresh_encoder;
        };
        first = false;
        const start = std.Io.Clock.awake.now(init.io);
        const written = pump(init.gpa, current, case.bytes, encoded, options.chunk_bytes) catch |err| {
            std.debug.print("encode failed for {s} level={d} lifecycle={s} repeat={d}: {s}\n", .{
                case.name, level, if (reuse) "reuse" else "fresh", index, @errorName(err),
            });
            return err;
        };
        const elapsed: u64 = @intCast(start.durationTo(std.Io.Clock.awake.now(init.io)).nanoseconds);
        if (index < options.warmup) continue;
        const slot = index - options.warmup;
        timings[slot] = elapsed;
        sizes[slot] = written;
        std.crypto.hash.sha2.Sha256.hash(encoded[0..written], &digests[slot], .{});
        if (options.decode_check and decoded_ok) {
            const plain = vort.decodeZlibAlloc(init.gpa, encoded[0..written]) catch |err| {
                std.debug.print("decode failed for {s} level={d}: {s}\n", .{ case.name, level, @errorName(err) });
                decoded_ok = false;
                continue;
            };
            defer init.gpa.free(plain);
            if (!std.mem.eql(u8, plain, case.bytes)) decoded_ok = false;
        }
    }

    var distinct: usize = 1;
    for (digests[1..], 1..) |digest, index| {
        for (digests[0..index]) |earlier| {
            if (std.mem.eql(u8, &digest, &earlier)) break;
        } else distinct += 1;
    }
    std.mem.sort(u64, timings, {}, comptime std.sort.asc(u64));
    const median = timings[timings.len / 2];

    if (options.dump_dir) |directory| {
        if (!reuse) {
            const name = std.fs.path.basename(case.name);
            const path = try std.fmt.allocPrint(allocator, "{s}/{s}-l{d}.zlib", .{ directory, name, level });
            defer allocator.free(path);
            try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = encoded[0..sizes[0]] });
        }
    }

    const observed = digests[0];
    const matches_reference = if (!have_reference.*) blk: {
        have_reference.* = true;
        reference_digest.* = observed;
        break :blk true;
    } else std.mem.eql(u8, &observed, reference_digest);

    return .{
        .name = case.name,
        .variant = options.patch.label orelse "base",
        .input_bytes = case.bytes.len,
        .level = level,
        .lifecycle = if (reuse) "reuse" else "fresh",
        .encoded_bytes = sizes[0],
        .digest = observed,
        .repeats = options.repeat,
        .distinct_outputs = distinct,
        .min_ns = timings[0],
        .median_ns = median,
        .max_ns = timings[timings.len - 1],
        .decoded_ok = decoded_ok,
        .reference_digest = reference_digest.*,
        .matches_reference = matches_reference,
    };
}

const Encoder = vort.ZlibIncrementalBestEncoder;

fn applyPatch(patch: *Patch, spec: []const u8) !void {
    var it = std.mem.tokenizeScalar(u8, spec, ',');
    while (it.next()) |item| {
        const eq = std.mem.indexOfScalar(u8, item, '=') orelse return error.InvalidPatch;
        const key = item[0..eq];
        const value = item[eq + 1 ..];
        if (std.mem.eql(u8, key, "parser")) {
            patch.parser = if (std.mem.eql(u8, value, "hash"))
                .hash
            else if (std.mem.eql(u8, value, "lazy"))
                .lazy
            else if (std.mem.eql(u8, value, "optimal"))
                .optimal
            else
                return error.InvalidPatch;
        } else if (std.mem.eql(u8, key, "min_savings_bits")) {
            patch.min_savings_bits = try std.fmt.parseInt(usize, value, 10);
        } else if (std.mem.eql(u8, key, "min_match")) {
            patch.min_match = try std.fmt.parseInt(usize, value, 10);
        } else if (std.mem.eql(u8, key, "max_match")) {
            patch.max_match = try std.fmt.parseInt(usize, value, 10);
        } else if (std.mem.eql(u8, key, "nice_len")) {
            patch.nice_len = try std.fmt.parseInt(usize, value, 10);
        } else if (std.mem.eql(u8, key, "max_chain")) {
            patch.max_chain = try std.fmt.parseInt(usize, value, 10);
        } else if (std.mem.eql(u8, key, "max_candidates")) {
            patch.max_candidates = try std.fmt.parseInt(usize, value, 10);
        } else if (std.mem.eql(u8, key, "lazy_min_gain")) {
            patch.lazy_min_gain = try std.fmt.parseInt(usize, value, 10);
        } else if (std.mem.eql(u8, key, "window_len")) {
            patch.window_len = try std.fmt.parseInt(usize, value, 10);
        } else if (std.mem.eql(u8, key, "selection")) {
            patch.selection = if (std.mem.eql(u8, value, "fixed"))
                .stored_fixed
            else if (std.mem.eql(u8, value, "dynamic"))
                .stored_fixed_dynamic
            else
                return error.InvalidPatch;
        } else if (std.mem.eql(u8, key, "label")) {
            patch.label = value;
        } else return error.InvalidPatch;
    }
}

fn makeEncoder(allocator: std.mem.Allocator, level: u8, input_len: usize, options: Options) !Encoder {
    var encoder_options = try vort.zlibIncrementalBestLadderOptions(@enumFromInt(level));
    encoder_options.raw.block_len = options.block_bytes;
    encoder_options.raw.max_input_len = input_len;
    encoder_options.raw.adaptive_blocks = false;
    encoder_options.raw.lookahead_len = 0;
    encoder_options.raw.low_entropy_block_len = 0;
    const compression = &encoder_options.raw.compression;
    if (options.patch.parser) |parser| compression.parser = switch (parser) {
        .hash => .hash,
        .lazy => .lazy,
        .optimal => .optimal,
    };
    if (options.patch.min_savings_bits) |value| compression.lz77_options.min_savings_bits = value;
    if (options.patch.min_match) |value| compression.lz77_options.min_match = value;
    if (options.patch.max_match) |value| compression.lz77_options.max_match = value;
    if (options.patch.nice_len) |value| compression.lz77_options.nice_len = value;
    if (options.patch.max_chain) |value| compression.lz77_options.max_chain = value;
    if (options.patch.max_candidates) |value| compression.lz77_options.max_candidates = value;
    if (options.patch.lazy_min_gain) |value| compression.lz77_options.lazy_min_gain = value;
    if (options.patch.window_len) |value| compression.lz77_options.window_len = value;
    if (options.patch.selection) |value| compression.block_selection = switch (value) {
        .stored_fixed => .stored_fixed,
        .stored_fixed_dynamic => .stored_fixed_dynamic,
    };
    return Encoder.initExactSize(allocator, encoder_options, input_len);
}

fn pump(allocator: std.mem.Allocator, encoder: *Encoder, input: []const u8, out: []u8, chunk_bytes: usize) !usize {
    _ = allocator;
    var in_pos: usize = 0;
    var out_pos: usize = 0;
    var finishing = false;
    while (true) {
        if (!finishing and in_pos == input.len) {
            encoder.finish();
            finishing = true;
        }
        const offered = if (chunk_bytes == 0)
            input[in_pos..]
        else
            input[in_pos..@min(input.len, in_pos + chunk_bytes)];
        const result = try encoder.step(offered, out[out_pos..]);
        in_pos += result.progress.input_read;
        out_pos += result.progress.output_written;
        switch (result.status) {
            .done => return out_pos,
            .need_output => return error.OutputTooSmall,
            .need_input => {
                if (finishing and in_pos == input.len and offered.len == 0) return error.EncodeStalled;
            },
        }
    }
}

fn writeCsvHeader(writer: *std.Io.Writer) !void {
    try writer.writeAll("case,variant,input_bytes,level,lifecycle,encoded_bytes,sha256,repeats," ++
        "distinct_outputs,min_ns,median_ns,max_ns,decoded_ok,matches_reference_lifecycle\n");
}

fn writeCsvRow(writer: *std.Io.Writer, row: Row) !void {
    var hex: [64]u8 = undefined;
    const encoded_hex = std.fmt.bufPrint(&hex, "{x}", .{&row.digest}) catch unreachable;
    try writer.print("{s},{s},{d},{d},{s},{d},{s},{d},{d},{d},{d},{d},{s},{s}\n", .{
        row.name,
        row.variant,
        row.input_bytes,
        row.level,
        row.lifecycle,
        row.encoded_bytes,
        encoded_hex,
        row.repeats,
        row.distinct_outputs,
        row.min_ns,
        row.median_ns,
        row.max_ns,
        if (row.decoded_ok) "ok" else "mismatch",
        if (row.matches_reference) "ok" else "mismatch",
    });
}
