const std = @import("std");
const arrow = @import("boltha").arrow;

const rows = 16_384;
const allocator = std.heap.c_allocator;
const texts = [8][]const u8{
    "",                              "alpha", "Boltha IPC sample", "sensor-0028",
    "设备-23/平均温度",
    "rows from an Arrow IPC stream",
    "β",
    "2026-12-16T09:30:00Z",
};

fn idValue(row: usize) ?i32 {
    if (row % 23 == 0) return null;
    return (@as(i32, @intCast(row % 2048)) - 512) * 17;
}

fn textValue(row: usize) ?[]const u8 {
    return if (row % 19 == 0) null else texts[row % texts.len];
}

fn buildBatch() !arrow.RecordBatch {
    var id_field = try arrow.Field.init(allocator, "id", .{ .int = .{ .bit_width = 32, .signed = true } }, true);
    defer id_field.deinit(allocator);
    var text_field = try arrow.Field.init(allocator, "text", .utf8, true);
    defer text_field.deinit(allocator);
    var schema = try arrow.Schema.init(allocator, &.{ id_field, text_field });
    errdefer schema.deinit(allocator);

    const ids = try allocator.alloc(?i32, rows);
    defer allocator.free(ids);
    const strings = try allocator.alloc(?[]const u8, rows);
    defer allocator.free(strings);
    for (ids, strings, 0..) |*id, *string, row| {
        id.* = idValue(row);
        string.* = textValue(row);
    }
    const columns = try allocator.alloc(arrow.AnyArray, 2);
    errdefer allocator.free(columns);
    columns[0] = .{ .int32 = try arrow.PrimitiveArray(i32).fromOptionalSlice(allocator, ids, 0) };
    errdefer columns[0].deinit(allocator);
    columns[1] = .{ .utf8 = try arrow.StringArray.fromOptionalSlice(allocator, strings) };
    errdefer columns[1].deinit(allocator);
    return arrow.RecordBatch.initOwned(schema, columns);
}

fn verify(bytes: []const u8) !void {
    var result = try arrow.ipc.readArrowRecordBatchStream(allocator, bytes, .{});
    defer result.deinit(allocator);
    if (result.batches.len != 1 or result.schema.fieldCount() != 2) return error.InvalidResult;
    const fields = result.schema.fields;
    if (!std.mem.eql(u8, fields[0].name, "id") or !std.mem.eql(u8, fields[1].name, "text") or
        !fields[0].nullable or !fields[1].nullable)
        return error.InvalidResult;
    const batch = result.batches[0];
    if (batch.row_count != rows or batch.columnCount() != 2 or
        batch.columns[0] != .int32 or batch.columns[1] != .utf8)
        return error.InvalidResult;
    const ids = batch.columns[0].int32;
    const strings = batch.columns[1].utf8;
    for (0..rows) |row| {
        if (ids.value(row) != idValue(row)) return error.InvalidResult;
        const actual = strings.value(row);
        if (textValue(row)) |expected| {
            if (!std.mem.eql(u8, actual orelse return error.InvalidResult, expected)) return error.InvalidResult;
        } else if (actual != null) {
            return error.InvalidResult;
        }
    }
}

const Codec = enum { lz4, zstd };

fn run(batch: *const arrow.RecordBatch, out: *std.ArrayList(u8), codec: Codec, iterations: usize) !usize {
    var checksum: usize = 0;
    for (0..iterations) |_| {
        std.mem.doNotOptimizeAway(batch);
        out.clearRetainingCapacity();
        try arrow.ipc.writeArrowRecordBatchStreamWithOptions(allocator, out, batch.schema, &.{batch.*}, .{
            .compression = switch (codec) {
                .lz4 => .lz4_frame,
                .zstd => .zstd,
            },
        });
        std.mem.doNotOptimizeAway(out.items);
        checksum += out.items.len;
    }
    return checksum;
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const codec = std.meta.stringToEnum(Codec, args[2]) orelse return error.InvalidMode;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    if (std.mem.eql(u8, args[1], "verify")) {
        const input = try std.Io.Dir.cwd().readFileAlloc(init.io, args[3], allocator, .limited(16 * 1024 * 1024));
        defer allocator.free(input);
        return verify(input);
    }
    var batch = try buildBatch();
    defer batch.deinit(allocator);
    const size = try run(&batch, &out, codec, 1);
    try verify(out.items);
    if (std.mem.eql(u8, args[1], "emit")) {
        return std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[3], .data = out.items });
    }
    if (!std.mem.eql(u8, args[1], "bench")) return error.InvalidMode;
    const iterations = try std.fmt.parseInt(usize, args[3], 10);
    const capacity = out.capacity;
    if (try run(&batch, &out, codec, 256) != 256 * size) return error.InvalidResult;
    const start = std.Io.Clock.now(.awake, init.io).nanoseconds;
    const checksum = try run(&batch, &out, codec, iterations);
    const elapsed: u128 = @intCast(std.Io.Clock.now(.awake, init.io).nanoseconds - start);
    if (checksum != iterations * size or out.capacity != capacity) return error.InvalidResult;
    var buffer: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writer(init.io, &buffer);
    try writer.interface.print("boltha,{d},{d},{d},{d}\n", .{
        size, iterations, elapsed, @as(u128, rows) * iterations * std.time.ns_per_s / elapsed,
    });
    try writer.interface.flush();
}
