//! Semantic literal-pair coverage on existing producer wires. No compression
//! or throughput measurement. Compile with named modules `br` and `sampling`.
const std = @import("std");
const builtin = @import("builtin");
const br = @import("br");
const sampling = @import("sampling");
const Stats = br.DecodeLiteralPairStats;
const Scope = @TypeOf(@as(Stats, undefined).scope);
const PairStats = @TypeOf(@as(Stats, undefined).w10);

const max_file_bytes = 256 * 1024 * 1024;
const usage =
    "literal-pair-probe --input WIRE --plain PLAIN --output JSON [--tree-limit N] [--scope inline-external|all-prepared]\n" ++
    "Reports greedy W10/W11 literal-pair coverage without measuring throughput.\n" ++
    "Scope defaults to inline-external; tree limit defaults to 8 (1..64 inline-external, 1..256 all-prepared).\n" ++
    "Singleton codes never pair; all-prepared measures abstract opportunity, not workspace fit.\n" ++
    "Files are limited to 256 MiB each; Linux /proc/self/exe identity is required.\n";

const Options = struct { input: []const u8, plain: []const u8, output: []const u8, tree_limit: u16 = 8, scope: Scope = .inline_external };
const Coverage = struct { paired_literals: u64, eligible_literal_fraction: ?f64, decoded_byte_fraction: ?f64 };
const BlockReport = struct { decoded_bytes: usize, stats: Stats, w10_coverage: Coverage, w11_coverage: Coverage };
const Aggregate = struct {
    compressed_meta_blocks: usize = 0,
    eligible_meta_blocks: usize = 0,
    eligible_tree_count: u64 = 0,
    compressed_decoded_bytes: u64 = 0,
    literal_symbols: u64 = 0,
    eligible_literals: u64 = 0,
    code_length_histogram: [16]u64 = @splat(0),
    max_code_bits: u5 = 0,
    runs: u64 = 0,
    segments: u64 = 0,
    max_run_literals: u64 = 0,
    max_segment_literals: u64 = 0,
    w10: PairStats = .{},
    w11: PairStats = .{},
};

pub fn main(init: std.process.Init) void {
    run(init) catch |err| {
        var buffer: [1024]u8 = undefined;
        var stderr = std.Io.File.stderr().writerStreaming(init.io, &buffer);
        stderr.interface.print("literal-pair-probe: {s}\n{s}", .{ @errorName(err), usage }) catch {};
        stderr.interface.flush() catch {};
        std.process.exit(2);
    };
}

fn run(init: std.process.Init) !void {
    if (comptime builtin.os.tag != .linux) return error.LinuxExecutableIdentityRequired;
    const allocator = init.gpa;
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, allocator);
    defer args.deinit();
    _ = args.next();
    var arguments: [10][]const u8 = undefined;
    var count: usize = 0;
    while (args.next()) |argument| {
        if (count == arguments.len) return error.ExtraArguments;
        arguments[count] = argument;
        count += 1;
    }
    if (count == 1 and std.mem.eql(u8, arguments[0], "--help")) {
        var buffer: [1024]u8 = undefined;
        var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
        try stdout.interface.writeAll(usage);
        try stdout.interface.flush();
        return;
    }
    const options = try parseOptions(arguments[0..count]);
    const protected_paths = [_][]const u8{ options.input, options.plain, "/proc/self/exe" };
    try sampling.rejectOutputAliases(init.io, allocator, options.output, &protected_paths);
    const wire = try std.Io.Dir.cwd().readFileAlloc(init.io, options.input, allocator, .limited(max_file_bytes));
    defer allocator.free(wire);
    const plain = try std.Io.Dir.cwd().readFileAlloc(init.io, options.plain, allocator, .limited(max_file_bytes));
    defer allocator.free(plain);
    const executable = std.Io.Dir.cwd().readFileAlloc(init.io, "/proc/self/exe", allocator, .limited(max_file_bytes)) catch return error.ExecutableIdentityUnavailable;
    defer allocator.free(executable);
    if (executable.len == 0) return error.ExecutableIdentityUnavailable;
    const executable_sha256 = sha256(executable);
    const wire_sha256 = sha256(wire);
    const plain_sha256 = sha256(plain);
    const guarded_wire = try sampling.GuardedBuffer.init(allocator, wire.len);
    defer guarded_wire.deinit(allocator);
    @memcpy(guarded_wire.data, wire);
    const output = try sampling.GuardedBuffer.init(allocator, plain.len);
    defer output.deinit(allocator);
    const written = try br.decodeStreamInto(guarded_wire.data, output.data);
    if (written != plain.len) return error.OutputSizeMismatch;
    try validate(guarded_wire, wire, output, plain);

    var report = try br.diagnoseMetaBlocksAlloc(init.io, allocator, guarded_wire.data, .{
        .max_output_len = plain.len,
        .capture_literal_pairs = true,
        .literal_pair_tree_limit = options.tree_limit,
        .literal_pair_scope = options.scope,
    });
    defer report.deinit(allocator);
    try validate(guarded_wire, wire, output, plain);
    if (!std.mem.eql(u8, report.output, plain)) return error.DiagnosticOutputMismatch;
    var blocks: std.ArrayList(BlockReport) = .empty;
    defer blocks.deinit(allocator);
    var aggregate: Aggregate = .{};
    for (report.records) |record| {
        if (record.kind != .compressed) continue;
        if (blocks.items.len >= report.literal_pairs.len) return error.PairRecordMismatch;
        const stats = report.literal_pairs[blocks.items.len];
        const route = record.route orelse return error.PairRecordMismatch;
        if (stats.meta_block_index != record.meta_block_index or stats.route != route or
            stats.tree_count != record.literal_trees or stats.tree_limit != options.tree_limit or stats.scope != options.scope) return error.PairRecordMismatch;
        var literal_count: u64 = 0;
        for (record.stats.literal_context_mode_bytes) |value| literal_count += value;
        if (stats.literal_symbols != literal_count) return error.LiteralCountMismatch;
        try validatePairCounts(stats.w10, stats.eligible_literals);
        try validatePairCounts(stats.w11, stats.eligible_literals);
        const decoded_bytes = record.decoded_end - record.decoded_start;
        try blocks.append(allocator, .{
            .decoded_bytes = decoded_bytes,
            .stats = stats,
            .w10_coverage = coverage(stats.w10.pairs, stats.eligible_literals, decoded_bytes),
            .w11_coverage = coverage(stats.w11.pairs, stats.eligible_literals, decoded_bytes),
        });
        addStats(&aggregate, stats, decoded_bytes);
    }
    if (blocks.items.len != report.literal_pairs.len) return error.PairRecordMismatch;
    const out_report = .{
        .schema = "vort.brotli.literal-pair-coverage.v1",
        .diagnostic = true,
        .input_path = options.input,
        .plain_path = options.plain,
        .wire_bytes = wire.len,
        .plain_bytes = plain.len,
        .wire_sha256 = wire_sha256[0..],
        .plain_sha256 = plain_sha256[0..],
        .executable_sha256 = executable_sha256[0..],
        .executable_bytes = executable.len,
        .executable_identity_origin = "SHA-256 of complete Linux /proc/self/exe bytes; capture failure is fatal",
        .producer_wire_reused_without_recompression = true,
        .source = .{
            .runtime_source_sha256 = @as(?[]const u8, null),
            .scope = "An external runner must bind its source digest and build command to executable_sha256",
        },
        .window_bits = report.window_bits,
        .scope = options.scope,
        .tree_limit = options.tree_limit,
        .blocks = blocks.items,
        .aggregate = .{
            .counts = aggregate,
            .w10_coverage = coverage(aggregate.w10.pairs, aggregate.eligible_literals, plain.len),
            .w11_coverage = coverage(aggregate.w11.pairs, aggregate.eligible_literals, plain.len),
        },
        .validation = .{
            .api = "br.decodeStreamInto",
            .output_written = written,
            .output_matches_complete_plain = true,
            .diagnostic_output_matches_complete_plain = true,
            .wire_unchanged_after_decode_and_replay = true,
            .wire_guards = true,
            .output_guards = true,
            .guard_bytes_per_side = sampling.GuardedBuffer.guard_bytes,
            .scope = "Guards cover caller wire and public validation output; private diagnostic buffers are not guarded",
        },
        .interpretation = .{
            .throughput_measured = false,
            .stage_timers_reported = false,
            .heap_measured = false,
            .eligibility = if (options.scope == .inline_external)
                "Actual external literal route, context-independent map and literal tree count within tree_limit"
            else
                "Any prepared route except small_generic, context-independent map and literal tree count within tree_limit",
            .scope_limitations = if (options.scope == .all_prepared)
                @as(?[]const u8, "Opportunity measurement only: no proof that the existing 128 KiB workspace holds these tables and no production route changes. W10/W11 simulate abstract code lengths; a wide9 W11 pair containing a 10-bit symbol needs a wider base lookup for a root-only builder.")
            else
                null,
            .pairing = "Independent greedy W10/W11 simulations consume two nonzero-bit codes when their sum fits; a miss consumes one literal; run and literal-block boundaries reset pairing",
            .singleton_codes_excluded_from_pairs = true,
            .coverage = "2 * greedy pairs divided by eligible literals or complete decoded bytes; zero denominators report null",
            .table_bytes = "required_table_bytes is proposed table capacity summed over eligible meta-blocks, not measured heap or peak memory",
            .scope = "Semantic replay counts outside diagnostic stage clocks; coverage alone does not establish a throughput improvement",
        },
        .build = .{
            .mode = @tagName(builtin.mode),
            .zig_version = builtin.zig_version_string,
            .target_arch = @tagName(builtin.target.cpu.arch),
            .target_os = @tagName(builtin.target.os.tag),
            .target_abi = @tagName(builtin.target.abi),
            .target_cpu_model = builtin.target.cpu.model.name,
            .pointer_bits = @bitSizeOf(usize),
            .single_threaded = builtin.single_threaded,
        },
        .limits = .{ .max_file_bytes = max_file_bytes, .max_output_len = plain.len },
    };
    const json = try std.json.Stringify.valueAlloc(allocator, out_report, .{ .whitespace = .indent_2 });
    defer allocator.free(json);
    try sampling.rejectOutputAliases(init.io, allocator, options.output, &protected_paths);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = options.output, .data = json });
}

fn validate(wire: sampling.GuardedBuffer, expected_wire: []const u8, output: sampling.GuardedBuffer, plain: []const u8) !void {
    try wire.validate();
    try output.validate();
    if (!std.mem.eql(u8, wire.data, expected_wire)) return error.InputChanged;
    if (!std.mem.eql(u8, output.data, plain)) return error.OutputMismatch;
}

fn sha256(bytes: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

fn validatePairCounts(stats: PairStats, eligible_literals: u64) !void {
    if (stats.pairs > eligible_literals / 2 or stats.singles != eligible_literals - stats.pairs * 2) return error.InvalidPairCoverage;
}

fn fraction(numerator: u64, denominator: u64) ?f64 {
    return if (denominator == 0) null else @as(f64, @floatFromInt(numerator)) / @as(f64, @floatFromInt(denominator));
}

fn coverage(pairs: u64, eligible_literals: u64, decoded_bytes: usize) Coverage {
    const paired_literals = pairs * 2;
    return .{ .paired_literals = paired_literals, .eligible_literal_fraction = fraction(paired_literals, eligible_literals), .decoded_byte_fraction = fraction(paired_literals, decoded_bytes) };
}

fn addStats(total: *Aggregate, stats: Stats, decoded_bytes: usize) void {
    total.compressed_meta_blocks += 1;
    total.eligible_meta_blocks += @intFromBool(stats.eligible);
    if (stats.eligible) total.eligible_tree_count += stats.tree_count;
    total.compressed_decoded_bytes += decoded_bytes;
    inline for (.{ "literal_symbols", "eligible_literals", "runs", "segments" }) |field| @field(total, field) += @field(stats, field);
    inline for (.{ "max_code_bits", "max_run_literals", "max_segment_literals" }) |field| @field(total, field) = @max(@field(total, field), @field(stats, field));
    for (stats.code_length_histogram, &total.code_length_histogram) |value, *sum| sum.* += value;
    inline for (.{ "w10", "w11" }) |width| inline for (std.meta.fields(PairStats)) |field| {
        @field(@field(total, width), field.name) += @field(@field(stats, width), field.name);
    };
}

fn parseOptions(arguments: []const []const u8) !Options {
    if (arguments.len > 10) return error.ExtraArguments;
    const Field = enum { input, plain, output, @"tree-limit", scope };
    var seen = std.EnumSet(Field).initEmpty();
    var input: ?[]const u8 = null;
    var plain: ?[]const u8 = null;
    var output: ?[]const u8 = null;
    var tree_limit: u16 = 8;
    var scope: Scope = .inline_external;
    var i: usize = 0;
    while (i < arguments.len) : (i += 2) {
        const flag = arguments[i];
        if (!std.mem.startsWith(u8, flag, "--")) return error.UnknownOption;
        const field = std.meta.stringToEnum(Field, flag[2..]) orelse return error.UnknownOption;
        if (seen.contains(field)) return error.DuplicateOption;
        seen.insert(field);
        if (i + 1 == arguments.len) return error.MissingOptionValue;
        const value = arguments[i + 1];
        if (value.len == 0 or std.mem.indexOfScalar(u8, value, 0) != null) return error.InvalidOptionValue;
        if (std.mem.startsWith(u8, value, "--")) return error.MissingOptionValue;
        switch (field) {
            .input => input = value,
            .plain => plain = value,
            .output => output = value,
            .@"tree-limit" => {
                tree_limit = std.fmt.parseInt(u16, value, 10) catch return error.InvalidTreeLimit;
                if (tree_limit == 0 or tree_limit > 256) return error.InvalidTreeLimit;
            },
            .scope => scope = if (std.mem.eql(u8, value, "inline-external")) .inline_external else if (std.mem.eql(u8, value, "all-prepared")) .all_prepared else return error.InvalidScope,
        }
    }
    if (scope == .inline_external and tree_limit > 64) return error.InvalidTreeLimit;
    return .{ .input = input orelse return error.MissingInput, .plain = plain orelse return error.MissingPlain, .output = output orelse return error.MissingOutput, .tree_limit = tree_limit, .scope = scope };
}

test "literal pair probe accepts paths and bounded optional tree limits" {
    const defaults = try parseOptions(&.{ "--output", "report.json", "--plain", "plain", "--input", "wire" });
    try std.testing.expectEqualStrings("wire", defaults.input);
    try std.testing.expectEqualStrings("plain", defaults.plain);
    try std.testing.expectEqualStrings("report.json", defaults.output);
    try std.testing.expectEqual(@as(u16, 8), defaults.tree_limit);
    try std.testing.expectEqual(Scope.inline_external, defaults.scope);
    for ([_][]const u8{ "1", "64" }) |limit| {
        const options = try parseOptions(&.{ "--tree-limit", limit, "--input", "wire", "--plain", "plain", "--output", "report.json" });
        try std.testing.expectEqual(try std.fmt.parseInt(u16, limit, 10), options.tree_limit);
    }
}

test "literal pair probe rejects malformed paths and tree limits" {
    try std.testing.expectError(error.UnknownOption, parseOptions(&.{ "--iterations", "1" }));
    try std.testing.expectError(error.MissingOptionValue, parseOptions(&.{"--input"}));
    try std.testing.expectError(error.MissingOptionValue, parseOptions(&.{ "--plain", "--output" }));
    try std.testing.expectError(error.InvalidOptionValue, parseOptions(&.{ "--input", "" }));
    try std.testing.expectError(error.InvalidOptionValue, parseOptions(&.{ "--input", "wire\x00suffix" }));
    try std.testing.expectError(error.DuplicateOption, parseOptions(&.{ "--tree-limit", "1", "--tree-limit", "2" }));
    try std.testing.expectError(error.MissingInput, parseOptions(&.{}));
    try std.testing.expectError(error.MissingPlain, parseOptions(&.{ "--input", "wire" }));
    try std.testing.expectError(error.MissingOutput, parseOptions(&.{ "--input", "wire", "--plain", "plain" }));
    try std.testing.expectError(error.ExtraArguments, parseOptions(&.{ "--input", "w", "--plain", "p", "--output", "o", "--tree-limit", "1", "--scope", "all-prepared", "extra" }));
    for ([_][]const u8{ "0", "65", "65536", "-1", "x" }) |limit|
        try std.testing.expectError(error.InvalidTreeLimit, parseOptions(&.{ "--tree-limit", limit, "--input", "w", "--plain", "p", "--output", "o" }));
}

test "literal pair probe scopes bound tree limits independent of option order" {
    for ([_][]const u8{ "1", "64", "65", "256" }) |limit| {
        const first = try parseOptions(&.{ "--scope", "all-prepared", "--tree-limit", limit, "--input", "w", "--plain", "p", "--output", "o" });
        const last = try parseOptions(&.{ "--tree-limit", limit, "--input", "w", "--plain", "p", "--output", "o", "--scope", "all-prepared" });
        try std.testing.expectEqual(Scope.all_prepared, first.scope);
        try std.testing.expectEqual(first.scope, last.scope);
        try std.testing.expectEqual(try std.fmt.parseInt(u16, limit, 10), first.tree_limit);
        try std.testing.expectEqual(first.tree_limit, last.tree_limit);
    }
    const defaults = try parseOptions(&.{ "--scope", "all-prepared", "--input", "w", "--plain", "p", "--output", "o" });
    try std.testing.expectEqual(@as(u16, 8), defaults.tree_limit);
    try std.testing.expectError(error.InvalidTreeLimit, parseOptions(&.{ "--scope", "inline-external", "--tree-limit", "65", "--input", "w", "--plain", "p", "--output", "o" }));
    for ([_][]const u8{ "0", "257", "65536" }) |limit|
        try std.testing.expectError(error.InvalidTreeLimit, parseOptions(&.{ "--scope", "all-prepared", "--tree-limit", limit, "--input", "w", "--plain", "p", "--output", "o" }));
    try std.testing.expectError(error.InvalidScope, parseOptions(&.{ "--scope", "all_prepared" }));
    try std.testing.expectError(error.MissingOptionValue, parseOptions(&.{"--scope"}));
    try std.testing.expectError(error.DuplicateOption, parseOptions(&.{ "--scope", "inline-external", "--scope", "all-prepared" }));
}

test "literal pair probe coverage counts disjoint pairs and empty denominators" {
    try validatePairCounts(.{ .pairs = 2, .singles = 2 }, 6);
    try std.testing.expectError(error.InvalidPairCoverage, validatePairCounts(.{ .pairs = 4 }, 6));
    try std.testing.expectError(error.InvalidPairCoverage, validatePairCounts(.{ .pairs = 2, .singles = 1 }, 6));
    const value = coverage(2, 6, 10);
    try std.testing.expectEqual(@as(u64, 4), value.paired_literals);
    try std.testing.expectApproxEqAbs(@as(f64, 2.0 / 3.0), value.eligible_literal_fraction.?, 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 0.4), value.decoded_byte_fraction.?, 1e-12);
    const empty = coverage(0, 0, 0);
    try std.testing.expect(empty.eligible_literal_fraction == null and empty.decoded_byte_fraction == null);
}
