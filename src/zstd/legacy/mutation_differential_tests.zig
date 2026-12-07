//! Mutation differential for the legacy frame paths that do not decode from
//! one contiguous output buffer.
//!
//! The one-shot legacy decoder is the oracle: it decodes one frame and
//! reports how many wire bytes it consumed. For sampled single-byte and
//! two-byte flips and for truncations, a frame that the oracle accepts and
//! consumes completely must decode to the same bytes through the
//! source-backed stream decoder, the chunk facades and the incremental
//! decoder in its direct-history, caller-history-workspace and stable-output
//! modes. A frame the oracle rejects must not be accepted as a complete
//! frame by any of those paths. Frames compressed with a legacy dictionary
//! run the same comparison with that dictionary attached.

const std = @import("std");
const byte_source = @import("../../io/source.zig");
const history_workspace = @import("../decode/history_workspace.zig");
const legacy_frames = @import("legacy.zig");
const support = @import("test_support.zig");
const v01_v03_tests = @import("v01_v03_tests.zig");
const v04_tests = @import("v04_tests.zig");
const v05_tests = @import("v05_tests.zig");
const v06_tests = @import("v06_tests.zig");
const v07_tests = @import("v07_tests.zig");

const allocator = support.allocator;
const output_len = 200_000;
const stable_len = 400_000;
const history_capacity: u64 = 1 << 20;
const history_len = (1 << 20) + 4096;
const wire_max = 4096;
const max_steps = 100_000;

const fixtures = v01_v03_tests.fixtures_v01 ++ v01_v03_tests.fixtures_v02 ++ v01_v03_tests.fixtures_v03 ++
    v04_tests.fixtures ++ v05_tests.fixtures ++ v06_tests.fixtures ++ v07_tests.fixtures;

const DictionaryCase = struct {
    frame: []const u8,
    dictionary: []const u8,
};

const dictionary_cases = [_]DictionaryCase{
    .{ .frame = "legacy-v05-dictionary-frame.frame.hex", .dictionary = "legacy-v05-dictionary.zdict.hex" },
    .{ .frame = "legacy-v06-dictionary-frame.frame.hex", .dictionary = "legacy-v06-dictionary.zdict.hex" },
    .{ .frame = "legacy-v07-dictionary-frame.frame.hex", .dictionary = "legacy-v07-dictionary.zdict.hex" },
};

/// Output storage for the oracle and the four decoder paths. The stable
/// output owns its history, so it gets a larger buffer; the caller history
/// workspace gets one window-sized buffer shared by every case.
const Buffers = struct {
    oracle: []u8,
    source: []u8,
    chunk: []u8,
    incremental: []u8,
    stable_storage: []u8,
    history_output: []u8,
    history_storage: []u8,
};

/// The source decoder needs caller history, block staging and a legacy
/// workspace. One owner serves every case of a fixture; each stream decode
/// resets the frame-local state.
fn OwnerOf(comptime Z: type) type {
    return struct {
        history: []u8,
        staging: []u8,
        pages: [2][16]u8 = undefined,
        legacy: []u8,

        const Self = @This();

        fn init() !Self {
            const history = try allocator.alloc(u8, try history_workspace.requiredLen(1 << 20, 0));
            errdefer allocator.free(history);
            const staging = try allocator.alloc(u8, 128 * 1024 + 3);
            errdefer allocator.free(staging);
            const legacy = try allocator.alignedAlloc(u8, Z.SourceFrameLegacyWorkspaceAlignment, Z.SourceFrameLegacyWorkspaceLen());
            return .{ .history = history, .staging = staging, .legacy = legacy };
        }

        fn deinit(self: *Self) void {
            allocator.free(self.history);
            allocator.free(self.staging);
            allocator.free(self.legacy);
        }

        fn view(self: *Self) Z.SourceFrameWorkspace {
            return .{
                .history = self.history,
                .staging = self.staging,
                .literal_page = &self.pages[0],
                .sequence_page = &self.pages[1],
                .legacy = self.legacy,
            };
        }
    };
}

const Oracle = struct {
    /// Null when the frame is rejected. A non-null result is only reported
    /// when the frame consumed the complete wire; trailing bytes are skipped
    /// because the one-shot oracle decodes exactly one frame.
    written: ?usize,
};

fn oracle(wire: []const u8, output: []u8, dictionary: []const u8) Oracle {
    const result = legacy_frames.decode(wire, output, dictionary, false) catch return .{ .written = null };
    if (result.input_read != wire.len) return .{ .written = null };
    return .{ .written = result.output_written };
}

fn decodeSource(
    comptime Z: type,
    wire: []const u8,
    output: []u8,
    owner: *OwnerOf(Z),
    dictionary: ?Z.NativeDictionary,
    source_error: *?anyerror,
) ?usize {
    var source = byte_source.SliceSource{ .bytes = wire };
    const result = Z.decodeSourceStreamInto(source.source(), output, owner.view(), .{ .dictionary = dictionary }) catch |err| {
        source_error.* = err;
        return null;
    };
    if (result.stream_end_offset != @as(u64, wire.len)) return null;
    return @intCast(result.decoded_len);
}

fn decodeChunks(
    comptime Z: type,
    wire: []const u8,
    output: []u8,
    scratch: []u8,
    chunks: [][]const u8,
    dictionary: ?Z.NativeDictionary,
) ?usize {
    for (chunks[0..wire.len], 0..) |*chunk, index| chunk.* = wire[index..][0..1];
    return Z.decodeFrameChunksIntoWithOptions(allocator, chunks[0..wire.len], scratch[0..wire.len], output, .{
        .max_frames = 1,
        .dictionary = dictionary,
    }) catch null;
}

fn decoderFor(comptime Z: type, dictionary: ?Z.NativeDictionary) Z.NativeIncrementalFrameDecoder {
    const Decoder = Z.NativeIncrementalFrameDecoder;
    return if (dictionary) |value|
        Decoder.initWithDictionary(allocator, value)
    else
        Decoder.init(allocator);
}

fn decoderForHistory(comptime Z: type, dictionary: ?Z.NativeDictionary) Z.NativeIncrementalFrameDecoder {
    const Decoder = Z.NativeIncrementalFrameDecoder;
    const options: Decoder.Options = .{ .max_window_size = history_capacity };
    return if (dictionary) |value|
        Decoder.initWithDictionaryAndOptions(allocator, value, options)
    else
        Decoder.initWithOptions(allocator, options);
}

/// A caller history workspace is bound with a finite 1 MiB window cap, so a
/// mutation that declares a larger window is outside this path's scope.
fn historyApplicable(wire: []const u8) bool {
    const info = (legacy_frames.framePrefixInfo(wire) catch return false) orelse return false;
    if (info.header.window_size) |window| return window <= history_capacity;
    return true;
}

fn decodeIncrementalDirect(
    comptime Z: type,
    wire: []const u8,
    output: []u8,
    dictionary: ?Z.NativeDictionary,
    seed: u64,
) ?usize {
    var decoder = decoderFor(Z, dictionary);
    defer decoder.deinit();
    var prng = std.Random.DefaultPrng.init(seed);
    const random = prng.random();
    var input: usize = 0;
    var written: usize = 0;
    var calls: usize = 0;
    while (true) {
        calls += 1;
        if (calls > max_steps) return null;
        if (input == wire.len and written == output.len) return null;
        const in_len = @min(random.intRangeAtMost(usize, 1, 7), wire.len - input);
        const out_len = @min(random.intRangeAtMost(usize, 1, 33), output.len - written);
        const result = decoder.step(wire[input..][0..in_len], output[written..][0..out_len]) catch return null;
        input += result.progress.input_read;
        written += result.progress.output_written;
        if (result.status == .done) break;
        if (input == wire.len and result.status == .need_input) return null;
    }
    decoder.finish() catch return null;
    if (input != wire.len) return null;
    return written;
}

fn decodeIncrementalHistory(
    comptime Z: type,
    wire: []const u8,
    output: []u8,
    dictionary: ?Z.NativeDictionary,
    seed: u64,
    storage: []u8,
    history_error: *?anyerror,
) ?usize {
    var decoder = decoderForHistory(Z, dictionary);
    defer decoder.deinit();
    decoder.bindHistoryWorkspace(storage) catch |err| {
        history_error.* = err;
        return null;
    };
    var prng = std.Random.DefaultPrng.init(seed);
    const random = prng.random();
    var input: usize = 0;
    var written: usize = 0;
    var calls: usize = 0;
    while (true) {
        calls += 1;
        if (calls > max_steps) return null;
        if (input == wire.len and written == output.len) return null;
        const in_len = @min(random.intRangeAtMost(usize, 1, 7), wire.len - input);
        const out_len = @min(random.intRangeAtMost(usize, 1, 33), output.len - written);
        const result = decoder.step(wire[input..][0..in_len], output[written..][0..out_len]) catch |err| {
            history_error.* = err;
            return null;
        };
        input += result.progress.input_read;
        written += result.progress.output_written;
        if (result.status == .done) break;
        if (input == wire.len and result.status == .need_input) return null;
    }
    decoder.finish() catch |err| {
        history_error.* = err;
        return null;
    };
    if (input != wire.len) return null;
    return written;
}

fn decodeIncrementalStable(
    comptime Z: type,
    wire: []const u8,
    dictionary: ?Z.NativeDictionary,
    seed: u64,
    storage: []u8,
) ?usize {
    var decoder = decoderFor(Z, dictionary);
    defer decoder.deinit();
    decoder.bindStableOutput(storage) catch return null;
    var prng = std.Random.DefaultPrng.init(seed);
    const random = prng.random();
    var input: usize = 0;
    var calls: usize = 0;
    while (true) {
        calls += 1;
        if (calls > max_steps) return null;
        const in_len = @min(random.intRangeAtMost(usize, 1, 7), wire.len - input);
        const result = decoder.stepStable(wire[input..][0..in_len]) catch return null;
        input += result.progress.input_read;
        if (result.status == .done) break;
        if (input == wire.len and result.status == .need_input) return null;
    }
    decoder.finish() catch return null;
    if (input != wire.len) return null;
    return @intCast(decoder.snapshot().output_written);
}

fn expectPath(
    name: []const u8,
    expected_len: usize,
    actual: ?usize,
    oracle_bytes: []const u8,
    actual_bytes: []const u8,
) !void {
    const written = actual orelse {
        std.debug.print("{s} rejected accepted mutation\n", .{name});
        return error.PathRejectedAcceptedFrame;
    };
    if (written != expected_len) {
        std.debug.print("{s} length {d} != oracle {d}\n", .{ name, written, expected_len });
        return error.PathLengthMismatch;
    }
    if (!std.mem.eql(u8, oracle_bytes[0..expected_len], actual_bytes[0..written])) {
        std.debug.print("{s} output differs from oracle\n", .{name});
        return error.PathOutputMismatch;
    }
}

fn checkCase(
    comptime Z: type,
    name: []const u8,
    wire: []const u8,
    dictionary: ?Z.NativeDictionary,
    dictionary_bytes: []const u8,
    buffers: *Buffers,
    scratch: []u8,
    chunks: [][]const u8,
    owner: *OwnerOf(Z),
    seed: u64,
) !void {
    @memset(buffers.oracle, 0xa5);
    const expected = oracle(wire, buffers.oracle, dictionary_bytes);
    var source_error: ?anyerror = null;
    const source_written = decodeSource(Z, wire, buffers.source, owner, dictionary, &source_error);
    const chunk_written = decodeChunks(Z, wire, buffers.chunk, scratch, chunks, dictionary);
    const incremental_written = decodeIncrementalDirect(Z, wire, buffers.incremental, dictionary, seed);
    const stable_written = decodeIncrementalStable(Z, wire, dictionary, seed, buffers.stable_storage);
    const history_applicable = historyApplicable(wire);
    var history_error: ?anyerror = null;
    const history_written = if (history_applicable)
        decodeIncrementalHistory(Z, wire, buffers.history_output, dictionary, seed, buffers.history_storage, &history_error)
    else
        null;

    if (expected.written) |written| {
        if (source_written == null) {
            std.debug.print("source rejected accepted mutation: {s} wire_len={d} expected={d} error={?}\n", .{ name, wire.len, written, source_error });
            return error.SourceRejectedAcceptedFrame;
        }
        try expectPath("source", written, source_written, buffers.oracle, buffers.source);
        try expectPath("chunk", written, chunk_written, buffers.oracle, buffers.chunk);
        try expectPath("incremental", written, incremental_written, buffers.oracle, buffers.incremental);
        try expectPath("stable", written, stable_written, buffers.oracle, buffers.stable_storage);
        if (history_applicable) {
            if (history_written == null) {
                std.debug.print("history rejected accepted mutation: {s} wire_len={d} expected={d} error={?}\n", .{ name, wire.len, written, history_error });
                return error.HistoryRejectedAcceptedFrame;
            }
            try expectPath("history", written, history_written, buffers.oracle, buffers.history_output);
        }
    } else {
        if (source_written != null) return error.SourceAcceptedRejectedFrame;
        if (chunk_written != null) return error.ChunkAcceptedRejectedFrame;
        if (incremental_written != null) return error.IncrementalAcceptedRejectedFrame;
        if (stable_written) |written| {
            std.debug.print("stable accepted rejected mutation: {s} wire_len={d} written={d} head={x}\n", .{ name, wire.len, written, wire[0..@min(16, wire.len)] });
            return error.StableAcceptedRejectedFrame;
        }
        if (history_written != null) return error.HistoryAcceptedRejectedFrame;
    }
}

fn mutateAndCheck(
    comptime Z: type,
    name: []const u8,
    wire: []const u8,
    dictionary: ?Z.NativeDictionary,
    dictionary_bytes: []const u8,
    buffers: *Buffers,
    mutated: []u8,
    scratch: []u8,
    chunks: [][]const u8,
    owner: *OwnerOf(Z),
) !void {
    const step = @max(1, wire.len / 6);
    var index: usize = 4;
    var round: u64 = 0;
    while (index < wire.len) {
        const seed = 0x9e3779b97f4a7c15 ^ round ^ @as(u64, wire.len);
        try checkCase(Z, name, wire[0..index], dictionary, dictionary_bytes, buffers, scratch, chunks, owner, seed);

        @memcpy(mutated, wire);
        mutated[index] ^= 0x01;
        try checkCase(Z, name, mutated, dictionary, dictionary_bytes, buffers, scratch, chunks, owner, seed +% 1);

        mutated[index] ^= 0x81;
        try checkCase(Z, name, mutated, dictionary, dictionary_bytes, buffers, scratch, chunks, owner, seed +% 2);

        @memcpy(mutated, wire);
        mutated[index] ^= 0x01;
        const second = if (index + 1 < wire.len) index + 1 else index - 1;
        mutated[second] ^= 0x80;
        try checkCase(Z, name, mutated, dictionary, dictionary_bytes, buffers, scratch, chunks, owner, seed +% 3);

        index += step;
        round += 1;
    }
    if (wire.len > 4) {
        try checkCase(Z, name, wire[0 .. wire.len - 1], dictionary, dictionary_bytes, buffers, scratch, chunks, owner, 0x517cc1b727220a95);
    }
}

fn decodeIncrementalSet(
    comptime Z: type,
    wire: []const u8,
    output: []u8,
    set: Z.NativeDictionarySet,
    seed: u64,
) ?usize {
    var decoder = Z.NativeIncrementalFrameDecoder.initWithDictionarySet(allocator, set);
    defer decoder.deinit();
    var prng = std.Random.DefaultPrng.init(seed);
    const random = prng.random();
    var input: usize = 0;
    var written: usize = 0;
    var calls: usize = 0;
    while (true) {
        calls += 1;
        if (calls > max_steps) return null;
        if (input == wire.len and written == output.len) return null;
        const in_len = @min(random.intRangeAtMost(usize, 1, 7), wire.len - input);
        const out_len = @min(random.intRangeAtMost(usize, 1, 33), output.len - written);
        const result = decoder.step(wire[input..][0..in_len], output[written..][0..out_len]) catch return null;
        input += result.progress.input_read;
        written += result.progress.output_written;
        if (result.status == .done) break;
        if (input == wire.len and result.status == .need_input) return null;
    }
    decoder.finish() catch return null;
    if (input != wire.len) return null;
    return written;
}

fn checkSetCase(
    comptime Z: type,
    wire: []const u8,
    set: Z.NativeDictionarySet,
    dictionary_bytes: []const u8,
    buffers: *Buffers,
    scratch: []u8,
    chunks: [][]const u8,
    owner: *OwnerOf(Z),
    seed: u64,
) !void {
    @memset(buffers.oracle, 0xa5);
    const expected = oracle(wire, buffers.oracle, dictionary_bytes);
    const one_shot = Z.decodeFrameIntoWithOptions(allocator, wire, buffers.source, .{
        .dictionary_set = set,
        .max_frames = 1,
    }) catch null;
    var source = byte_source.SliceSource{ .bytes = wire };
    const source_result = Z.decodeSourceStreamInto(source.source(), buffers.chunk, owner.view(), .{ .dictionary_set = set }) catch null;
    const source_written: ?usize = if (source_result) |result|
        (if (result.stream_end_offset == @as(u64, wire.len)) @intCast(result.decoded_len) else null)
    else
        null;
    for (chunks[0..wire.len], 0..) |*chunk, index| chunk.* = wire[index..][0..1];
    const chunk_written = Z.decodeFrameChunksIntoWithOptions(allocator, chunks[0..wire.len], scratch[0..wire.len], buffers.incremental, .{
        .max_frames = 1,
        .dictionary_set = set,
    }) catch null;
    const incremental_written = decodeIncrementalSet(Z, wire, buffers.history_output, set, seed);

    if (expected.written) |written| {
        try expectPath("set one-shot", written, one_shot, buffers.oracle, buffers.source);
        try expectPath("set source", written, source_written, buffers.oracle, buffers.chunk);
        try expectPath("set chunk", written, chunk_written, buffers.oracle, buffers.incremental);
        try expectPath("set incremental", written, incremental_written, buffers.oracle, buffers.history_output);
    } else {
        if (one_shot != null) return error.SetOneShotAcceptedRejectedFrame;
        if (source_written != null) return error.SetSourceAcceptedRejectedFrame;
        if (chunk_written != null) return error.SetChunkAcceptedRejectedFrame;
        if (incremental_written != null) return error.SetIncrementalAcceptedRejectedFrame;
    }
}

fn mutateBodyWithSetAndCheck(
    comptime Z: type,
    wire: []const u8,
    set: Z.NativeDictionarySet,
    dictionary_bytes: []const u8,
    buffers: *Buffers,
    mutated: []u8,
    scratch: []u8,
    chunks: [][]const u8,
    owner: *OwnerOf(Z),
) !void {
    const info = (legacy_frames.framePrefixInfo(wire) orelse return).?;
    const start = info.header.size;
    if (start >= wire.len) return;
    const step = @max(1, (wire.len - start) / 6);
    var index: usize = start;
    var round: u64 = 0;
    while (index < wire.len) {
        const seed = 0x2545f4914f6cdd1d ^ round ^ @as(u64, wire.len);
        try checkSetCase(Z, wire[0..index], set, dictionary_bytes, buffers, scratch, chunks, owner, seed);
        @memcpy(mutated, wire);
        mutated[index] ^= 0x01;
        try checkSetCase(Z, mutated, set, dictionary_bytes, buffers, scratch, chunks, owner, seed +% 1);
        mutated[index] ^= 0x81;
        try checkSetCase(Z, mutated, set, dictionary_bytes, buffers, scratch, chunks, owner, seed +% 2);
        @memcpy(mutated, wire);
        mutated[index] ^= 0x01;
        const second = if (index + 1 < wire.len) index + 1 else index - 1;
        mutated[second] ^= 0x80;
        try checkSetCase(Z, mutated, set, dictionary_bytes, buffers, scratch, chunks, owner, seed +% 3);
        index += step;
        round += 1;
    }
    if (wire.len > start) {
        try checkSetCase(Z, wire[0 .. wire.len - 1], set, dictionary_bytes, buffers, scratch, chunks, owner, 0x6a09e667f3bcc909);
    }
}

pub fn contracts(comptime Z: type) !void {
    const Owner = OwnerOf(Z);
    const oracle_output = try allocator.alloc(u8, output_len);
    defer allocator.free(oracle_output);
    const source_output = try allocator.alloc(u8, output_len);
    defer allocator.free(source_output);
    const chunk_output = try allocator.alloc(u8, output_len);
    defer allocator.free(chunk_output);
    const incremental_output = try allocator.alloc(u8, output_len);
    defer allocator.free(incremental_output);
    const stable_storage = try allocator.alloc(u8, stable_len);
    defer allocator.free(stable_storage);
    const history_output = try allocator.alloc(u8, output_len);
    defer allocator.free(history_output);
    const history_storage = try allocator.alloc(u8, history_len);
    defer allocator.free(history_storage);
    var buffers = Buffers{
        .oracle = oracle_output,
        .source = source_output,
        .chunk = chunk_output,
        .incremental = incremental_output,
        .stable_storage = stable_storage,
        .history_output = history_output,
        .history_storage = history_storage,
    };
    var scratch: [wire_max]u8 = undefined;
    var chunk_storage: [wire_max][]const u8 = undefined;

    inline for (fixtures) |fixture| {
        const wire = try support.decodeHex(fixture.name ++ ".frame.hex");
        defer allocator.free(wire);
        try std.testing.expect(wire.len <= wire_max);
        const mutated = try allocator.dupe(u8, wire);
        defer allocator.free(mutated);
        var owner = try Owner.init();
        defer owner.deinit();
        try mutateAndCheck(Z, fixture.name, wire, null, "", &buffers, mutated, &scratch, &chunk_storage, &owner);
    }

    inline for (dictionary_cases) |case| {
        const wire = try support.decodeHex(case.frame);
        defer allocator.free(wire);
        const dictionary_bytes = try support.decodeHex(case.dictionary);
        defer allocator.free(dictionary_bytes);
        const dictionary = try Z.NativeDictionary.initFromLegacyDictionary(dictionary_bytes);
        const oracle_dictionary = dictionary.legacy_bytes orelse dictionary.content;
        try std.testing.expect(wire.len <= wire_max);
        const mutated = try allocator.dupe(u8, wire);
        defer allocator.free(mutated);
        var owner = try Owner.init();
        defer owner.deinit();
        try mutateAndCheck(Z, case.frame, wire, dictionary, oracle_dictionary, &buffers, mutated, &scratch, &chunk_storage, &owner);
        if (case.frame[8] == '7') {
            const set = Z.NativeDictionarySet.init(&.{dictionary});
            try mutateBodyWithSetAndCheck(Z, wire, set, oracle_dictionary, &buffers, mutated, &scratch, &chunk_storage, &owner);
        }
    }
}
