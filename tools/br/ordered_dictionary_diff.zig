//! Ordered attachment and fragmented input/output comparison with libbrotli.
const std = @import("std");
const vort = @import("vort");
const Runtime = @import("libbrotli_runtime.zig").Runtime;

const standard = [_]u8{ 0xa1, 0xa8, 0x00, 0xc0, 0x2f, 0x01, 0x10, 0xc4, 0x44, 0x09, 0x00 };
// Same compound command, with the window header rewritten to Large Window 25.
const wide = [_]u8{ 0x11, 0x59, 0x54, 0x00, 0xe0, 0x97, 0x00, 0x08, 0x62, 0xa2, 0x04, 0x00 };
const plain = "Kot lomom kolol slona!";
const first = plain[0..13];
const last = plain[13..];
const first_container = [_]u8{ 0x91, 0, first.len } ++ first.* ++ [_]u8{ 0, 0 };
const last_container = [_]u8{ 0x91, 0, last.len } ++ last.* ++ [_]u8{ 0, 0 };
const Kind = enum(c_int) { raw = 0, serialized = 1 };

pub fn validate(runtime: Runtime) !?usize {
    if (!runtime.supportsSerializedDictionary(&first_container, 5)) return null;
    var cases: usize = 0;
    for ([_]bool{ false, true }) |large_window| {
        const wire: []const u8 = if (large_window) &wide else &standard;
        for ([_]Kind{ .raw, .serialized }) |kind| {
            const reference = try decodeReference(runtime, wire, large_window, kind);
            const actual = try decodeVort(wire, large_window, kind);
            if (!std.mem.eql(u8, plain, &reference) or !std.mem.eql(u8, &reference, &actual))
                return error.OrderedDictionaryMismatch;
            cases += 1;
        }
    }
    return cases;
}

fn decodeReference(runtime: Runtime, wire: []const u8, large_window: bool, kind: Kind) ![plain.len]u8 {
    const attach = runtime.decoder_attach_dictionary orelse return error.ReferenceUnavailable;
    const state = runtime.create_decoder(null, null, null) orelse return error.ReferenceDecodeFailed;
    defer runtime.destroy_decoder(state);
    if (large_window and runtime.set_decoder_parameter(state, 1, 1) == 0) return error.ReferenceDecodeFailed;
    if (attach(state, @intFromEnum(Kind.serialized), first_container.len, &first_container) == 0)
        return error.ReferenceDecodeFailed;
    const second: []const u8 = if (kind == .serialized) &last_container else last;
    if (attach(state, @intFromEnum(kind), second.len, second.ptr) == 0)
        return error.ReferenceDecodeFailed;

    var output: [plain.len]u8 = undefined;
    var accepted: usize = 0;
    var written: usize = 0;
    while (true) {
        const input_len: usize = @min(1, wire.len - accepted);
        const output_len: usize = @min(1, output.len - written);
        var available_in = input_len;
        var available_out = output_len;
        var next_in = wire[accepted..].ptr;
        var next_out = output[written..].ptr;
        const status = runtime.decompress_stream(state, &available_in, &next_in, &available_out, &next_out, null);
        accepted += input_len - available_in;
        written += output_len - available_out;
        if (status == 1) break;
        if (status == 0 or (available_in == input_len and available_out == output_len))
            return error.ReferenceDecodeFailed;
    }
    if (accepted != wire.len or written != output.len) return error.OrderedDictionaryMismatch;
    return output;
}

fn decodeVort(wire: []const u8, large_window: bool, kind: Kind) ![plain.len]u8 {
    const serialized_first = try vort.brParseSerializedSharedDictionary(&first_container);
    const serialized_last = try vort.brParseSerializedSharedDictionary(&last_container);
    var history: [plain.len]u8 = undefined;
    var decoder = vort.BrotliIncrementalCopyStreamDecoder.initWithOptions(&history, .{
        .dictionary_attachment_order = .call_order,
        .decode = .{ .allow_large_window = large_window, .max_window_bits = 25 },
    });
    try decoder.attachSerializedDictionary(&serialized_first);
    switch (kind) {
        .raw => try decoder.attachRawDictionary(last),
        .serialized => try decoder.attachSerializedDictionary(&serialized_last),
    }
    var output: [plain.len]u8 = undefined;
    var accepted: usize = 0;
    var written: usize = 0;
    while (true) {
        const step = try decoder.step(wire[accepted..@min(accepted + 1, wire.len)], output[written..@min(written + 1, output.len)]);
        accepted += step.progress.input_read;
        written += step.progress.output_written;
        if (step.status == .done) break;
        if (step.progress.input_read == 0 and step.progress.output_written == 0)
            return error.VortDecodeStalled;
    }
    try decoder.finish();
    if (accepted != wire.len or written != output.len) return error.OrderedDictionaryMismatch;
    return output;
}
