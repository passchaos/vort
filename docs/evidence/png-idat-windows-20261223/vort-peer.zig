const std = @import("std");
const vort = @import("vort");

extern "c" fn sched_getcpu() c_int;

const Arm = enum { streaming, windowed };
const strict: vort.ZlibDecodeOptions = .{ .ignore_adler = false, .allow_trailing_data = false, .enforce_window_distance = true };

fn hexDigest(bytes: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

fn cpuTime() !u64 {
    var stamp: std.c.timespec = undefined;
    if (std.c.clock_gettime(std.c.CLOCK.PROCESS_CPUTIME_ID, &stamp) != 0) return error.ClockFailed;
    return @as(u64, @intCast(stamp.sec)) * 1_000_000_000 + @as(u64, @intCast(stamp.nsec));
}

const Case = struct {
    info: vort.PngImageInfo,
    chunks: []const []const u8,
    compressed_len: usize,
    output: []u8,
    oracle: []const u8,
    ring: []u8,
    filtered: []u8,
    previous: []u8,
    window: []u8,

    fn decode(self: *const Case, comptime arm: Arm) !vort.PngImageDecodeResult {
        return switch (arm) {
            .streaming => vort.decodePngStreamingZlibImageFromChunksWithOptionsDirect(self.chunks, self.ring, self.filtered, self.previous, self.info, strict, self.output),
            .windowed => vort.decodePngWindowedZlibImageFromChunksWithOptions(self.chunks, self.window, self.info, strict, self.output),
        };
    }

    fn sample(self: *const Case, comptime arm: Arm, writer: *std.Io.Writer, warmup: bool, round: usize, iterations: usize) !void {
        @memset(self.output, 0xa5);
        const cpu_before = sched_getcpu();
        var result: vort.PngImageDecodeResult = undefined;
        const start = try cpuTime();
        for (0..iterations) |_| {
            result = try self.decode(arm);
            if (result.rows != self.info.height or result.output_written != self.output.len or result.zlib_input_read != self.compressed_len)
                return error.DecodeProgressMismatch;
            std.mem.doNotOptimizeAway(self.output.ptr);
        }
        const elapsed = (try cpuTime()) - start;
        const cpu_after = sched_getcpu();
        const digest = hexDigest(self.output);
        if (!std.mem.eql(u8, &digest, self.oracle)) return error.PixelHashMismatch;
        const history_bytes = if (arm == .streaming) self.ring.len else self.window.len;
        const filtered_bytes = if (arm == .streaming) self.filtered.len else 0;
        const previous_bytes = if (arm == .streaming) self.previous.len else 0;
        try std.json.Stringify.value(.{
            .arm = @tagName(arm),
            .warmup = warmup,
            .round = round,
            .iterations = iterations,
            .elapsed_ns = elapsed,
            .pid = std.c.getpid(),
            .cpu_before = cpu_before,
            .cpu_after = cpu_after,
            .idat_count = self.chunks.len,
            .zlib_input_read = result.zlib_input_read,
            .rows = result.rows,
            .output_bytes = result.output_written,
            .sha256 = digest[0..],
            .history_bytes = history_bytes,
            .filtered_row_bytes = filtered_bytes,
            .previous_row_bytes = previous_bytes,
            .scratch_bytes = history_bytes + filtered_bytes + previous_bytes,
        }, .{}, writer);
        try writer.writeByte('\n');
        try writer.flush();
    }
};

fn argument(args: *std.process.Args.Iterator) ![]const u8 {
    return args.next() orelse error.MissingArgument;
}

fn number(comptime T: type, args: *std.process.Args.Iterator) !T {
    return std.fmt.parseInt(T, try argument(args), 10);
}

pub fn main(init: std.process.Init) !void {
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);
    defer args.deinit();
    _ = args.next();
    const path = try argument(&args);
    const input_sha = try argument(&args);
    const pixel_sha = try argument(&args);
    const width = try number(usize, &args);
    const height = try number(usize, &args);
    const depth = try number(u8, &args);
    const color = try number(u8, &args);
    const rounds = try number(usize, &args);
    const iterations = try number(usize, &args);
    const phase = try number(u1, &args);
    const count = try number(usize, &args);
    if (iterations == 0 or rounds < 16 or rounds % 2 != 0 or count == 0) return error.InvalidPlan;
    const input = try std.Io.Dir.cwd().readFileAlloc(init.io, path, init.gpa, .limited(128 << 20));
    defer init.gpa.free(input);
    if (!std.mem.eql(u8, &hexDigest(input), input_sha)) return error.InputHashMismatch;
    const info = try vort.pngImageInfoFromColorType(width, height, depth, color);
    const sizes = try vort.pngZlibDecodeBufferSizes(info);
    const chunks = try init.gpa.alloc([]const u8, count);
    defer init.gpa.free(chunks);
    var compressed_len: usize = 0;
    for (chunks) |*chunk| {
        const offset = try number(usize, &args);
        const len = try number(usize, &args);
        if (offset > input.len or len > input.len - offset) return error.InvalidIdatRange;
        chunk.* = input[offset..][0..len];
        compressed_len = try std.math.add(usize, compressed_len, len);
    }
    if (args.next() != null) return error.UnexpectedArgument;
    const output = try init.gpa.alloc(u8, sizes.image_output_len);
    defer init.gpa.free(output);
    const ring = try init.gpa.alloc(u8, vort.PngStreamingZlibChunkedScanlineDecoder.history_scratch_len);
    defer init.gpa.free(ring);
    const filtered = try init.gpa.alloc(u8, sizes.filtered_row_scratch_len);
    defer init.gpa.free(filtered);
    const previous = try init.gpa.alloc(u8, sizes.previous_row_scratch_len);
    defer init.gpa.free(previous);
    const window = try init.gpa.alloc(u8, vort.png_windowed_history_scratch_len);
    defer init.gpa.free(window);
    const work: Case = .{ .info = info, .chunks = chunks, .compressed_len = compressed_len, .output = output, .oracle = pixel_sha, .ring = ring, .filtered = filtered, .previous = previous, .window = window };
    var buffer: [2048]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buffer);
    for (0..rounds + 2) |cycle| {
        const warmup = cycle < 2;
        const round = if (warmup) cycle else cycle - 2;
        const batch = if (warmup) 1 else iterations;
        for (0..2) |position| {
            if ((round + phase + position) % 2 == 0)
                try work.sample(.streaming, &stdout.interface, warmup, round, batch)
            else
                try work.sample(.windowed, &stdout.interface, warmup, round, batch);
        }
    }
}
