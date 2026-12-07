//! Mutation differential for the legacy frame paths that do not decode from
//! one contiguous output buffer.
//!
//! The one-shot legacy decoder is the oracle: it decodes one frame and
//! reports how many wire bytes it consumed. For a sampled set of single-byte
//! flips and truncations, a frame that the oracle accepts and consumes
//! completely must decode to the same bytes through the source-backed stream
//! decoder and through the chunk facades. A frame the oracle rejects must not
//! be accepted as a complete frame by either path.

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
const output_len = 100_000;
const wire_max = 4096;

const fixtures = v01_v03_tests.fixtures_v01 ++ v01_v03_tests.fixtures_v02 ++ v01_v03_tests.fixtures_v03 ++
    v04_tests.fixtures ++ v05_tests.fixtures ++ v06_tests.fixtures ++ v07_tests.fixtures;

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

fn oracle(wire: []const u8, output: []u8) Oracle {
    const result = legacy_frames.decode(wire, output, "", false) catch return .{ .written = null };
    if (result.input_read != wire.len) return .{ .written = null };
    return .{ .written = result.output_written };
}

fn decodeSource(comptime Z: type, wire: []const u8, output: []u8, owner: *OwnerOf(Z), source_error: *?anyerror) ?usize {
    var source = byte_source.SliceSource{ .bytes = wire };
    const result = Z.decodeSourceStreamInto(source.source(), output, owner.view(), .{}) catch |err| {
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
) ?usize {
    for (chunks[0..wire.len], 0..) |*chunk, index| chunk.* = wire[index..][0..1];
    return Z.decodeFrameChunksIntoWithOptions(allocator, chunks[0..wire.len], scratch[0..wire.len], output, .{
        .max_frames = 1,
    }) catch null;
}

fn checkCase(
    comptime Z: type,
    name: []const u8,
    wire: []const u8,
    oracle_output: []u8,
    source_output: []u8,
    chunk_output: []u8,
    scratch: []u8,
    chunks: [][]const u8,
    owner: *OwnerOf(Z),
) !void {
    @memset(oracle_output, 0xa5);
    const expected = oracle(wire, oracle_output);
    @memset(source_output, 0xa5);
    var source_error: ?anyerror = null;
    const source_written = decodeSource(Z, wire, source_output, owner, &source_error);
    @memset(chunk_output, 0xa5);
    const chunk_written = decodeChunks(Z, wire, chunk_output, scratch, chunks);

    if (expected.written) |written| {
        const source = source_written orelse {
            std.debug.print("source rejected accepted mutation: {s} wire_len={d} expected={d} error={?}\n", .{ name, wire.len, written, source_error });
            return error.SourceRejectedAcceptedFrame;
        };
        try std.testing.expectEqual(written, source);
        try std.testing.expectEqualSlices(u8, oracle_output[0..written], source_output[0..source]);
        const chunk = chunk_written orelse return error.ChunkRejectedAcceptedFrame;
        try std.testing.expectEqual(written, chunk);
        try std.testing.expectEqualSlices(u8, oracle_output[0..written], chunk_output[0..chunk]);
    } else {
        if (source_written != null) return error.SourceAcceptedRejectedFrame;
        if (chunk_written != null) return error.ChunkAcceptedRejectedFrame;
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

        // Sample the header and body. Positions before the magic number are
        // skipped so the element stays a legacy frame.
        const step = @max(1, wire.len / 8);
        var index: usize = 4;
        while (index < wire.len) : (index += step) {
            try checkCase(Z, fixture.name, wire[0..index], oracle_output, source_output, chunk_output, &scratch, &chunk_storage, &owner);
            @memcpy(mutated, wire);
            mutated[index] ^= 0x01;
            try checkCase(Z, fixture.name, mutated, oracle_output, source_output, chunk_output, &scratch, &chunk_storage, &owner);
            mutated[index] ^= 0x81;
            try checkCase(Z, fixture.name, mutated, oracle_output, source_output, chunk_output, &scratch, &chunk_storage, &owner);
        }
        if (wire.len > 4) {
            try checkCase(Z, fixture.name, wire[0 .. wire.len - 1], oracle_output, source_output, chunk_output, &scratch, &chunk_storage, &owner);
        }
    }
}
