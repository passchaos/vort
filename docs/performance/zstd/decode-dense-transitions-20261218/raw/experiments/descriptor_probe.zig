const std = @import("std");
const zstd = @import("zstd");

const Stats = struct {
    sequence_blocks: usize = 0,
    fresh_blocks: usize = 0,
    fresh_table_bytes: usize = 0,
    consecutive_hits: usize = 0,
    consecutive_same_count_hits: usize = 0,
    consecutive_table_bytes: usize = 0,
    repeat_blocks: usize = 0,
    unique_descriptions: usize = 0,
    global_description_hits: usize = 0,
    all_fse_blocks: usize = 0,
    all_fse_direct_offset_blocks: usize = 0,
    all_fse_direct_offset_sequences: usize = 0,
};

pub fn main(init: std.process.Init) !void {
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);
    defer args.deinit();
    _ = args.next();
    const encoded_path = args.next() orelse return error.MissingFrame;
    const plain_path = args.next() orelse return error.MissingPlain;
    const frame = try std.Io.Dir.cwd().readFileAlloc(init.io, encoded_path, init.gpa, .limited(64 * 1024 * 1024 + 1));
    defer init.gpa.free(frame);
    const plain = try std.Io.Dir.cwd().readFileAlloc(init.io, plain_path, init.gpa, .limited(64 * 1024 * 1024 + 1));
    defer init.gpa.free(plain);
    const backing = try init.gpa.alloc(u8, plain.len + 128);
    defer init.gpa.free(backing);
    @memset(backing, 0xa5);
    const written = try zstd.decodeFrameInto(frame, backing[64..][0..plain.len]);
    if (written != plain.len or !std.mem.eql(u8, plain, backing[64..][0..plain.len])) return error.OutputMismatch;
    for (backing[0..64]) |b| if (b != 0xa5) return error.GuardMismatch;
    for (backing[64 + plain.len ..]) |b| if (b != 0xa5) return error.GuardMismatch;

    var stage = try zstd.prepareNativeSequenceDecodeStage(init.gpa, frame);
    defer stage.deinit();
    var seen: std.StringHashMap(void) = .init(init.gpa);
    defer seen.deinit();
    var state: zstd.ParallelCodecSupport.DecodeState = .{};
    var stats: Stats = .{};
    var previous: ?[]const u8 = null;
    var previous_count: usize = 0;
    var position = (try zstd.inspectNativeFrameHeader(frame)).payload_offset;
    var sequence_index: usize = 0;
    while (true) {
        const header = try zstd.inspectNativeFrameBlockAt(frame, position);
        if (header.block_type == .compressed) {
            const payload = frame[header.payload_offset..][0..header.payload_len];
            const literals = try zstd.ParallelCodecSupport.parseLiterals(payload, &state);
            if (literals.sequence_count != 0) {
                const prepared = &stage.blocks[sequence_index];
                sequence_index += 1;
                const spec = &prepared.spec;
                if (prepared.sequence_count != literals.sequence_count or
                    @intFromPtr(prepared.bitstream.ptr) != @intFromPtr(payload.ptr) + spec.bitstream_offset) return error.StageMismatch;
                stats.sequence_blocks += 1;
                const description = payload[literals.sequence_payload_offset..spec.bitstream_offset];
                const mode = description[0];
                const repeat = mode >> 6 == 3 or (mode >> 4) & 3 == 3 or (mode >> 2) & 3 == 3;
                if (repeat) {
                    stats.repeat_blocks += 1;
                    previous = null;
                } else {
                    stats.fresh_blocks += 1;
                    var table_bytes: usize = 0;
                    if (mode >> 6 == 2) table_bytes += spec.literal_fse.len * 8;
                    if ((mode >> 4) & 3 == 2) table_bytes += spec.offset_fse.len * 8;
                    if ((mode >> 2) & 3 == 2) table_bytes += spec.match_fse.len * 8;
                    stats.fresh_table_bytes += table_bytes;
                    if (previous) |old| if (std.mem.eql(u8, old, description)) {
                        stats.consecutive_hits += 1;
                        stats.consecutive_table_bytes += table_bytes;
                        stats.consecutive_same_count_hits += @intFromBool(previous_count == literals.sequence_count);
                    };
                    previous = description;
                    previous_count = literals.sequence_count;
                    const result = try seen.getOrPut(description);
                    stats.global_description_hits += @intFromBool(result.found_existing);
                }
                if (spec.ll_mode == .compressed and spec.of_mode == .compressed and spec.ml_mode == .compressed) {
                    stats.all_fse_blocks += 1;
                    var direct = true;
                    for (spec.offset_fse.entries[0..spec.offset_fse.len]) |entry|
                        direct = direct and entry.additional_bits > 1;
                    if (direct) {
                        stats.all_fse_direct_offset_blocks += 1;
                        stats.all_fse_direct_offset_sequences += literals.sequence_count;
                    }
                }
            }
        }
        if (header.last) break;
        position = header.next_header_offset;
    }
    if (sequence_index != stage.blocks.len) return error.StageMismatch;
    stats.unique_descriptions = seen.count();
    const json = try std.json.Stringify.valueAlloc(init.gpa, stats, .{});
    defer init.gpa.free(json);
    std.debug.print("{s}\n", .{json});
}
