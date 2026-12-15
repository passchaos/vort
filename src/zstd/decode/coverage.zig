//! Compile-time diagnostic observer. Ordinary roots have no enabled callbacks.
//! The diagnostic root owns recording storage; codec hot paths never allocate.
const root = @import("root");

pub const enabled = if (@hasDecl(root, "vort_zstd_decode_coverage"))
    root.vort_zstd_decode_coverage
else
    false;

pub const SequencePath = enum { medium, compact, dense, wide, generic };
pub const HuffmanRoute = enum { attempt, x1, x2, wide_x2, declined };

pub const Header = struct {
    width: u8,
    regenerated_size: usize,
    compressed_size: usize,
    sequence_count: usize,
    stream_addresses: [4]usize,
    stream_lengths: [4]usize,
};

pub const Initial = struct {
    reader_bits: [4]usize,
    positions: [4]usize,
    ends: [4]usize,
};

pub const Bulk = struct {
    offsets: [4]usize,
    initial_eight: bool,
    initial_five: bool,
};

pub const Final = struct { reader_bits: [4]usize, positions: [4]usize };

pub const Event = union(enum) {
    begin_four: Header,
    initial: Initial,
    begin_bulk: Bulk,
    batch_eight,
    batch_five,
    end_bulk: Final,
    tail_begin: u8,
    tail_batch_five,
    tail_end,
    complete: HuffmanRoute,
    sequence: SequencePath,
};

pub inline fn emit(event: Event) void {
    if (comptime enabled) root.vortZstdCoverageRecord(event);
}

pub const Record = struct {
    ordinal: usize,
    source_offset: ?usize,
    header: Header,
    route: HuffmanRoute = .attempt,
    reader_bits_initial: ?[4]usize = null,
    positions_initial: ?[4]usize = null,
    ends: ?[4]usize = null,
    reader_admitted: ?bool = null,
    reservoir_offsets: ?[4]usize = null,
    initial_eight: ?bool = null,
    initial_five: ?bool = null,
    eight_batches: usize = 0,
    five_batches: usize = 0,
    reader_bits_after_bulk: ?[4]usize = null,
    positions_after_bulk: ?[4]usize = null,
    tail_batches_five: [4]usize = @splat(0),
    completed: bool = false,
};

pub const Recorder = struct {
    storage: []Record,
    input_address: usize,
    input_length: usize,
    count: usize = 0,
    dropped: usize = 0,
    current: ?usize = null,
    tail: ?u8 = null,
    sequence_counts: [5]usize = @splat(0),
    orphan_events: usize = 0,

    pub fn init(storage: []Record, input: []const u8) Recorder {
        return .{ .storage = storage, .input_address = @intFromPtr(input.ptr), .input_length = input.len };
    }

    pub fn records(self: *const Recorder) []const Record {
        return self.storage[0..self.count];
    }

    pub fn record(self: *Recorder, event: Event) void {
        switch (event) {
            .begin_four => |header| {
                self.tail = null;
                if (self.count == self.storage.len) {
                    self.dropped += 1;
                    self.current = null;
                    return;
                }
                const address = header.stream_addresses[0];
                const offset = if (address >= self.input_address and address - self.input_address <= self.input_length)
                    address - self.input_address
                else
                    null;
                self.storage[self.count] = .{ .ordinal = self.count, .source_offset = offset, .header = header };
                self.current = self.count;
                self.count += 1;
            },
            .sequence => |path| self.sequence_counts[@intFromEnum(path)] += 1,
            else => {
                const index = self.current orelse {
                    self.orphan_events += 1;
                    return;
                };
                const item = &self.storage[index];
                switch (event) {
                    .initial => |initial| {
                        item.reader_bits_initial = initial.reader_bits;
                        item.positions_initial = initial.positions;
                        item.ends = initial.ends;
                        var admitted = true;
                        for (initial.reader_bits) |bits| admitted = admitted and bits > 56;
                        item.reader_admitted = admitted;
                    },
                    .begin_bulk => |bulk| {
                        item.reservoir_offsets = bulk.offsets;
                        item.initial_eight = bulk.initial_eight;
                        item.initial_five = bulk.initial_five;
                    },
                    .batch_eight => item.eight_batches += 1,
                    .batch_five => item.five_batches += 1,
                    .end_bulk => |final| {
                        item.reader_bits_after_bulk = final.reader_bits;
                        item.positions_after_bulk = final.positions;
                    },
                    .tail_begin => |stream| self.tail = stream,
                    .tail_batch_five => {
                        if (self.tail) |stream| item.tail_batches_five[stream] += 1 else self.orphan_events += 1;
                    },
                    .tail_end => self.tail = null,
                    .complete => |route| {
                        item.route = route;
                        item.completed = route != .declined;
                        self.current = null;
                        self.tail = null;
                    },
                    .begin_four, .sequence => unreachable,
                }
            },
        }
    }
};

test "Zstd diagnostic observer records execution and preserves incomplete state" {
    try @import("coverage_tests.zig").contracts(@This());
}
