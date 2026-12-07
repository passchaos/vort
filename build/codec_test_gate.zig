const std = @import("std");
const codecModule = @import("incremental_encode_borrows.zig").codecModule;

/// One focused codec gate in Native and actual WASI execution. Runtime gates
/// stay explicit; check-wasm only compiles the test artifact.
pub fn registerGate(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    compile_wasm: *std.Build.Step,
    family: []const u8,
    name: []const u8,
    filter: []const u8,
    description: []const u8,
) void {
    const wasi = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .wasi });
    for ([_]struct { target: std.Build.ResolvedTarget, suffix: []const u8 }{
        .{ .target = target, .suffix = "" },
        .{ .target = wasi, .suffix = "-wasm" },
    }, 0..) |variant, index| {
        const tests = b.addTest(.{
            .name = b.fmt("vort-{s}{s}-tests", .{ name, variant.suffix }),
            .root_module = codecModule(b, family, variant.target, optimize),
            .filters = &.{filter},
        });
        const gate = b.step(b.fmt("test-{s}{s}", .{ name, variant.suffix }), description);
        if (index == 0) {
            gate.dependOn(&b.addRunArtifact(tests).step);
        } else {
            tests.stack_size = 16 * 1024 * 1024;
            compile_wasm.dependOn(&tests.step);
            const run = b.addSystemCommand(&.{ "node", "tools/wasi_test_gate.js", family, filter });
            run.addArtifactArg(tests);
            gate.dependOn(&b.addInstallFile(run.captureStdOut(.{}), b.fmt("{s}-wasm.json", .{name})).step);
        }
    }
}
