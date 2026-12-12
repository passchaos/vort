const std = @import("std");
const core = @import("../../../core.zig");
const rolling_hash = @import("match_finder/rolling_hash.zig");
const step_borrows = @import("step_borrows.zig");
const content_boundary = @import("content_boundary.zig");
const prime_bits = @import("prime_bits.zig");
const resource_budget = @import("resource_budget.zig");
const allocator_identity = @import("../../../io/requested_heap_budget/identity.zig");
const shared_budget = @import("../../../io/requested_heap_budget.zig");
const wire_output = @import("wire_output.zig");
const history_export = @import("history_export.zig");

/// Only these factories lend the private raw bridge to a format adapter. The
/// public raw entrypoints always perform their own complete borrow admission.
pub fn ZlibEncoder(comptime Codec: type) type {
    return @import("zlib_fixed.zig").Encoder(Codec, Codec.RawEncoder.stepWrapperScopedDetailed);
}

pub fn GzipEncoder(comptime Codec: type) type {
    return @import("gzip_fixed.zig").Encoder(Codec, Codec.RawEncoder.stepWrapperScopedDetailed);
}

/// Incremental block-planned raw-DEFLATE encoder. Blocks share up to 32 KiB of
/// history and hash-parser levels additionally share a persistent match index;
/// bit packing stays continuous until finish writes BFINAL. The codec adapter
/// chooses fixed-only or stored/fixed/dynamic best emission. Block flush ends
/// the current block without alignment; partial flush adds zlib's ten-bit
/// empty fixed block; sync flush emits an empty stored byte boundary. Full
/// flush additionally starts a new independent match-history segment.
pub fn Encoder(comptime Codec: type) type {
    return struct {
        allocator: std.mem.Allocator,
        resources: resource_budget.Owner = .{},
        options: Options,
        state: Codec.State = .{},
        match_finder: rolling_hash.Matcher = .{},
        plan_tokens: std.ArrayList(Codec.Token) = .empty,
        plain: std.ArrayList(u8) = .empty,
        history: std.ArrayList(u8) = .empty,
        pending: std.ArrayList(u8) = .empty,
        pending_offset: usize = 0,
        flush_mode: FlushMode = .none,
        flush_boundary: FlushBoundary = .none,
        priming_closed: bool = false,
        finishing: bool = false,
        final_block_written: bool = false,
        final_written: bool = false,
        done: bool = false,
        low_entropy_expanded: bool = false,
        rsync_hash: u64 = 0,
        rsync_boundary_pending: bool = false,
        total_input: core.StreamCount = 0,
        total_output: core.StreamCount = 0,
        expected_input_len: ?core.StreamCount = null,
        dictionary: []const u8 = &.{},
        dictionary_available: bool = true,
        /// Format-owned distance cap, independent of a compression preset's
        /// search window. Wrappers rebind this without replacing preset state.
        window_limit: usize = Codec.history_len,
        retained_window_limit: usize = Codec.history_len,
        active_params: ?Codec.ResolvedParams = null,
        requested_params: ?Codec.ResolvedParams = null,
        params_boundary_pending: bool = false,
        params_change_count: core.StreamCount = 0,
        stored_only: bool = false,

        const Self = @This();
        const FlushMode = enum { none, block, partial, sync, full };
        const FlushBoundary = enum { none, partial, sync };
        pub const Error = Codec.Error || resource_budget.Error;
        pub const StepOutcome = core.StepOutcome(Error);
        pub const CloneError = std.mem.Allocator.Error || resource_budget.Error;
        pub const ParamsError = Codec.ParamsError || error{IntegerOverflow};
        pub const supports_runtime_params = Codec.supports_params;
        pub const MatchFinderSnapshot = rolling_hash.Matcher.Snapshot;
        pub const Snapshot = struct {
            input_read: core.StreamCount,
            output_written: core.StreamCount,
            buffered_input: usize,
            pending_output: usize,
            pending_bits: u3,
            retained_token_capacity: usize,
            active_params: ?Codec.Params,
            requested_params: ?Codec.Params,
            params_boundary_pending: bool,
            params_change_count: core.StreamCount,
            stored_only: bool,
            flushing: bool,
            finishing: bool,
            done: bool,
        };
        pub const Options = struct {
            max_input_len: core.StreamCount = std.math.maxInt(core.StreamCount),
            block_len: usize = 32 * 1024,
            /// Optional larger bounded buffer for low-entropy input. When the
            /// first block-sized prefix has very low byte diversity, delay the
            /// block boundary up to this cap so dynamic-tree header cost is
            /// amortized. Zero preserves the fixed block_len policy.
            low_entropy_block_len: usize = 0,
            compression: Codec.CompressionOptions = .{},
            /// Enable costed block sizing within `compression.split_options`.
            /// Input buffering remains bounded by that policy's max block size.
            adaptive_blocks: bool = false,
            /// Retain this many bytes past a normal block target so matches that
            /// begin near the boundary can be planned with next-call lookahead.
            /// Flush and finish still publish every accepted byte immediately.
            lookahead_len: usize = 0,
            /// Use content-defined, byte-aligned full-flush boundaries.
            /// Incompatible with adaptive sizing, coalescing, or lookahead.
            rsyncable: bool = false,
        };

        pub fn init(allocator: std.mem.Allocator) Self {
            return initWithOptions(allocator, .{});
        }
        pub fn initWithOptions(allocator: std.mem.Allocator, options: Options) Self {
            return .{ .allocator = allocator, .options = options };
        }
        pub fn initExactSize(allocator: std.mem.Allocator, options: Options, expected_input_len: core.StreamCount) Self {
            return .{ .allocator = allocator, .options = options, .expected_input_len = expected_input_len };
        }
        pub fn initWithDictionary(allocator: std.mem.Allocator, options: Options, dictionary: []const u8) Self {
            return .{ .allocator = allocator, .options = options, .dictionary = dictionary };
        }
        pub fn initExactSizeWithDictionary(allocator: std.mem.Allocator, options: Options, expected_input_len: core.StreamCount, dictionary: []const u8) Self {
            return .{ .allocator = allocator, .options = options, .expected_input_len = expected_input_len, .dictionary = dictionary };
        }
        /// Copy the complete stream state, match index and retained buffer
        /// capacities into `allocator`. The copy can continue, reset and deinit
        /// independently; allocation failure leaves the source unchanged.
        /// The immutable dictionary remains borrowed: its storage must remain
        /// valid until each encoder replaces it or is deinitialized.
        pub fn clone(self: *const Self, allocator: std.mem.Allocator) CloneError!Self {
            const policy = self.resources.policyForClone(resource_budget.Policy.fromCompression(self.options.compression));
            return self.cloneWithMemoryPolicy(allocator, policy.limit, null);
        }

        /// Ordinary targets get an independent cap and observer. Explicitly
        /// tracked targets inherit their caller's shared resource authority.
        pub fn cloneWithMemoryPolicy(self: *const Self, allocator: std.mem.Allocator, limit: ?usize, profile: ?*resource_budget.MemoryProfile) CloneError!Self {
            try step_borrows.validateProfile(self, profile, "", "");
            try step_borrows.validateProfile(self, step_borrows.inheritedProfile(allocator), "", "");
            const source_allocator = self.allocationAllocator();
            const source_profile = step_borrows.inheritedProfile(source_allocator) orelse self.options.compression.memory_profile;
            if (profile != null and profile == source_profile and
                (!@import("../../../io/requested_heap_budget.zig").isTracked(allocator) or
                    !allocator_identity.equal(source_allocator, allocator)))
                return error.InvalidBlockPlan;
            var cloned = self.*;
            cloned.allocator = allocator;
            cloned.resources = self.resources.freshClone();
            cloned.state.bytes = .empty;
            cloned.match_finder = .{};
            cloned.plan_tokens = .empty;
            cloned.plain = .empty;
            cloned.history = .empty;
            cloned.pending = .empty;
            errdefer cloned.deinit();
            const policy: resource_budget.Policy = .{ .limit = limit, .profile = profile };
            policy.writeCompression(&cloned.options.compression);
            const target = try cloned.resources.begin(allocator, policy, 0);
            cloned.state.bytes = self.state.bytes.clone(target) catch |err| return cloned.resources.mapError(err);
            cloned.match_finder = self.match_finder.clone(target) catch |err| return cloned.resources.mapError(err);
            cloned.plan_tokens = self.plan_tokens.clone(target) catch |err| return cloned.resources.mapError(err);
            cloned.plain = self.plain.clone(target) catch |err| return cloned.resources.mapError(err);
            cloned.history = self.history.clone(target) catch |err| return cloned.resources.mapError(err);
            cloned.pending = self.pending.clone(target) catch |err| return cloned.resources.mapError(err);
            return cloned;
        }
        /// Bind a format's distance cap after its side-effect-free admission
        /// checks. Reset and public compression-option changes retain this cap.
        pub fn bindWindowLimit(self: *Self, limit: usize) void {
            self.window_limit = limit;
            self.trimHistoryToWindowLimit();
        }
        /// Validate all block-buffer controls without consuming input or
        /// allocating. Adapters that publish an outer header before calling
        /// `step` use this to reject deterministic configuration errors first.
        pub fn validateOptions(options: Options) Error!void {
            _ = try baseBlockTarget(options);
            _ = try maxBufferedInput(options);
        }

        /// A new independently pledged stream must fit its logical input cap.
        pub fn validateExactSizeOptions(options: Options, expected_input_len: core.StreamCount) Error!void {
            try validateOptions(options);
            if (expected_input_len > options.max_input_len) return error.OutputLimitExceeded;
        }

        /// Maximum caller input retained for one planned block, excluding the
        /// format-bounded match history and encoded pending output.
        pub fn maxBufferedInput(options: Options) Error!usize {
            const base = try baseBlockTarget(options);
            const active = if (!options.adaptive_blocks and options.low_entropy_block_len != 0)
                @max(base, options.low_entropy_block_len)
            else
                base;
            return std.math.add(usize, active, options.lookahead_len) catch
                error.IntegerOverflow;
        }
        pub fn deinit(self: *Self) void {
            const allocator = self.allocationAllocator();
            Codec.deinitState(&self.state, allocator);
            self.match_finder.deinit(allocator);
            self.plan_tokens.deinit(allocator);
            self.plain.deinit(allocator);
            self.history.deinit(allocator);
            self.pending.deinit(allocator);
            self.resources.deinit();
            self.* = undefined;
        }
        pub fn memorySnapshot(self: *const Self) resource_budget.Snapshot {
            return self.resources.snapshot();
        }
        fn allocationAllocator(self: *const Self) std.mem.Allocator {
            return self.resources.allocator(self.allocator);
        }
        fn admitResources(self: *Self, input: []const u8, output: []const u8) Error!void {
            const policy = resource_budget.Policy.fromCompression(self.options.compression);
            if (self.resources.untracked(self.allocator, policy)) {
                _ = try self.resources.begin(self.allocator, policy, 0);
                return;
            }
            try step_borrows.validateProfile(self, policy.profile, input, output);
            const lease = self.resources.leaseHandle();
            if (lease == null or !lease.?.coordinator)
                try step_borrows.validateProfile(self, step_borrows.inheritedProfile(self.allocationAllocator()), input, output);
            const existing = if (lease == null and (policy.limit != null or policy.profile != null)) try resource_budget.retained(self) else 0;
            _ = try self.resources.begin(self.allocator, policy, existing);
        }
        pub fn reset(self: *Self) void {
            self.history.clearRetainingCapacity();
            self.dictionary_available = true;
            self.resetKeepHistory();
        }

        /// Start a new raw stream with the current options and input pledge.
        /// Retain history through the last encoded block, even if its wire is
        /// pending, and preserve deferred dictionary availability. Discard
        /// pending wire and unencoded input. Drain the finished stream before
        /// resetting both sides of a paired continuation.
        pub fn resetKeepHistory(self: *Self) void {
            Codec.resetState(&self.state);
            self.trimHistoryToWindowLimit();
            self.match_finder.reset();
            self.plan_tokens.clearRetainingCapacity();
            self.plain.clearRetainingCapacity();
            self.pending.clearRetainingCapacity();
            self.pending_offset = 0;
            self.flush_mode = .none;
            self.flush_boundary = .none;
            self.priming_closed = false;
            self.finishing = false;
            self.final_block_written = false;
            self.final_written = false;
            self.done = false;
            self.low_entropy_expanded = false;
            self.rsync_hash = 0;
            self.rsync_boundary_pending = false;
            self.total_input = 0;
            self.total_output = 0;
            self.requested_params = null;
            self.params_boundary_pending = false;
            self.params_change_count = 0;
        }
        /// Reset the stream with caller-supplied raw options. Unlike `reset`,
        /// this explicitly replaces runtime parameter state because the new
        /// compression options do not necessarily correspond to a public
        /// zlib-compatible level and strategy pair.
        pub fn resetWithOptions(self: *Self, options: Options) void {
            self.replaceOptions(options);
            self.reset();
        }

        /// Preserve history as in `resetKeepHistory` with new options and a
        /// new input pledge. Pass `null` for an unpledged stream. Explicit
        /// options clear the previously active runtime parameter selection.
        pub fn resetKeepHistoryWithOptions(self: *Self, options: Options, expected_input_len: ?core.StreamCount) void {
            self.replaceOptions(options);
            self.expected_input_len = expected_input_len;
            self.resetKeepHistory();
        }

        fn replaceOptions(self: *Self, options: Options) void {
            self.options = options;
            self.active_params = null;
            self.stored_only = false;
        }
        /// Reset the stream while changing its pledged input size. Wrapper
        /// encoders use this between independent gzip members.
        pub fn resetExactSize(self: *Self, expected_input_len: core.StreamCount) void {
            self.expected_input_len = expected_input_len;
            self.reset();
        }
        pub fn resetDictionary(self: *Self, dictionary: []const u8) void {
            self.dictionary = dictionary;
            self.reset();
        }
        pub fn resetExactSizeDictionary(self: *Self, expected_input_len: core.StreamCount, dictionary: []const u8) void {
            self.expected_input_len = expected_input_len;
            self.dictionary = dictionary;
            self.reset();
        }
        /// Queue the low `bit_count` bits before this raw stream's first block.
        /// Repeat before accepting plaintext, delivering bytes or requesting a
        /// flush or finish. Complete bytes drain through `step` as usual.
        pub fn primeBits(self: *Self, bit_count: u5, value: u16) Error!void {
            try prime_bits.validate(self, bit_count);
            if (bit_count == 0) return;
            try self.admitResources(&.{}, &.{});
            prime_bits.append(self.allocationAllocator(), &self.pending, &self.state, bit_count, value) catch |err|
                return self.resources.mapError(err);
        }
        pub fn matchFinderSnapshot(self: *const Self) MatchFinderSnapshot {
            return self.match_finder.snapshot();
        }
        pub fn pendingOutputLen(self: *const Self) usize {
            return wire_output.pendingLen(self);
        }

        /// Length of the current match-window suffix, including accepted
        /// plaintext still waiting in the next block.
        pub fn retainedHistoryLen(self: *const Self) usize {
            return history_export.length(self, self.effectiveWindowLimit());
        }

        /// Copy the suffix oldest byte first into disjoint caller storage.
        /// A committed full flush starts a new history segment.
        pub fn copyHistory(self: *const Self, output: []u8) Error![]u8 {
            return history_export.copy(self, self.effectiveWindowLimit(), output);
        }

        /// Extend the raw stream's match window at a drained block boundary.
        /// The decoder must receive the same bytes at the corresponding point.
        /// No wire marker or plaintext progress is generated by this call.
        pub fn appendDictionary(self: *Self, dictionary: []const u8) (Error || error{InvalidEncoderState})!void {
            if (dictionary.len == 0) return;
            if (self.finishing or self.done or self.plain.items.len != 0 or
                self.pendingOutputLen() != 0 or self.flush_mode != .none or
                self.params_boundary_pending or self.rsync_boundary_pending)
                return error.InvalidEncoderState;
            try step_borrows.validate(self, dictionary, &.{});
            const limit = self.effectiveWindowLimit();
            const kept = @min(dictionary.len, limit);
            if (kept == 0) return;
            const previous = self.effectiveHistoryLen();
            try self.match_finder.validateAdvance(kept, previous);
            try self.admitResources(dictionary, &.{});
            self.history.ensureTotalCapacity(self.allocationAllocator(), @min(limit, previous + kept)) catch |err|
                return self.resources.mapError(err);
            if (kept < limit) self.seedDeferredHistory(limit);
            self.retainHistory(dictionary);
            self.match_finder.observeUnindexedBlock(kept, previous) catch unreachable;
            self.match_finder.recent_distance = 0;
        }

        /// Lend ready wire until the next mutating call. Zero takes all ready
        /// bytes. Step again after draining to acknowledge a flush or finish.
        pub fn takeOutput(self: *Self, limit: usize) Error![]const u8 {
            const available = self.pendingOutputLen();
            const n = if (limit == 0) available else @min(limit, available);
            if (n == 0) return &.{};
            try step_borrows.validate(self, &.{}, &.{});
            try self.admitResources(&.{}, &.{});
            return wire_output.consume(self, n);
        }
        pub fn snapshot(self: *const Self) Snapshot {
            const managed_valid = self.managedParamsValid();
            const managed_active = if (managed_valid)
                if (self.active_params) |params| params.params else null
            else
                null;
            return .{
                .input_read = self.total_input,
                .output_written = self.total_output,
                .buffered_input = self.plain.items.len,
                .pending_output = self.pending.items.len - self.pending_offset,
                .pending_bits = self.state.bit_index,
                .retained_token_capacity = self.plan_tokens.capacity,
                .active_params = managed_active,
                .requested_params = if (managed_valid)
                    if (self.requested_params) |params| params.params else null
                else
                    null,
                .params_boundary_pending = managed_valid and self.params_boundary_pending,
                .params_change_count = self.params_change_count,
                .stored_only = self.stored_only,
                // Wrapper admission treats this as an explicit input barrier.
                .flushing = self.flush_mode != .none or (managed_valid and self.params_boundary_pending),
                .finishing = self.finishing,
                .done = self.done,
            };
        }
        /// Request zlib-compatible compression parameters for subsequent
        /// input. Changes within one algorithm family and strategy take effect
        /// immediately. Other changes are committed after the already accepted
        /// input has been published as a non-final block. Repeated requests are
        /// idempotent and a newer request replaces an uncommitted one.
        pub fn requestParams(self: *Self, params: Codec.Params) ParamsError!void {
            if (!Codec.supports_params) return error.UnsupportedOperation;
            if (self.finishing or self.done)
                return error.InvalidEncoderState;

            self.syncExternallyModifiedCompression();
            const resolved = try Codec.resolveParams(params);
            if (self.requested_params) |requested| {
                if (paramsEqual(requested, resolved)) return;
            }
            if (self.active_params) |active| {
                if (paramsEqual(active, resolved)) {
                    self.requested_params = null;
                    self.params_boundary_pending = false;
                    return;
                }
            }
            // With no accepted bytes there is no old-parameter block to
            // terminate, even when reset retained a parameter identity from a
            // prior stream. Match zlib by replacing the active parameters
            // immediately before the first input byte.
            if (self.total_input == 0) {
                try self.applyParams(resolved);
                return;
            }
            if (self.active_params) |active| {
                if (active.family == resolved.family and
                    active.params.strategy == resolved.params.strategy)
                {
                    try self.applyParams(resolved);
                    return;
                }
            }
            // Reserve the next exact change count before queuing a boundary.
            // Committing it later must not fail after publishing the old block.
            _ = try core.stream_count.addLocal(self.params_change_count, 1);
            self.requested_params = resolved;
            self.params_boundary_pending = true;
        }
        /// End and publish a non-final block without adding a sync-flush
        /// marker or aligning the bit stream. Match history remains available
        /// to later blocks.
        pub fn blockFlush(self: *Self) void {
            if (self.finishing or self.done or self.flush_mode != .none) return;
            self.priming_closed = true;
            self.flush_mode = .block;
        }
        /// Publish all accepted input and append zlib's ten-bit empty fixed
        /// block without byte-aligning the stream. Match history is retained.
        pub fn partialFlush(self: *Self) void {
            if (self.finishing or self.done or self.flush_mode == .sync or
                self.flush_mode == .full or self.flush_boundary == .sync)
                return;
            self.priming_closed = true;
            if (self.flush_boundary != .partial) self.flush_mode = .partial;
        }
        pub fn flush(self: *Self) void {
            if (self.finishing or self.done or self.flush_mode == .sync or self.flush_mode == .full) return;
            self.priming_closed = true;
            if (self.flush_boundary != .sync) self.flush_mode = .sync;
        }
        pub fn fullFlush(self: *Self) void {
            if (self.finishing or self.done or self.flush_mode == .full) return;
            self.priming_closed = true;
            if (self.flush_boundary == .sync) {
                // A completed sync boundary can be upgraded in place: its wire
                // marker is identical to full flush, so only match history
                // changes. If the marker is still pending, retain the request
                // until all of that output has drained.
                self.resetMatchHistory();
                if (self.flush_mode == .sync) self.flush_mode = .full;
                return;
            }
            self.flush_mode = .full;
        }
        pub fn finish(self: *Self) void {
            self.finishing = true;
        }

        /// Side-effect-free admission for outer wrappers that must reject
        /// invalid input before publishing their header or pending bytes.
        pub fn validateInput(self: *const Self, input_len: usize) Error!void {
            return self.validateInputWithWindowLimit(input_len, self.window_limit);
        }

        /// Validate a wrapper's proposed cap before binding it, so a Count or
        /// configuration error cannot trim owned history or invalidate indexes.
        pub fn validateInputWithWindowLimit(self: *const Self, input_len: usize, limit: usize) Error!void {
            if (self.done) {
                if (input_len != 0) return error.TrailingData;
                return;
            }
            const boundary_pending = self.managedParamsValid() and self.params_boundary_pending;
            if ((self.finishing or self.flush_mode != .none or boundary_pending) and input_len != 0)
                return error.TrailingData;
            _ = try self.blockTarget();
            _ = try maxBufferedInput(self.options);
            const offered_total = try core.stream_count.addLocal(self.total_input, input_len);
            if (offered_total > self.options.max_input_len) return error.OutputLimitExceeded;
            if (self.expected_input_len) |expected| {
                if (expected > self.options.max_input_len) return error.OutputLimitExceeded;
                if (offered_total > expected or (self.finishing and offered_total != expected))
                    return error.SizeMismatch;
            }
            if (boundary_pending)
                _ = try core.stream_count.addLocal(self.params_change_count, 1);
            try self.validateMatchInput(input_len, limit);
        }

        /// Side-effect-free output admission for wrappers that must validate
        /// their raw scratch drain before rebinding history or publishing bytes.
        pub fn validateOutput(self: *const Self, input_len: usize, output_len: usize) Error!void {
            // Bound all drains together, so a later block cannot overflow
            // after earlier bytes or input have already been committed.
            if (output_len != 0 and self.total_output == std.math.maxInt(core.StreamCount)) {
                const will_publish = input_len != 0 or self.rsync_boundary_pending or (self.finishing and !self.final_written) or
                    (self.managedParamsValid() and self.params_boundary_pending and self.plain.items.len != 0) or
                    (self.flush_mode != .none and
                        (self.plain.items.len != 0 or
                            (self.flush_mode == .partial and self.flush_boundary == .none) or
                            ((self.flush_mode == .sync or self.flush_mode == .full) and self.flush_boundary != .sync)));
                if (self.pending_offset != self.pending.items.len or will_publish)
                    return error.IntegerOverflow;
            }
        }

        pub fn step(self: *Self, input: []const u8, output: []u8) Error!core.StepResult {
            return self.stepImpl(true, false, input, output) catch |err|
                return self.resources.mapError(err);
        }

        /// Recoverable failures carry the prefix actually consumed or delivered
        /// by this call. Only resend its unconsumed input and retain its output.
        pub fn stepDetailed(self: *Self, input: []const u8, output: []u8) StepOutcome {
            return self.stepOutcome(true, false, input, output);
        }

        /// Format adapters share one outer resource operation with the raw core.
        pub fn stepScopedDetailed(self: *Self, input: []const u8, output: []u8) StepOutcome {
            return self.stepOutcome(false, false, input, output);
        }
        // The adapter calls this only after its complete caller-window borrow
        // gate, offered-input validation and resource admission, and after its
        // own direct drain of a pending suffix that fills the window. The
        // suffixes it passes remain inside those spans. Reuse is local to this
        // call, with no caller-visible token or flag.
        fn stepWrapperScopedDetailed(wrapper: anytype, input: []const u8, output: []u8) StepOutcome {
            const self: *Self = &wrapper.raw;
            const reuse_aliases = self.resources.leaseHandle() == null and
                self.options.compression.max_total_working_memory == null and
                self.options.compression.memory_profile == null and
                wrapper.options.raw.compression.max_total_working_memory == null and
                wrapper.options.raw.compression.memory_profile == null and
                !shared_budget.isTracked(self.allocator) and
                !shared_budget.isTracked(wrapper.allocator);
            if (reuse_aliases) return self.stepOutcome(false, true, input, output);
            return self.stepOutcome(false, false, input, output);
        }
        fn stepOutcome(self: *Self, comptime managed: bool, comptime reuse_wrapper_aliases: bool, input: []const u8, output: []u8) StepOutcome {
            const before_input = self.total_input;
            const before_output = self.total_output;
            const value = self.stepImpl(managed, reuse_wrapper_aliases, input, output) catch |err| return .{ .failure = .{
                .err = self.resources.mapError(err),
                .progress = .{ .input_read = @intCast(self.total_input - before_input), .output_written = @intCast(self.total_output - before_output) },
            } };
            return .{ .result = value };
        }

        fn stepImpl(self: *Self, comptime managed: bool, comptime reuse_wrapper_aliases: bool, input: []const u8, output: []u8) Error!core.StepResult {
            if (self.done) {
                if (input.len != 0) return error.TrailingData;
                const policy = resource_budget.Policy.fromCompression(self.options.compression);
                if (managed and !self.resources.untracked(self.allocator, policy)) {
                    try step_borrows.validate(self, input, output);
                    try self.admitResources(input, output);
                }
                if (!managed) {
                    if (!policy.eql(self.resources.applied) or
                        ((policy.limit != null or policy.profile != null or @import("../../../io/requested_heap_budget.zig").isTracked(self.allocator)) and
                            self.resources.leaseHandle() == null)) return error.InvalidBlockPlan;
                    try self.resources.beforePublish();
                }
                return .{ .status = .done };
            }
            try self.validateInput(input.len);
            const base_block_target = try self.blockTarget();
            try self.validateOutput(input.len, output.len);
            const output_limit = core.stream_count.bounded(std.math.maxInt(core.StreamCount) - self.total_output, output.len);
            if (!reuse_wrapper_aliases)
                try step_borrows.validate(self, input, output[0..output_limit]);
            if (managed) {
                try self.admitResources(input, output[0..output_limit]);
            } else {
                // The adapter admitted this call. A default untracked stream
                // has no ledger or profile to re-check before new work.
                const policy = resource_budget.Policy.fromCompression(self.options.compression);
                if (!self.resources.untracked(self.allocator, policy)) {
                    if (!policy.eql(self.resources.applied) or
                        ((policy.limit != null or policy.profile != null or @import("../../../io/requested_heap_budget.zig").isTracked(self.allocator)) and
                            self.resources.leaseHandle() == null)) return error.InvalidBlockPlan;
                    try step_borrows.validateProfile(self, policy.profile, input, output[0..output_limit]);
                    const lease = self.resources.leaseHandle();
                    if (lease != null and !lease.?.coordinator)
                        try step_borrows.validateProfile(self, step_borrows.inheritedProfile(self.allocationAllocator()), input, output[0..output_limit]);
                    try self.resources.beforePublish();
                }
            }
            self.syncExternallyModifiedCompression();
            self.trimHistoryToWindowLimit();

            var input_read: usize = 0;
            var output_written: usize = 0;
            while (true) {
                const available = self.pendingOutputLen();
                if (available != 0) {
                    const n = @min(output_limit - output_written, available);
                    if (n == 0) return result(input_read, output_written, .need_output);
                    const bytes = try wire_output.consume(self, n);
                    @memcpy(output[output_written..][0..n], bytes);
                    output_written += n;
                    if (n != available) return result(input_read, output_written, .need_output);
                    if (output_written == output_limit and output.len != 0) return result(input_read, output_written, .need_output);
                }

                // Unlike a requested flush, an automatic cut must accept
                // a retry with the unconsumed input suffix after backpressure.
                if (self.rsync_boundary_pending) {
                    if (self.plain.items.len != 0) {
                        try self.writeDataBlock(false);
                        continue;
                    }
                    try Codec.writeSyncFlush(self.allocationAllocator(), &self.pending, &self.state);
                    self.resetMatchHistory();
                    self.flush_boundary = .sync;
                    self.rsync_boundary_pending = false;
                    continue;
                }

                if (self.params_boundary_pending) {
                    if (self.plain.items.len != 0)
                        try self.writeDataBlock(false);
                    const requested = self.requested_params orelse unreachable;
                    try self.applyParams(requested);
                    continue;
                }

                const block_target = self.activeBlockTarget(base_block_target);
                const block_capacity = std.math.add(usize, block_target, self.options.lookahead_len) catch return error.IntegerOverflow;
                const room = if (self.plain.items.len < block_capacity)
                    block_capacity - self.plain.items.len
                else
                    0;
                if (self.canWriteDirectBlock(input[input_read..], base_block_target, block_capacity)) {
                    // The complete non-final block already lives contiguously
                    // in caller input. Plan and emit it in place instead of
                    // copying it into `plain`; retainHistory copies the owned
                    // window before this call returns. Low-entropy prefixes
                    // still take the buffered coalescing path.
                    const block = input[input_read..][0..block_capacity];
                    const total_input = try core.stream_count.addLocal(self.total_input, block.len);
                    try self.writeDirectBlock(block);
                    self.flush_boundary = .none;
                    input_read += block.len;
                    self.total_input = total_input;
                    continue;
                }
                const offered = input[input_read..][0..@min(room, input.len - input_read)];
                if (offered.len != 0) {
                    const scan = if (self.options.rsyncable)
                        content_boundary.scan(self.rsync_hash, self.plain.items.len, block_target, offered)
                    else
                        content_boundary.Scan{ .take = offered.len };
                    const total_input = try core.stream_count.addLocal(self.total_input, scan.take);
                    try self.plain.appendSlice(self.allocationAllocator(), offered[0..scan.take]);
                    self.flush_boundary = .none;
                    input_read += scan.take;
                    self.total_input = total_input;
                    if (self.options.rsyncable) {
                        self.rsync_hash = scan.hash;
                        self.rsync_boundary_pending = scan.boundary;
                        if (scan.boundary) continue;
                    }
                }
                const active_capacity = std.math.add(usize, self.activeBlockTarget(base_block_target), self.options.lookahead_len) catch return error.IntegerOverflow;
                if (self.plain.items.len >= active_capacity and
                    (input_read < input.len or self.options.lookahead_len != 0))
                {
                    try self.writeDataBlock(false);
                    continue;
                }
                if (self.flush_mode != .none) {
                    if (self.plain.items.len != 0) {
                        try self.writeDataBlock(false);
                        continue;
                    }
                    if (self.flush_mode == .block) {
                        self.flush_mode = .none;
                        continue;
                    }
                    if (self.flush_mode == .partial) {
                        if (self.flush_boundary == .none) {
                            try Codec.writePartialFlush(self.allocationAllocator(), &self.pending, &self.state);
                            self.flush_boundary = .partial;
                            continue;
                        }
                        self.flush_mode = .none;
                        continue;
                    }
                    if (self.flush_boundary != .sync) {
                        try Codec.writeSyncFlush(self.allocationAllocator(), &self.pending, &self.state);
                        self.flush_boundary = .sync;
                        if (self.flush_mode == .full) self.resetMatchHistory();
                        continue;
                    }
                    self.flush_mode = .none;
                    continue;
                }
                if (self.finishing and !self.final_written) {
                    if (self.expected_input_len) |expected| {
                        if (self.total_input != expected) return error.SizeMismatch;
                    }
                    // The final block is committed independently of its byte
                    // alignment. A failed tail allocation must resume that
                    // alignment without writing another BFINAL block.
                    if (!self.final_block_written) {
                        try self.writeDataBlock(true);
                        self.final_block_written = true;
                    }
                    try Codec.finishState(self.allocationAllocator(), &self.pending, &self.state);
                    self.final_written = true;
                    continue;
                }
                if (self.finishing) {
                    self.done = true;
                    return result(input_read, output_written, .done);
                }
                return result(input_read, output_written, .need_input);
            }
        }

        fn canWriteDirectBlock(self: *Self, input: []const u8, base_target: usize, block_capacity: usize) bool {
            if (self.plain.items.len != 0 or
                self.options.rsyncable or
                self.options.adaptive_blocks or
                self.options.lookahead_len != 0 or
                block_capacity != base_target or
                input.len <= block_capacity) return false;
            if (self.options.low_entropy_block_len == 0) return true;
            if (uniqueByteCount(input[0..block_capacity]) > 4) return true;
            self.low_entropy_expanded = true;
            return false;
        }

        fn writeDirectBlock(self: *Self, block: []const u8) Error!void {
            try self.match_finder.validateAdvance(block.len, self.effectiveHistoryLen());
            try self.prepareHistory();
            if (self.stored_only)
                try Codec.writeStoredOnlyBlock(self.allocationAllocator(), &self.pending, &self.state, &self.match_finder, block, self.history.items, false)
            else
                try Codec.writeBlock(self.allocationAllocator(), &self.pending, &self.state, &self.match_finder, &self.plan_tokens, block, self.history.items, false, self.effectiveCompression());
            self.retainHistory(block);
        }

        fn writeDataBlock(self: *Self, final: bool) Error!void {
            try self.match_finder.validateAdvance(self.plain.items.len, self.effectiveHistoryLen());
            try self.prepareHistory();
            const selected_len = if (self.stored_only)
                self.plain.items.len
            else if (!final and self.flush_mode == .none and !self.params_boundary_pending and self.options.lookahead_len != 0)
                try Codec.chooseLookaheadLen(
                    self.allocationAllocator(),
                    self.plain.items,
                    self.history.items,
                    self.plain.items.len - self.options.lookahead_len,
                    self.effectiveCompression(),
                )
            else if (self.options.adaptive_blocks and !final and self.flush_mode == .none and !self.params_boundary_pending)
                try Codec.chooseBlockLen(self.allocationAllocator(), self.plain.items, self.effectiveCompression())
            else
                self.plain.items.len;
            if ((selected_len == 0 and !(final and self.plain.items.len == 0)) or selected_len > self.plain.items.len) return error.InvalidBlockPlan;
            const block = self.plain.items[0..selected_len];
            if (self.stored_only)
                try Codec.writeStoredOnlyBlock(self.allocationAllocator(), &self.pending, &self.state, &self.match_finder, block, self.history.items, final)
            else
                try Codec.writeBlock(self.allocationAllocator(), &self.pending, &self.state, &self.match_finder, &self.plan_tokens, block, self.history.items, final, self.effectiveCompression());
            self.retainHistory(block);
            self.low_entropy_expanded = false;
            if (selected_len == self.plain.items.len) {
                self.plain.clearRetainingCapacity();
            } else {
                std.mem.copyForwards(u8, self.plain.items[0 .. self.plain.items.len - selected_len], self.plain.items[selected_len..]);
                self.plain.items.len -= selected_len;
            }
        }
        fn prepareHistory(self: *Self) Error!void {
            const limit = self.effectiveWindowLimit();
            try self.history.ensureTotalCapacity(self.allocationAllocator(), limit);
            self.seedDeferredHistory(limit);
        }
        fn seedDeferredHistory(self: *Self, limit: usize) void {
            if (self.history.items.len == 0 and self.dictionary_available and self.dictionary.len != 0) {
                const keep = @min(self.dictionary.len, limit);
                self.history.appendSliceAssumeCapacity(self.dictionary[self.dictionary.len - keep ..]);
            }
        }
        fn effectiveHistoryLen(self: *const Self) usize {
            return self.effectiveHistoryLenWithWindowLimit(self.window_limit);
        }
        fn effectiveHistoryLenWithWindowLimit(self: *const Self, limit: usize) usize {
            const cap = @min(limit, Codec.history_len);
            if (self.history.items.len == 0 and self.dictionary_available)
                return @min(self.dictionary.len, cap);
            return @min(self.history.items.len, cap);
        }
        fn effectiveWindowLimit(self: *const Self) usize {
            return @min(self.window_limit, Codec.history_len);
        }
        fn effectiveCompression(self: *const Self) Codec.CompressionOptions {
            var options = codingOptions(self.options.compression);
            options.lz77_options.window_len = @min(options.lz77_options.window_len, self.effectiveWindowLimit());
            return options;
        }
        fn trimHistoryToWindowLimit(self: *Self) void {
            const limit = self.effectiveWindowLimit();
            if (self.history.items.len > limit) {
                const start = self.history.items.len - limit;
                std.mem.copyForwards(u8, self.history.items[0..limit], self.history.items[start..]);
                self.history.items.len = limit;
            }
            if (limit < self.retained_window_limit) {
                // The next indexed parse reseeds from the retained suffix,
                // preserving its absolute stream position across the resize.
                self.match_finder.observeUnindexedBlock(0, self.history.items.len) catch unreachable;
            }
            self.retained_window_limit = limit;
        }
        fn validateMatchInput(self: *const Self, input_len: usize, limit: usize) Error!void {
            // Input accepted into `plain` still needs an absolute match
            // position when its block is published. Include the initial
            // dictionary prefix before accepting it, keeping this logical sum
            // wide even when caller input and retained bytes exceed usize
            // together.
            const base = @max(self.match_finder.absolute_position, core.stream_count.fromLocal(self.effectiveHistoryLenWithWindowLimit(limit)));
            const buffered_end = try core.stream_count.addLocal(base, self.plain.items.len);
            _ = try core.stream_count.addLocal(buffered_end, input_len);
        }
        fn resetMatchHistory(self: *Self) void {
            self.history.clearRetainingCapacity();
            self.match_finder.reset();
            self.dictionary_available = false;
        }
        fn retainHistory(self: *Self, block: []const u8) void {
            const limit = self.effectiveWindowLimit();
            if (block.len >= limit) {
                self.history.clearRetainingCapacity();
                self.history.appendSliceAssumeCapacity(block[block.len - limit ..]);
            } else {
                const keep = @min(self.history.items.len, limit - block.len);
                const start = self.history.items.len - keep;
                std.mem.copyForwards(u8, self.history.items[0..keep], self.history.items[start..]);
                self.history.items.len = keep;
                self.history.appendSliceAssumeCapacity(block);
            }
        }
        fn applyParams(self: *Self, params: Codec.ResolvedParams) error{IntegerOverflow}!void {
            const change_count = try core.stream_count.addLocal(self.params_change_count, 1);
            const limit = self.options.compression.max_total_working_memory;
            const profile = self.options.compression.memory_profile;
            self.options.compression = params.compression;
            self.options.compression.max_total_working_memory = limit;
            self.options.compression.memory_profile = profile;
            self.active_params = params;
            self.requested_params = null;
            self.params_boundary_pending = false;
            self.stored_only = params.stored_only;
            self.params_change_count = change_count;
        }
        fn managedParamsValid(self: *const Self) bool {
            const active = self.active_params orelse return true;
            return self.stored_only == active.stored_only and
                std.meta.eql(codingOptions(self.options.compression), codingOptions(active.compression));
        }
        fn codingOptions(compression: Codec.CompressionOptions) Codec.CompressionOptions {
            var coding = compression;
            coding.max_total_working_memory = null;
            coding.memory_profile = null;
            return coding;
        }
        fn syncExternallyModifiedCompression(self: *Self) void {
            if (self.managedParamsValid()) return;
            self.active_params = null;
            self.requested_params = null;
            self.params_boundary_pending = false;
            self.stored_only = false;
        }
        fn blockTarget(self: *const Self) Error!usize {
            return baseBlockTarget(self.options);
        }
        fn activeBlockTarget(self: *Self, base: usize) usize {
            const expanded = self.options.low_entropy_block_len;
            if (expanded == 0 or self.options.adaptive_blocks or self.options.lookahead_len != 0) return base;
            if (self.plain.items.len < base) return base;
            if (self.low_entropy_expanded) return expanded;
            // A 32 KiB prefix is enough to distinguish byte runs and tiny
            // alphabets from text/source without another parser or allocation.
            // Once expanded, retain that decision until the block is emitted.
            if (uniqueByteCount(self.plain.items[0..base]) > 4) return base;
            self.low_entropy_expanded = true;
            return expanded;
        }
        fn result(input_read: usize, output_written: usize, status: core.StepResult.Status) core.StepResult {
            return .{ .progress = .{ .input_read = input_read, .output_written = output_written }, .status = status };
        }

        fn baseBlockTarget(options: Options) Error!usize {
            if (options.rsyncable and (options.adaptive_blocks or
                options.low_entropy_block_len != 0 or options.lookahead_len != 0)) return error.InvalidBlockPlan;
            if (!options.adaptive_blocks) {
                if (options.block_len == 0) return error.InvalidBlockPlan;
                if (options.lookahead_len >= options.block_len) return error.InvalidBlockPlan;
                if (options.low_entropy_block_len != 0 and
                    options.low_entropy_block_len < options.block_len) return error.InvalidBlockPlan;
                return options.block_len;
            }
            const split = options.compression.split_options;
            if (split.min_block_len == 0 or split.max_block_len == 0 or
                split.min_block_len > split.max_block_len)
                return error.InvalidBlockPlan;
            if (options.lookahead_len >= split.max_block_len) return error.InvalidBlockPlan;
            return split.max_block_len;
        }
    };
}

fn paramsEqual(a: anytype, b: @TypeOf(a)) bool {
    return a.params.level == b.params.level and
        a.params.strategy == b.params.strategy;
}

fn uniqueByteCount(input: []const u8) usize {
    if (input.len != 0 and allBytesEqual(input, input[0])) return 1;
    var seen: [256]bool = @splat(false);
    var count: usize = 0;
    for (input) |byte| {
        if (!seen[byte]) {
            seen[byte] = true;
            count += 1;
            if (count > 4) break;
        }
    }
    return count;
}

fn allBytesEqual(input: []const u8, byte: u8) bool {
    // Long byte runs dominate low-entropy admission. Compare a cache-line half
    // at a time before the word/scalar tails instead of clearing and updating
    // the general 256-entry distinct-byte set for the common uniform case.
    const repeated: @Vector(32, u8) = @splat(byte);
    var cursor: usize = 0;
    while (cursor + 32 <= input.len) : (cursor += 32) {
        const values: @Vector(32, u8) = input[cursor..][0..32].*;
        if (@as(u32, @bitCast(values == repeated)) != std.math.maxInt(u32)) return false;
    }
    while (cursor + 8 <= input.len) : (cursor += 8) {
        const value = std.mem.readInt(u64, input[cursor..][0..8], .little);
        if (value != @as(u64, byte) * 0x0101_0101_0101_0101) return false;
    }
    for (input[cursor..]) |value| if (value != byte) return false;
    return true;
}

test "saturated unique byte count handles uniform and mixed inputs" {
    try std.testing.expectEqual(@as(usize, 0), uniqueByteCount(""));
    try std.testing.expectEqual(@as(usize, 1), uniqueByteCount("aaaaaaaaaaaaaaaa"));
    try std.testing.expectEqual(@as(usize, 4), uniqueByteCount("abacabadabacaba"));
    try std.testing.expectEqual(@as(usize, 5), uniqueByteCount("abcdeeeeeeeeeeee"));

    var bytes: [97]u8 = @splat('x');
    for (0..bytes.len + 1) |len|
        try std.testing.expect(allBytesEqual(bytes[0..len], 'x'));
    for (&bytes) |*value| {
        value.* = 'y';
        try std.testing.expect(!allBytesEqual(&bytes, 'x'));
        try std.testing.expectEqual(@as(usize, 2), uniqueByteCount(&bytes));
        value.* = 'x';
    }
}
