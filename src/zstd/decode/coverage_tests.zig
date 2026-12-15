const std = @import("std");

pub fn contracts(comptime C: type) !void {
    var input: [32]u8 = @splat(0);
    var storage: [3]C.Record = undefined;
    var recorder = C.Recorder.init(&storage, &input);
    const header: C.Header = .{
        .width = 9,
        .regenerated_size = 400,
        .compressed_size = input.len,
        .sequence_count = 5,
        .stream_addresses = .{ @intFromPtr(input[3..].ptr), 0, 0, 0 },
        .stream_lengths = .{ 5, 5, 5, 5 },
    };
    recorder.record(.{ .begin_four = header });
    recorder.record(.{ .initial = .{ .reader_bits = @splat(72), .positions = .{ 0, 100, 200, 300 }, .ends = .{ 100, 200, 300, 400 } } });
    recorder.record(.{ .begin_bulk = .{ .offsets = @splat(7), .initial_eight = false, .initial_five = true } });
    recorder.record(.batch_five);
    recorder.record(.batch_five);
    recorder.record(.{ .end_bulk = .{ .reader_bits = @splat(16), .positions = .{ 10, 110, 210, 310 } } });
    recorder.record(.{ .tail_begin = 2 });
    recorder.record(.tail_batch_five);
    recorder.record(.tail_end);
    recorder.record(.{ .complete = .x1 });
    recorder.record(.{ .sequence = .wide });
    const first = recorder.records()[0];
    try std.testing.expectEqual(@as(?usize, 3), first.source_offset);
    try std.testing.expectEqual(@as(usize, 2), first.five_batches);
    try std.testing.expectEqual(@as(usize, 0), first.eight_batches);
    try std.testing.expectEqual(@as(usize, 1), first.tail_batches_five[2]);
    try std.testing.expectEqual(@as(?bool, true), first.reader_admitted);
    try std.testing.expect(first.completed and recorder.current == null and recorder.tail == null);
    try std.testing.expectEqual(@as(usize, 1), recorder.sequence_counts[@intFromEnum(C.SequencePath.wide)]);

    // X2 has no observed X1 reservoir state. A declined attempt is terminal.
    recorder.record(.{ .begin_four = header });
    recorder.record(.{ .complete = .x2 });
    const second = recorder.records()[1];
    try std.testing.expect(second.completed and second.reader_bits_initial == null and second.initial_eight == null);
    recorder.record(.{ .begin_four = header });
    recorder.record(.{ .complete = .declined });
    const third = recorder.records()[2];
    try std.testing.expect(!third.completed and third.route == .declined and recorder.current == null);

    // Capacity failure preserves every captured record and records missing events.
    recorder.record(.{ .begin_four = header });
    recorder.record(.batch_eight);
    recorder.record(.{ .sequence = .generic });
    try std.testing.expectEqual(@as(usize, 3), recorder.count);
    try std.testing.expectEqual(@as(usize, 1), recorder.dropped);
    try std.testing.expectEqual(@as(usize, 1), recorder.orphan_events);
    try std.testing.expectEqual(@as(usize, 1), recorder.sequence_counts[@intFromEnum(C.SequencePath.generic)]);
    try std.testing.expectEqual(@as(usize, 2), recorder.records()[0].five_batches);

    recorder = C.Recorder.init(&storage, &input);
    recorder.record(.{ .begin_four = header });
    recorder.record(.{ .tail_begin = 1 });
    try std.testing.expectEqual(C.HuffmanRoute.attempt, recorder.records()[0].route);
    try std.testing.expectEqual(@as(?usize, 0), recorder.current);
    try std.testing.expectEqual(@as(?u8, 1), recorder.tail);
}
