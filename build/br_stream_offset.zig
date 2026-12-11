const std = @import("std");
const codecModule = @import("incremental_encode_borrows.zig").codecModule;

pub const Gates = struct {
    compile_wasm: *std.Build.Step,
    compile_probe: *std.Build.Step,
};

pub fn register(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    native_tests: *std.Build.Module,
    public_module: *std.Build.Module,
) Gates {
    const filter = "Brotli incremental stream offset";
    const check = b.step("check-br-stream-offset", "Execute Brotli fragmented stream contracts on native, x86 and WASI");
    const compile_wasm = b.step("check-br-stream-offset-wasm", "Compile the Brotli stream-offset WASI contracts");
    const x86 = b.resolveTargetQuery(.{ .cpu_arch = .x86, .os_tag = .linux, .abi = .musl });
    const wasi = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .wasi });
    for ([_]struct { suffix: []const u8, module: *std.Build.Module }{
        .{ .suffix = "", .module = native_tests },
        .{ .suffix = "-x86", .module = codecModule(b, "br", x86, optimize) },
        .{ .suffix = "-wasm", .module = codecModule(b, "br", wasi, optimize) },
    }, 0..) |variant, index| {
        const gate = b.step(b.fmt("test-br-stream-offset{s}", .{variant.suffix}), "Run incremental Brotli stream-offset contracts");
        const tests = b.addTest(.{
            .name = b.fmt("vort-br-stream-offset{s}-tests", .{variant.suffix}),
            .root_module = variant.module,
            .filters = &.{filter},
        });
        if (index == 2) {
            tests.stack_size = 8 * 1024 * 1024;
            compile_wasm.dependOn(&tests.step);
            const run = b.addSystemCommand(&.{ "node", "tools/wasi_test_gate.js", "brotli", filter });
            run.addArtifactArg(tests);
            gate.dependOn(&b.addInstallFile(run.captureStdOut(.{}), "br-stream-offset-wasm.json").step);
        } else {
            gate.dependOn(&b.addRunArtifact(tests).step);
        }
        check.dependOn(gate);
    }

    const probe = b.addExecutable(.{
        .name = "vort-br-stream-offset-interop",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/br/stream_offset_interop.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "vort", .module = public_module }},
        }),
    });
    const run = b.addRunArtifact(probe);
    if (b.args) |args| run.addArgs(args);
    b.step("run-br-stream-offset-diff", "Compare mixed libbrotli and Vort stream fragments")
        .dependOn(&run.step);
    return .{ .compile_wasm = compile_wasm, .compile_probe = &probe.step };
}
