const std = @import("std");
const codec = @import("codec");
const OwnedDecoder = codec.BrotliIncrementalStreamDecoder;
const CopyDecoder = codec.BrotliIncrementalCopyStreamDecoder;

pub fn main(init: std.process.Init) !void {
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);
    defer args.deinit();
    _ = args.next();
    const input_path = args.next() orelse return error.MissingInput;
    const plain_path = args.next() orelse return error.MissingPlain;
    const mode = args.next() orelse return error.MissingMode;
    if (args.next() != null) return error.UnexpectedArgument;
    const input = try std.Io.Dir.cwd().readFileAlloc(init.io, input_path, init.gpa, .limited(32 * 1024 * 1024));
    defer init.gpa.free(input);
    const plain = try std.Io.Dir.cwd().readFileAlloc(init.io, plain_path, init.gpa, .limited(32 * 1024 * 1024));
    defer init.gpa.free(plain);

    const output = try init.gpa.alloc(u8, plain.len + 7);
    defer init.gpa.free(output);
    @memset(output, 0xa5);
    const direct = try codec.brDecodeStreamPrefixInto(input, output);
    try require(direct.output_written == plain.len);
    try require(std.mem.eql(u8, output[0..plain.len], plain));
    try require(std.mem.allEqual(u8, output[plain.len..], 0xa5));
    try expectStrictTail(input, output);

    const size = try codec.brDecodedStreamPrefixSize(input);
    try require(size.input_read == direct.input_read and size.decoded_bytes == plain.len);
    const owned = try codec.brDecodeStreamPrefixAllocExactSize(init.gpa, input, plain.len);
    defer owned.deinit(init.gpa);
    try require(owned.input_read == direct.input_read and std.mem.eql(u8, owned.bytes, plain));
    var appended: std.ArrayList(u8) = .empty;
    defer appended.deinit(init.gpa);
    try appended.appendSlice(init.gpa, "saved:");
    const appended_result = try codec.brDecodeStreamPrefixAppend(init.gpa, &appended, input);
    try require(appended_result.input_read == direct.input_read);
    try require(std.mem.eql(u8, appended.items["saved:".len..], plain));

    var chunks: std.ArrayList([]const u8) = .empty;
    defer chunks.deinit(init.gpa);
    if (std.mem.eql(u8, mode, "byte")) try appendByteChunks(init.gpa, &chunks, input) else if (std.mem.eql(u8, mode, "patterned")) try appendPatternedChunks(init.gpa, &chunks, input) else return error.InvalidMode;
    const scratch = try init.gpa.alloc(u8, input.len);
    defer init.gpa.free(scratch);
    const chunked = try codec.brDecodeStreamPrefixChunksInto(chunks.items, scratch, output);
    try require(chunked.input_read == direct.input_read and chunked.output_written == direct.output_written);
    const exact = try boundedHandoff(OwnedDecoder, init.gpa, input, plain, direct.input_read, true);
    const limited = try boundedHandoff(OwnedDecoder, init.gpa, input, plain, direct.input_read, false);
    try require(std.meta.eql(exact, limited));

    // One history byte per plaintext byte covers every fixture match distance.
    const history = output[0..plain.len];
    for ([_]bool{ true, false }) |pledged| {
        @memset(history, 0xa5);
        const receipt = try boundedHandoff(CopyDecoder, history, input, plain, direct.input_read, pledged);
        try require(std.meta.eql(exact, receipt));
    }

    var stdout_buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &stdout_buffer);
    try std.json.Stringify.value(.{
        .schema = "vort.br.prefix-decode-probe.v1",
        .status = "ok",
        .mode = mode,
        .pointer_bits = @bitSizeOf(usize),
        .input_bytes = input.len,
        .input_read = direct.input_read,
        .output_written = direct.output_written,
        .chunk_count = chunks.items.len,
        .handoff_metadata = exact,
    }, .{}, &stdout.interface);
    try stdout.interface.writeByte('\n');
    try stdout.interface.flush();
}

const MetadataReceipt = struct { blocks: usize, bytes: usize, crc32: u32 };
const Observer = struct {
    blocks: usize = 0,
    bytes: usize = 0,
    crc: std.hash.Crc32 = .init(),

    fn observe(context: ?*anyopaque, event: OwnedDecoder.MetadataEvent) void {
        const self: *Observer = @ptrCast(@alignCast(context.?));
        switch (event) {
            .start => self.blocks += 1,
            .chunk => |chunk| {
                self.bytes += chunk.bytes.len;
                self.crc.update(chunk.bytes);
            },
        }
    }
};

fn boundedHandoff(comptime Decoder: type, storage: anytype, input: []const u8, plain: []const u8, frame_len: usize, pledged: bool) !MetadataReceipt {
    var observer: Observer = .{};
    const options: Decoder.Options = .{
        .allow_trailing_data = true,
        .expected_output_len = plain.len,
        .max_compressed_len = if (pledged) std.math.maxInt(codec.StreamCount) else frame_len,
        .metadata_observer = .{ .context = &observer, .on_event = Observer.observe },
    };
    var decoder = if (pledged)
        Decoder.initExactCompressedSize(storage, options, frame_len)
    else
        Decoder.initWithOptions(storage, options);
    defer if (Decoder == OwnedDecoder) decoder.deinit();
    var read: usize = 0;
    var written: usize = 0;
    while (true) {
        const piece = try decoder.stepBorrowed(input[read..], 127);
        try require(piece.progress.output_written == piece.output.len and piece.output.len <= plain.len - written);
        if (Decoder == CopyDecoder and piece.output.len != 0)
            try require(piece.output.ptr == storage[written..].ptr);
        try require(std.mem.eql(u8, piece.output, plain[written..][0..piece.output.len]));
        read += piece.progress.input_read;
        written += piece.output.len;
        try require(read <= frame_len);
        if (piece.status == .done) break;
        try require(piece.progress.input_read != 0 or piece.output.len != 0);
    }
    try decoder.finish();
    try require(read == frame_len and written == plain.len and decoder.trailingInput().len == 0);
    return .{ .blocks = observer.blocks, .bytes = observer.bytes, .crc32 = observer.crc.final() };
}

fn expectStrictTail(input: []const u8, output: []u8) !void {
    const result = codec.brDecodeStreamInto(input, output);
    if (result) |_| return error.ExpectedTrailingData else |err| try require(err == error.TrailingData);
}

fn appendByteChunks(allocator: std.mem.Allocator, chunks: *std.ArrayList([]const u8), input: []const u8) !void {
    for (input, 0..) |_, index| {
        try chunks.append(allocator, input[index .. index + 1]);
        try chunks.append(allocator, input[index + 1 .. index + 1]);
    }
}

fn appendPatternedChunks(allocator: std.mem.Allocator, chunks: *std.ArrayList([]const u8), input: []const u8) !void {
    const widths = [_]usize{ 1, 7, 2, 31, 5, 257, 4093 };
    var offset: usize = 0;
    var index: usize = 0;
    while (offset < input.len) : (index += 1) {
        const end = @min(input.len, offset + widths[index % widths.len]);
        try chunks.append(allocator, input[offset..end]);
        try chunks.append(allocator, input[end..end]);
        offset = end;
    }
}

fn require(ok: bool) !void {
    if (!ok) return error.BrotliPrefixProbeMismatch;
}
