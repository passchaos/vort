const std = @import("std");
const br = @import("vort").br;
const libbrotli = @import("libbrotli_runtime.zig");

const Encoder = br.IncrementalPlannedStreamEncoder;
const TakeOutputFn = *const fn (*anyopaque, *usize) callconv(.c) ?[*]const u8;
const Operation = enum(c_int) { process = 0, flush = 1, finish = 2 };
const ReferenceParameter = enum(c_int) { quality = 1, lgwin = 2 };
const ReferenceDecoderResult = enum(c_int) { success = 1, needs_more_input = 2 };
const Mode = enum { take_output, retry_schedules, quality_blocks };

const quality = 5;
const window_bits = 22;
const plain_size = 384;
const prefix_size = 123;
const copy_grant = 3;
const grants = [_]usize{ 0, 1, 3 };

const Encoded = struct {
    wire: std.ArrayList(u8) = .empty,
    flush_len: usize = 0,
    spans: usize = 0,
};

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, allocator);
    defer args.deinit();
    _ = args.next();

    var mode: Mode = .take_output;
    var reference = try openReference(&args, &mode);
    defer reference.deinit();
    const encoder_version = reference.encoder_version();
    const decoder_version = reference.decoder_version();
    if (encoder_version != decoder_version) {
        std.debug.print("libbrotli version mismatch encoder={x} decoder={x}\n", .{ encoder_version, decoder_version });
        return error.ReferenceVersionMismatch;
    }
    var buffer: [512]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    switch (mode) {
        .retry_schedules => {
            try @import("encoder_retry_schedule.zig").verify(allocator, &stdout.interface, reference);
            return stdout.interface.flush();
        },
        .quality_blocks => {
            try @import("quality_block_length_interop.zig").verify(allocator, &stdout.interface, &reference);
            return stdout.interface.flush();
        },
        .take_output => {},
    }
    const take_output = reference.encoder.lookup(TakeOutputFn, "BrotliEncoderTakeOutput") orelse
        return error.ReferenceUnavailable;

    const pattern = "vort data; one reusable encoder; two flushing intervals. ";
    var plaintext: [plain_size]u8 = undefined;
    for (&plaintext, 0..) |*byte, index| byte.* = pattern[index % pattern.len];

    var copied = try encodeVort(allocator, &plaintext, null);
    defer copied.wire.deinit(allocator);
    for (grants) |grant| {
        checkGrant(allocator, &reference, take_output, &plaintext, copied, grant, &stdout.interface) catch |err| {
            std.debug.print("Brotli encoder take output grant={d} error={s}\n", .{ grant, @errorName(err) });
            return err;
        };
    }
    try @import("metadata_take_output_interop.zig").verify(allocator, &stdout.interface, &reference);
    try @import("source_encode_interop.zig").verify(allocator, &stdout.interface, &reference);
    try stdout.interface.print(
        "br_encoder_take_output_interop=ok encoder_version={x} decoder_version={x} quality={d} lgwin={d} prefix={d} plaintext={d}\n",
        .{ encoder_version, decoder_version, quality, window_bits, prefix_size, plaintext.len },
    );
    try stdout.interface.flush();
}

fn openReference(args: *std.process.Args.Iterator, mode: *Mode) !libbrotli.Runtime {
    var paths: libbrotli.Paths = .{ .encoder = "", .decoder = "", .common = "" };
    var explicit_paths = false;
    while (args.next()) |arg| {
        const requested: ?Mode = if (std.mem.eql(u8, arg, "--retry-schedules"))
            .retry_schedules
        else if (std.mem.eql(u8, arg, "--quality-blocks"))
            .quality_blocks
        else
            null;
        if (requested) |selected| {
            if (mode.* != .take_output) return error.UnknownArgument;
            mode.* = selected;
            continue;
        }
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
    if (!explicit_paths) return libbrotli.Runtime.open();
    return libbrotli.Runtime.openPaths(paths);
}

fn checkGrant(
    allocator: std.mem.Allocator,
    reference: *const libbrotli.Runtime,
    take_output: TakeOutputFn,
    plaintext: []const u8,
    copied: Encoded,
    grant: usize,
    writer: *std.Io.Writer,
) !void {
    var reference_wire = try encodeReference(allocator, reference, take_output, plaintext, grant);
    defer reference_wire.wire.deinit(allocator);
    var vort_wire = try encodeVort(allocator, plaintext, grant);
    defer vort_wire.wire.deinit(allocator);

    if (copied.flush_len != vort_wire.flush_len or !std.mem.eql(u8, copied.wire.items, vort_wire.wire.items)) {
        var common: usize = 0;
        while (common < @min(copied.wire.items.len, vort_wire.wire.items.len) and
            copied.wire.items[common] == vort_wire.wire.items[common]) : (common += 1)
        {}
        std.debug.print("copied flush/total={d}/{d}, borrowed flush/total={d}/{d}, common prefix={d}\n", .{
            copied.flush_len, copied.wire.items.len, vort_wire.flush_len, vort_wire.wire.items.len, common,
        });
        return error.VortWireMismatch;
    }
    try decodeReference(reference, vort_wire, plaintext);
    try decodeVort(allocator, reference_wire, plaintext);
    try writer.print(
        "grant={d} libbrotli_spans={d} libbrotli_flush_wire={d} libbrotli_total_wire={d} " ++
            "vort_spans={d} vort_flush_wire={d} vort_total_wire={d}\n",
        .{ grant, reference_wire.spans, reference_wire.flush_len, reference_wire.wire.items.len, vort_wire.spans, vort_wire.flush_len, vort_wire.wire.items.len },
    );
}

fn encodeReference(
    allocator: std.mem.Allocator,
    reference: *const libbrotli.Runtime,
    take_output: TakeOutputFn,
    plaintext: []const u8,
    grant: usize,
) !Encoded {
    const state = reference.create_encoder(null, null, null) orelse return error.ReferenceEncodeFailed;
    defer reference.destroy_encoder(state);
    if (reference.set_encoder_parameter(state, @intFromEnum(ReferenceParameter.quality), quality) == 0 or
        reference.set_encoder_parameter(state, @intFromEnum(ReferenceParameter.lgwin), window_bits) == 0)
        return error.ReferenceInvalidParameters;

    var output: Encoded = .{};
    errdefer output.wire.deinit(allocator);
    try pumpReference(allocator, reference, take_output, state, .process, plaintext[0..prefix_size], grant, &output);
    const before_flush = output.spans;
    try pumpReference(allocator, reference, take_output, state, .flush, "", grant, &output);
    if (output.spans == before_flush or reference.encoder_is_finished(state) != 0)
        return error.ReferenceFlushDidNotPublish;
    output.flush_len = output.wire.items.len;

    try pumpReference(allocator, reference, take_output, state, .process, plaintext[prefix_size..], grant, &output);
    const before_finish = output.spans;
    try pumpReference(allocator, reference, take_output, state, .finish, "", grant, &output);
    if (output.spans == before_finish) return error.ReferenceFinishDidNotPublish;
    return output;
}

fn pumpReference(
    allocator: std.mem.Allocator,
    reference: *const libbrotli.Runtime,
    take_output: TakeOutputFn,
    state: anytype,
    operation: Operation,
    input: []const u8,
    grant: usize,
    output: *Encoded,
) !void {
    var available_in = input.len;
    var next_in = input.ptr;
    while (true) {
        const previous_in = available_in;
        const previous_out = output.wire.items.len;
        var scratch: [1]u8 = undefined;
        var available_out: usize = 0;
        var next_out: [*]u8 = &scratch;
        if (reference.compress_stream(state, @intFromEnum(operation), &available_in, &next_in, &available_out, &next_out, null) == 0)
            return error.ReferenceEncodeFailed;
        if (available_out != 0 or next_out != &scratch) return error.ReferenceUnexpectedDirectOutput;

        while (reference.encoder_has_more_output(state) != 0) {
            var len = grant;
            const bytes = take_output(@ptrCast(state), &len) orelse return error.ReferenceInvalidBorrow;
            if (len == 0 or (grant != 0 and len > grant)) return error.ReferenceInvalidBorrow;
            try output.wire.appendSlice(allocator, bytes[0..len]);
            output.spans += 1;
        }
        if (available_in == 0 and (operation != .finish or reference.encoder_is_finished(state) != 0)) return;
        if (available_in == previous_in and output.wire.items.len == previous_out) return error.ReferenceEncoderStalled;
    }
}

fn encodeVort(allocator: std.mem.Allocator, plaintext: []const u8, grant: ?usize) !Encoded {
    var encoder = Encoder.initWithOptions(allocator, .{ .stream = .{ .quality = quality, .window_bits = window_bits } });
    defer encoder.deinit();
    var output: Encoded = .{};
    errdefer output.wire.deinit(allocator);

    try pumpVort(allocator, &encoder, .process, plaintext[0..prefix_size], grant, &output);
    encoder.flush();
    const before_flush = output.spans;
    try pumpVort(allocator, &encoder, .flush, "", grant, &output);
    const flushed = encoder.snapshot();
    if (flushed.flush_requested or flushed.done or flushed.input_read != prefix_size or
        flushed.output_written != output.wire.items.len or (grant != null and output.spans == before_flush))
        return error.VortFlushDidNotPublish;
    output.flush_len = output.wire.items.len;

    try pumpVort(allocator, &encoder, .process, plaintext[prefix_size..], grant, &output);
    try encoder.finish();
    const before_finish = output.spans;
    try pumpVort(allocator, &encoder, .finish, "", grant, &output);
    const finished = encoder.snapshot();
    if (!finished.done or finished.stream_count != 1 or finished.input_read != plaintext.len or
        finished.output_written != output.wire.items.len or (grant != null and output.spans == before_finish))
        return error.VortFinishDidNotPublish;
    return output;
}

fn pumpVort(
    allocator: std.mem.Allocator,
    encoder: *Encoder,
    operation: Operation,
    offered: []const u8,
    grant: ?usize,
    output: *Encoded,
) !void {
    var input = offered;
    while (true) {
        const previous_out = output.wire.items.len;
        var scratch: [copy_grant]u8 = undefined;
        const caller_output: []u8 = if (grant != null) &.{} else &scratch;
        const result = try encoder.step(input, caller_output);
        if (result.progress.output_written > caller_output.len) return error.VortUnexpectedDirectOutput;
        input = input[result.progress.input_read..];
        try output.wire.appendSlice(allocator, caller_output[0..result.progress.output_written]);

        if (grant) |limit| {
            var pending = encoder.pendingOutputLen();
            while (pending != 0) {
                const bytes = try encoder.takeOutput(limit);
                const requested = if (limit == 0) pending else @min(limit, pending);
                if (bytes.len != requested) return error.VortInvalidBorrow;
                try output.wire.appendSlice(allocator, bytes);
                output.spans += 1;
                pending -= bytes.len;
                if (encoder.pendingOutputLen() != pending) return error.VortPendingMismatch;
            }
        }

        const expected_status: @TypeOf(result.status) = if (operation == .finish) .done else .need_input;
        if (result.status == expected_status and input.len == 0 and encoder.pendingOutputLen() == 0) return;
        if (result.status != .need_output) return error.VortUnexpectedStatus;
        if (result.progress.input_read == 0 and output.wire.items.len == previous_out) return error.VortEncoderStalled;
    }
}

fn decodeReference(reference: *const libbrotli.Runtime, encoded: Encoded, plaintext: []const u8) !void {
    const state = reference.create_decoder(null, null, null) orelse return error.ReferenceDecodeFailed;
    defer reference.destroy_decoder(state);
    var decoded: [plain_size + 1]u8 = undefined;
    var available_out: usize = decoded.len;
    var next_out: [*]u8 = &decoded;

    const wire = encoded.wire.items;
    var available_in = encoded.flush_len;
    var next_in: [*]const u8 = wire.ptr;
    if (reference.decompress_stream(state, &available_in, &next_in, &available_out, &next_out, null) != @intFromEnum(ReferenceDecoderResult.needs_more_input) or
        available_in != 0 or decoded.len - available_out != prefix_size or
        !std.mem.eql(u8, decoded[0..prefix_size], plaintext[0..prefix_size]))
        return error.ReferenceFlushDecodeMismatch;

    available_in = wire.len - encoded.flush_len;
    if (reference.decompress_stream(state, &available_in, &next_in, &available_out, &next_out, null) != @intFromEnum(ReferenceDecoderResult.success) or
        available_in != 0 or decoded.len - available_out != plaintext.len or
        !std.mem.eql(u8, decoded[0..plaintext.len], plaintext))
        return error.ReferenceFinishDecodeMismatch;
}

fn decodeVort(allocator: std.mem.Allocator, encoded: Encoded, plaintext: []const u8) !void {
    var decoder = br.IncrementalStreamDecoder.initWithOptions(allocator, .{ .expected_output_len = plaintext.len });
    defer decoder.deinit();
    var decoded: [plain_size + 1]u8 = undefined;
    const wire = encoded.wire.items;

    const flushed = try decoder.step(wire[0..encoded.flush_len], &decoded);
    if (flushed.status != .need_input or flushed.progress.input_read != encoded.flush_len or flushed.progress.output_written != prefix_size or
        !std.mem.eql(u8, decoded[0..prefix_size], plaintext[0..prefix_size]))
        return error.VortFlushDecodeMismatch;

    const suffix = wire[encoded.flush_len..];
    const finished = try decoder.step(suffix, decoded[prefix_size..]);
    if (finished.status != .done or finished.progress.input_read != suffix.len or finished.progress.output_written != plaintext.len - prefix_size or
        !std.mem.eql(u8, decoded[0..plaintext.len], plaintext))
        return error.VortFinishDecodeMismatch;
}
