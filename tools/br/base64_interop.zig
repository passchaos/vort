const std = @import("std");
const br = @import("vort").br;
const libbrotli = @import("libbrotli_runtime.zig");

const quality = 5;
const window_bits = 16;
const lgblock = 14;
const block_len = 1 << lgblock;
const max_file_len = 2 * 1024 * 1024;

const BlockLog = enum(u5) { kib16 = 14, kib64 = 16 };
const BlockLogs = std.EnumSet(BlockLog);

const ReferenceParameter = enum(c_int) {
    quality = 1,
    lgwin = 2,
    lgblock = 3,
    base64_mode = 10,
    max_base64_regions = 11,
    min_base64_region_len = 14,
};
const reference_flush = 1;
const reference_finish = 2;

const Setting = struct {
    name: []const u8,
    enabled: bool = true,
    max_regions: u8 = 2,
    min_region_len: u32 = 128,

    fn vortOptions(self: Setting) ?br.Base64LiteralOptions {
        if (!self.enabled) return null;
        return .{ .max_regions = self.max_regions, .min_region_len = self.min_region_len };
    }

    fn excludesAll(self: Setting) bool {
        return self.max_regions == 0 or self.min_region_len >= block_len;
    }
};

const disabled: Setting = .{ .name = "disabled", .enabled = false };
const enabled_settings = [_]Setting{
    .{ .name = "enabled" },
    .{ .name = "max_one", .max_regions = 1 },
    .{ .name = "max_zero", .max_regions = 0 },
    .{ .name = "above_min", .min_region_len = block_len },
};
const corpus_base64: br.Base64LiteralOptions = .{};
const corpus_enabled: Setting = .{
    .name = "enabled",
    .max_regions = corpus_base64.max_regions,
    .min_region_len = corpus_base64.min_region_len,
};

const Arguments = struct {
    paths: libbrotli.Paths = .{ .encoder = "", .decoder = "", .common = "" },
    explicit_paths: bool = false,
    files: std.ArrayList([]const u8) = .empty,
    block_logs: BlockLogs = .empty,
};

const first_uri = "<img src=\"data:application/octet-stream;base64,";
const second_uri = "<img src=\"data:image/png;base64,";
const close_uri = "\">\n";
const near_misses = "<img src=\"data:text/plain;Base64," ++ ("AZ09" ** 48) ++ close_uri ++
    "<img src=\"data:text/plain;base64,Zm9vYg==\">\ndata:text/plain;base64,";
const outside_len = 1536;
const encoder = std.base64.standard.Encoder;
const first_raw_len = 1537;
const second_raw_len = 1727;
const mixed_len = 2 * outside_len + first_uri.len + second_uri.len + 2 * close_uri.len +
    encoder.calcSize(first_raw_len) + encoder.calcSize(second_raw_len);

const Wires = struct {
    reference: []u8,
    one_shot: []u8,
    chunks: []u8,

    fn deinit(self: Wires, allocator: std.mem.Allocator) void {
        allocator.free(self.chunks);
        allocator.free(self.one_shot);
        allocator.free(self.reference);
    }
};

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, allocator);
    defer args.deinit();
    _ = args.next();

    var options = try parseArgs(allocator, &args);
    defer options.files.deinit(allocator);
    var reference = if (options.explicit_paths) try libbrotli.Runtime.openPaths(options.paths) else try libbrotli.Runtime.open();
    defer reference.deinit();
    var scratch: [1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &scratch);
    errdefer stdout.interface.flush() catch {};
    if (options.files.items.len == 0) {
        try verify(allocator, &stdout.interface, &reference);
    } else {
        try verifyCorpus(allocator, init.io, &stdout.interface, &reference, options);
    }
    try stdout.interface.flush();
}

fn parseArgs(allocator: std.mem.Allocator, args: *std.process.Args.Iterator) !Arguments {
    var options: Arguments = .{};
    errdefer options.files.deinit(allocator);
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--file")) {
            try options.files.append(allocator, args.next() orelse return error.MissingInputPath);
            continue;
        }
        if (std.mem.eql(u8, arg, "--block-log")) {
            const log = args.next() orelse return error.MissingBlockLog;
            const geometry: BlockLog = if (std.mem.eql(u8, log, "14"))
                .kib16
            else if (std.mem.eql(u8, log, "16"))
                .kib64
            else
                return error.InvalidBlockLog;
            options.block_logs.insert(geometry);
            continue;
        }
        const path = if (std.mem.eql(u8, arg, "--libbrotli-encoder"))
            &options.paths.encoder
        else if (std.mem.eql(u8, arg, "--libbrotli-decoder"))
            &options.paths.decoder
        else if (std.mem.eql(u8, arg, "--libbrotli-common"))
            &options.paths.common
        else
            return error.UnknownArgument;
        if (path.len != 0) return error.DuplicateReferencePath;
        path.* = args.next() orelse return error.MissingReferencePath;
        options.explicit_paths = true;
    }
    if (options.block_logs.count() != 0 and options.files.items.len == 0) return error.BlockLogRequiresInputFile;
    if (options.block_logs.count() == 0) options.block_logs = BlockLogs.initFull();
    return options;
}

fn referenceVersion(reference: *const libbrotli.Runtime) !u32 {
    const version = reference.encoder_version();
    if (version != reference.decoder_version()) return error.ReferenceVersionMismatch;
    return version;
}

pub fn verify(allocator: std.mem.Allocator, writer: *std.Io.Writer, reference: *const libbrotli.Runtime) !void {
    const version = try referenceVersion(reference);
    var mixed: [mixed_len]u8 = undefined;
    fillMixed(&mixed);
    try verifyFixture(allocator, writer, reference, "mixed_data_uris", &mixed, true);
    try verifyFixture(allocator, writer, reference, "near_misses", near_misses, false);
    try writer.print("br_base64_interop=ok reference_version={x} quality={d} lgwin={d} block_len={d}\n", .{
        version, quality, window_bits, block_len,
    });
}

fn verifyCorpus(
    allocator: std.mem.Allocator,
    io: std.Io,
    writer: *std.Io.Writer,
    reference: *const libbrotli.Runtime,
    options: Arguments,
) !void {
    const version = try referenceVersion(reference);
    try writer.print(
        "br_base64_file_interop reference_version={x} quality={d} lgwin={d} min_region_len={d} max_regions={d} reference_boundary=flush_nonfinal\n",
        .{ version, quality, window_bits, corpus_enabled.min_region_len, corpus_enabled.max_regions },
    );
    const row_count = options.files.items.len * options.block_logs.count();
    var rows_left = row_count;
    var exact_cap_checked = false;
    for (options.files.items) |path| {
        const input = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(max_file_len + 1)) catch |err| {
            std.debug.print("Brotli Base64 file=\"{f}\" read_error={s}\n", .{ std.zig.fmtString(path), @errorName(err) });
            return err;
        };
        defer allocator.free(input);
        var logs = options.block_logs.iterator();
        while (logs.next()) |geometry| {
            const log = @intFromEnum(geometry);
            rows_left -= 1;
            verifyFileRow(allocator, writer, reference, path, input, log, &exact_cap_checked, rows_left == 0) catch |err| {
                std.debug.print("Brotli Base64 file=\"{f}\" block_log={d} error={s}\n", .{
                    std.zig.fmtString(path), log, @errorName(err),
                });
                return err;
            };
        }
    }
    try writer.print("br_base64_file_interop=ok files={d} rows={d}\n", .{ options.files.items.len, row_count });
}

fn verifyFileRow(
    allocator: std.mem.Allocator,
    writer: *std.Io.Writer,
    reference: *const libbrotli.Runtime,
    path: []const u8,
    input: []const u8,
    log: u5,
    exact_cap_checked: *bool,
    last_row: bool,
) !void {
    const chunk_len = @as(usize, 1) << @as(std.math.Log2Int(usize), log);
    const chunks = try allocator.alloc([]const u8, @max(1, (input.len + chunk_len - 1) / chunk_len));
    defer allocator.free(chunks);
    for (chunks, 0..) |*chunk, i| {
        const start = i * chunk_len;
        chunk.* = input[start..@min(start + chunk_len, input.len)];
    }

    var options: br.PlannedStreamChunksOptions = .{
        .quality = quality,
        .window_bits = window_bits,
        .block_len = chunk_len,
        .adaptive_blocks = false,
    };
    const baseline = try br.encodePlannedStreamChunksWithOptionsAlloc(allocator, chunks, options);
    defer allocator.free(baseline);
    options.base64 = corpus_base64;
    const legacy = try br.encodePlannedStreamChunksWithOptionsAlloc(allocator, chunks, options);
    defer allocator.free(legacy);
    options.base64.?.cross_meta_blocks = true;
    const carry = try br.encodePlannedStreamChunksWithOptionsAlloc(allocator, chunks, options);
    defer allocator.free(carry);

    const decoded = try allocator.alloc(u8, input.len);
    defer allocator.free(decoded);
    for ([_][]const u8{ baseline, legacy, carry }) |wire| {
        try reference.decode(wire, decoded);
        if (!std.mem.eql(u8, input, decoded)) return error.ReferenceDecodedMismatch;
    }

    const incremental = try allocator.alloc(u8, try br.encodedPlannedStreamChunksBoundWithOptions(chunks, options));
    defer allocator.free(incremental);
    var profile: br.EncodeMemoryProfile = .{};
    options.memory_profile = &profile;
    const written = try encodeIncremental(allocator, input, incremental, options);
    if (!std.mem.eql(u8, incremental[0..written], carry)) return error.VortChunkedIncrementalMismatch;
    if (!profile.available or profile.limit != null or profile.peak_requested_bytes == 0 or
        profile.live_requested_bytes > profile.peak_requested_bytes)
        return error.VortInvalidMemoryProfile;

    // Repeat the first row whose carry wire changes, or the final row if all
    // wires agree. The caller-owned output buffer is outside this budget.
    const check_cap = !exact_cap_checked.* and (last_row or !std.mem.eql(u8, legacy, carry));
    if (check_cap) {
        const peak = profile.peak_requested_bytes;
        options.memory_profile = null;
        options.max_total_working_memory = peak;
        const capped_written = try encodeIncremental(allocator, input, incremental, options);
        if (!std.mem.eql(u8, incremental[0..capped_written], carry)) return error.VortExactCapWireMismatch;
        options.max_total_working_memory = peak - 1;
        if (encodeIncremental(allocator, input, incremental, options)) |_| {
            return error.VortBelowExactCapSucceeded;
        } else |err| {
            if (err != error.WorkingMemoryLimitExceeded) return err;
        }
        exact_cap_checked.* = true;
    }

    const reference_disabled = try verifyReferenceWire(allocator, reference, chunks, log, input, disabled);
    const reference_enabled = try verifyReferenceWire(allocator, reference, chunks, log, input, corpus_enabled);
    try writer.print(
        "file=\"{f}\" input={d} block_log={d} block_len={d} vort_disabled={d} vort_legacy={d} vort_carry={d}" ++
            " reference_disabled={d} reference_enabled={d} vort_carry_incremental_peak_requested={d} exact_cap_checked={}\n",
        .{ std.zig.fmtString(path), input.len, log, chunk_len, baseline.len, legacy.len, carry.len, reference_disabled, reference_enabled, profile.peak_requested_bytes, check_cap },
    );
}

fn verifyReferenceWire(
    allocator: std.mem.Allocator,
    reference: *const libbrotli.Runtime,
    chunks: []const []const u8,
    log: u5,
    input: []const u8,
    setting: Setting,
) !usize {
    const wire = try encodeReference(allocator, reference, chunks, log, setting);
    defer allocator.free(wire);
    try verifyVortDecode(allocator, wire, input);
    return wire.len;
}

fn fillMixed(output: *[mixed_len]u8) void {
    // Distinct uniform alphabets make the two literal models measurable.
    // Use valid standard Base64 with different padding lengths in the URIs.
    const outside_alphabet = ".# ,:;()[]{}!@%_";
    var prng = std.Random.DefaultPrng.init(0x9f3b_f403_6a2a_a514);
    const random = prng.random();
    var offset: usize = 0;
    inline for (.{ first_uri, second_uri }, .{ first_raw_len, second_raw_len }) |uri, raw_len| {
        @memcpy(output[offset..][0..uri.len], uri);
        offset += uri.len;
        var raw: [raw_len]u8 = undefined;
        random.bytes(&raw);
        const payload_len = encoder.calcSize(raw_len);
        _ = encoder.encode(output[offset..][0..payload_len], &raw);
        offset += payload_len;
        @memcpy(output[offset..][0..close_uri.len], close_uri);
        offset += close_uri.len;
        for (output[offset..][0..outside_len]) |*byte| {
            byte.* = outside_alphabet[random.uintLessThan(usize, outside_alphabet.len)];
        }
        offset += outside_len;
    }
}

fn verifyFixture(
    allocator: std.mem.Allocator,
    writer: *std.Io.Writer,
    reference: *const libbrotli.Runtime,
    name: []const u8,
    input: []const u8,
    has_regions: bool,
) !void {
    const baseline = verifySetting(allocator, writer, reference, name, input, disabled) catch |err| {
        std.debug.print("Brotli Base64 fixture={s} setting=disabled error={s}\n", .{ name, @errorName(err) });
        return err;
    };
    defer baseline.deinit(allocator);

    var reference_effect = false;
    var one_shot_savings = false;
    var chunked_savings = false;
    for (enabled_settings) |setting| {
        const current = verifySetting(allocator, writer, reference, name, input, setting) catch |err| {
            std.debug.print("Brotli Base64 fixture={s} setting={s} error={s}\n", .{ name, setting.name, @errorName(err) });
            return err;
        };
        defer current.deinit(allocator);
        if (current.one_shot.len > baseline.one_shot.len or current.chunks.len > baseline.chunks.len)
            return error.VortBase64SizeRegression;
        if (!has_regions or setting.excludesAll()) {
            if (!std.mem.eql(u8, baseline.reference, current.reference))
                return error.ReferenceBase64ControlChanged;
            if (!std.mem.eql(u8, baseline.one_shot, current.one_shot) or
                !std.mem.eql(u8, baseline.chunks, current.chunks))
                return error.VortBase64ControlChanged;
        } else {
            reference_effect = reference_effect or !std.mem.eql(u8, baseline.reference, current.reference);
            one_shot_savings = one_shot_savings or current.one_shot.len < baseline.one_shot.len;
            chunked_savings = chunked_savings or current.chunks.len < baseline.chunks.len;
        }
    }
    if (has_regions and !reference_effect) return error.ReferenceBase64NoEffect;
    if (has_regions and (!one_shot_savings or !chunked_savings)) return error.VortBase64NoSavings;
}

fn verifySetting(
    allocator: std.mem.Allocator,
    writer: *std.Io.Writer,
    reference: *const libbrotli.Runtime,
    fixture: []const u8,
    input: []const u8,
    setting: Setting,
) !Wires {
    const chunks = [_][]const u8{input};
    const reference_wire = try encodeReference(allocator, reference, &chunks, lgblock, setting);
    errdefer allocator.free(reference_wire);
    try verifyVortDecode(allocator, reference_wire, input);

    const one_shot = try br.encodePlannedStreamWithOptionsAlloc(allocator, input, .{
        .base64 = setting.vortOptions(),
        .quality = quality,
        .window_bits = window_bits,
        .block_len = block_len,
    });
    errdefer allocator.free(one_shot);
    const options: br.PlannedStreamChunksOptions = .{
        .base64 = setting.vortOptions(),
        .quality = quality,
        .window_bits = window_bits,
        .block_len = block_len,
        .adaptive_blocks = false,
    };
    const chunk_wire = try br.encodePlannedStreamChunksWithOptionsAlloc(allocator, &chunks, options);
    errdefer allocator.free(chunk_wire);
    const incremental = try allocator.alloc(u8, try br.encodedPlannedStreamChunksBoundWithOptions(&chunks, options));
    defer allocator.free(incremental);
    const incremental_len = try encodeIncremental(allocator, input, incremental, options);
    if (!std.mem.eql(u8, incremental[0..incremental_len], chunk_wire))
        return error.VortChunkedIncrementalMismatch;

    const reference_decoded = try allocator.alloc(u8, input.len);
    defer allocator.free(reference_decoded);
    for ([_][]const u8{ one_shot, chunk_wire }) |wire| {
        try reference.decode(wire, reference_decoded);
        if (!std.mem.eql(u8, input, reference_decoded)) return error.ReferenceDecodedMismatch;
    }
    try writer.print(
        "fixture={s} setting={s} input={d} reference_wire={d} vort_one_shot_wire={d} vort_chunked_wire={d}\n",
        .{ fixture, setting.name, input.len, reference_wire.len, one_shot.len, chunk_wire.len },
    );
    return .{ .reference = reference_wire, .one_shot = one_shot, .chunks = chunk_wire };
}

fn verifyVortDecode(allocator: std.mem.Allocator, wire: []const u8, input: []const u8) !void {
    const decoded = try br.decodeStreamAllocExactSize(allocator, wire, input.len);
    defer allocator.free(decoded);
    if (!std.mem.eql(u8, input, decoded)) return error.VortDecodedMismatch;
}

fn encodeReference(
    allocator: std.mem.Allocator,
    reference: *const libbrotli.Runtime,
    chunks: []const []const u8,
    log: u5,
    setting: Setting,
) ![]u8 {
    const state = reference.create_encoder(null, null, null) orelse return error.ReferenceEncodeFailed;
    defer reference.destroy_encoder(state);
    for ([_]struct { ReferenceParameter, u32 }{
        .{ .quality, quality },
        .{ .lgwin, window_bits },
        .{ .lgblock, log },
        .{ .base64_mode, @intFromBool(setting.enabled) },
        .{ .max_base64_regions, setting.max_regions },
        .{ .min_base64_region_len, setting.min_region_len },
    }) |parameter| {
        if (reference.set_encoder_parameter(state, @intFromEnum(parameter[0]), parameter[1]) == 0) {
            std.debug.print("libbrotli encoder rejected {s}={d} from {s}\n", .{
                @tagName(parameter[0]), parameter[1], reference.opened_names.encoder,
            });
            return error.ReferenceParameterRejected;
        }
    }

    // The finish-only reference bound includes stored-block framing. Account
    // for each input chunk and the longest empty metadata padding each FLUSH
    // can produce. At q5, libbrotli clamps lgblock=14 to 16 internally.
    var bound: usize = 0;
    for (chunks, 1..) |chunk, index| {
        const chunk_bound = reference.max_compressed_size(chunk.len);
        if (chunk_bound == 0) return error.ReferenceEncodeFailed;
        bound = try std.math.add(usize, bound, chunk_bound);
        if (index != chunks.len) bound = try std.math.add(usize, bound, 3);
    }
    const output = try allocator.alloc(u8, bound);
    errdefer allocator.free(output);
    var available_out = output.len;
    var next_out = output.ptr;
    for (chunks, 1..) |chunk, index| {
        const final = index == chunks.len;
        const operation: c_int = if (final) reference_finish else reference_flush;
        var available_in = chunk.len;
        var next_in = chunk.ptr;
        while (true) {
            const before_in = available_in;
            const before_out = available_out;
            if (reference.compress_stream(state, operation, &available_in, &next_in, &available_out, &next_out, null) == 0)
                return error.ReferenceEncodeFailed;
            const complete = if (final) reference.encoder_is_finished(state) != 0 else available_in == 0 and reference.encoder_has_more_output(state) == 0;
            if (complete) break;
            if (available_out == 0 or (available_in == before_in and available_out == before_out))
                return error.ReferenceEncodeFailed;
        }
        if (available_in != 0)
            return error.ReferenceEncodeFailed;
    }
    return allocator.realloc(output, output.len - available_out);
}

fn encodeIncremental(
    allocator: std.mem.Allocator,
    input: []const u8,
    output: []u8,
    options: br.PlannedStreamChunksOptions,
) !usize {
    var stream = br.IncrementalPlannedStreamEncoder.initWithOptions(allocator, .{
        .stream = options,
        .max_input_len = input.len,
    });
    defer stream.deinit();
    var read: usize = 0;
    var written: usize = 0;
    while (read < input.len) {
        const input_chunk = input[read..][0..@min(37, input.len - read)];
        const output_chunk = output[written..][0..@min(29, output.len - written)];
        const result = try stream.step(input_chunk, output_chunk);
        if (result.progress.input_read == 0 and result.progress.output_written == 0)
            return error.VortIncrementalStalled;
        read += result.progress.input_read;
        written += result.progress.output_written;
    }
    try stream.finish();
    while (true) {
        const result = try stream.step("", output[written..][0..@min(29, output.len - written)]);
        written += result.progress.output_written;
        if (result.status == .done) return written;
        if (result.progress.output_written == 0) return error.VortIncrementalStalled;
    }
}
