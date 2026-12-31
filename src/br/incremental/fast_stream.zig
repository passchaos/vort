//! High-throughput incremental Brotli payload tables and burst decoder.
//!
//! Uses the same 1-pass 2-level fused lookup tables (`LitEntry`, `CmdEntry`,
//! `DistEntry`, `SymEntry`, `BlenEntry`) and register-resident branchless
//! refill as `fast_decode.zig`, while storing only pool-relative `u32` offsets
//! so `IncrementalCopyStreamDecoder` remains 100% move-safe and zero-heap.

const std = @import("std");
const core = @import("../../core.zig");
const fast = @import("../fast_decode.zig");
const literal_context = @import("../encoder/literal_context.zig");
const static_dictionary = @import("../static_dictionary.zig");
const shared_dictionary = @import("../shared_dictionary.zig");
const match_copy = @import("../match_copy.zig");

pub const LitEntry = fast.LitEntry;
pub const LitX2Entry = fast.LitX2Entry;
pub const CmdEntry = fast.CmdEntry;
pub const DistEntry = fast.DistEntry;
pub const SymEntry = fast.SymEntry;
pub const BlenEntry = fast.BlenEntry;

const normal_lit_root_bits: u4 = 9;
const normal_cmd_root_bits: u4 = 9;
const normal_dist_root_bits: u4 = 8;
const compact_lit_root_bits: u4 = 8;
const compact_cmd_root_bits: u4 = 6;
const compact_dist_root_bits: u4 = 6;

const x2_size = fast.x2_size;
const x2_mask = fast.x2_mask;
const safe_tail_guard = fast.safe_tail_guard;

pub const SavedBlockState = struct {
    current_type: u16,
    previous_type: u16,
    remaining: usize,
};

pub const Command = struct {
    insert_len: usize,
    copy_len: usize,
    implicit_last_distance: bool,
};

pub const DecodedDistance = struct {
    distance: usize,
    update_ring: bool,
};

pub const BurstStatus = enum {
    /// Burst paused cleanly at command boundary (near input tail, output full, or meta-block end).
    command_boundary,
    /// Burst filled output mid-literal-run; caller transitions to `.literals`.
    paused_literals,
    /// Burst filled output mid-history-copy; caller transitions to `.copy`.
    paused_copy,
    /// Out-of-window dictionary reference requires `beginCopy` handoff (chunk boundary or serialized/compound).
    handoff_dict,
    /// History ring smaller than protocol window cannot satisfy match distance.
    history_capacity_exceeded,
};

pub const BurstOutcome = struct {
    status: BurstStatus,
    emitted: usize,
    pending_literals: usize = 0,
    pending_copy: usize = 0,
    copy_distance: usize = 0,
    implicit_last_distance: bool = false,
    update_ring: bool = false,
};

pub const FastStreamTables = struct {
    sym_pool: [4096]SymEntry = undefined,
    blen_pool: [1536]BlenEntry = undefined,
    lit_pool: [192 * 1024]LitEntry = undefined,
    cmd_pool: [56 * 1024]CmdEntry = undefined,
    dist_pool: [32 * 1024]DistEntry = undefined,

    lit_offs: [256]u32 = undefined,
    cmd_offs: [256]u32 = undefined,
    dist_offs: [256]u32 = undefined,
    lit_modes: [256]u2 = undefined,
    lit_cmap: [256 * 64]u8 = undefined,
    dist_cmap: [256 * 4]u8 = undefined,

    lit_block: fast.BlockState = .{},
    cmd_block: fast.BlockState = .{},
    dist_block: fast.BlockState = .{},

    npostfix: u2 = 0,
    compact: bool = false,
    ndirect: u16 = 0,
    literal_tree_count: u16 = 0,
    distance_tree_count: u16 = 0,
    meta_block_len: u64 = 0,

    active_cmd_off: u32 = 0,
    active_dist_offs: [4]u32 = .{ 0, 0, 0, 0 },
    active_lit_mode: fast.LitDispatchMode = .trivial,
    active_lit_single: u8 = 0,
    active_lit_off: u32 = 0,
    active_lit_offs: [64]u32 = undefined,

    utf8_direct: [4][256]u32 = undefined,
    utf8_cached_bt: u16 = 0xffff,
    x2_tables: [8][x2_size]LitX2Entry = undefined,
    x2_tree_ids: [8]u16 = @splat(0xffff),
    x2_next_slot: u3 = 0,
    active_x2_slot: u3 = 0,

    pub fn parseHeader(
        self: *FastStreamTables,
        prefix: []const u8,
        bit_len: usize,
        decoded_len: u64,
        completed_trees: *usize,
    ) fast.FastError!usize {
        return self.parseHeaderImpl(false, prefix, bit_len, decoded_len, completed_trees);
    }

    pub fn parseHeaderCompact(
        self: *FastStreamTables,
        prefix: []const u8,
        bit_len: usize,
        decoded_len: u64,
        completed_trees: *usize,
    ) fast.FastError!usize {
        return self.parseHeaderImpl(true, prefix, bit_len, decoded_len, completed_trees);
    }

    fn parseHeaderImpl(
        self: *FastStreamTables,
        comptime force_compact: bool,
        prefix: []const u8,
        bit_len: usize,
        decoded_len: u64,
        completed_trees: *usize,
    ) fast.FastError!usize {
        var reader = fast.SafeBitReader.initBitLength(prefix, bit_len);

        self.lit_block = .{};
        self.cmd_block = .{};
        self.dist_block = .{};
        self.meta_block_len = decoded_len;
        self.utf8_cached_bt = 0xffff;
        self.x2_tree_ids = @splat(0xffff);
        self.x2_next_slot = 0;
        self.active_x2_slot = 0;

        var sym_used: usize = 0;
        var blen_used: usize = 0;
        var trees: usize = 0;

        inline for (.{ &self.lit_block, &self.cmd_block, &self.dist_block }) |blk_state| {
            const ntypes = try fast.readBlockTypeCount(&reader);
            if (ntypes > 256) return error.NeedFallback;
            blk_state.num_types = ntypes;
            if (ntypes > 1) {
                blk_state.type_off = try fast.readAndBuildTable(
                    SymEntry,
                    fast.sym_root_bits,
                    258,
                    @as(usize, ntypes) + 2,
                    &reader,
                    &self.sym_pool,
                    &sym_used,
                    {},
                    fast.makeSymDirect,
                    fast.makeSymLink,
                );
                blk_state.len_off = try fast.readAndBuildTable(
                    BlenEntry,
                    fast.blen_root_bits,
                    26,
                    26,
                    &reader,
                    &self.blen_pool,
                    &blen_used,
                    {},
                    fast.makeBlenDirect,
                    fast.makeBlenLink,
                );
                blk_state.remaining = try fast.decodeBlenSafe(self.blen_pool[blk_state.len_off..].ptr, &reader);
            }
        }

        const npostfix = try reader.readBits(u2, 2);
        const ndirect: u16 = @as(u16, try reader.readBits(u4, 4)) << npostfix;
        const dist_alpha: usize = 16 + @as(usize, ndirect) + (@as(usize, 48) << npostfix);
        const dist_ctx = fast.DistCtx{ .npostfix = npostfix, .ndirect = ndirect };
        self.npostfix = npostfix;
        self.ndirect = ndirect;

        for (0..self.lit_block.num_types) |i| {
            self.lit_modes[i] = try reader.readBits(u2, 2);
        }

        const ntrees_l = try fast.readBlockTypeCount(&reader);
        if (ntrees_l > 256) return error.NeedFallback;
        self.literal_tree_count = ntrees_l;
        try fast.readContextMap(&reader, self.lit_cmap[0 .. @as(usize, self.lit_block.num_types) * 64], ntrees_l);

        const ntrees_d = try fast.readBlockTypeCount(&reader);
        if (ntrees_d > 256) return error.NeedFallback;
        self.distance_tree_count = ntrees_d;
        try fast.readContextMap(&reader, self.dist_cmap[0 .. @as(usize, self.dist_block.num_types) * 4], ntrees_d);

        const trees_start_bit = reader.bitPosition();
        if (force_compact) {
            trees += try self.readTrees(compact_lit_root_bits, compact_cmd_root_bits, compact_dist_root_bits, &reader, ntrees_l, ntrees_d, dist_alpha, dist_ctx);
            self.compact = true;
        } else if (self.readTrees(normal_lit_root_bits, normal_cmd_root_bits, normal_dist_root_bits, &reader, ntrees_l, ntrees_d, dist_alpha, dist_ctx)) |t_count| {
            self.compact = false;
            trees += t_count;
        } else |err| switch (err) {
            error.NeedFallback => {
                reader.restoreBitPosition(trees_start_bit);
                trees += try self.readTrees(compact_lit_root_bits, compact_cmd_root_bits, compact_dist_root_bits, &reader, ntrees_l, ntrees_d, dist_alpha, dist_ctx);
                self.compact = true;
            },
            else => return err,
        }

        self.active_cmd_off = self.cmd_offs[0];
        self.refreshDistOffs(0);
        self.applyLitBlock(0);
        completed_trees.* = trees;
        return reader.bitPosition();
    }

    fn readTrees(
        self: *FastStreamTables,
        comptime lrb: u4,
        comptime crb: u4,
        comptime drb: u4,
        reader: *fast.SafeBitReader,
        ntrees_l: u16,
        ntrees_d: u16,
        dist_alpha: usize,
        dist_ctx: fast.DistCtx,
    ) fast.FastError!usize {
        var trees: usize = 0;
        var lit_used: usize = 0;
        for (0..ntrees_l) |t| {
            self.lit_offs[t] = try fast.readAndBuildTable(
                LitEntry,
                lrb,
                256,
                256,
                reader,
                &self.lit_pool,
                &lit_used,
                {},
                fast.makeLitDirect,
                fast.makeLitLink,
            );
            trees += 1;
        }

        var cmd_used: usize = 0;
        for (0..self.cmd_block.num_types) |t| {
            self.cmd_offs[t] = try fast.readAndBuildTable(
                CmdEntry,
                crb,
                704,
                704,
                reader,
                &self.cmd_pool,
                &cmd_used,
                {},
                fast.makeCmdDirect,
                fast.makeCmdLink,
            );
            trees += 1;
        }

        var dist_used: usize = 0;
        for (0..ntrees_d) |t| {
            self.dist_offs[t] = try fast.readAndBuildTable(
                DistEntry,
                drb,
                520,
                dist_alpha,
                reader,
                &self.dist_pool,
                &dist_used,
                dist_ctx,
                fast.makeDistDirect,
                fast.makeDistLink,
            );
            trees += 1;
        }
        return trees;
    }

    inline fn refreshDistOffs(self: *FastStreamTables, bt: u16) void {
        const drow = self.dist_cmap[@as(usize, bt) * 4 ..][0..4];
        inline for (0..4) |c| {
            self.active_dist_offs[c] = self.dist_offs[drow[c]];
        }
    }

    fn applyLitBlock(self: *FastStreamTables, bt: u16) void {
        const row = self.lit_cmap[@as(usize, bt) * 64 ..][0..64];
        const first = row[0];
        var trivial = true;
        for (row[1..]) |tid| {
            if (tid != first) {
                trivial = false;
                break;
            }
        }
        if (trivial) {
            const off = self.lit_offs[first];
            self.active_lit_off = off;
            const e0 = self.lit_pool[off];
            if ((e0 & 0xf) == 0) {
                self.active_lit_single = @truncate(e0 >> 8);
                self.active_lit_mode = .single_sym;
                return;
            }
            if (self.meta_block_len >= 8192 and self.lit_block.remaining >= 256) {
                var found: ?u3 = null;
                for (0..8) |slot| {
                    if (self.x2_tree_ids[slot] == first) {
                        found = @intCast(slot);
                        break;
                    }
                }
                if (found) |slot| {
                    self.active_x2_slot = slot;
                    self.active_lit_mode = .trivial_x2;
                    return;
                }
                const tree_ptr = self.lit_pool[off..].ptr;
                const build_x2 = if (self.compact)
                    fast.shouldBuildLitX2(compact_lit_root_bits, tree_ptr)
                else
                    fast.shouldBuildLitX2(normal_lit_root_bits, tree_ptr);
                if (self.lit_block.remaining >= 1024 and build_x2) {
                    const slot = self.x2_next_slot;
                    self.x2_next_slot +%= 1;
                    if (self.compact) {
                        fast.buildLitX2(compact_lit_root_bits, tree_ptr, &self.x2_tables[slot]);
                    } else {
                        fast.buildLitX2(normal_lit_root_bits, tree_ptr, &self.x2_tables[slot]);
                    }
                    self.x2_tree_ids[slot] = first;
                    self.active_x2_slot = slot;
                    self.active_lit_mode = .trivial_x2;
                    return;
                }
            }
            self.active_lit_mode = .trivial;
            return;
        }
        const m = self.lit_modes[bt];
        if (m == literal_context.mode_utf8 and self.lit_block.remaining >= 256) {
            if (self.utf8_cached_bt != bt) {
                var c_offs: [64]u32 = undefined;
                for (0..64) |c| c_offs[c] = self.lit_offs[row[c]];
                for (0..4) |p2c| {
                    for (0..256) |p1v| {
                        const ctx = literal_context.utf8_last_byte_table[p1v] | p2c;
                        self.utf8_direct[p2c][p1v] = c_offs[ctx];
                    }
                }
                self.utf8_cached_bt = bt;
            }
            self.active_lit_mode = .utf8_direct;
            return;
        }
        for (0..64) |c| self.active_lit_offs[c] = self.lit_offs[row[c]];
        self.active_lit_mode = switch (m) {
            literal_context.mode_lsb6 => .lsb6,
            literal_context.mode_msb6 => .msb6,
            literal_context.mode_utf8 => .utf8_ptr,
            literal_context.mode_signed => .signed_ptr,
        };
    }

    // ------------------------------------------------------------------------
    // Block State Checkpoint / Rollback for Progressive Reader Tail
    // ------------------------------------------------------------------------

    pub inline fn literalState(self: *const FastStreamTables) SavedBlockState {
        return .{ .current_type = self.lit_block.cur_type, .previous_type = self.lit_block.prev_type, .remaining = self.lit_block.remaining };
    }

    pub inline fn restoreLiteralState(self: *FastStreamTables, state: SavedBlockState) void {
        const changed = self.lit_block.cur_type != state.current_type;
        self.lit_block.cur_type = state.current_type;
        self.lit_block.prev_type = state.previous_type;
        self.lit_block.remaining = state.remaining;
        if (changed) self.applyLitBlock(state.current_type);
    }

    pub inline fn commandState(self: *const FastStreamTables) SavedBlockState {
        return .{ .current_type = self.cmd_block.cur_type, .previous_type = self.cmd_block.prev_type, .remaining = self.cmd_block.remaining };
    }

    pub inline fn restoreCommandState(self: *FastStreamTables, state: SavedBlockState) void {
        self.cmd_block.cur_type = state.current_type;
        self.cmd_block.prev_type = state.previous_type;
        self.cmd_block.remaining = state.remaining;
        self.active_cmd_off = self.cmd_offs[state.current_type];
    }

    pub inline fn distanceState(self: *const FastStreamTables) SavedBlockState {
        return .{ .current_type = self.dist_block.cur_type, .previous_type = self.dist_block.prev_type, .remaining = self.dist_block.remaining };
    }

    pub inline fn restoreDistanceState(self: *FastStreamTables, state: SavedBlockState) void {
        const changed = self.dist_block.cur_type != state.current_type;
        self.dist_block.cur_type = state.current_type;
        self.dist_block.prev_type = state.previous_type;
        self.dist_block.remaining = state.remaining;
        if (changed) self.refreshDistOffs(state.current_type);
    }

    pub inline fn dictionaryContext(self: *const FastStreamTables, p1: u8, p2: u8) usize {
        return literal_context.valueClustered(self.lit_modes[self.lit_block.cur_type], p1, p2);
    }

    // ------------------------------------------------------------------------
    // Progressive Single-Symbol Fallbacks (Chunk Boundary <32B Tail & 1B IO)
    // ------------------------------------------------------------------------

    inline fn decodeSymProg(table: [*]const SymEntry, reader: anytype) core.Error!u16 {
        const bits15: u16 = reader.peekBitsPadded(u16, 15);
        var e = table[bits15 & fast.sym_root_mask];
        if (e.bits > fast.sym_root_bits) {
            const sub_bits: u4 = @intCast(e.bits - fast.sym_root_bits);
            const sub_idx: usize = (bits15 >> fast.sym_root_bits) & ((@as(usize, 1) << sub_bits) - 1);
            e = table[@as(usize, e.sym) + sub_idx];
        }
        if (!reader.hasStagedBits(@intCast(e.bits))) return error.TruncatedFrame;
        if (e.bits != 0) reader.advanceBitsStagedAssumeAvailable(@intCast(e.bits));
        return e.sym;
    }

    inline fn decodeBlenProg(table: [*]const BlenEntry, reader: anytype) core.Error!usize {
        const bits15: u16 = reader.peekBitsPadded(u16, 15);
        var e = table[bits15 & fast.blen_root_mask];
        if (e.bits > fast.blen_root_bits) {
            const sub_bits: u4 = @intCast(e.bits - fast.blen_root_bits);
            const sub_idx: usize = (bits15 >> fast.blen_root_bits) & ((@as(usize, 1) << sub_bits) - 1);
            e = table[@as(usize, e.base) + sub_idx];
        }
        if (!reader.hasStagedBits(@intCast(e.bits))) return error.TruncatedFrame;
        if (e.bits != 0) reader.advanceBitsStagedAssumeAvailable(@intCast(e.bits));
        const extra = if (e.extra_bits == 0) 0 else try reader.readBits(usize, @intCast(e.extra_bits));
        return @as(usize, e.base) + extra;
    }

    pub fn readCommandProg(self: *FastStreamTables, reader: anytype) core.Error!Command {
        if (self.cmd_block.remaining == 0) {
            const code = try decodeSymProg(self.sym_pool[self.cmd_block.type_off..].ptr, reader);
            try self.cmd_block.nextType(code);
            self.cmd_block.remaining = try decodeBlenProg(self.blen_pool[self.cmd_block.len_off..].ptr, reader);
            self.active_cmd_off = self.cmd_offs[self.cmd_block.cur_type];
        }
        const tbl: [*]const CmdEntry = self.cmd_pool[self.active_cmd_off..].ptr;
        const crb: u4 = if (self.compact) compact_cmd_root_bits else normal_cmd_root_bits;
        const cmask: usize = (@as(usize, 1) << crb) - 1;
        const bits15: u16 = reader.peekBitsPadded(u16, 15);
        var ce = tbl[bits15 & cmask];
        if (ce.bits > crb) {
            const sub_bits: u4 = @intCast(ce.bits - crb);
            const sub_idx: usize = (bits15 >> crb) & ((@as(usize, 1) << sub_bits) - 1);
            ce = tbl[@as(usize, ce.ins_base) + sub_idx];
        }
        if (!reader.hasStagedBits(@intCast(ce.bits))) return error.TruncatedFrame;
        if (ce.bits != 0) reader.advanceBitsStagedAssumeAvailable(@intCast(ce.bits));
        const ins_extra = if (ce.ins_extra == 0) 0 else try reader.readBits(usize, @intCast(ce.ins_extra));
        const copy_extra = if (ce.copy_extra == 0) 0 else try reader.readBits(usize, @intCast(ce.copy_extra));
        self.cmd_block.remaining -= 1;
        return .{
            .insert_len = @as(usize, ce.ins_base) + ins_extra,
            .copy_len = @as(usize, ce.copy_base) + copy_extra,
            .implicit_last_distance = ce.dist_mode == 0,
        };
    }

    pub fn readLiteralProg(self: *FastStreamTables, reader: anytype, p1: u8, p2: u8) core.Error!u8 {
        if (self.lit_block.remaining == 0) {
            const code = try decodeSymProg(self.sym_pool[self.lit_block.type_off..].ptr, reader);
            try self.lit_block.nextType(code);
            self.lit_block.remaining = try decodeBlenProg(self.blen_pool[self.lit_block.len_off..].ptr, reader);
            self.applyLitBlock(self.lit_block.cur_type);
        }
        const tree: [*]const LitEntry = switch (self.active_lit_mode) {
            .single_sym => {
                self.lit_block.remaining -= 1;
                return self.active_lit_single;
            },
            .trivial, .trivial_x2 => self.lit_pool[self.active_lit_off..].ptr,
            else => blk: {
                const ctx = literal_context.valueClustered(self.lit_modes[self.lit_block.cur_type], p1, p2);
                const tid = self.lit_cmap[@as(usize, self.lit_block.cur_type) * 64 + ctx];
                break :blk self.lit_pool[self.lit_offs[tid]..].ptr;
            },
        };
        const lrb: u4 = if (self.compact) compact_lit_root_bits else normal_lit_root_bits;
        const lmask: usize = (@as(usize, 1) << lrb) - 1;
        const bits15: u16 = reader.peekBitsPadded(u16, 15);
        var e = tree[bits15 & lmask];
        var bits: u8 = @truncate(e);
        if (bits > lrb) {
            const sub_bits: u4 = @intCast((bits & 0xf) - lrb);
            const sub_idx: usize = (bits15 >> lrb) & ((@as(usize, 1) << sub_bits) - 1);
            e = tree[@as(usize, e >> 4) + sub_idx];
            bits = @truncate(e);
        }
        if (!reader.hasStagedBits(@intCast(bits))) return error.TruncatedFrame;
        if (bits != 0) reader.advanceBitsStagedAssumeAvailable(@intCast(bits));
        self.lit_block.remaining -= 1;
        return @truncate(e >> 8);
    }

    pub fn readDistanceProg(
        self: *FastStreamTables,
        reader: anytype,
        copy_len: usize,
        last_distances: *const [4]usize,
    ) core.Error!DecodedDistance {
        if (self.dist_block.remaining == 0) {
            const code = try decodeSymProg(self.sym_pool[self.dist_block.type_off..].ptr, reader);
            try self.dist_block.nextType(code);
            self.dist_block.remaining = try decodeBlenProg(self.blen_pool[self.dist_block.len_off..].ptr, reader);
            self.refreshDistOffs(self.dist_block.cur_type);
        }
        const ctx: usize = if (copy_len <= 4) copy_len - 2 else 3;
        const dtree: [*]const DistEntry = self.dist_pool[self.active_dist_offs[ctx]..].ptr;
        const drb: u4 = if (self.compact) compact_dist_root_bits else normal_dist_root_bits;
        const dmask: usize = (@as(usize, 1) << drb) - 1;
        const bits15: u16 = reader.peekBitsPadded(u16, 15);
        var de = dtree[bits15 & dmask];
        if (de.bits > drb) {
            const sub_bits: u4 = @intCast(de.bits - drb);
            const sub_idx: usize = (bits15 >> drb) & ((@as(usize, 1) << sub_bits) - 1);
            de = dtree[@as(usize, de.base) + sub_idx];
        }
        if (!reader.hasStagedBits(@intCast(de.bits))) return error.TruncatedFrame;
        if (de.bits != 0) reader.advanceBitsStagedAssumeAvailable(@intCast(de.bits));
        var distance: usize = undefined;
        var update_ring: bool = false;
        if (de.extra_bits < 0x80) {
            const extra = if (de.extra_bits == 0) 0 else try reader.readBits(usize, @intCast(de.extra_bits));
            distance = @as(usize, de.base) + (extra << self.npostfix);
            update_ring = true;
        } else {
            // In `last_distances`, index 3 is newest (slot 0), index 0 is oldest (slot 3).
            const base_d = last_distances[3 - de.slot];
            if (de.delta < 0) {
                const mag: usize = @intCast(-@as(i16, de.delta));
                if (base_d <= mag) return error.InvalidMatch;
                distance = base_d - mag;
            } else {
                distance = base_d + @as(usize, @intCast(de.delta));
            }
            update_ring = (de.extra_bits != 0x80);
        }
        self.dist_block.remaining -= 1;
        return .{ .distance = distance, .update_ring = update_ring };
    }

    // ------------------------------------------------------------------------
    // Register-Resident High-Throughput Streaming Burst Loop
    // ------------------------------------------------------------------------

    /// Decode commands, literals, distances, and matches directly into the
    /// contiguous ring slice `history[ring_pos .. ring_pos + burst_cap]`.
    /// Caller guarantees:
    /// - `staged_bit_count.* <= input_read.* * 8`
    /// - `burst_cap > 0` and `ring_pos + burst_cap <= history.len`
    /// - `burst_cap <= meta_block_remaining` and `burst_cap <= output_limit_remaining`
    pub inline fn stepBurst(
        self: *FastStreamTables,
        input: []const u8,
        input_read: *usize,
        staged_bits: *u128,
        staged_bit_count: *u8,
        stream_bits: *usize,
        history: []u8,
        ring_pos: usize,
        burst_cap: usize,
        start_total_output: u64,
        meta_block_decoded_len: u64,
        window_max_hist: usize,
        last_distances: *[4]usize,
        previous: *[2]u8,
        dict_total_size: usize,
        single_raw_dict: ?[]const u8,
        has_serialized_static: bool,
        entry_pending_literals: usize,
        entry_pending_copy: usize,
        entry_implicit_dist: bool,
    ) core.Error!BurstOutcome {
        if (self.compact) {
            @branchHint(.unlikely);
            return self.stepBurstImpl(
                compact_lit_root_bits,
                compact_cmd_root_bits,
                compact_dist_root_bits,
                input,
                input_read,
                staged_bits,
                staged_bit_count,
                stream_bits,
                history,
                ring_pos,
                burst_cap,
                start_total_output,
                meta_block_decoded_len,
                window_max_hist,
                last_distances,
                previous,
                dict_total_size,
                single_raw_dict,
                has_serialized_static,
                entry_pending_literals,
                entry_pending_copy,
                entry_implicit_dist,
            );
        }
        return self.stepBurstImpl(
            normal_lit_root_bits,
            normal_cmd_root_bits,
            normal_dist_root_bits,
            input,
            input_read,
            staged_bits,
            staged_bit_count,
            stream_bits,
            history,
            ring_pos,
            burst_cap,
            start_total_output,
            meta_block_decoded_len,
            window_max_hist,
            last_distances,
            previous,
            dict_total_size,
            single_raw_dict,
            has_serialized_static,
            entry_pending_literals,
            entry_pending_copy,
            entry_implicit_dist,
        );
    }

    noinline fn stepBurstImpl(
        self: *FastStreamTables,
        comptime lit_root_bits: u4,
        comptime cmd_root_bits: u4,
        comptime dist_root_bits: u4,
        input: []const u8,
        input_read: *usize,
        staged_bits: *u128,
        staged_bit_count: *u8,
        stream_bits: *usize,
        history: []u8,
        ring_pos: usize,
        burst_cap: usize,
        start_total_output: u64,
        meta_block_decoded_len: u64,
        window_max_hist: usize,
        last_distances: *[4]usize,
        previous: *[2]u8,
        dict_total_size: usize,
        single_raw_dict: ?[]const u8,
        has_serialized_static: bool,
        entry_pending_literals: usize,
        entry_pending_copy: usize,
        entry_implicit_dist: bool,
    ) core.Error!BurstOutcome {
        const cmd_root_mask: usize = (@as(usize, 1) << cmd_root_bits) - 1;
        const dist_root_mask: usize = (@as(usize, 1) << dist_root_bits) - 1;
        const start_bit_offset = input_read.* * 8 - @as(usize, staged_bit_count.*);
        const start_byte = start_bit_offset >> 3;
        if (input.len < safe_tail_guard or start_byte >= input.len - safe_tail_guard) {
            return .{ .status = .command_boundary, .emitted = 0 };
        }

        const ip_guard: [*]const u8 = input.ptr + (input.len - safe_tail_guard);
        var ip: [*]const u8 = input.ptr + start_byte;
        var consumed: usize = start_bit_offset & 7;
        var bit_buf: u64 = std.mem.readInt(u64, ip[0..8], .little) >> @as(u6, @intCast(consumed));

        var dist_rb = last_distances.*;
        var rb_idx: usize = 3;
        const burst_end = ring_pos + burst_cap;
        var op = ring_pos;
        const start_prev = previous.*;
        const npostfix = self.npostfix;
        const lpool: [*]const LitEntry = self.lit_pool[0..].ptr;
        const cpool: [*]const CmdEntry = self.cmd_pool[0..].ptr;
        const dpool: [*]const DistEntry = self.dist_pool[0..].ptr;

        // Hoist hot block counters & active table pointers into registers so
        // `history[op]` stores never force LLVM to reload through `self.*`.
        var cmd_rem: usize = self.cmd_block.remaining;
        var lit_rem: usize = self.lit_block.remaining;
        var dist_rem: usize = self.dist_block.remaining;
        var cmd_tbl: [*]const CmdEntry = cpool + self.active_cmd_off;
        var lit_mode = self.active_lit_mode;
        var lit_single = self.active_lit_single;
        var lit_tbl: [*]const LitEntry = lpool + self.active_lit_off;
        var x2_ptr: [*]const LitX2Entry = &self.x2_tables[self.active_x2_slot];

        defer {
            self.cmd_block.remaining = cmd_rem;
            self.lit_block.remaining = lit_rem;
            self.dist_block.remaining = dist_rem;
        }

        var resuming_lits = entry_pending_literals;
        var cur_copy_len = entry_pending_copy;
        var cur_dist_mode: u8 = if (entry_pending_literals == 0 or entry_implicit_dist or entry_pending_copy < 2)
            0
        else
            @intCast((if (entry_pending_copy <= 4) entry_pending_copy - 2 else 3) + 1);

        var outcome = BurstOutcome{ .status = .command_boundary, .emitted = 0 };

        burst: while (op < burst_end and @intFromPtr(ip) < @intFromPtr(ip_guard)) {
            var insert_len: usize = undefined;
            if (resuming_lits != 0) {
                insert_len = resuming_lits;
                resuming_lits = 0;
            } else {
                if (cmd_rem == 0) {
                    @branchHint(.unlikely);
                    const code = fast.decodeSymHot(self.sym_pool[self.cmd_block.type_off..].ptr, &ip, &bit_buf, &consumed);
                    self.cmd_block.nextType(code) catch |err| {
                        syncBack(input, ip, consumed, start_bit_offset, input_read, staged_bits, staged_bit_count, stream_bits, history, ring_pos, op, dist_rb, rb_idx, last_distances, previous);
                        return err;
                    };
                    cmd_rem = fast.decodeBlenHot(self.blen_pool[self.cmd_block.len_off..].ptr, &ip, &bit_buf, &consumed);
                    self.active_cmd_off = self.cmd_offs[self.cmd_block.cur_type];
                    cmd_tbl = cpool + self.active_cmd_off;
                    if (@intFromPtr(ip) >= @intFromPtr(ip_guard)) break :burst;
                }
                cmd_rem -= 1;

                fast.refillHot(&ip, &bit_buf, &consumed);
                var ce = cmd_tbl[@intCast(bit_buf & cmd_root_mask)];
                if (ce.bits > cmd_root_bits) {
                    @branchHint(.unlikely);
                    const sub_bits: u4 = @intCast(ce.bits - cmd_root_bits);
                    const sub_idx: usize = @intCast((bit_buf >> cmd_root_bits) & ((@as(u64, 1) << sub_bits) - 1));
                    ce = cmd_tbl[@as(usize, ce.ins_base) + sub_idx];
                }
                bit_buf >>= @as(u6, @truncate(ce.bits));
                consumed += ce.bits;

                const ins_eb: u6 = @intCast(ce.ins_extra);
                const copy_eb: u6 = @intCast(ce.copy_extra);
                const ins_extra: usize = @intCast(bit_buf & ((@as(u64, 1) << ins_eb) - 1));
                bit_buf >>= ins_eb;
                consumed += ins_eb;
                if (consumed >= 32) {
                    @branchHint(.unlikely);
                    fast.refillHot(&ip, &bit_buf, &consumed);
                }
                const copy_extra: usize = @intCast(bit_buf & ((@as(u64, 1) << copy_eb) - 1));
                bit_buf >>= copy_eb;
                consumed += copy_eb;

                insert_len = @as(usize, ce.ins_base) + ins_extra;
                cur_copy_len = @as(usize, ce.copy_base) + copy_extra;
                cur_dist_mode = ce.dist_mode;

                const meta_rem: u64 = meta_block_decoded_len - (start_total_output + (op - ring_pos));
                if (insert_len > meta_rem) {
                    syncBack(input, ip, consumed, start_bit_offset, input_read, staged_bits, staged_bit_count, stream_bits, history, ring_pos, op, dist_rb, rb_idx, last_distances, previous);
                    return error.CorruptFrame;
                }
            }

            // Decode literals up to `min(insert_len, burst_end - op)`.
            if (insert_len != 0) {
                var ins_rem = insert_len;
                while (ins_rem != 0) {
                    const out_room = burst_end - op;
                    if (out_room == 0) {
                        outcome = .{
                            .status = .paused_literals,
                            .emitted = op - ring_pos,
                            .pending_literals = ins_rem,
                            .pending_copy = cur_copy_len,
                            .implicit_last_distance = (cur_dist_mode == 0),
                        };
                        break :burst;
                    }
                    if (lit_rem == 0) {
                        @branchHint(.unlikely);
                        if (@intFromPtr(ip) >= @intFromPtr(ip_guard)) {
                            outcome = .{
                                .status = .paused_literals,
                                .emitted = op - ring_pos,
                                .pending_literals = ins_rem,
                                .pending_copy = cur_copy_len,
                                .implicit_last_distance = (cur_dist_mode == 0),
                            };
                            break :burst;
                        }
                        const code = fast.decodeSymHot(self.sym_pool[self.lit_block.type_off..].ptr, &ip, &bit_buf, &consumed);
                        self.lit_block.nextType(code) catch |err| {
                            syncBack(input, ip, consumed, start_bit_offset, input_read, staged_bits, staged_bit_count, stream_bits, history, ring_pos, op, dist_rb, rb_idx, last_distances, previous);
                            return err;
                        };
                        lit_rem = fast.decodeBlenHot(self.blen_pool[self.lit_block.len_off..].ptr, &ip, &bit_buf, &consumed);
                        self.lit_block.remaining = lit_rem;
                        self.applyLitBlock(self.lit_block.cur_type);
                        lit_mode = self.active_lit_mode;
                        lit_single = self.active_lit_single;
                        lit_tbl = lpool + self.active_lit_off;
                        x2_ptr = &self.x2_tables[self.active_x2_slot];
                    }
                    const chunk = @min(@min(ins_rem, lit_rem), out_room);
                    if (lit_mode == .single_sym) {
                        match_copy.fillByte(history[op..][0..chunk], lit_single);
                        op += chunk;
                        lit_rem -= chunk;
                        ins_rem -= chunk;
                        continue;
                    }
                    if (@intFromPtr(ip) >= @intFromPtr(ip_guard)) {
                        outcome = .{
                            .status = .paused_literals,
                            .emitted = op - ring_pos,
                            .pending_literals = ins_rem,
                            .pending_copy = cur_copy_len,
                            .implicit_last_distance = (cur_dist_mode == 0),
                        };
                        break :burst;
                    }
                    const avail_bytes = @intFromPtr(ip_guard) - @intFromPtr(ip);
                    const safe_lits = @min(chunk, avail_bytes >> 1);
                    if (safe_lits == 0) {
                        outcome = .{
                            .status = .paused_literals,
                            .emitted = op - ring_pos,
                            .pending_literals = ins_rem,
                            .pending_copy = cur_copy_len,
                            .implicit_last_distance = (cur_dist_mode == 0),
                        };
                        break :burst;
                    }

                    var dst = history.ptr + op;
                    switch (lit_mode) {
                        .single_sym => unreachable,
                        .trivial_x2 => {
                            fast.decodeTrivialX2Hot(lit_root_bits, x2_ptr, lit_tbl, dst, safe_lits, &ip, &bit_buf, &consumed);
                        },
                        .trivial => {
                            fast.decodeTrivialHot(lit_root_bits, lit_tbl, dst, safe_lits, &ip, &bit_buf, &consumed);
                        },
                        .utf8_direct => {
                            const em = op - ring_pos;
                            const p1: u8 = if (em >= 1) history[op - 1] else start_prev[1];
                            const p2: u8 = if (em >= 2) history[op - 2] else if (em == 1) start_prev[1] else start_prev[0];
                            fast.decodeUtf8DirectHot(lit_root_bits, lpool, &self.utf8_direct, dst, safe_lits, p1, p2, &ip, &bit_buf, &consumed);
                        },
                        .lsb6 => {
                            const em = op - ring_pos;
                            var p1: u8 = if (em >= 1) history[op - 1] else start_prev[1];
                            var rem = safe_lits;
                            while (rem >= 3) : (rem -= 3) {
                                fast.refillHot(&ip, &bit_buf, &consumed);
                                inline for (0..3) |k| {
                                    p1 = fast.decodeLitOneHot(lit_root_bits, lpool + self.active_lit_offs[p1 & 0x3f], &bit_buf, &consumed);
                                    dst[k] = p1;
                                }
                                dst += 3;
                            }
                            if (rem != 0) {
                                fast.refillHot(&ip, &bit_buf, &consumed);
                                while (rem != 0) : (rem -= 1) {
                                    p1 = fast.decodeLitOneHot(lit_root_bits, lpool + self.active_lit_offs[p1 & 0x3f], &bit_buf, &consumed);
                                    dst[0] = p1;
                                    dst += 1;
                                }
                            }
                        },
                        .msb6 => {
                            const em = op - ring_pos;
                            var p1: u8 = if (em >= 1) history[op - 1] else start_prev[1];
                            var rem = safe_lits;
                            while (rem >= 3) : (rem -= 3) {
                                fast.refillHot(&ip, &bit_buf, &consumed);
                                inline for (0..3) |k| {
                                    p1 = fast.decodeLitOneHot(lit_root_bits, lpool + self.active_lit_offs[p1 >> 2], &bit_buf, &consumed);
                                    dst[k] = p1;
                                }
                                dst += 3;
                            }
                            if (rem != 0) {
                                fast.refillHot(&ip, &bit_buf, &consumed);
                                while (rem != 0) : (rem -= 1) {
                                    p1 = fast.decodeLitOneHot(lit_root_bits, lpool + self.active_lit_offs[p1 >> 2], &bit_buf, &consumed);
                                    dst[0] = p1;
                                    dst += 1;
                                }
                            }
                        },
                        .utf8_ptr => {
                            const em = op - ring_pos;
                            var p1: u8 = if (em >= 1) history[op - 1] else start_prev[1];
                            const p2: u8 = if (em >= 2) history[op - 2] else if (em == 1) start_prev[1] else start_prev[0];
                            var p2_cls: usize = literal_context.utf8_second_last_byte_table[p2];
                            var rem = safe_lits;
                            while (rem >= 3) : (rem -= 3) {
                                fast.refillHot(&ip, &bit_buf, &consumed);
                                inline for (0..3) |k| {
                                    const ctx = literal_context.utf8_last_byte_table[p1] | p2_cls;
                                    p2_cls = literal_context.utf8_second_last_byte_table[p1];
                                    p1 = fast.decodeLitOneHot(lit_root_bits, lpool + self.active_lit_offs[ctx], &bit_buf, &consumed);
                                    dst[k] = p1;
                                }
                                dst += 3;
                            }
                            if (rem != 0) {
                                fast.refillHot(&ip, &bit_buf, &consumed);
                                while (rem != 0) : (rem -= 1) {
                                    const ctx = literal_context.utf8_last_byte_table[p1] | p2_cls;
                                    p2_cls = literal_context.utf8_second_last_byte_table[p1];
                                    p1 = fast.decodeLitOneHot(lit_root_bits, lpool + self.active_lit_offs[ctx], &bit_buf, &consumed);
                                    dst[0] = p1;
                                    dst += 1;
                                }
                            }
                        },
                        .signed_ptr => {
                            const em = op - ring_pos;
                            var p1: u8 = if (em >= 1) history[op - 1] else start_prev[1];
                            const p2: u8 = if (em >= 2) history[op - 2] else if (em == 1) start_prev[1] else start_prev[0];
                            var p2_bkt: usize = literal_context.signed_bucket_table[p2];
                            var rem = safe_lits;
                            while (rem >= 3) : (rem -= 3) {
                                fast.refillHot(&ip, &bit_buf, &consumed);
                                inline for (0..3) |k| {
                                    const b1 = literal_context.signed_bucket_table[p1];
                                    const ctx = (@as(usize, b1) << 3) | p2_bkt;
                                    p2_bkt = b1;
                                    p1 = fast.decodeLitOneHot(lit_root_bits, lpool + self.active_lit_offs[ctx], &bit_buf, &consumed);
                                    dst[k] = p1;
                                }
                                dst += 3;
                            }
                            if (rem != 0) {
                                fast.refillHot(&ip, &bit_buf, &consumed);
                                while (rem != 0) : (rem -= 1) {
                                    const b1 = literal_context.signed_bucket_table[p1];
                                    const ctx = (@as(usize, b1) << 3) | p2_bkt;
                                    p2_bkt = b1;
                                    p1 = fast.decodeLitOneHot(lit_root_bits, lpool + self.active_lit_offs[ctx], &bit_buf, &consumed);
                                    dst[0] = p1;
                                    dst += 1;
                                }
                            }
                        },
                    }
                    op += safe_lits;
                    lit_rem -= safe_lits;
                    ins_rem -= safe_lits;
                }

                // Final command ends right at meta-block end without a copy!
                if (start_total_output + (op - ring_pos) == meta_block_decoded_len) {
                    outcome = .{ .status = .command_boundary, .emitted = op - ring_pos };
                    break :burst;
                }
            }

            // Decode distance!
            var distance: usize = undefined;
            var update_ring = false;
            if (cur_dist_mode == 0) {
                distance = dist_rb[rb_idx & 3];
            } else {
                if (@intFromPtr(ip) >= @intFromPtr(ip_guard)) {
                    // Hand off to `.distance` phase cleanly!
                    outcome = .{
                        .status = .paused_literals,
                        .emitted = op - ring_pos,
                        .pending_literals = 0,
                        .pending_copy = cur_copy_len,
                        .implicit_last_distance = false,
                    };
                    break :burst;
                }
                if (dist_rem == 0) {
                    @branchHint(.unlikely);
                    const code = fast.decodeSymHot(self.sym_pool[self.dist_block.type_off..].ptr, &ip, &bit_buf, &consumed);
                    self.dist_block.nextType(code) catch |err| {
                        syncBack(input, ip, consumed, start_bit_offset, input_read, staged_bits, staged_bit_count, stream_bits, history, ring_pos, op, dist_rb, rb_idx, last_distances, previous);
                        return err;
                    };
                    dist_rem = fast.decodeBlenHot(self.blen_pool[self.dist_block.len_off..].ptr, &ip, &bit_buf, &consumed);
                    self.refreshDistOffs(self.dist_block.cur_type);
                    if (@intFromPtr(ip) >= @intFromPtr(ip_guard)) {
                        outcome = .{
                            .status = .paused_literals,
                            .emitted = op - ring_pos,
                            .pending_literals = 0,
                            .pending_copy = cur_copy_len,
                            .implicit_last_distance = false,
                        };
                        break :burst;
                    }
                }
                dist_rem -= 1;
                fast.refillHot(&ip, &bit_buf, &consumed);
                const dtree = dpool + self.active_dist_offs[cur_dist_mode - 1];
                var de = dtree[@intCast(bit_buf & dist_root_mask)];
                if (de.bits > dist_root_bits) {
                    @branchHint(.unlikely);
                    const sub_bits: u4 = @intCast(de.bits - dist_root_bits);
                    const sub_idx: usize = @intCast((bit_buf >> dist_root_bits) & ((@as(u64, 1) << sub_bits) - 1));
                    de = dtree[@as(usize, de.base) + sub_idx];
                }
                bit_buf >>= @as(u6, @truncate(de.bits));
                consumed += de.bits;
                if (de.extra_bits < 0x80) {
                    const eb: u6 = @intCast(de.extra_bits);
                    const extra: usize = @intCast(bit_buf & ((@as(u64, 1) << eb) - 1));
                    bit_buf >>= eb;
                    consumed += eb;
                    distance = @as(usize, de.base) + (extra << npostfix);
                    update_ring = true;
                } else {
                    const base_d = dist_rb[(rb_idx -% de.slot) & 3];
                    if (de.delta < 0) {
                        const mag: usize = @intCast(-@as(i16, de.delta));
                        if (base_d <= mag) {
                            syncBack(input, ip, consumed, start_bit_offset, input_read, staged_bits, staged_bit_count, stream_bits, history, ring_pos, op, dist_rb, rb_idx, last_distances, previous);
                            return error.InvalidMatch;
                        }
                        distance = base_d - mag;
                    } else {
                        distance = base_d + @as(usize, @intCast(de.delta));
                    }
                    update_ring = (de.extra_bits != 0x80);
                }
            }

            // Execute history copy or out-of-window dictionary copy!
            const cur_total = start_total_output + (op - ring_pos);
            const max_hist: usize = @intCast(@min(cur_total, @as(u64, window_max_hist)));
            const meta_rem: u64 = meta_block_decoded_len - cur_total;
            const out_room = burst_end - op;

            if (distance <= max_hist) {
                if (distance == 0) {
                    syncBack(input, ip, consumed, start_bit_offset, input_read, staged_bits, staged_bit_count, stream_bits, history, ring_pos, op, dist_rb, rb_idx, last_distances, previous);
                    return error.InvalidMatch;
                }
                if (cur_copy_len > meta_rem) {
                    syncBack(input, ip, consumed, start_bit_offset, input_read, staged_bits, staged_bit_count, stream_bits, history, ring_pos, op, dist_rb, rb_idx, last_distances, previous);
                    return error.CorruptFrame;
                }
                if (distance > history.len) {
                    outcome = .{ .status = .history_capacity_exceeded, .emitted = op - ring_pos };
                    break :burst;
                }
                if (update_ring) {
                    rb_idx +%= 1;
                    dist_rb[rb_idx & 3] = distance;
                }
                if (cur_copy_len <= out_room) {
                    if (distance <= op) {
                        match_copy.appendFast(history, &op, distance, cur_copy_len, burst_end);
                    } else {
                        appendRingWrapped(history, &op, distance, cur_copy_len);
                    }
                } else {
                    if (out_room != 0) {
                        if (distance <= op) {
                            match_copy.appendFast(history, &op, distance, out_room, burst_end);
                        } else {
                            appendRingWrapped(history, &op, distance, out_room);
                        }
                    }
                    outcome = .{
                        .status = .paused_copy,
                        .emitted = op - ring_pos,
                        .pending_copy = cur_copy_len - out_room,
                        .copy_distance = distance,
                    };
                    break :burst;
                }
            } else {
                @branchHint(.unlikely);
                const excess = distance - max_hist;
                if (has_serialized_static) {
                    outcome = .{
                        .status = .handoff_dict,
                        .emitted = op - ring_pos,
                        .pending_copy = cur_copy_len,
                        .copy_distance = distance,
                        .update_ring = update_ring,
                    };
                    break :burst;
                }
                if (excess <= dict_total_size) {
                    if (single_raw_dict) |raw| {
                        if (cur_copy_len <= out_room and cur_copy_len <= meta_rem) {
                            const addr = dict_total_size - excess;
                            if (addr > raw.len or raw.len - addr < cur_copy_len) {
                                syncBack(input, ip, consumed, start_bit_offset, input_read, staged_bits, staged_bit_count, stream_bits, history, ring_pos, op, dist_rb, rb_idx, last_distances, previous);
                                return error.InvalidMatch;
                            }
                            match_copy.copyBytesFast(history[op..][0..cur_copy_len], raw[addr..][0..cur_copy_len]);
                            op += cur_copy_len;
                            if (update_ring) {
                                rb_idx +%= 1;
                                dist_rb[rb_idx & 3] = distance;
                            }
                            continue;
                        }
                    }
                    outcome = .{
                        .status = .handoff_dict,
                        .emitted = op - ring_pos,
                        .pending_copy = cur_copy_len,
                        .copy_distance = distance,
                        .update_ring = update_ring,
                    };
                    break :burst;
                }
                // Standard RFC 7932 static dictionary word: write directly if
                // `out_room >= 64` (larger than any RFC static transformed word).
                if (out_room < 64) {
                    outcome = .{
                        .status = .handoff_dict,
                        .emitted = op - ring_pos,
                        .pending_copy = cur_copy_len,
                        .copy_distance = distance,
                        .update_ring = update_ring,
                    };
                    break :burst;
                }
                const static_addr = excess - dict_total_size - 1;
                const cap_len: usize = @intCast(@min(@as(u64, out_room), meta_rem));
                const n = static_dictionary.transformDirect(static_addr, cur_copy_len, history[op..][0..cap_len]) catch |err| {
                    syncBack(input, ip, consumed, start_bit_offset, input_read, staged_bits, staged_bit_count, stream_bits, history, ring_pos, op, dist_rb, rb_idx, last_distances, previous);
                    return switch (err) {
                        error.InvalidMatch => error.UnsupportedBrotliFeature,
                        error.CorruptFrame => error.CorruptFrame,
                    };
                };
                if (n == 0 and distance <= 120) {
                    syncBack(input, ip, consumed, start_bit_offset, input_read, staged_bits, staged_bit_count, stream_bits, history, ring_pos, op, dist_rb, rb_idx, last_distances, previous);
                    return error.CorruptFrame;
                }
                op += n;
            }
        }

        outcome.emitted = op - ring_pos;
        syncBack(input, ip, consumed, start_bit_offset, input_read, staged_bits, staged_bit_count, stream_bits, history, ring_pos, op, dist_rb, rb_idx, last_distances, previous);
        return outcome;
    }
};

pub noinline fn appendRingWrapped(history: []u8, op: *usize, distance: usize, len: usize) void {
    var dst = op.*;
    var rem = len;
    if (distance == history.len) {
        op.* = dst + rem;
        return;
    }
    while (rem != 0) {
        const src = if (distance <= dst) dst - distance else history.len + dst - distance;
        const src_avail = history.len - src;
        if (src > dst) {
            const gap = src - dst;
            const step = @min(rem, src_avail);
            if (step <= gap) {
                match_copy.copyBytesFast(history[dst..][0..step], history[src..][0..step]);
            } else {
                std.mem.copyForwards(u8, history[dst..][0..step], history[src..][0..step]);
            }
            dst += step;
            rem -= step;
        } else {
            const step = @min(rem, @min(src_avail, distance));
            match_copy.copyBytesFast(history[dst..][0..step], history[src..][0..step]);
            dst += step;
            rem -= step;
        }
    }
    op.* = dst;
}

inline fn syncBack(
    input: []const u8,
    ip: [*]const u8,
    consumed: usize,
    start_bit_offset: usize,
    input_read: *usize,
    staged_bits: *u128,
    staged_bit_count: *u8,
    stream_bits: *usize,
    history: []const u8,
    ring_pos: usize,
    op: usize,
    dist_rb: [4]usize,
    rb_idx: usize,
    last_distances: *[4]usize,
    previous: *[2]u8,
) void {
    const final_p = ip + (consumed >> 3);
    const bit_rem: u3 = @intCast(consumed & 7);
    const new_byte_pos = @intFromPtr(final_p) - @intFromPtr(input.ptr);
    const bits_advanced = (new_byte_pos * 8 + bit_rem) - start_bit_offset;
    stream_bits.* +%= bits_advanced;
    if (bit_rem == 0) {
        input_read.* = new_byte_pos;
        staged_bits.* = 0;
        staged_bit_count.* = 0;
    } else {
        input_read.* = new_byte_pos + 1;
        staged_bits.* = input[new_byte_pos] >> bit_rem;
        staged_bit_count.* = 8 - @as(u8, bit_rem);
    }
    last_distances.* = .{
        dist_rb[(rb_idx -% 3) & 3],
        dist_rb[(rb_idx -% 2) & 3],
        dist_rb[(rb_idx -% 1) & 3],
        dist_rb[rb_idx & 3],
    };
    const emitted = op - ring_pos;
    if (emitted >= 2) {
        previous.* = .{ history[op - 2], history[op - 1] };
    } else if (emitted == 1) {
        previous.* = .{ previous.*[1], history[op - 1] };
    }
}
