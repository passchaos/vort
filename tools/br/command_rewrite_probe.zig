//! Hold a decoded command plan fixed and measure the planned writer's wire.
const std = @import("std");
const br = @import("vort_br");
const Rewrite = br.BrTestSupport.CommandRewrite;
const output_identity = @import("encode_samples.zig");
const provenance = @import("benchmark_provenance");

pub fn main(init: std.process.Init) !void {
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);
    defer args.deinit();
    _ = args.next();
    const input_path = args.next() orelse return error.MissingInput;
    const wire_path = args.next() orelse return error.MissingWire;
    const quality = try std.fmt.parseInt(u4, args.next() orelse "11", 10);
    const output_path = args.next() orelse return error.MissingOutput;
    if (args.next() != null) return error.UnknownArgument;
    try output_identity.requireDistinctOutputs(init.io, init.gpa, output_path, input_path);
    try output_identity.requireDistinctOutputs(init.io, init.gpa, output_path, wire_path);
    // Zig 0.16's readFileAlloc limit is exclusive; the inspector admits 64 KiB.
    const input = try std.Io.Dir.cwd().readFileAlloc(init.io, input_path, init.gpa, .limited(64 * 1024 + 1));
    defer init.gpa.free(input);
    const wire = try std.Io.Dir.cwd().readFileAlloc(init.io, wire_path, init.gpa, .limited(1024 * 1024 + 1));
    defer init.gpa.free(wire);
    const plan = try Rewrite.collect(init.gpa, input, wire);
    defer plan.deinit(init.gpa);
    const rewritten = try Rewrite.encode(init.gpa, input, plan.commands, quality, plan.window_bits);
    defer init.gpa.free(rewritten);
    const rewritten_plan = try Rewrite.collect(init.gpa, input, rewritten);
    defer rewritten_plan.deinit(init.gpa);
    if (!Rewrite.sameCommands(plan.commands, rewritten_plan.commands)) return error.ProbePlanChanged;
    const normal = try br.encodePlannedStreamWithOptionsAlloc(init.gpa, input, .{ .quality = quality });
    defer init.gpa.free(normal);
    const normal_plan = try Rewrite.collect(init.gpa, input, normal);
    defer normal_plan.deinit(init.gpa);
    const Fixed = struct { bytes: usize, stats: @TypeOf(plan.stats) };
    var fixed: [2]?Fixed = .{ null, null };
    var fixed_joint: [2]?Fixed = .{ null, null };
    var fixed_joint_errors: [2]?[]const u8 = .{ null, null };
    var remodeled: ?Fixed = null;
    if (plan.context) |context| {
        for (0..2) |variant| {
            const fixed_wire = try Rewrite.encodeFixedContext(init.gpa, input, plan.commands, context, plan.window_bits, plan.stats.npostfix, plan.stats.ndirect, variant == 1);
            defer init.gpa.free(fixed_wire);
            const fixed_plan = try Rewrite.collect(init.gpa, input, fixed_wire);
            defer fixed_plan.deinit(init.gpa);
            if (!Rewrite.sameCommands(plan.commands, fixed_plan.commands)) return error.ProbePlanChanged;
            fixed[variant] = .{ .bytes = fixed_wire.len, .stats = fixed_plan.stats };
            try writeVariant(init, input_path, wire_path, output_path, "context", variant, fixed_wire);
        }
    }
    if (plan.joint) |*joint| {
        for (0..2) |variant| {
            const fixed_wire = Rewrite.encodeFixedJoint(init.gpa, input, plan.commands, joint, plan.window_bits, if (variant == 0) plan.stats.npostfix else 0, if (variant == 0) plan.stats.ndirect else 15) catch |err| {
                fixed_joint_errors[variant] = @errorName(err);
                continue;
            };
            defer init.gpa.free(fixed_wire);
            const fixed_plan = try Rewrite.collect(init.gpa, input, fixed_wire);
            defer fixed_plan.deinit(init.gpa);
            if (!Rewrite.sameCommands(plan.commands, fixed_plan.commands)) return error.ProbePlanChanged;
            fixed_joint[variant] = .{ .bytes = fixed_wire.len, .stats = fixed_plan.stats };
            try writeVariant(init, input_path, wire_path, output_path, "joint", variant, fixed_wire);
        }
        if (try Rewrite.remodel(init.gpa, input, plan.commands, joint)) |model| {
            defer model.deinit(init.gpa);
            const model_wire = try Rewrite.encodeFixedJoint(init.gpa, input, plan.commands, &model, plan.window_bits, plan.stats.npostfix, plan.stats.ndirect);
            defer init.gpa.free(model_wire);
            const model_plan = try Rewrite.collect(init.gpa, input, model_wire);
            defer model_plan.deinit(init.gpa);
            if (!Rewrite.sameCommands(plan.commands, model_plan.commands)) return error.ProbePlanChanged;
            remodeled = .{ .bytes = model_wire.len, .stats = model_plan.stats };
            try writeVariant(init, input_path, wire_path, output_path, "modeled", 0, model_wire);
        }
    }
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = output_path, .data = rewritten });
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    const info = try provenance.capture(init.io, init.gpa, init.minimal.args, "single");
    defer info.deinit(init.gpa);
    const input_sha = provenance.sha256Hex(input);
    const reference_sha = provenance.sha256Hex(wire);
    const rewritten_sha = provenance.sha256Hex(rewritten);
    try std.json.Stringify.value(.{
        .schema = "vort.brotli.command-rewrite.v1",
        .provenance = info,
        .input_sha256 = input_sha[0..],
        .reference_sha256 = reference_sha[0..],
        .rewritten_sha256 = rewritten_sha[0..],
        .semantic_commands_verified = true,
        .input_bytes = input.len,
        .quality = quality,
        .reference_bytes = wire.len,
        .normal_bytes = normal.len,
        .rewritten_bytes = rewritten.len,
        .reference_commands = plan.commands.len,
        .normal_commands = normal_plan.commands.len,
        .rewritten_commands = rewritten_plan.commands.len,
        .reference = plan.stats,
        .normal = normal_plan.stats,
        .rewritten = rewritten_plan.stats,
        .fixed_reference_context = fixed,
        .fixed_reference_joint = fixed_joint,
        .fixed_reference_joint_errors = fixed_joint_errors,
        .remodeled_reference_blocks = remodeled,
    }, .{}, &stdout.interface);
    try stdout.interface.writeByte('\n');
    try stdout.interface.flush();
}

fn writeVariant(init: std.process.Init, input: []const u8, wire: []const u8, output: []const u8, family: []const u8, variant: usize, bytes: []const u8) !void {
    const path = try std.fmt.allocPrint(init.gpa, "{s}.{s}-{d}.br", .{ output, family, variant });
    defer init.gpa.free(path);
    try output_identity.requireDistinctOutputs(init.io, init.gpa, path, input);
    try output_identity.requireDistinctOutputs(init.io, init.gpa, path, wire);
    try output_identity.requireDistinctOutputs(init.io, init.gpa, path, output);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = bytes });
}
