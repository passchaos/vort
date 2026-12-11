//! Bidirectional prepared RAW dictionary interoperability with libbrotli 1.2.0.
const std = @import("std");
const br = @import("vort").br;
const libbrotli = @import("libbrotli_runtime.zig");

const reference_version = 0x0100_2000;
const raw_dictionary_type = 0;
const finish_operation = 2;
const quality_parameter = 1;
const lgwin_parameter = 2;
const window_bits = 22;
const plain_len = 1024;

const Fixture = struct {
    quality: u4,
    offset: usize,
};

const fixtures = [_]Fixture{
    .{ .quality = 5, .offset = 521 },
    .{ .quality = 11, .offset = 2017 },
};

pub fn main(init: std.process.Init) !void {
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);
    defer args.deinit();
    _ = args.next();
    var reference = try openReference(&args);
    defer reference.deinit();
    const encoder_version = reference.encoder_version();
    const decoder_version = reference.decoder_version();
    if (encoder_version != reference_version or decoder_version != reference_version)
        return error.UnexpectedReferenceVersion;
    const prepare_reference = reference.prepare_dictionary orelse return error.ReferenceUnavailable;
    const destroy_reference = reference.destroy_prepared_dictionary orelse return error.ReferenceUnavailable;
    const attach_reference = reference.attach_prepared_dictionary orelse return error.ReferenceUnavailable;

    // Use slices beginning well inside a common prefix so both encoders must
    // locate a dictionary match rather than reproduce local repeated data.
    var dictionary_bytes: [4096]u8 = undefined;
    var random_state: u32 = 1;
    for (&dictionary_bytes) |*byte| {
        random_state = random_state *% 1_664_525 +% 1_013_904_223;
        byte.* = @truncate(random_state >> 24);
    }
    const prefixes = [_][]const u8{&dictionary_bytes};
    const shared: br.SharedDictionary = .{ .raw_prefixes = &prefixes };
    var prepared = try br.PreparedEncodeDictionary.init(init.gpa, shared);
    defer prepared.deinit();

    const reference_dictionary = prepare_reference(
        raw_dictionary_type,
        dictionary_bytes.len,
        &dictionary_bytes,
        11,
        null,
        null,
        null,
    ) orelse return error.ReferencePrepareFailed;
    defer destroy_reference(reference_dictionary);

    var buffer: [512]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    for (fixtures) |fixture| {
        const plain = dictionary_bytes[fixture.offset..][0..plain_len];
        const state = reference.create_encoder(null, null, null) orelse return error.ReferenceEncodeFailed;
        defer reference.destroy_encoder(state);
        if (reference.set_encoder_parameter(state, quality_parameter, fixture.quality) == 0 or
            reference.set_encoder_parameter(state, lgwin_parameter, window_bits) == 0 or
            attach_reference(state, reference_dictionary) == 0)
            return error.ReferenceInvalidParameters;

        var reference_buffer: [2 * plain_len]u8 = undefined;
        var available_in: usize = plain.len;
        var available_out: usize = reference_buffer.len;
        var next_in: [*]const u8 = plain.ptr;
        var next_out: [*]u8 = &reference_buffer;
        if (reference.compress_stream(state, finish_operation, &available_in, &next_in, &available_out, &next_out, null) == 0 or
            available_in != 0 or reference.encoder_is_finished(state) == 0)
            return error.ReferenceEncodeFailed;
        const reference_wire = reference_buffer[0 .. reference_buffer.len - available_out];

        const vort_wire = try br.encodePlannedStreamWithOptionsAlloc(init.gpa, plain, .{
            .quality = fixture.quality,
            .window_bits = window_bits,
            .shared_dictionary = prepared.view(),
        });
        defer init.gpa.free(vort_wire);
        const ordinary_wire = try br.encodePlannedStreamWithOptionsAlloc(init.gpa, plain, .{
            .quality = fixture.quality,
            .window_bits = window_bits,
            .shared_dictionary = shared,
        });
        defer init.gpa.free(ordinary_wire);
        if (!std.mem.eql(u8, vort_wire, ordinary_wire)) {
            std.debug.print("prepared dictionary quality={d} prepared_wire={d} ordinary_wire={d}\n", .{
                fixture.quality, vort_wire.len, ordinary_wire.len,
            });
            return error.VortPreparedWireMismatch;
        }

        const decode_options: br.DecodeOptions = .{ .shared_dictionary = prepared.dictionary() };
        try verifyWire(reference, shared.raw_prefixes, decode_options, vort_wire, plain, .vort, fixture.quality);
        try verifyWire(reference, shared.raw_prefixes, decode_options, reference_wire, plain, .libbrotli, fixture.quality);
        try stdout.interface.print("quality={d} offset={d} plaintext={d} vort_wire={d} libbrotli_wire={d}\n", .{
            fixture.quality, fixture.offset, plain.len, vort_wire.len, reference_wire.len,
        });
    }
    try stdout.interface.print("br_prepared_dictionary_interop=ok fixtures={d} dictionary={d} window_bits={d} encoder_version={x} decoder_version={x}\n", .{
        fixtures.len, dictionary_bytes.len, window_bits, encoder_version, decoder_version,
    });
    try stdout.interface.flush();
}

fn openReference(args: *std.process.Args.Iterator) !libbrotli.Runtime {
    var paths: libbrotli.Paths = .{ .encoder = "", .decoder = "", .common = "" };
    while (args.next()) |arg| {
        const path = if (std.mem.eql(u8, arg, "--libbrotli-encoder"))
            &paths.encoder
        else if (std.mem.eql(u8, arg, "--libbrotli-decoder"))
            &paths.decoder
        else if (std.mem.eql(u8, arg, "--libbrotli-common"))
            &paths.common
        else
            return error.UnknownArgument;
        path.* = args.next() orelse return error.MissingReferencePath;
    }
    return libbrotli.Runtime.openPaths(paths);
}

const Encoder = enum { vort, libbrotli };

fn verifyWire(
    reference: libbrotli.Runtime,
    prefixes: []const []const u8,
    options: br.DecodeOptions,
    wire: []const u8,
    plain: *const [plain_len]u8,
    encoder: Encoder,
    quality: u4,
) !void {
    errdefer |err| std.debug.print("prepared dictionary quality={d} encoder={s} error={s}\n", .{
        quality, @tagName(encoder), @errorName(err),
    });
    if (wire.len >= plain.len) return error.DictionaryWireNotSmaller;

    var vort_output: [plain_len]u8 = undefined;
    var reference_output: [plain_len]u8 = undefined;
    const written = try br.decodeStreamIntoExactSizeWithOptions(wire, &vort_output, vort_output.len, options);
    if (written != plain.len or !std.mem.eql(u8, plain, &vort_output)) return error.VortPlaintextMismatch;
    try reference.decodeWithRawDictionaries(wire, &reference_output, prefixes);
    if (!std.mem.eql(u8, plain, &reference_output)) return error.ReferencePlaintextMismatch;

    // A missing dictionary can either invalidate the distance or change what
    // it resolves to. Neither decoder may recover the original plaintext.
    if (br.decodeStreamIntoExactSize(wire, &vort_output, vort_output.len)) |size| {
        if (size == plain.len and std.mem.eql(u8, plain, &vort_output)) return error.VortDictionaryUnused;
    } else |_| {}
    if (reference.decodeWithRawDictionaries(wire, &reference_output, &.{})) |_| {
        if (std.mem.eql(u8, plain, &reference_output)) return error.ReferenceDictionaryUnused;
    } else |_| {}
}
