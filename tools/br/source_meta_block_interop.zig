//! Check source meta-block progress against libbrotli's streamed plaintext and metadata.
const std = @import("std");
const vort = @import("vort");
const br = vort.br;
const libbrotli = @import("libbrotli_runtime.zig");

const MetadataStart = *const fn (*anyopaque, usize) callconv(.c) void;
const MetadataChunk = *const fn (*anyopaque, [*]const u8, usize) callconv(.c) void;
const SetMetadata = *const fn (*anyopaque, MetadataStart, MetadataChunk, *anyopaque) callconv(.c) void;
const Operation = enum(c_int) { flush = 1, finish = 2, metadata = 3 };
const DecodeStatus = enum(c_int) { success = 1, needs_input = 2 };

const window_bits = 16;
const metadata = "\x00Brotli source meta-block metadata\xff";
const random_len = 521;
const middle = "Brotli plaintext at a second FLUSH boundary. " ** 11;
const tail = "Final compressed Brotli plaintext. " ** 17;
const plaintext_len = random_len + middle.len + tail.len;
const input_prefix = "\xffignored source bytes\x00";
const output_base = 13;

const Checkpoint = struct {
    wire_end: usize,
    decoded_end: usize,
    metadata_complete: bool = false,
};

const ExpectedBlock = struct {
    bit_end: u64,
    decoded_end: u64,
    kind: enum { compressed, uncompressed, metadata },
    final: bool = false,
};

const Fixture = struct {
    wire: []const u8,
    plaintext: []const u8,
    checkpoints: []const Checkpoint,
    expected_metadata: []const u8 = "",
    blocks: ?[]const ExpectedBlock = null,
};

const Coverage = struct { events: usize, output_retries: usize };

pub fn verify(allocator: std.mem.Allocator, out: *std.Io.Writer, reference: *const libbrotli.Runtime) !void {
    var decoder_library = reference.decoder;
    const set_metadata = decoder_library.lookup(SetMetadata, "BrotliDecoderSetMetadataCallbacks");
    const history = try allocator.alloc(u8, 1 << window_bits);
    defer allocator.free(history);

    var plaintext: [plaintext_len]u8 = undefined;
    var prng: std.Random.DefaultPrng = .init(0x4c68f536fa1db315);
    prng.random().bytes(plaintext[0..random_len]);
    @memcpy(plaintext[random_len..][0..middle.len], middle);
    @memcpy(plaintext[random_len + middle.len ..], tail);
    var checkpoints: [4]Checkpoint = undefined;
    var wire_buffer: [plaintext_len * 2]u8 = undefined;
    const reference_wire = try encodeReference(reference, &plaintext, &wire_buffer, &checkpoints);
    const staged_events = try checkFixture(allocator, history, reference, set_metadata, .{
        .wire = reference_wire,
        .plaintext = &plaintext,
        .checkpoints = &checkpoints,
        .expected_metadata = metadata,
    });

    const mixed_wire = try br.IncrementalTestSupport.encodeCompressedHelloThenMetadataAndStoredBlocks(allocator, metadata, &.{ "ABC", "def" });
    defer allocator.free(mixed_wire);
    // The hello fixture uses 1 window bit, 20 meta-block bits, 74 entropy
    // header bits and 10 literal bits. A 14-bit metadata header aligns at
    // byte 15. Each subsequent stored header uses three bytes with alignment.
    const hello_end = 105;
    const metadata_end = (15 + metadata.len) * 8;
    const mixed_events = try checkFixture(allocator, history, reference, set_metadata, .{
        .wire = mixed_wire,
        .plaintext = "helloABCdef",
        .checkpoints = &.{.{ .wire_end = mixed_wire.len, .decoded_end = 11, .metadata_complete = true }},
        .expected_metadata = metadata,
        .blocks = &.{
            .{ .bit_end = hello_end, .decoded_end = 5, .kind = .compressed },
            .{ .bit_end = metadata_end, .decoded_end = 5, .kind = .metadata },
            .{ .bit_end = metadata_end + 6 * 8, .decoded_end = 8, .kind = .uncompressed },
            .{ .bit_end = metadata_end + 12 * 8, .decoded_end = 11, .kind = .uncompressed },
        },
    });

    const final_wire = try br.IncrementalTestSupport.encodeCompressedHello(allocator);
    defer allocator.free(final_wire);
    const final_events = try checkFixture(allocator, history, reference, set_metadata, .{
        .wire = final_wire,
        .plaintext = "hello",
        .checkpoints = &.{.{ .wire_end = final_wire.len, .decoded_end = 5 }},
        .blocks = &.{.{ .bit_end = hello_end, .decoded_end = 5, .kind = .compressed, .final = true }},
    });

    try out.print("br_source_meta_block_interop=ok staged_events={d} mixed_events={d} final_events={d} output_limit_retries={d} libbrotli_metadata_callbacks={}\n", .{
        staged_events.events,                                                                           mixed_events.events,  final_events.events,
        2 * (staged_events.output_retries + mixed_events.output_retries + final_events.output_retries), set_metadata != null,
    });
}

fn encodeReference(reference: *const libbrotli.Runtime, plaintext: *const [plaintext_len]u8, wire: []u8, checkpoints: *[4]Checkpoint) ![]const u8 {
    const state = reference.create_encoder(null, null, null) orelse return error.ReferenceEncodeFailed;
    defer reference.destroy_encoder(state);
    if (reference.set_encoder_parameter(state, 1, 4) == 0 or // quality
        reference.set_encoder_parameter(state, 2, window_bits) == 0) return error.ReferenceEncodeFailed;

    const operations = [_]struct { Operation, []const u8, usize, bool }{
        .{ .flush, plaintext[0..random_len], random_len, false },
        .{ .flush, plaintext[random_len..][0..middle.len], random_len + middle.len, false },
        .{ .metadata, metadata, random_len + middle.len, true },
        .{ .finish, plaintext[random_len + middle.len ..], plaintext.len, true },
    };
    var available_out = wire.len;
    var next_out = wire.ptr;
    for (operations, checkpoints) |operation, *checkpoint| {
        const code, const input, const decoded_end, const metadata_complete = operation;
        var available_in = input.len;
        var next_in = input.ptr;
        if (reference.compress_stream(state, @intFromEnum(code), &available_in, &next_in, &available_out, &next_out, null) == 0 or
            available_in != 0 or available_out == 0 or reference.encoder_has_more_output(state) != 0)
            return error.ReferenceEncodeFailed;
        checkpoint.* = .{ .wire_end = wire.len - available_out, .decoded_end = decoded_end, .metadata_complete = metadata_complete };
    }
    if (reference.encoder_is_finished(state) == 0) return error.ReferenceEncodeFailed;
    return wire[0 .. wire.len - available_out];
}

const MetadataObserver = struct {
    expected: []const u8,
    remaining: []const u8 = "",
    blocks: usize = 0,
    seen: bool = false,
    valid: bool = true,

    fn start(context: *anyopaque, len: usize) callconv(.c) void {
        const self: *MetadataObserver = @ptrCast(@alignCast(context));
        self.blocks += 1;
        if (self.remaining.len != 0) self.valid = false;
        // An upstream FLUSH may insert empty metadata for byte alignment.
        if (len == 0) return;
        if (self.seen or self.expected.len != len) self.valid = false;
        self.seen = true;
        self.remaining = self.expected;
    }

    fn chunk(context: *anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void {
        const self: *MetadataObserver = @ptrCast(@alignCast(context));
        if (len == 0 or !std.mem.startsWith(u8, self.remaining, bytes[0..len])) {
            self.valid = false;
            return;
        }
        self.remaining = self.remaining[len..];
    }

    fn onVortEvent(context: ?*anyopaque, event: br.IncrementalStreamDecoder.MetadataEvent) void {
        switch (event) {
            .start => |block| start(context.?, block.len),
            .chunk => |body| chunk(context.?, body.bytes.ptr, body.bytes.len),
        }
    }

    fn complete(self: MetadataObserver) bool {
        return self.seen and self.remaining.len == 0;
    }
};

fn checkReference(reference: *const libbrotli.Runtime, set_metadata: ?SetMetadata, fixture: Fixture) !?usize {
    const state = reference.create_decoder(null, null, null) orelse return error.ReferenceDecodeFailed;
    defer reference.destroy_decoder(state);
    var observer: MetadataObserver = .{ .expected = fixture.expected_metadata };
    if (set_metadata) |set| set(@ptrCast(state), MetadataObserver.start, MetadataObserver.chunk, &observer);

    var output: [plaintext_len + 1]u8 = undefined;
    var available_out = output.len;
    var next_out: [*]u8 = &output;
    var wire_start: usize = 0;
    for (fixture.checkpoints, 0..) |checkpoint, index| {
        const input = fixture.wire[wire_start..checkpoint.wire_end];
        var available_in = input.len;
        var next_in = input.ptr;
        const status: DecodeStatus = if (index + 1 == fixture.checkpoints.len) .success else .needs_input;
        if (reference.decompress_stream(state, &available_in, &next_in, &available_out, &next_out, null) != @intFromEnum(status) or
            available_in != 0 or output.len - available_out != checkpoint.decoded_end or
            !std.mem.eql(u8, output[0..checkpoint.decoded_end], fixture.plaintext[0..checkpoint.decoded_end]))
            return error.ReferenceMetaBlockPlaintext;
        if (set_metadata != null and (!observer.valid or observer.remaining.len != 0 or
            observer.complete() != checkpoint.metadata_complete))
            return error.ReferenceMetaBlockMetadata;
        wire_start = checkpoint.wire_end;
    }
    return if (set_metadata != null) observer.blocks else null;
}

fn checkFixture(allocator: std.mem.Allocator, history: []u8, reference: *const libbrotli.Runtime, set_metadata: ?SetMetadata, fixture: Fixture) !Coverage {
    errdefer std.log.err("Brotli meta-block fixture wire={d} plaintext={d}", .{ fixture.wire.len, fixture.plaintext.len });
    const reference_metadata_count = try checkReference(reference, set_metadata, fixture);
    const input = try std.mem.concat(allocator, u8, &.{ input_prefix, fixture.wire });
    defer allocator.free(input);
    const owned_events = try checkSource(vort.BrotliSourceDecoder, allocator, history, input, fixture, reference_metadata_count);
    const copy_events = try checkSource(vort.BrotliCopySourceDecoder, allocator, history, input, fixture, reference_metadata_count);
    if (owned_events.events != copy_events.events or owned_events.output_retries != copy_events.output_retries)
        return error.SourceMetaBlockDecoderMismatch;
    return owned_events;
}

fn checkSource(comptime Decoder: type, allocator: std.mem.Allocator, history: []u8, bytes: []const u8, fixture: Fixture, reference_metadata_count: ?usize) !Coverage {
    const storage = if (Decoder == vort.BrotliSourceDecoder) allocator else history;
    var input: vort.SliceByteSource = .{ .bytes = bytes };
    var output = vort.BufferByteSink.init(allocator);
    defer output.deinit();
    var source = input.source();
    source.max_read_size = 29;
    var sink = output.sink();
    sink.max_write_size = 19;
    var scratch: [37]u8 = undefined;
    var observer: MetadataObserver = .{ .expected = fixture.expected_metadata };
    var decoder = try Decoder.init(.{
        .input_offset = input_prefix.len,
        .output_offset = output_base,
        .decode = .{
            .max_output_len = 0,
            .max_total_output_len = 0,
            .retry_output_limits = true,
            .metadata_observer = .{ .context = &observer, .on_event = MetadataObserver.onVortEvent },
        },
    }, storage, &scratch);
    defer decoder.deinit();

    var prior_bits: u64 = 0;
    var prior_decoded: u64 = 0;
    var prior_metadata_count: usize = 0;
    var prior_metadata_complete = false;
    var checkpoint_index: usize = 0;
    var saw_final = false;
    var retries: usize = 0;
    const wire_bits = fixture.wire.len * 8;
    for (0..wire_bits + 1) |block_index| {
        const event = decoder.pumpNextMetaBlock(source, sink) catch |err| retry: {
            if (err != error.OutputLimitExceeded) return err;
            const needed = decoder.outputLimitFailure() orelse return error.SourceMetaBlockMissingQuota;
            const paused = decoder.snapshot();
            if (paused.output_written != prior_decoded or paused.decoded_output != prior_decoded or paused.pending_output != 0 or
                needed.required_output_len <= prior_decoded or needed.required_output_len > fixture.plaintext.len or
                needed.required_output_len != needed.required_total_output_len) return error.SourceMetaBlockQuota;
            try decoder.retryOutputLimits(.{
                .max_output_len = needed.required_output_len,
                .max_total_output_len = needed.required_total_output_len,
            });
            const resumed = try decoder.pumpNextMetaBlock(source, sink);
            if (resumed != .meta_block or resumed.meta_block.decoded_offset != needed.required_output_len)
                return error.SourceMetaBlockQuota;
            retries += 1;
            break :retry resumed;
        };
        switch (event) {
            .meta_block => |block| {
                if (block.compressed_byte_offset > fixture.wire.len) return error.SourceMetaBlockBitOffset;
                const bits = block.compressed_byte_offset * 8 + block.compressed_bit_offset;
                if (bits <= prior_bits or bits > wire_bits or saw_final) return error.SourceMetaBlockBitOffset;
                if (block.decoded_offset < prior_decoded or block.decoded_offset > fixture.plaintext.len or
                    (block.kind == .metadata) != (block.decoded_offset == prior_decoded) or
                    output.bytes.items.len != if (block.decoded_offset == 0) 0 else output_base + block.decoded_offset)
                    return error.SourceMetaBlockOutputOffset;
                const decoded: usize = @intCast(block.decoded_offset);
                const prior: usize = @intCast(prior_decoded);
                if (decoded != prior and !std.mem.eql(u8, output.bytes.items[output_base + prior .. output_base + decoded], fixture.plaintext[prior..decoded]))
                    return error.SourceMetaBlockPlaintext;
                if (!observer.valid or observer.remaining.len != 0 or
                    observer.blocks != prior_metadata_count + @intFromBool(block.kind == .metadata))
                    return error.SourceMetaBlockMetadata;
                if (fixture.blocks) |expected| {
                    if (block_index >= expected.len) return error.SourceMetaBlockExtraEvent;
                    const want = expected[block_index];
                    if (bits != want.bit_end or block.decoded_offset != want.decoded_end or block.final != want.final or
                        !std.mem.eql(u8, @tagName(block.kind), @tagName(want.kind))) return error.SourceMetaBlockUnexpectedEvent;
                }

                // FLUSH guarantees the decoded prefix at its byte limit. Match
                // all completed events within that prefix, including empty
                // metadata blocks that may align the next stage.
                while (checkpoint_index < fixture.checkpoints.len and
                    bits > fixture.checkpoints[checkpoint_index].wire_end * 8) : (checkpoint_index += 1)
                {
                    try checkCheckpoint(fixture.checkpoints[checkpoint_index], prior_decoded, prior_metadata_complete);
                }
                prior_bits = bits;
                prior_decoded = block.decoded_offset;
                prior_metadata_count = observer.blocks;
                prior_metadata_complete = observer.complete();
                saw_final = block.final;
            },
            .done => |result| {
                if (result.input_read != fixture.wire.len or result.next_input_offset != input_prefix.len + fixture.wire.len or
                    result.output_written != fixture.plaintext.len or result.next_output_offset != output_base + fixture.plaintext.len or
                    prior_decoded != fixture.plaintext.len or output.bytes.items.len != output_base + fixture.plaintext.len or
                    !std.mem.eql(u8, output.bytes.items[output_base..], fixture.plaintext)) return error.SourceMetaBlockDone;
                if (fixture.blocks) |expected| if (block_index != expected.len) return error.SourceMetaBlockMissingEvent;
                if (!observer.valid or observer.blocks != prior_metadata_count or observer.complete() != prior_metadata_complete)
                    return error.SourceMetaBlockMetadata;
                if (reference_metadata_count) |count|
                    if (observer.blocks != count) return error.SourceMetaBlockMetadata;
                for (fixture.checkpoints[checkpoint_index..]) |checkpoint|
                    try checkCheckpoint(checkpoint, prior_decoded, prior_metadata_complete);
                if (retries != block_index - observer.blocks) return error.SourceMetaBlockMissingQuota;
                return .{ .events = block_index, .output_retries = retries };
            },
        }
    }
    return error.SourceMetaBlockMissingDone;
}

fn checkCheckpoint(checkpoint: Checkpoint, decoded: u64, metadata_complete: bool) !void {
    if (decoded != checkpoint.decoded_end or metadata_complete != checkpoint.metadata_complete)
        return error.SourceMetaBlockCheckpoint;
}
