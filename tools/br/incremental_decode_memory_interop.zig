const std = @import("std");
const br = @import("vort").br;
const libbrotli = @import("libbrotli_runtime.zig");

const pinned_version = (1 << 24) | (2 << 12);
const stored_hello = "\x03\x02\x80hello\x03";
const vort_plain = "A" ** 384;
const reference_plain = "Brotli incremental decode exercises repeated distances and literal contexts.\n" ** 24;

const Fixture = struct {
    name: []const u8,
    wire: []const u8,
    plain: []const u8,

    fn check(self: Fixture, read: usize, output: []const u8) !void {
        if (read != self.wire.len) return error.InputSizeMismatch;
        if (!std.mem.eql(u8, output, self.plain)) return error.PlaintextMismatch;
    }
};

const ReferenceResult = enum(c_int) {
    failed = 0,
    success = 1,
    need_input = 2,
    need_output = 3,
    _,
};
const GetReferenceError = *const fn (*const anyopaque) callconv(.c) c_int;

// The map and malloc bookkeeping are outside the requested-byte count.
const ReferenceHeap = struct {
    limit: usize,
    live: usize = 0,
    peak: usize = 0,
    refused: bool = false,
    out_of_memory: bool = false,
    invalid_free: bool = false,
    allocations: std.AutoHashMapUnmanaged(*anyopaque, usize) = .empty,

    fn alloc(context: ?*anyopaque, size: usize) callconv(.c) ?*anyopaque {
        const self: *ReferenceHeap = @ptrCast(@alignCast(context.?));
        if (size > self.limit - self.live) {
            self.refused = true;
            return null;
        }
        const ptr = std.c.malloc(@max(size, 1)) orelse {
            self.out_of_memory = true;
            return null;
        };
        self.allocations.put(std.heap.c_allocator, ptr, size) catch {
            std.c.free(ptr);
            self.out_of_memory = true;
            return null;
        };
        self.live += size;
        self.peak = @max(self.peak, self.live);
        return ptr;
    }

    fn free(context: ?*anyopaque, allocation: ?*anyopaque) callconv(.c) void {
        const self: *ReferenceHeap = @ptrCast(@alignCast(context.?));
        const ptr = allocation orelse return;
        const entry = self.allocations.fetchRemove(ptr) orelse {
            self.invalid_free = true;
            return;
        };
        self.live -= entry.value;
        std.c.free(ptr);
    }
};

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const lib_dir = try referenceDir(init, allocator);
    var reference = try libbrotli.Runtime.openPaths(.{
        .encoder = try std.fs.path.join(allocator, &.{ lib_dir, "libbrotlienc.so.1.2.0" }),
        .decoder = try std.fs.path.join(allocator, &.{ lib_dir, "libbrotlidec.so.1.2.0" }),
        .common = try std.fs.path.join(allocator, &.{ lib_dir, "libbrotlicommon.so.1.2.0" }),
    });
    defer reference.deinit();
    if (reference.encoder_version() != pinned_version or reference.decoder_version() != pinned_version)
        return error.ReferenceVersionMismatch;
    const get_error = reference.decoder.lookup(GetReferenceError, "BrotliDecoderGetErrorCode") orelse
        return error.ReferenceUnavailable;

    const vort_wire = try br.encodeRleStreamAlloc(allocator, vort_plain);
    const reference_wire = try reference.encodeAlloc(allocator, reference_plain, 5);
    const fixtures = [_]Fixture{
        .{ .name = "stored-hello", .wire = stored_hello, .plain = "hello" },
        .{ .name = "vort-rle", .wire = vort_wire, .plain = vort_plain },
        .{ .name = "libbrotli-q5", .wire = reference_wire, .plain = reference_plain },
    };
    if (vort_wire.len >= vort_plain.len or reference_wire.len >= reference_plain.len)
        return error.ExpectedCompressedFixture;

    var buffer: [1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    for (fixtures) |fixture| {
        runFixture(init.gpa, &reference, get_error, fixture, &stdout.interface) catch |err| {
            std.debug.print("incremental Brotli memory fixture={s} error={s}\n", .{ fixture.name, @errorName(err) });
            return err;
        };
    }
    try stdout.interface.print(
        "br_incremental_decode_memory_interop=ok fixtures={d} libbrotli_version=1.2.0 libbrotli_dir={s} scope=requested_heap input_grant=1 output_grant=1\n",
        .{ fixtures.len, lib_dir },
    );
    try stdout.interface.flush();
}

fn referenceDir(init: std.process.Init, allocator: std.mem.Allocator) ![]const u8 {
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, allocator);
    defer args.deinit();
    _ = args.next();
    if (args.next()) |arg| {
        if (!std.mem.eql(u8, arg, "--libbrotli-dir")) return error.UnknownArgument;
        const path = args.next() orelse return error.MissingReferencePath;
        if (args.next() != null) return error.UnknownArgument;
        if (!std.fs.path.isAbsolute(path)) return error.InvalidReferencePaths;
        return allocator.dupe(u8, path);
    }
    const home = init.environ_map.get("HOME") orelse return error.MissingReferencePath;
    return std.fs.path.join(allocator, &.{ home, "Work", "brotli", "build-vort" });
}

fn runFixture(allocator: std.mem.Allocator, reference: *libbrotli.Runtime, get_error: GetReferenceError, fixture: Fixture, writer: *std.Io.Writer) !void {
    // Keep one spare byte to detect output beyond the fixture's plaintext.
    const output = try allocator.alloc(u8, fixture.plain.len + 1);
    defer allocator.free(output);

    const reference_peak = try observeReference(reference, get_error, fixture, output, std.math.maxInt(usize), .success);
    if (reference_peak == 0) return error.ReferenceMissingHeapObservation;
    const reference_exact = try observeReference(reference, get_error, fixture, output, reference_peak, .success);
    if (reference_exact != reference_peak) return error.ReferencePeakMismatch;
    const reference_refused_peak = try observeReference(reference, get_error, fixture, output, reference_peak - 1, .decode_quota);

    const vort_peak = try observeVortOwned(allocator, fixture, output, null, false);
    if (vort_peak == 0) return error.VortMissingHeapObservation;
    const vort_exact = try observeVortOwned(allocator, fixture, output, vort_peak, false);
    if (vort_exact != vort_peak) return error.VortPeakMismatch;
    const vort_refused_peak = try observeVortOwned(allocator, fixture, output, vort_peak - 1, true);
    try checkBorrowedVort(allocator, fixture, output);

    try writer.print(
        "fixture={s} wire_bytes={d} plaintext_bytes={d} " ++
            "libbrotli_peak_requested_bytes={d} libbrotli_refused_peak_requested_bytes={d} libbrotli_disposed_live_requested_bytes=0 " ++
            "vort_owned_peak_requested_bytes={d} vort_owned_refused_peak_requested_bytes={d} vort_owned_disposed_live_requested_bytes=0 " ++
            "vort_borrowed_peak_requested_bytes=0\n",
        .{ fixture.name, fixture.wire.len, fixture.plain.len, reference_peak, reference_refused_peak, vort_peak, vort_refused_peak },
    );
}

const ReferenceExpectation = enum { success, decode_quota };

fn observeReference(reference: *libbrotli.Runtime, get_error: GetReferenceError, fixture: Fixture, output: []u8, limit: usize, expected: ReferenceExpectation) !usize {
    var heap: ReferenceHeap = .{ .limit = limit };
    defer heap.allocations.deinit(std.heap.c_allocator);
    const result: anyerror!void = decoded: {
        const state = reference.create_decoder(ReferenceHeap.alloc, ReferenceHeap.free, &heap) orelse
            break :decoded error.ReferenceCreateFailed;
        defer reference.destroy_decoder(state);
        break :decoded drainReference(reference, state, get_error, fixture, output);
    };
    if (heap.live != 0 or heap.allocations.count() != 0 or heap.invalid_free) return error.ReferenceHeapCleanupFailed;
    if (heap.peak > limit) return error.ReferencePeakExceededLimit;
    if (heap.out_of_memory) return error.OutOfMemory;
    switch (expected) {
        .success => {
            try result;
            if (heap.refused) return error.ReferenceUnexpectedQuotaRefusal;
        },
        .decode_quota => {
            if (result) |_| return error.ReferenceQuotaAccepted else |err| {
                if (err != error.ReferenceAllocationFailed or !heap.refused) return err;
            }
        },
    }
    return heap.peak;
}

fn drainReference(reference: *libbrotli.Runtime, state: anytype, get_error: GetReferenceError, fixture: Fixture, output: []u8) !void {
    var read: usize = 0;
    var written: usize = 0;
    while (true) {
        const input = fixture.wire[read..@min(read + 1, fixture.wire.len)];
        const grant = output[written..@min(written + 1, output.len)];
        var available_in = input.len;
        var available_out = grant.len;
        var next_in = input.ptr;
        var next_out = grant.ptr;
        const result: ReferenceResult = @enumFromInt(reference.decompress_stream(state, &available_in, &next_in, &available_out, &next_out, null));
        read += input.len - available_in;
        written += grant.len - available_out;
        switch (result) {
            .success => return fixture.check(read, output[0..written]),
            .failed => switch (get_error(state)) {
                -30...-21 => return error.ReferenceAllocationFailed,
                else => return error.ReferenceDecodeFailed,
            },
            .need_input, .need_output => {
                if (available_in == input.len and available_out == grant.len) return error.ReferenceDecoderStalled;
            },
            else => return error.ReferenceUnexpectedStatus,
        }
    }
}

noinline fn observeVortOwned(allocator: std.mem.Allocator, fixture: Fixture, output: []u8, limit: ?usize, expect_refusal: bool) !usize {
    var profile: br.DecodeMemoryProfile = .{};
    const result = decoded: {
        var decoder = br.IncrementalStreamDecoder.initWithOptions(allocator, .{
            .expected_output_len = fixture.plain.len,
            .decode = .{ .max_total_working_memory = limit, .memory_profile = &profile },
        });
        defer decoder.deinit();
        break :decoded drainVort(&decoder, fixture, output);
    };
    if (expect_refusal) {
        if (result) |_| return error.VortQuotaAccepted else |err| {
            if (err != error.WorkingMemoryLimitExceeded) return err;
        }
    } else {
        try result;
    }
    if (!profile.available or profile.limit != limit or profile.live_requested_bytes != 0)
        return error.VortHeapCleanupFailed;
    if (profile.peak_requested_bytes > (limit orelse std.math.maxInt(usize))) return error.VortPeakExceededLimit;
    return profile.peak_requested_bytes;
}

noinline fn checkBorrowedVort(allocator: std.mem.Allocator, fixture: Fixture, output: []u8) !void {
    const history = try allocator.alloc(u8, fixture.plain.len);
    defer allocator.free(history);
    var profile: br.DecodeMemoryProfile = .{};
    var decoder = br.IncrementalCopyStreamDecoder.initWithOptions(history, .{
        .expected_output_len = fixture.plain.len,
        .decode = .{ .max_total_working_memory = 0, .memory_profile = &profile },
    });
    try drainVort(&decoder, fixture, output);
    if (!profile.available or profile.limit != 0 or profile.peak_requested_bytes != 0 or profile.live_requested_bytes != 0)
        return error.VortBorrowedHeapObservationMismatch;
}

fn drainVort(decoder: anytype, fixture: Fixture, output: []u8) !void {
    var read: usize = 0;
    var written: usize = 0;
    while (true) {
        const step = try decoder.step(fixture.wire[read..@min(read + 1, fixture.wire.len)], output[written..@min(written + 1, output.len)]);
        read += step.progress.input_read;
        written += step.progress.output_written;
        if (step.status == .done) {
            try decoder.finish();
            return fixture.check(read, output[0..written]);
        }
        if (step.progress.input_read == 0 and step.progress.output_written == 0) return error.VortDecoderStalled;
    }
}
