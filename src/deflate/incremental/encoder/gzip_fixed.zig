const std = @import("std");
const core = @import("../../../core.zig");
const counts = core.stream_count;
const Count = core.StreamCount;
const step_borrows = @import("step_borrows.zig");
const resource_budget = @import("resource_budget.zig");
const wrapper_resources = @import("wrapper_resources.zig");
const wire_output = @import("wire_output.zig");
const history_export = @import("history_export.zig");

/// Upper bound of one raw pending batch copied through stack storage.
const raw_batch = 4096;

/// Incremental gzip wrapper around the fixed-Huffman raw-DEFLATE stream core.
/// Header metadata, CRC-32/ISIZE footer, flush and caller I/O accounting are
/// all owned here; the raw core remains usable independently.
pub fn Encoder(comptime Codec: type, comptime step_raw: anytype) type {
    return struct {
        allocator: std.mem.Allocator,
        options: Options,
        raw: Codec.RawEncoder,
        pending: std.ArrayList(u8) = .empty,
        pending_offset: usize = 0,
        resource_admitted: bool = false,
        crc: Codec.Crc32 = Codec.Crc32.init(),
        header_written: bool = false,
        footer_written: bool = false,
        finishing: bool = false,
        done: bool = false,
        total_input: Count = 0,
        total_output: Count = 0,
        stream_input: Count = 0,
        stream_output: Count = 0,
        member_count: Count = 0,

        const Self = @This();
        pub const Error = Codec.Error || Codec.RawEncoder.Error;
        pub const StepOutcome = core.StepOutcome(Error);
        pub const CloneError = Codec.RawEncoder.CloneError || std.mem.Allocator.Error;
        pub const ParamsError = Codec.ParamsError;
        pub const supports_runtime_params = Codec.RawEncoder.supports_runtime_params;
        pub const Options = struct { raw: Codec.RawOptions = .{}, header: Codec.HeaderOptions = .{} };
        pub const Snapshot = struct {
            input_read: Count,
            output_written: Count,
            member_input: Count,
            member_output: Count,
            pending_output: usize,
            pending_bits: u3,
            active_params: ?Codec.Params,
            requested_params: ?Codec.Params,
            params_boundary_pending: bool,
            params_change_count: Count,
            stored_only: bool,
            flushing: bool,
            member_count: Count,
            member_index: Count,
            finishing: bool,
            done: bool,
        };

        pub fn init(allocator: std.mem.Allocator) Self {
            return initWithOptions(allocator, .{});
        }
        pub fn initWithOptions(allocator: std.mem.Allocator, options: Options) Self {
            return .{ .allocator = allocator, .options = options, .raw = Codec.RawEncoder.initWithOptions(allocator, options.raw) };
        }
        pub fn initExactSize(allocator: std.mem.Allocator, options: Options, expected_input_len: Count) Self {
            return .{ .allocator = allocator, .options = options, .raw = Codec.RawEncoder.initExactSize(allocator, options.raw, expected_input_len) };
        }
        /// Copy the raw encoder, pending wrapper bytes, checksum and member
        /// progress into `allocator`, preserving every retained capacity.
        /// The source and copy can continue, reset and deinit independently;
        /// allocation failure leaves the source unchanged. Immutable extra,
        /// filename and comment metadata remain borrowed and must stay valid
        /// until each encoder replaces its header options or is deinitialized.
        pub fn clone(self: *const Self, allocator: std.mem.Allocator) CloneError!Self {
            const policy = self.raw.resources.policyForClone(resource_budget.Policy.fromCompression(self.raw.options.compression));
            return self.cloneWithMemoryPolicy(allocator, policy.limit, null);
        }
        pub fn cloneWithMemoryPolicy(self: *const Self, allocator: std.mem.Allocator, limit: ?usize, profile: ?*resource_budget.MemoryProfile) CloneError!Self {
            try wrapper_resources.cloneAdmission(self, allocator, profile);
            var raw = try self.raw.cloneWithMemoryPolicy(allocator, limit, profile);
            errdefer raw.deinit();
            const pending = self.pending.clone(raw.resources.allocator(allocator)) catch |err| return raw.resources.mapError(err);
            var cloned = self.*;
            cloned.allocator = allocator;
            cloned.raw = raw;
            cloned.pending = pending;
            cloned.resource_admitted = raw.memorySnapshot().available;
            (resource_budget.Policy{ .limit = limit, .profile = profile }).writeCompression(&cloned.options.raw.compression);
            return cloned;
        }
        pub fn deinit(self: *Self) void {
            self.pending.deinit(wrapper_resources.allocator(self));
            self.raw.deinit();
            self.* = undefined;
        }
        pub fn reset(self: *Self) void {
            self.member_count = 0;
            self.stream_input = 0;
            self.stream_output = 0;
            self.resetMember();
        }
        fn resetMember(self: *Self) void {
            self.raw.reset();
            self.options.raw.compression = self.raw.options.compression;
            self.resetMemberWrapper();
        }
        fn resetMemberWrapper(self: *Self) void {
            self.pending.clearRetainingCapacity();
            self.pending_offset = 0;
            self.crc = Codec.Crc32.init();
            self.header_written = false;
            self.footer_written = false;
            self.finishing = false;
            self.done = false;
            self.total_input = 0;
            self.total_output = 0;
        }
        /// Start another RFC 1952 member after the current member has been
        /// fully drained. Allocations are retained, while DEFLATE history, CRC,
        /// ISIZE, and header state reset because gzip members are independent.
        pub fn nextMember(self: *Self, header: Codec.HeaderOptions) Error!void {
            if (!self.done or self.pending_offset != self.pending.items.len) return error.InvalidBlockPlan;
            _ = try counts.addLocal(self.member_count, 1);
            try step_borrows.validateHeaderTransition(self, header);
            try Codec.validateHeader(header);
            const policy = try wrapper_resources.resolvedPolicy(self);
            try step_borrows.validateProfileHeader(wrapper_resources.profileFor(self, policy), header);
            try wrapper_resources.begin(self, "", "");
            self.options.header = header;
            self.resetMember();
        }
        /// Start a member with independent wrapper metadata and raw-DEFLATE
        /// settings. This permits mixed compression levels and block policies
        /// within one concatenated gzip stream.
        pub fn nextMemberWithOptions(self: *Self, options: Options) Error!void {
            if (!self.done or self.pending_offset != self.pending.items.len) return error.InvalidBlockPlan;
            _ = try counts.addLocal(self.member_count, 1);
            try Codec.RawEncoder.validateOptions(options.raw);
            try step_borrows.validateHeaderTransition(self, options.header);
            try Codec.validateHeader(options.header);
            const policy = resource_budget.Policy.fromCompression(options.raw.compression);
            try step_borrows.validateProfileHeader(wrapper_resources.profileFor(self, policy), options.header);
            try wrapper_resources.admit(self, policy, "", "");
            self.options = options;
            self.raw.resetWithOptions(options.raw);
            self.resetMemberWrapper();
        }
        /// Start a member with a new pledged uncompressed size. This is the
        /// multi-member counterpart of `initExactSize`.
        pub fn nextMemberExactSize(self: *Self, header: Codec.HeaderOptions, expected_input_len: Count) Error!void {
            if (!self.done or self.pending_offset != self.pending.items.len) return error.InvalidBlockPlan;
            _ = try counts.addLocal(self.member_count, 1);
            try Codec.RawEncoder.validateExactSizeOptions(self.raw.options, expected_input_len);
            try step_borrows.validateHeaderTransition(self, header);
            try Codec.validateHeader(header);
            const policy = try wrapper_resources.resolvedPolicy(self);
            try step_borrows.validateProfileHeader(wrapper_resources.profileFor(self, policy), header);
            try wrapper_resources.begin(self, "", "");
            self.options.header = header;
            self.resetMemberExactSize(expected_input_len);
        }
        /// Combine per-member raw/header options with a pledged input size.
        pub fn nextMemberExactSizeWithOptions(self: *Self, options: Options, expected_input_len: Count) Error!void {
            if (!self.done or self.pending_offset != self.pending.items.len) return error.InvalidBlockPlan;
            _ = try counts.addLocal(self.member_count, 1);
            try Codec.RawEncoder.validateExactSizeOptions(options.raw, expected_input_len);
            try step_borrows.validateHeaderTransition(self, options.header);
            try Codec.validateHeader(options.header);
            const policy = resource_budget.Policy.fromCompression(options.raw.compression);
            try step_borrows.validateProfileHeader(wrapper_resources.profileFor(self, policy), options.header);
            try wrapper_resources.admit(self, policy, "", "");
            self.options = options;
            self.raw.resetWithOptions(options.raw);
            self.resetMemberExactSize(expected_input_len);
        }
        pub fn snapshot(self: *const Self) Snapshot {
            const raw_snapshot = self.raw.snapshot();
            return .{
                .input_read = self.stream_input,
                .output_written = self.stream_output,
                .member_input = self.total_input,
                .member_output = self.total_output,
                .pending_output = self.pendingOutputLen(),
                .pending_bits = raw_snapshot.pending_bits,
                .active_params = raw_snapshot.active_params,
                .requested_params = raw_snapshot.requested_params,
                .params_boundary_pending = raw_snapshot.params_boundary_pending,
                .params_change_count = raw_snapshot.params_change_count,
                .stored_only = raw_snapshot.stored_only,
                .flushing = raw_snapshot.flushing,
                .member_count = self.member_count,
                .member_index = if (self.done and self.member_count != 0) self.member_count - 1 else self.member_count,
                .finishing = self.finishing,
                .done = self.done,
            };
        }
        pub fn memorySnapshot(self: *const Self) resource_budget.Snapshot {
            return self.raw.memorySnapshot();
        }
        pub fn pendingOutputLen(self: *const Self) usize {
            return wire_output.wrappedPendingLen(self);
        }

        /// Length of the current member's match-window suffix, including
        /// accepted plaintext still waiting in the next block.
        pub fn retainedHistoryLen(self: *const Self) usize {
            return self.raw.retainedHistoryLen();
        }

        pub fn copyHistory(self: *const Self, output: []u8) Error![]u8 {
            return history_export.copy(self, self.raw.window_limit, output);
        }

        /// Lend the next contiguous span in wrapper order. Zero takes all
        /// bytes in that span. Step again to advance flush or finish.
        pub fn takeOutput(self: *Self, limit: usize) Error![]const u8 {
            return wire_output.takeWrapped(self, limit);
        }
        /// Request zlib-compatible compression parameters for subsequent raw
        /// DEFLATE blocks without resetting the member checksum or history.
        pub fn requestParams(self: *Self, params: Codec.Params) ParamsError!void {
            try self.raw.requestParams(params);
        }
        /// End and publish the accepted input as a non-final DEFLATE block
        /// without byte alignment. CRC-32, ISIZE, and match history remain
        /// active for subsequent input.
        pub fn blockFlush(self: *Self) void {
            if (!self.finishing and !self.done) self.raw.blockFlush();
        }
        /// Publish accepted input with zlib Z_PARTIAL_FLUSH wire semantics.
        /// CRC-32, ISIZE, and match history remain continuous.
        pub fn partialFlush(self: *Self) void {
            if (!self.finishing and !self.done) self.raw.partialFlush();
        }
        pub fn flush(self: *Self) void {
            if (!self.finishing and !self.done) self.raw.flush();
        }
        /// Publish all accepted input at a byte boundary and reset the raw
        /// DEFLATE match history without ending the gzip member. CRC-32 and
        /// ISIZE continue across the boundary.
        pub fn fullFlush(self: *Self) void {
            if (!self.finishing and !self.done) self.raw.fullFlush();
        }
        pub fn finish(self: *Self) void {
            self.finishing = true;
            self.raw.finish();
        }

        pub fn step(self: *Self, input: []const u8, caller_output: []u8) Error!core.StepResult {
            return self.stepImpl(input, caller_output) catch |err|
                return self.raw.resources.mapError(err);
        }

        /// Errors report every input/output byte committed before the failure.
        pub fn stepDetailed(self: *Self, input: []const u8, caller_output: []u8) StepOutcome {
            const before_input = self.stream_input;
            const before_output = self.stream_output;
            const value = self.stepImpl(input, caller_output) catch |err| return .{ .failure = .{
                .err = self.raw.resources.mapError(err),
                .progress = .{ .input_read = @intCast(self.stream_input - before_input), .output_written = @intCast(self.stream_output - before_output) },
            } };
            return .{ .result = value };
        }

        fn stepImpl(self: *Self, input: []const u8, caller_output: []u8) Error!core.StepResult {
            if (self.done) {
                if (input.len != 0) return error.TrailingData;
                if (self.raw.resources.leaseHandle() != null or
                    self.raw.options.compression.max_total_working_memory != null or self.raw.options.compression.memory_profile != null or
                    self.options.raw.compression.max_total_working_memory != null or self.options.raw.compression.memory_profile != null)
                {
                    try step_borrows.validate(self, input, caller_output);
                    try wrapper_resources.begin(self, input, caller_output);
                }
                return .{ .status = .done };
            }
            if ((self.finishing or self.raw.snapshot().flushing) and input.len != 0) return error.TrailingData;
            // Check the whole offered input before a header, checksum, history,
            // or pending output can change. Per-step progress stays local.
            _ = try counts.addLocal(self.total_input, input.len);
            try self.raw.validateInput(input.len);
            _ = try counts.addLocal(self.stream_input, input.len);
            const completed_count = try counts.addLocal(self.member_count, 1);
            const output_room = @min(std.math.maxInt(Count) - self.total_output, std.math.maxInt(Count) - self.stream_output);
            const output = caller_output[0..counts.bounded(output_room, caller_output.len)];
            if (caller_output.len != 0 and output.len == 0 and
                (self.pending_offset != self.pending.items.len or !self.header_written or !self.footer_written))
                return error.IntegerOverflow;
            try step_borrows.validate(self, input, output);
            try wrapper_resources.begin(self, input, output);
            // Hot path: deliver already-produced bytes. A default drain ends
            // here without entering the production loop below.
            const output_written = try self.drainPending(output, 0);
            if (self.pending_offset != self.pending.items.len or (output_written != 0 and output_written == output.len))
                return result(0, output_written, .need_output);
            return self.produce(input, output, output_written, completed_count);
        }

        /// Copy pending bytes into the remaining window. Returns the count.
        fn drainPending(self: *Self, output: []u8, output_written: usize) Error!usize {
            const n = @min(output.len - output_written, wire_output.pendingLen(self));
            if (n == 0) return 0;
            const bytes = try wire_output.consume(self, n);
            @memcpy(output[output_written..][0..n], bytes);
            return n;
        }

        /// Cold path: publish the header, batch or step raw, and write the
        /// footer. Kept out of line so the drain above stays small.
        noinline fn produce(self: *Self, input: []const u8, output: []u8, output_written_in: usize, completed_count: Count) Error!core.StepResult {
            var input_read: usize = 0;
            var output_written = output_written_in;
            while (true) {
                output_written += try self.drainPending(output, output_written);
                if (self.pending_offset != self.pending.items.len or (output_written != 0 and output_written == output.len))
                    return result(input_read, output_written, .need_output);
                if (!self.header_written) {
                    try Codec.RawEncoder.validateOptions(self.raw.options);
                    try Codec.writeHeader(wrapper_resources.allocator(self), &self.pending, self.options.header);
                    self.header_written = true;
                    continue;
                }

                // A window too small for raw's pending suffix would otherwise
                // re-enter raw admission once per caller drain. Serve it from
                // one bounded raw step instead.
                const raw_pending = self.raw.pending.items.len - self.raw.pending_offset;
                const room = output.len - output_written;
                if (raw_pending != 0 and room != 0 and room < raw_pending) {
                    input_read += try self.serveBatch(input[input_read..]);
                    continue;
                }
                const raw_outcome = step_raw(self, input[input_read..], output[output_written..]);
                const progress = switch (raw_outcome) {
                    .result => |value| value.progress,
                    .failure => |value| value.progress,
                };
                try self.commitRawProgress(input[input_read..], progress);
                input_read += progress.input_read;
                output_written += progress.output_written;
                const raw_result = switch (raw_outcome) {
                    .result => |value| value,
                    .failure => |value| return value.err,
                };
                if (raw_result.status == .need_output) return result(input_read, output_written, .need_output);
                if (raw_result.status == .done and !self.footer_written) {
                    try Codec.writeFooter(wrapper_resources.allocator(self), &self.pending, self.crc.digest(), self.total_input);
                    self.footer_written = true;
                    continue;
                }
                if (raw_result.status == .done) {
                    self.member_count = completed_count;
                    self.done = true;
                    return result(input_read, output_written, .done);
                }
                return result(input_read, output_written, .need_input);
            }
        }

        /// Copy raw's pending suffix into `pending` through one bounded raw
        /// step. Capacity is reserved before raw runs, so the transfer cannot
        /// fail after raw output. Batched bytes reach the caller through the
        /// ordinary drain and are counted there; only input commits here.
        /// Returns the input this call consumed.
        fn serveBatch(self: *Self, input: []const u8) Error!usize {
            const raw_pending = self.raw.pending.items.len - self.raw.pending_offset;
            const batch = @min(raw_pending, raw_batch);
            try self.pending.ensureUnusedCapacity(wrapper_resources.allocator(self), batch);
            var scratch: [raw_batch]u8 = undefined;
            const batched = step_raw(self, input, scratch[0..batch]);
            const progress = switch (batched) {
                .result => |value| value.progress,
                .failure => |value| value.progress,
            };
            try self.commitRawInput(input, progress.input_read);
            self.pending.appendSliceAssumeCapacity(scratch[0..progress.output_written]);
            if (batched == .failure) return batched.failure.err;
            return progress.input_read;
        }

        fn commitRawProgress(self: *Self, input: []const u8, progress: core.Progress) Error!void {
            if (progress.input_read == 0 and progress.output_written == 0) return;
            const next_input = if (progress.input_read != 0) try counts.addLocal(self.total_input, progress.input_read) else self.total_input;
            const next_stream_input = if (progress.input_read != 0) try counts.addLocal(self.stream_input, progress.input_read) else self.stream_input;
            const next_output = if (progress.output_written != 0) try counts.addLocal(self.total_output, progress.output_written) else self.total_output;
            const next_stream_output = if (progress.output_written != 0) try counts.addLocal(self.stream_output, progress.output_written) else self.stream_output;
            if (progress.input_read != 0) {
                self.crc.update(input[0..progress.input_read]);
                self.total_input = next_input;
                self.stream_input = next_stream_input;
            }
            if (progress.output_written != 0) {
                self.total_output = next_output;
                self.stream_output = next_stream_output;
            }
        }

        fn commitRawInput(self: *Self, input: []const u8, input_read: usize) Error!void {
            if (input_read == 0) return;
            const next_input = try counts.addLocal(self.total_input, input_read);
            const next_stream_input = try counts.addLocal(self.stream_input, input_read);
            self.crc.update(input[0..input_read]);
            self.total_input = next_input;
            self.stream_input = next_stream_input;
        }

        fn result(input_read: usize, output_written: usize, status: core.StepResult.Status) core.StepResult {
            return .{ .progress = .{ .input_read = input_read, .output_written = output_written }, .status = status };
        }

        fn resetMemberExactSize(self: *Self, expected_input_len: Count) void {
            self.raw.resetExactSize(expected_input_len);
            self.options.raw.compression = self.raw.options.compression;
            self.resetMemberWrapper();
        }
    };
}
