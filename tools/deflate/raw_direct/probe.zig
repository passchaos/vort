//! Bounded correctness probe; "codec" is the public package root module.
const std = @import("std");
const Root = @import("codec");
const guard_len = 16;
const sentinel = 0xa5;
const max_bytes = 64 * 1024 * 1024;

pub fn main(init: std.process.Init) !void {
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);
    defer args.deinit();
    _ = args.next();
    const frame_path = args.next() orelse return error.MissingFrame;
    const plain_path = args.next() orelse return error.MissingPlain;
    const mode = args.next() orelse return error.MissingMode;
    const dictionary_path = args.next() orelse return error.MissingDictionary;
    const expected_read = try std.fmt.parseInt(usize, args.next() orelse return error.MissingConsumption, 10);
    const expected_error = args.next() orelse return error.MissingExpectedError;
    const capacity = try std.fmt.parseInt(usize, args.next() orelse return error.MissingCapacity, 10);
    if (args.next() != null) return error.UnexpectedArgument;
    if (capacity > max_bytes) return error.ProbeCapacityExceeded;

    const frame = try std.Io.Dir.cwd().readFileAlloc(init.io, frame_path, init.gpa, .limited(max_bytes));
    defer init.gpa.free(frame);
    const plain = try std.Io.Dir.cwd().readFileAlloc(init.io, plain_path, init.gpa, .limited(max_bytes));
    defer init.gpa.free(plain);
    const dictionary: ?[]const u8 = if (std.mem.eql(u8, dictionary_path, "-")) null else try std.Io.Dir.cwd().readFileAlloc(init.io, dictionary_path, init.gpa, .limited(64 * 1024));
    defer if (dictionary) |bytes| init.gpa.free(bytes);

    var chunks: std.ArrayList([]const u8) = .empty;
    defer chunks.deinit(init.gpa);
    if (std.mem.eql(u8, mode, "byte")) {
        if (frame.len > 4096) return error.ByteChunkProbeLimitExceeded;
        try appendByteChunks(init.gpa, &chunks, frame);
    } else if (std.mem.eql(u8, mode, "patterned")) {
        try appendPatternedChunks(init.gpa, &chunks, frame);
    } else if (std.mem.eql(u8, mode, "single")) {
        try chunks.appendSlice(init.gpa, &.{ frame[0..0], frame, frame[frame.len..] });
    } else return error.InvalidMode;

    const direct_storage = try init.gpa.alloc(u8, capacity + 2 * guard_len);
    defer init.gpa.free(direct_storage);
    const oracle_storage = try init.gpa.alloc(u8, direct_storage.len);
    defer init.gpa.free(oracle_storage);
    const join_storage = try init.gpa.alloc(u8, direct_storage.len);
    defer init.gpa.free(join_storage);
    const scratch = try init.gpa.alloc(u8, frame.len);
    defer init.gpa.free(scratch);
    @memset(direct_storage, sentinel);
    @memset(oracle_storage, sentinel);
    @memset(join_storage, sentinel);
    const direct_output = direct_storage[guard_len..][0..capacity];
    const oracle_output = oracle_storage[guard_len..][0..capacity];
    const join_output = join_storage[guard_len..][0..capacity];
    const reject = !std.mem.eql(u8, expected_error, "-");
    var observed: Root.DeflateDecodeResult = .{ .input_read = 0, .output_written = 0 };
    if (reject) {
        try requireFailure(Root.decodeRawDeflateWithDictionary(frame, dictionary orelse "", oracle_output), expected_error);
        try requireFailure(Root.decodeRawDeflateChunksWithDictionary(chunks.items, scratch, join_output, dictionary orelse ""), expected_error);
        for (0..2) |_| try requireFailure(decode(chunks.items, direct_output, dictionary), expected_error);
    } else {
        const oracle = try Root.decodeRawDeflateWithDictionary(frame, dictionary orelse "", oracle_output);
        const joined = try Root.decodeRawDeflateChunksWithDictionary(chunks.items, scratch, join_output, dictionary orelse "");
        try require(oracle.input_read == expected_read and oracle.output_written == plain.len);
        try equalResult(oracle, joined);
        try require(capacity >= plain.len and std.mem.eql(u8, oracle_output[0..plain.len], plain));
        try require(std.mem.eql(u8, join_output[0..plain.len], plain));
        for (0..2) |_| {
            observed = try decode(chunks.items, direct_output, dictionary);
            try equalResult(oracle, observed);
            try require(std.mem.eql(u8, direct_output[0..plain.len], plain));
            // With exact caller capacity every output byte is payload or guard.
            if (capacity == plain.len) try require(std.mem.eql(u8, oracle_storage, direct_storage));
            try guards(direct_storage, capacity);
        }
    }
    try guards(direct_storage, capacity);
    try guards(oracle_storage, capacity);
    try guards(join_storage, capacity);

    var stdout_buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &stdout_buffer);
    try std.json.Stringify.value(.{
        .schema = "vort.deflate.raw-direct-probe.v1",
        .status = "ok",
        .decode_status = if (reject) "rejected" else "decoded",
        .expected_error = if (reject) expected_error else "",
        .mode = mode,
        .pointer_bits = @bitSizeOf(usize),
        .frame_bytes = frame.len,
        .plain_bytes = plain.len,
        .dictionary_bytes = if (dictionary) |bytes| bytes.len else 0,
        .output_capacity = capacity,
        .chunk_count = chunks.items.len,
        .input_read = observed.input_read,
        .output_written = observed.output_written,
        .repeat_calls = 2,
    }, .{}, &stdout.interface);
    try stdout.interface.writeByte('\n');
    try stdout.interface.flush();
}

fn decode(chunks: []const []const u8, output: []u8, dictionary: ?[]const u8) Root.DeflateError!Root.DeflateDecodeResult {
    return if (dictionary) |bytes| Root.decodeRawDeflateChunksIntoWithDictionary(chunks, output, bytes) else Root.decodeRawDeflateChunksInto(chunks, output);
}

fn requireFailure(result: Root.DeflateError!Root.DeflateDecodeResult, expected: []const u8) !void {
    _ = result catch |err| {
        if (!std.mem.eql(u8, @errorName(err), expected)) std.debug.print("expected raw error {s}, observed {s}\n", .{ expected, @errorName(err) });
        try require(std.mem.eql(u8, @errorName(err), expected));
        return;
    };
    return error.ExpectedDecodeFailure;
}

fn equalResult(expected: Root.DeflateDecodeResult, actual: Root.DeflateDecodeResult) !void {
    try require(expected.input_read == actual.input_read and expected.output_written == actual.output_written);
}

fn guards(storage: []const u8, capacity: usize) !void {
    try require(std.mem.allEqual(u8, storage[0..guard_len], sentinel));
    try require(std.mem.allEqual(u8, storage[guard_len + capacity ..], sentinel));
}

fn appendByteChunks(allocator: std.mem.Allocator, chunks: *std.ArrayList([]const u8), frame: []const u8) !void {
    try chunks.append(allocator, frame[0..0]);
    for (frame, 0..) |_, index| {
        try chunks.append(allocator, frame[index .. index + 1]);
        try chunks.append(allocator, frame[index + 1 .. index + 1]);
    }
    try chunks.append(allocator, frame[frame.len..]);
}

fn appendPatternedChunks(allocator: std.mem.Allocator, chunks: *std.ArrayList([]const u8), frame: []const u8) !void {
    const widths = [_]usize{ 1, 2, 7, 31, 3, 257, 5, 4093 };
    var offset: usize = 0;
    var index: usize = 0;
    try chunks.append(allocator, frame[0..0]);
    while (offset < frame.len) : (index += 1) {
        const end = @min(frame.len, offset + widths[index % widths.len]);
        try chunks.append(allocator, frame[offset..end]);
        try chunks.append(allocator, frame[end..end]);
        offset = end;
    }
}

fn require(ok: bool) !void {
    if (!ok) return error.RawDirectProbeMismatch;
}
