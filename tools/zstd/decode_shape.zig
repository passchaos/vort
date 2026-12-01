//! Untimed whole-frame validation and structural decode counters on frozen wires.
const std = @import("std");
const vort = @import("vort");
const reference = @import("libzstd_runtime.zig");
const provenance = @import("benchmark_provenance");

pub fn run(init: std.process.Init, runtime: reference.Runtime, name: []const u8, plain: []const u8, wire: []const u8, info: provenance.Info) !void {
    const capacity = try std.math.add(usize, plain.len, 32);
    const storage = try init.gpa.alloc(u8, capacity);
    defer init.gpa.free(storage);
    @memset(storage, 0xa5);
    const output = storage[16..][0..plain.len];
    @memset(output, 0x3c);
    const written = try vort.zstdDecodeFrameInto(wire, output);
    if (written != plain.len or !std.mem.eql(u8, plain, output)) return error.ContentMismatch;
    if (!std.mem.allEqual(u8, storage[0..16], 0xa5) or !std.mem.allEqual(u8, storage[16 + plain.len ..], 0xa5)) return error.GuardChanged;
    @memset(output, 0x5a);
    try runtime.decode(wire, output);
    if (!std.mem.eql(u8, plain, output)) return error.ReferenceContentMismatch;
    if (!std.mem.allEqual(u8, storage[0..16], 0xa5) or !std.mem.allEqual(u8, storage[16 + plain.len ..], 0xa5)) return error.GuardChanged;
    var decoder = vort.ZstdNativeFrameDecoder.init(init.gpa);
    defer decoder.deinit();
    @memset(output, 0x96);
    const reused = try decoder.decodeIntoSlice(wire, output);
    if (reused != plain.len or !std.mem.eql(u8, plain, output)) return error.ContentMismatch;
    if (!std.mem.allEqual(u8, storage[0..16], 0xa5) or !std.mem.allEqual(u8, storage[16 + plain.len ..], 0xa5)) return error.GuardChanged;
    @memset(output, 0x69);
    const warmed = try decoder.decodeIntoSlice(wire, output);
    if (warmed != plain.len or !std.mem.eql(u8, plain, output)) return error.ContentMismatch;
    if (!std.mem.allEqual(u8, storage[0..16], 0xa5) or !std.mem.allEqual(u8, storage[16 + plain.len ..], 0xa5)) return error.GuardChanged;
    const blocks = try vort.zstdSummarizeNativeFrameBlocks(wire);
    const copies = try vort.zstd.benchmarkNativeSequenceCopyProfile(wire);
    const coverage = try byteCoverage(wire, copies);
    if (coverage.total_decoded_bytes != plain.len) return error.CoverageMismatch;
    var tables = try vort.zstd.inspectNativeFrameNormalizedTableReuse(wire, init.gpa);
    defer tables.deinit(init.gpa);
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    try std.json.Stringify.value(.{
        .schema = "vort.zstd.decode-shape.v1",
        .name = name,
        .timed = false,
        .plain_bytes = plain.len,
        .wire_bytes = wire.len,
        .plain_sha256 = provenance.sha256Hex(plain),
        .wire_sha256 = provenance.sha256Hex(wire),
        .reference_version = runtime.version(),
        .validated = .{ .one_shot = true, .reference = true, .reusable = true, .reusable_repeat = true, .guards = true },
        .counter_scope = .{
            .copies = "compressed blocks, including trailing literals",
            .split_paths = "diagnostic policy classification, not executor observations",
            .table_reuse = "within-frame normalized-count hashes, not production cache hits",
        },
        .blocks = blocks,
        .byte_coverage = coverage,
        .split_path_order = vort.zstd.native_sequence_split_path_order,
        .copies = CopyCounters{ .profile = &copies },
        .table_reuse = .{ .compressed_tables = tables.compressed_tables, .unique_signatures = tables.unique_signatures, .content_hits = tables.content_hits },
        .provenance = info,
    }, .{}, &stdout.interface);
    try stdout.interface.writeByte('\n');
    try stdout.interface.flush();
}

// The diagnostic profile retains an internal observation ring whose unused
// slots are undefined. Serialize only its initialized aggregate counters.
const CopyCounters = struct {
    profile: *const vort.zstd.NativeSequenceCopyProfile,

    pub fn jsonStringify(self: CopyCounters, writer: *std.json.Stringify) !void {
        try writer.beginObject();
        inline for (std.meta.fields(vort.zstd.NativeSequenceCopyProfile)) |field| {
            try writer.objectField(field.name);
            if (comptime std.mem.eql(u8, field.name, "far_batch8")) {
                const far = &self.profile.far_batch8;
                try writer.write(.{
                    .window_count = far.window_count,
                    .all_far_window_count = far.all_far_window_count,
                    .all_far_common_window_count = far.all_far_common_window_count,
                    .all_far_same_offset_window_count = far.all_far_same_offset_window_count,
                });
            } else {
                try writer.write(@field(self.profile, field.name));
            }
        }
        try writer.endObject();
    }
};

const ByteCoverage = struct {
    raw_block_bytes: usize = 0,
    rle_block_bytes: usize = 0,
    compressed_literal_bytes: usize,
    match_bytes: usize,
    total_decoded_bytes: usize,
};

fn byteCoverage(wire: []const u8, copies: vort.zstd.NativeSequenceCopyProfile) !ByteCoverage {
    var result: ByteCoverage = .{
        .compressed_literal_bytes = copies.literal_bytes,
        .match_bytes = copies.match_bytes,
        .total_decoded_bytes = try std.math.add(usize, copies.literal_bytes, copies.match_bytes),
    };
    var offset = (try vort.zstd.inspectNativeFrameHeader(wire)).payload_offset;
    while (true) {
        const block = try vort.zstd.inspectNativeFrameBlockAt(wire, offset);
        switch (block.block_type) {
            .raw => result.raw_block_bytes = try std.math.add(usize, result.raw_block_bytes, block.payload_len),
            .rle => result.rle_block_bytes = try std.math.add(usize, result.rle_block_bytes, block.payload_len),
            .compressed => {},
        }
        if (block.last) break;
        offset = block.next_header_offset;
    }
    result.total_decoded_bytes = try std.math.add(usize, result.total_decoded_bytes, result.raw_block_bytes);
    result.total_decoded_bytes = try std.math.add(usize, result.total_decoded_bytes, result.rle_block_bytes);
    return result;
}
