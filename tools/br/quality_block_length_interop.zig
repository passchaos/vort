const std = @import("std");
const br = @import("vort").br;
const libbrotli = @import("libbrotli_runtime.zig");

const window_bits = 16;
const small_block = 16 * 1024;
const uneven_block = small_block + 257;
const plaintext_len = 2 * uneven_block + 313;
const data_block_count = 3;

const Case = struct {
    quality: u4,
    block_len: usize,
};

const cases = [_]Case{
    .{ .quality = 5, .block_len = small_block },
    .{ .quality = 8, .block_len = uneven_block },
};

pub fn verify(allocator: std.mem.Allocator, out: *std.Io.Writer, reference: *const libbrotli.Runtime) !void {
    const plaintext = try allocator.alloc(u8, plaintext_len);
    defer allocator.free(plaintext);
    const decoded = try allocator.alloc(u8, plaintext.len);
    defer allocator.free(decoded);
    const pattern = "Brotli data blocks carry a shared history across their boundaries.\n";
    for (plaintext, 0..) |*byte, index| byte.* = pattern[index % pattern.len];

    for (cases) |case| verifyCase(allocator, out, reference, case, plaintext, decoded) catch |err| {
        std.debug.print("Brotli explicit block quality={d} block_len={d} error={s}\n", .{
            case.quality, case.block_len, @errorName(err),
        });
        return err;
    };
}

fn verifyCase(
    allocator: std.mem.Allocator,
    out: *std.Io.Writer,
    reference: *const libbrotli.Runtime,
    case: Case,
    plaintext: []const u8,
    decoded: []u8,
) !void {
    const chunks = [_][]const u8{
        plaintext[0..case.block_len],
        plaintext[case.block_len .. 2 * case.block_len],
        plaintext[2 * case.block_len ..],
    };
    const oneshot = try br.encodePlannedStreamWithOptionsAlloc(allocator, plaintext, .{
        .quality = case.quality,
        .window_bits = window_bits,
        .block_len = case.block_len,
    });
    defer allocator.free(oneshot);
    const chunked = try br.encodePlannedStreamChunksWithOptionsAlloc(allocator, &chunks, .{
        .quality = case.quality,
        .window_bits = window_bits,
        .block_len = case.block_len,
    });
    defer allocator.free(chunked);

    const vort_summary = try br.summarizeStreamAllocLimited(allocator, oneshot, plaintext.len);
    try verifyDataBlocks(vort_summary, plaintext.len);
    if (!std.mem.eql(u8, oneshot, chunked)) return error.VortWireMismatch;
    @memset(decoded, 0);
    try reference.decode(oneshot, decoded);
    if (!std.mem.eql(u8, plaintext, decoded)) return error.ReferencePlaintextMismatch;

    // LGBLOCK sets an internal input block target. Completed FLUSH operations
    // impose the intended wire boundaries, including the non-power-of-two case.
    const reference_wire = try reference.encodeOperationsAlloc(allocator, &.{
        .{ .flush = chunks[0] },
        .{ .flush = chunks[1] },
        .{ .finish = chunks[2] },
    }, .{
        .quality = case.quality,
        .lgwin = window_bits,
        .lgblock = std.math.log2_int_ceil(usize, case.block_len),
    });
    defer allocator.free(reference_wire);
    const reference_summary = try br.summarizeStreamAllocLimited(allocator, reference_wire, plaintext.len);
    try verifyDataBlocks(reference_summary, plaintext.len);
    @memset(decoded, 0);
    _ = try br.decodeStreamIntoExactSize(reference_wire, decoded, plaintext.len);
    if (!std.mem.eql(u8, plaintext, decoded)) return error.VortPlaintextMismatch;

    try out.print(
        "br_quality_block_length_interop=ok quality={d} lgwin={d} block_len={d} input={d} " ++
            "data_blocks={d} vort_wire={d} libbrotli_wire={d} libbrotli_version={x}\n",
        .{ case.quality, window_bits, case.block_len, plaintext.len, data_block_count, oneshot.len, reference_wire.len, reference.version() },
    );
}

fn verifyDataBlocks(summary: br.StreamSummary, expected_bytes: usize) !void {
    const blocks = summary.compressed_meta_block_count + summary.uncompressed_meta_block_count;
    if (summary.window_bits != window_bits or summary.decoded_bytes != expected_bytes or
        blocks != data_block_count or summary.compressed_meta_block_count == 0)
        return error.UnexpectedDataBlocks;
}
