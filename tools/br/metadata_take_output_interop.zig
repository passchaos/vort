const std = @import("std");
const br = @import("vort").br;
const libbrotli = @import("libbrotli_runtime.zig");

const Decoder = br.IncrementalStreamDecoder;
const TakeOutputFn = *const fn (*anyopaque, *usize) callconv(.c) ?[*]const u8;
const MetadataStart = *const fn (*anyopaque, usize) callconv(.c) void;
const MetadataChunk = *const fn (*anyopaque, [*]const u8, usize) callconv(.c) void;
const SetMetadataCallbacks = *const fn (*anyopaque, MetadataStart, MetadataChunk, *anyopaque) callconv(.c) void;
const Operation = enum(c_int) { process = 0, flush = 1, finish = 2, emit_metadata = 3 };
const ReferenceParameter = enum(c_int) { quality = 1, lgwin = 2 };
const ReferenceDecoderResult = enum(c_int) { success = 1, needs_more_input = 2 };

const quality = 5;
const window_bits = 22;
const limits = [_]usize{ 1, 7, 31 };
const prefix = "A complete prefix must be visible at the flush boundary. " ** 3;
const middle = "Buffered plaintext precedes the first metadata block. " ** 3;
const suffix = "The stream resumes after two consecutive metadata blocks. " ** 3;
const plaintext = prefix ++ middle ++ suffix;
const metadata_blocks = [_][]const u8{
    "\x00\xff\x81first" ** 5,
    "\x01\x00\xfesecond" ** 31,
};

const Checkpoint = struct { plaintext_len: usize, metadata_count: usize };
const operations = [_]struct {
    code: Operation,
    input: []const u8 = "",
    checkpoint: ?Checkpoint = null,
}{
    .{ .code = .process, .input = prefix },
    .{ .code = .flush, .checkpoint = .{ .plaintext_len = prefix.len, .metadata_count = 0 } },
    .{ .code = .process, .input = middle },
    .{
        .code = .emit_metadata,
        .input = metadata_blocks[0],
        .checkpoint = .{ .plaintext_len = prefix.len + middle.len, .metadata_count = 1 },
    },
    .{
        .code = .emit_metadata,
        .input = metadata_blocks[1],
        .checkpoint = .{ .plaintext_len = prefix.len + middle.len, .metadata_count = 2 },
    },
    .{ .code = .process, .input = suffix },
    .{ .code = .finish, .checkpoint = .{ .plaintext_len = plaintext.len, .metadata_count = 2 } },
};

const Encoded = struct {
    wire: std.ArrayList(u8) = .empty,
    ends: [operations.len]usize = undefined,
};

pub fn verify(allocator: std.mem.Allocator, writer: *std.Io.Writer, reference: *const libbrotli.Runtime) !void {
    var encoder_library = reference.encoder;
    const take_output = encoder_library.lookup(TakeOutputFn, "BrotliEncoderTakeOutput") orelse
        return error.ReferenceUnavailable;
    var decoder_library = reference.decoder;
    const set_metadata = decoder_library.lookup(SetMetadataCallbacks, "BrotliDecoderSetMetadataCallbacks");

    for (limits) |limit| {
        var reference_encoded = try encodeReference(allocator, reference, take_output, limit);
        defer reference_encoded.wire.deinit(allocator);
        try decodeVort(allocator, reference_encoded);

        inline for (.{
            .{ "stored", br.IncrementalStoredStreamEncoder },
            .{ "planned", br.IncrementalPlannedStreamEncoder },
            .{ "static_dictionary", br.IncrementalStaticDictionaryStreamEncoder },
        }) |entry| {
            verifyVort(entry[1], allocator, reference, set_metadata, limit) catch |err| {
                std.debug.print("Brotli metadata take output encoder={s} limit={d} error={s}\n", .{ entry[0], limit, @errorName(err) });
                return err;
            };
        }
    }
    try writer.print(
        "br_metadata_take_output_interop=ok limits={any} libbrotli_metadata_callbacks={} plaintext={d} metadata={d}/{d}\n",
        .{ limits, set_metadata != null, plaintext.len, metadata_blocks[0].len, metadata_blocks[1].len },
    );
}

fn verifyVort(
    comptime Encoder: type,
    allocator: std.mem.Allocator,
    reference: *const libbrotli.Runtime,
    set_metadata: ?SetMetadataCallbacks,
    limit: usize,
) !void {
    var encoded = try encodeVort(Encoder, allocator, limit);
    defer encoded.wire.deinit(allocator);
    try decodeReference(reference, set_metadata, encoded);
    if (set_metadata == null) try decodeVort(allocator, encoded);
}

fn encodeReference(
    allocator: std.mem.Allocator,
    reference: *const libbrotli.Runtime,
    take_output: TakeOutputFn,
    limit: usize,
) !Encoded {
    const state = reference.create_encoder(null, null, null) orelse return error.ReferenceEncodeFailed;
    defer reference.destroy_encoder(state);
    if (reference.set_encoder_parameter(state, @intFromEnum(ReferenceParameter.quality), quality) == 0 or
        reference.set_encoder_parameter(state, @intFromEnum(ReferenceParameter.lgwin), window_bits) == 0)
        return error.ReferenceInvalidParameters;

    var encoded: Encoded = .{};
    errdefer encoded.wire.deinit(allocator);
    for (operations, &encoded.ends) |operation, *end| {
        var available_in = operation.input.len;
        var next_in = operation.input.ptr;
        while (true) {
            const previous_in = available_in;
            const previous_out = encoded.wire.items.len;
            var scratch: [1]u8 = undefined;
            var available_out: usize = 0;
            var next_out: [*]u8 = &scratch;
            if (reference.compress_stream(state, @intFromEnum(operation.code), &available_in, &next_in, &available_out, &next_out, null) == 0)
                return error.ReferenceEncodeFailed;
            if (available_out != 0 or next_out != &scratch) return error.ReferenceUnexpectedDirectOutput;

            while (reference.encoder_has_more_output(state) != 0) {
                var len = limit;
                const bytes = take_output(@ptrCast(state), &len) orelse return error.ReferenceInvalidBorrow;
                if (len == 0 or len > limit) return error.ReferenceInvalidBorrow;
                try encoded.wire.appendSlice(allocator, bytes[0..len]);
            }

            const wrote_output = encoded.wire.items.len != previous_out;
            if (available_in == 0) {
                const complete = switch (operation.code) {
                    // The final TakeOutput drains the body. A subsequent
                    // zero-input metadata call leaves the metadata state.
                    .emit_metadata => !wrote_output,
                    .finish => reference.encoder_is_finished(state) != 0,
                    .process, .flush => true,
                };
                if (complete) break;
            }
            if (available_in == previous_in and !wrote_output) return error.ReferenceEncoderStalled;
        }
        end.* = encoded.wire.items.len;
    }
    return encoded;
}

fn encodeVort(comptime Encoder: type, allocator: std.mem.Allocator, limit: usize) !Encoded {
    var options: Encoder.Options = .{ .stream = .{ .window_bits = window_bits } };
    if (comptime @hasField(@TypeOf(options.stream), "quality")) options.stream.quality = quality;
    var encoder = Encoder.initWithOptions(allocator, options);
    defer encoder.deinit();

    var encoded: Encoded = .{};
    errdefer encoded.wire.deinit(allocator);
    for (operations, &encoded.ends) |operation, *end| {
        var input = operation.input;
        switch (operation.code) {
            .emit_metadata => {
                try encoder.beginMetadata(input.len);
                while (encoder.snapshot().metadata_pending) {
                    const result = try encoder.stepMetadataBorrowed(input, limit);
                    const consumed = result.progress.input_read;
                    if (result.output.len > limit or result.progress.output_written != result.output.len or consumed > input.len)
                        return error.VortInvalidMetadataProgress;
                    if (consumed != 0 and (result.output.len != consumed or result.output.ptr != input.ptr))
                        return error.VortInvalidMetadataBorrow;
                    try encoded.wire.appendSlice(allocator, result.output);
                    input = input[consumed..];
                    if (result.output.len == 0 and encoder.snapshot().metadata_pending)
                        return error.VortMetadataEncoderStalled;
                }
                if (input.len != 0) return error.VortInvalidMetadataProgress;
            },
            .process, .flush, .finish => {
                if (operation.code == .flush) encoder.flush();
                if (operation.code == .finish) try encoder.finish();
                var scratch: [limits[limits.len - 1]]u8 = undefined;
                while (true) {
                    const result = try encoder.step(input, scratch[0..limit]);
                    input = input[result.progress.input_read..];
                    try encoded.wire.appendSlice(allocator, scratch[0..result.progress.output_written]);
                    const expected_status: @TypeOf(result.status) = if (operation.code == .finish) .done else .need_input;
                    if (result.status == expected_status and input.len == 0) break;
                    if (result.status != .need_output) return error.VortUnexpectedStatus;
                    if (result.progress.input_read == 0 and result.progress.output_written == 0)
                        return error.VortEncoderStalled;
                }
            },
        }
        end.* = encoded.wire.items.len;
    }
    const finished = encoder.snapshot();
    if (!finished.done or finished.stream_count != 1 or finished.input_read != plaintext.len or
        finished.output_written != encoded.wire.items.len)
        return error.VortFinishMismatch;
    return encoded;
}

const MetadataObserver = struct {
    next: usize = 0,
    remaining: []const u8 = "",
    valid: bool = true,

    fn start(context: *anyopaque, size: usize) callconv(.c) void {
        const self: *MetadataObserver = @ptrCast(@alignCast(context));
        if (!self.valid) return;
        if (self.remaining.len != 0) {
            self.valid = false;
            return;
        }
        // Some encoders use an empty metadata block to byte-align FLUSH.
        if (size == 0) return;
        if (self.next == metadata_blocks.len or size != metadata_blocks[self.next].len) {
            self.valid = false;
            return;
        }
        self.remaining = metadata_blocks[self.next];
        self.next += 1;
    }

    fn chunk(context: *anyopaque, data: [*]const u8, size: usize) callconv(.c) void {
        const self: *MetadataObserver = @ptrCast(@alignCast(context));
        if (!self.valid) return;
        if (size == 0 or size > self.remaining.len or !std.mem.eql(u8, data[0..size], self.remaining[0..size])) {
            self.valid = false;
            return;
        }
        self.remaining = self.remaining[size..];
    }

    fn onVortEvent(context: ?*anyopaque, event: Decoder.MetadataEvent) void {
        switch (event) {
            .start => |block| start(context.?, block.len),
            .chunk => |body| chunk(context.?, body.bytes.ptr, body.bytes.len),
        }
    }

    fn complete(self: MetadataObserver, count: usize) bool {
        return self.valid and self.next == count and self.remaining.len == 0;
    }
};

fn decodeReference(reference: *const libbrotli.Runtime, set_metadata: ?SetMetadataCallbacks, encoded: Encoded) !void {
    const state = reference.create_decoder(null, null, null) orelse return error.ReferenceDecodeFailed;
    defer reference.destroy_decoder(state);
    var metadata: MetadataObserver = .{};
    if (set_metadata) |set| set(@ptrCast(state), MetadataObserver.start, MetadataObserver.chunk, &metadata);

    var decoded: [plaintext.len + 1]u8 = undefined;
    var available_out: usize = decoded.len;
    var next_out: [*]u8 = &decoded;
    var wire_offset: usize = 0;
    for (operations, encoded.ends) |operation, end| {
        const checkpoint = operation.checkpoint orelse continue;
        const input = encoded.wire.items[wire_offset..end];
        var available_in = input.len;
        var next_in: [*]const u8 = input.ptr;
        const expected: ReferenceDecoderResult = if (operation.code == .finish) .success else .needs_more_input;
        if (reference.decompress_stream(state, &available_in, &next_in, &available_out, &next_out, null) != @intFromEnum(expected) or
            available_in != 0 or decoded.len - available_out != checkpoint.plaintext_len or
            !std.mem.eql(u8, decoded[0..checkpoint.plaintext_len], plaintext[0..checkpoint.plaintext_len]))
            return error.ReferencePlaintextMismatch;
        if (set_metadata != null and !metadata.complete(checkpoint.metadata_count))
            return error.ReferenceMetadataMismatch;
        wire_offset = end;
    }
}

fn decodeVort(allocator: std.mem.Allocator, encoded: Encoded) !void {
    var metadata: MetadataObserver = .{};
    var decoder = Decoder.initWithOptions(allocator, .{
        .expected_output_len = plaintext.len,
        .metadata_observer = .{ .context = &metadata, .on_event = MetadataObserver.onVortEvent },
    });
    defer decoder.deinit();

    var decoded: [plaintext.len + 1]u8 = undefined;
    var output_offset: usize = 0;
    var wire_offset: usize = 0;
    for (operations, encoded.ends) |operation, end| {
        const checkpoint = operation.checkpoint orelse continue;
        const input = encoded.wire.items[wire_offset..end];
        const result = try decoder.step(input, decoded[output_offset..]);
        output_offset += result.progress.output_written;
        const expected: @TypeOf(result.status) = if (operation.code == .finish) .done else .need_input;
        if (result.status != expected or result.progress.input_read != input.len or output_offset != checkpoint.plaintext_len or
            !std.mem.eql(u8, decoded[0..output_offset], plaintext[0..checkpoint.plaintext_len]))
            return error.VortPlaintextMismatch;
        if (!metadata.complete(checkpoint.metadata_count)) return error.VortMetadataMismatch;
        wire_offset = end;
    }
}
