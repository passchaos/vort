const std = @import("std");
const br = @import("vort").br;
const libbrotli = @import("libbrotli_runtime.zig");

const quality = 5;
const window_bits = 16;
const lgblock = 14;
const block_len = 1 << lgblock;

const ReferenceParameter = enum(c_int) {
    quality = 1,
    lgwin = 2,
    lgblock = 3,
    base64_mode = 10,
    max_base64_regions = 11,
    min_base64_region_len = 14,
};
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

    var reference = try openReference(&args);
    defer reference.deinit();
    var scratch: [1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &scratch);
    errdefer stdout.interface.flush() catch {};
    try verify(allocator, &stdout.interface, &reference);
    try stdout.interface.flush();
}

fn openReference(args: *std.process.Args.Iterator) !libbrotli.Runtime {
    var paths: libbrotli.Paths = .{ .encoder = "", .decoder = "", .common = "" };
    var explicit_paths = false;
    while (args.next()) |arg| {
        const path = if (std.mem.eql(u8, arg, "--libbrotli-encoder"))
            &paths.encoder
        else if (std.mem.eql(u8, arg, "--libbrotli-decoder"))
            &paths.decoder
        else if (std.mem.eql(u8, arg, "--libbrotli-common"))
            &paths.common
        else
            return error.UnknownArgument;
        if (path.len != 0) return error.DuplicateReferencePath;
        path.* = args.next() orelse return error.MissingReferencePath;
        explicit_paths = true;
    }
    return if (explicit_paths) libbrotli.Runtime.openPaths(paths) else libbrotli.Runtime.open();
}

pub fn verify(allocator: std.mem.Allocator, writer: *std.Io.Writer, reference: *const libbrotli.Runtime) !void {
    const version = reference.encoder_version();
    if (version != reference.decoder_version()) return error.ReferenceVersionMismatch;

    var mixed: [mixed_len]u8 = undefined;
    fillMixed(&mixed);
    try verifyFixture(allocator, writer, reference, "mixed_data_uris", &mixed, true);
    try verifyFixture(allocator, writer, reference, "near_misses", near_misses, false);
    try writer.print("br_base64_interop=ok reference_version={x} quality={d} lgwin={d} block_len={d}\n", .{
        version, quality, window_bits, block_len,
    });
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
    const reference_wire = try encodeReference(allocator, reference, input, setting);
    errdefer allocator.free(reference_wire);
    const vort_decoded = try br.decodeStreamAllocExactSize(allocator, reference_wire, input.len);
    defer allocator.free(vort_decoded);
    if (!std.mem.eql(u8, input, vort_decoded)) return error.VortDecodedMismatch;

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
    const chunks = [_][]const u8{input};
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

fn encodeReference(
    allocator: std.mem.Allocator,
    reference: *const libbrotli.Runtime,
    input: []const u8,
    setting: Setting,
) ![]u8 {
    const state = reference.create_encoder(null, null, null) orelse return error.ReferenceEncodeFailed;
    defer reference.destroy_encoder(state);
    for ([_]struct { ReferenceParameter, u32 }{
        .{ .quality, quality },
        .{ .lgwin, window_bits },
        .{ .lgblock, lgblock },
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

    // With no FLUSH operations and quality >= 2, the reference bound applies
    // to the streaming API as well as the one-shot API.
    const bound = reference.max_compressed_size(input.len);
    if (bound == 0) return error.ReferenceEncodeFailed;
    const output = try allocator.alloc(u8, bound);
    errdefer allocator.free(output);
    var available_in = input.len;
    var next_in = input.ptr;
    var available_out = output.len;
    var next_out = output.ptr;
    while (true) {
        const before_in = available_in;
        const before_out = available_out;
        if (reference.compress_stream(state, reference_finish, &available_in, &next_in, &available_out, &next_out, null) == 0)
            return error.ReferenceEncodeFailed;
        if (reference.encoder_is_finished(state) != 0) break;
        if (available_out == 0 or (available_in == before_in and available_out == before_out))
            return error.ReferenceEncodeFailed;
    }
    if (available_in != 0) return error.ReferenceEncodeFailed;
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
