const std = @import("std");
const br = @import("vort").br;
const libbrotli = @import("libbrotli_runtime.zig");

const window_bits = 18;
const output_grant = 3;
const qualities = [_]u4{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11 };

const Encoder = enum { vort, libbrotli };
const Operation = enum(c_int) { flush = 1, finish = 2 };
const ReferenceParameter = enum(c_int) { quality = 1, lgwin = 2, stream_offset = 9 };

const Fixture = struct {
    name: []const u8,
    pieces: []const []const u8,
};

// The first piece changes the distance cache and ends with two distinct bytes.
// The continuation starts with a different literal context and a distance-four
// match, which a fresh stream could encode using its initial distance cache.
const cache_prefix = ("prefix-0123456789<>" ** 64) ++ "\x91\xe2";
const context_suffix = "\xc3\xa9" ++ ("Az0!" ** 64) ++ ("literal\x00 context\xf0\x9f\x8c\x8d: ABaba!\xff\n" ** 60);
const fixtures = [_]Fixture{
    .{ .name = "one-byte-pieces", .pieces = &.{ "\xff", "\xc3" } },
    .{ .name = "one-byte-suffix", .pieces = &.{ cache_prefix, "\x00" } },
    .{ .name = "empty-final-piece", .pieces = &.{ cache_prefix, "" } },
    .{ .name = "repetitive-context-and-distance", .pieces = &.{ cache_prefix, context_suffix } },
    .{ .name = "dictionary-words", .pieces = &.{ cache_prefix, "!?internationalization and communication" } },
    .{ .name = "four-pieces", .pieces = &.{ cache_prefix, "\xff", context_suffix, "final" } },
};

pub fn main(init: std.process.Init) !void {
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);
    defer args.deinit();
    _ = args.next();
    var reference = try openReference(&args);
    defer reference.deinit();
    const encoder_version = reference.encoder_version();
    const decoder_version = reference.decoder_version();
    if (encoder_version != decoder_version) return error.ReferenceVersionMismatch;

    var mixed_streams: usize = 0;
    for (fixtures) |fixture| {
        const expected = try std.mem.concat(init.gpa, u8, fixture.pieces);
        defer init.gpa.free(expected);
        for (qualities) |quality| {
            for ([_]Encoder{ .vort, .libbrotli }) |first_encoder| {
                validateStream(init.gpa, reference, fixture.pieces, expected, quality, first_encoder) catch |err| {
                    std.debug.print("stream offset fixture={s} quality={d} first_encoder={s} error={s}\n", .{
                        fixture.name, quality, @tagName(first_encoder), @errorName(err),
                    });
                    return err;
                };
                mixed_streams += 1;
            }
        }
    }

    var buffer: [512]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    try stdout.interface.print(
        "br_stream_offset_interop=ok mixed_streams={d} fixtures={d} qualities={d} window_bits={d} " ++
            "output_grant={d} encoder_version={x} decoder_version={x}\n",
        .{ mixed_streams, fixtures.len, qualities.len, window_bits, output_grant, encoder_version, decoder_version },
    );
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
        path.* = args.next() orelse return error.MissingReferencePath;
        explicit_paths = true;
    }
    return if (explicit_paths) libbrotli.Runtime.openPaths(paths) else libbrotli.Runtime.open();
}

fn validateStream(
    allocator: std.mem.Allocator,
    reference: libbrotli.Runtime,
    pieces: []const []const u8,
    expected: []const u8,
    quality: u4,
    first_encoder: Encoder,
) !void {
    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(allocator);
    var stream_offset: usize = 0;
    var encoder = first_encoder;
    for (pieces, 0..) |piece, index| {
        const operation: Operation = if (index + 1 == pieces.len) .finish else .flush;
        switch (encoder) {
            .libbrotli => try appendReferencePiece(allocator, reference, piece, quality, stream_offset, operation, &wire),
            .vort => try appendVortPiece(allocator, piece, quality, stream_offset, operation, &wire),
        }
        stream_offset += piece.len;
        encoder = switch (encoder) {
            .vort => .libbrotli,
            .libbrotli => .vort,
        };
    }

    const decoded = try allocator.alloc(u8, expected.len);
    defer allocator.free(decoded);
    if (try br.decodeStreamIntoExactSize(wire.items, decoded, expected.len) != expected.len or
        !std.mem.eql(u8, expected, decoded)) return error.VortPlaintextMismatch;
    try decodeReference(reference, wire.items, decoded);
    if (!std.mem.eql(u8, expected, decoded)) return error.ReferencePlaintextMismatch;
}

fn appendReferencePiece(
    allocator: std.mem.Allocator,
    reference: libbrotli.Runtime,
    input: []const u8,
    quality: u4,
    stream_offset: usize,
    operation: Operation,
    wire: *std.ArrayList(u8),
) !void {
    const state = reference.create_encoder(null, null, null) orelse return error.ReferenceEncodeFailed;
    defer reference.destroy_encoder(state);
    if (reference.set_encoder_parameter(state, @intFromEnum(ReferenceParameter.quality), quality) == 0 or
        reference.set_encoder_parameter(state, @intFromEnum(ReferenceParameter.lgwin), window_bits) == 0 or
        reference.set_encoder_parameter(state, @intFromEnum(ReferenceParameter.stream_offset), @intCast(stream_offset)) == 0)
        return error.ReferenceInvalidParameters;

    var available_in = input.len;
    var next_in = input.ptr;
    while (true) {
        var scratch: [output_grant]u8 = undefined;
        var available_out: usize = scratch.len;
        var next_out: [*]u8 = &scratch;
        const previous_available_in = available_in;
        if (reference.compress_stream(state, @intFromEnum(operation), &available_in, &next_in, &available_out, &next_out, null) == 0)
            return error.ReferenceEncodeFailed;
        const written = scratch.len - available_out;
        try wire.appendSlice(allocator, scratch[0..written]);
        if (available_in == 0 and switch (operation) {
            .flush => reference.encoder_has_more_output(state) == 0,
            .finish => reference.encoder_is_finished(state) != 0,
        }) return;
        if (written == 0 and available_in == previous_available_in) return error.ReferenceEncoderStalled;
    }
}

fn appendVortPiece(
    allocator: std.mem.Allocator,
    input: []const u8,
    quality: u4,
    stream_offset: usize,
    operation: Operation,
    wire: *std.ArrayList(u8),
) !void {
    var encoder = br.IncrementalPlannedStreamEncoder.initWithOptions(allocator, .{
        .stream_offset = stream_offset,
        .stream = .{ .quality = quality, .window_bits = window_bits },
    });
    defer encoder.deinit();

    var scratch: [output_grant]u8 = undefined;
    var consumed: usize = 0;
    while (consumed < input.len) {
        const result = try encoder.step(input[consumed..], &scratch);
        consumed += result.progress.input_read;
        const written = result.progress.output_written;
        try wire.appendSlice(allocator, scratch[0..written]);
        if (result.progress.input_read == 0 and written == 0) return error.VortEncoderStalled;
    }

    switch (operation) {
        .flush => encoder.flush(),
        .finish => try encoder.finish(),
    }
    while (true) {
        const result = try encoder.step("", &scratch);
        const written = result.progress.output_written;
        try wire.appendSlice(allocator, scratch[0..written]);
        if (switch (operation) {
            .flush => result.status == .need_input,
            .finish => result.status == .done,
        }) return;
        if (result.status != .need_output) return error.VortUnexpectedStatus;
        if (written == 0) return error.VortEncoderStalled;
    }
}

fn decodeReference(reference: libbrotli.Runtime, wire: []const u8, output: []u8) !void {
    const state = reference.create_decoder(null, null, null) orelse return error.ReferenceDecodeFailed;
    defer reference.destroy_decoder(state);
    var available_in = wire.len;
    var next_in = wire.ptr;
    var available_out = output.len;
    var next_out = output.ptr;
    if (reference.decompress_stream(state, &available_in, &next_in, &available_out, &next_out, null) != 1 or
        available_in != 0 or available_out != 0) return error.ReferenceDecodeFailed;
}
