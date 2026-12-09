//! Allocation-free semantic coverage diagnostic for hypothetical Brotli W10/W11
//! pair lookups. This never participates in production decoding or builds a LUT.
//! The caller supplies valid literal code lengths (0..15), keeps observed output
//! within its 256 MiB limit, and marks insert-run and literal-block boundaries.
const std = @import("std");
const prepared_dispatch = @import("../decoder/prepared_dispatch.zig");

pub const w10_bytes_per_tree: u64 = 4 * 1024;
pub const w11_bytes_per_tree: u64 = 8 * 1024;
pub const max_all_prepared_trees: u16 = 256;

/// The caller explicitly chooses the route set being studied. Scope never
/// changes or infers the actual dispatcher route recorded in the report.
pub const Scope = enum { inline_external, all_prepared };
pub const PairCountInterpretation = enum { abstract_greedy_two_code_potential };

pub const PairStats = struct {
    /// Greedy, non-overlapping two-symbol decodes and single-symbol fallbacks.
    /// Singles include zero-bit singleton literals on eligible meta-blocks.
    pairs: u64 = 0,
    singles: u64 = 0,
    /// Zero-bit literals cannot participate in pairs and break pending state.
    singleton_misses: u64 = 0,
    /// Failed greedy attempts containing at least one code longer than W.
    /// One long literal may affect two attempts, but consumes one single only.
    long_code_misses: u64 = 0,
    /// Failed greedy attempts with both codes <= W but their sum > W.
    wide_pair_misses: u64 = 0,
    /// Count each observed code longer than W once, independent of attempts.
    long_code_literals: u64 = 0,
    /// Hypothetical complete tree-set LUT payload, zero for ineligible records.
    /// This is a geometry estimate, not allocated or measured decoder memory.
    required_table_bytes: u64 = 0,
};

/// Pointer-free record suitable for direct JSON serialization. General literal
/// and run counters cover every route; W10/W11 counters cover eligible rows only.
pub const Stats = struct {
    meta_block_index: usize,
    route: prepared_dispatch.Route,
    scope: Scope = .inline_external,
    tree_count: u16,
    context_independent: bool,
    tree_limit: u16,
    eligible: bool,
    /// Counts use semantic code lengths, not the current executor's root table.
    /// Root-only table construction needs W-1 root bits to cover every pair of
    /// positive codes whose sum is <= W. W10 therefore fits a nine-bit root;
    /// W11 can include 10+1 and 1+10, which a nine-bit root cannot supply.
    /// Eligibility and table-byte estimates do not establish root feasibility.
    pair_count_interpretation: PairCountInterpretation = .abstract_greedy_two_code_potential,
    w10_minimum_root_bits: u5 = 9,
    w11_minimum_root_bits: u5 = 10,
    root_width_verified: bool = false,
    literal_symbols: u64 = 0,
    /// All literal symbols on eligible rows, including singleton fallbacks.
    eligible_literals: u64 = 0,
    code_length_histogram: [16]u64 = @splat(0),
    max_code_bits: u5 = 0,
    /// Nonempty insert runs and nonempty portions within one literal block.
    /// Empty boundary calls add neither. Zero-bit literals remain in these
    /// semantic runs/segments while independently breaking pending pairs.
    runs: u64 = 0,
    segments: u64 = 0,
    max_run_literals: u64 = 0,
    max_segment_literals: u64 = 0,
    w10: PairStats = .{},
    w11: PairStats = .{},
};

pub const Tracker = struct {
    stats: Stats,
    pending_w10: ?u5 = null,
    pending_w11: ?u5 = null,
    in_run: bool = false,
    run_literals: u64 = 0,
    segment_literals: u64 = 0,

    pub fn init(meta_index: usize, route: prepared_dispatch.Route, tree_count: u16, context_independent: bool, tree_limit: u16) Tracker {
        return initWithScope(meta_index, route, tree_count, context_independent, tree_limit, .inline_external);
    }

    pub fn initWithScope(meta_index: usize, route: prepared_dispatch.Route, tree_count: u16, context_independent: bool, tree_limit: u16, scope: Scope) Tracker {
        const selected_route = switch (scope) {
            .inline_external => switch (route) {
                .single_external_literal,
                .external_auxiliary_zero_postfix,
                .external_auxiliary_postfix,
                .external_generic,
                => true,
                else => false,
            },
            .all_prepared => switch (route) {
                .flat_literal_tail,
                .single_external_literal,
                .external_auxiliary_zero_postfix,
                .external_auxiliary_postfix,
                .external_generic,
                .wide9_literal,
                .paired_wide_literal,
                .wide10_generic_literal,
                .generic_prepared,
                => true,
                .small_generic => false,
            },
        };
        const geometry = scope == .inline_external or (tree_count <= max_all_prepared_trees and tree_limit <= max_all_prepared_trees);
        const eligible = selected_route and geometry and context_independent and tree_count != 0 and tree_count <= tree_limit;
        return .{ .stats = .{
            .meta_block_index = meta_index,
            .route = route,
            .scope = scope,
            .tree_count = tree_count,
            .context_independent = context_independent,
            .tree_limit = tree_limit,
            .eligible = eligible,
            .w10 = .{ .required_table_bytes = if (eligible) @as(u64, tree_count) * w10_bytes_per_tree else 0 },
            .w11 = .{ .required_table_bytes = if (eligible) @as(u64, tree_count) * w11_bytes_per_tree else 0 },
        } };
    }

    /// Also ends an unfinished previous run, preventing a pair across copies.
    pub fn beginRun(self: *Tracker) void {
        self.endRun();
        self.in_run = true;
    }

    pub fn endRun(self: *Tracker) void {
        self.flush();
        self.in_run = false;
        self.run_literals = 0;
        self.segment_literals = 0;
    }

    /// A literal-block switch splits pair eligibility, but not the insert run.
    pub fn splitBlock(self: *Tracker) void {
        self.flush();
        self.segment_literals = 0;
    }

    /// Observing outside a run begins one implicitly. Valid code lengths come
    /// from the already-parsed Huffman tree; zero denotes a singleton tree.
    pub fn observe(self: *Tracker, code_bits: u5) void {
        std.debug.assert(code_bits <= 15);
        if (!self.in_run) self.beginRun();
        if (self.run_literals == 0) self.stats.runs += 1;
        if (self.segment_literals == 0) self.stats.segments += 1;
        self.run_literals += 1;
        self.segment_literals += 1;
        self.stats.max_run_literals = @max(self.stats.max_run_literals, self.run_literals);
        self.stats.max_segment_literals = @max(self.stats.max_segment_literals, self.segment_literals);
        self.stats.literal_symbols += 1;
        self.stats.code_length_histogram[code_bits] += 1;
        self.stats.max_code_bits = @max(self.stats.max_code_bits, code_bits);
        if (!self.stats.eligible) return;
        self.stats.eligible_literals += 1;
        observeWidth(10, &self.stats.w10, &self.pending_w10, code_bits);
        observeWidth(11, &self.stats.w11, &self.pending_w11, code_bits);
    }

    /// Drain odd tails and return a value snapshot. Repeated finish calls are
    /// idempotent; observing again subsequently begins another semantic run.
    pub fn finish(self: *Tracker) Stats {
        self.endRun();
        std.debug.assert(2 * self.stats.w10.pairs + self.stats.w10.singles == self.stats.eligible_literals);
        std.debug.assert(2 * self.stats.w11.pairs + self.stats.w11.singles == self.stats.eligible_literals);
        return self.stats;
    }

    fn flush(self: *Tracker) void {
        flushWidth(&self.stats.w10, &self.pending_w10);
        flushWidth(&self.stats.w11, &self.pending_w11);
    }
};

fn flushWidth(stats: *PairStats, pending: *?u5) void {
    if (pending.* != null) stats.singles += 1;
    pending.* = null;
}

fn observeWidth(comptime width: u5, stats: *PairStats, pending: *?u5, bits: u5) void {
    if (bits == 0) {
        flushWidth(stats, pending);
        stats.singles += 1;
        stats.singleton_misses += 1;
        return;
    }
    if (bits > width) stats.long_code_literals += 1;
    if (pending.*) |previous| {
        if (@as(u8, previous) + bits <= width) {
            stats.pairs += 1;
            pending.* = null;
            return;
        }
        // The failed lookup consumes only the previous literal. Keep current
        // as the next lookup's first literal instead of counting overlapping
        // adjacent pairs or discarding a possible current/next success.
        stats.singles += 1;
        if (previous > width or bits > width) {
            stats.long_code_misses += 1;
        } else stats.wide_pair_misses += 1;
    }
    pending.* = bits;
}

test {
    _ = @import("literal_pairs_tests.zig");
}
