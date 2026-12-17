const std = @import("std");
const zstd = @import("vort").zstd;
const gpa = std.heap.c_allocator;
const Pattern = enum { text, binary, repeat };
const input_len = 4096;

fn fill(input: []u8, pattern: Pattern) void {
    switch (pattern) {
        .text => {
            const phrase = "{\"device\":\"sensor-0028\",\"value\":23,\"status\":\"ready\"}\n";
            for (input, 0..) |*byte, i| {
                byte.* = phrase[i % phrase.len];
                if (i % 67 == 0) byte.* = '0' + @as(u8, @intCast(i / 67 % 10));
            }
        },
        .binary => {
            var random = std.Random.DefaultPrng.init(0x20261217);
            random.random().bytes(input);
            for (1..input.len / 256) |chunk|
                @memcpy(input[chunk * 256 ..][0..64], input[0..64]);
        },
        .repeat => {
            const phrase = "aaaabbbbccccddddeeeeffff";
            for (input, 0..) |*byte, i| byte.* = phrase[i % phrase.len];
        },
    }
}

fn run(input: []const u8, out: *std.ArrayList(u8), level: c_int, iterations: usize) !usize {
    var checksum: usize = 0;
    for (0..iterations) |_| {
        std.mem.doNotOptimizeAway(input);
        out.clearRetainingCapacity();
        _ = try zstd.encodeFrameAppendWithLevel(gpa, out, input, level);
        std.mem.doNotOptimizeAway(out.items);
        checksum += out.items.len;
    }
    return checksum;
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const pattern = std.meta.stringToEnum(Pattern, args[2]) orelse return error.InvalidPattern;
    const level = try std.fmt.parseInt(c_int, args[3], 10);
    var input: [input_len]u8 = undefined;
    fill(&input, pattern);
    if (std.mem.eql(u8, args[1], "input"))
        return std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[4], .data = &input });
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    const size = try run(&input, &out, level, 1);
    const decoded = try zstd.decodeFrameAlloc(gpa, out.items);
    defer gpa.free(decoded);
    if (!std.mem.eql(u8, decoded, &input)) return error.InvalidResult;
    if (std.mem.eql(u8, args[1], "emit"))
        return std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[4], .data = out.items });
    const capacity = out.capacity;
    if (try run(&input, &out, level, 32) != 32 * size) return error.InvalidResult;
    const calibrate = std.mem.eql(u8, args[1], "calibrate");
    if (!calibrate and !std.mem.eql(u8, args[1], "bench")) return error.InvalidMode;
    var iterations: usize = if (calibrate) 16 else try std.fmt.parseInt(usize, args[4], 10);
    var elapsed: u128 = 0;
    var buffer: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writer(init.io, &buffer);
    while (true) {
        const start = std.Io.Clock.now(.awake, init.io).nanoseconds;
        const checksum = try run(&input, &out, level, iterations);
        elapsed = @intCast(std.Io.Clock.now(.awake, init.io).nanoseconds - start);
        if (checksum != iterations * size or out.capacity != capacity) return error.InvalidResult;
        if (calibrate) {
            try writer.interface.print("calibration,{s},{d},{d},{d},{d}\n", .{ @tagName(pattern), level, size, iterations, elapsed });
            try writer.interface.flush();
        }
        if (!calibrate or elapsed >= 250 * std.time.ns_per_ms or iterations >= 131072) break;
        iterations *= 2;
    }
    try writer.interface.print("vort,{s},{d},{d},{d},{d}\n", .{ @tagName(pattern), level, size, iterations, elapsed });
    try writer.interface.flush();
}
