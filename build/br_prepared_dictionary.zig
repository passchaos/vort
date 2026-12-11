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
    const filter = "Brotli prepared encode dictionary contracts";
    const check = b.step("check-br-prepared-dictionary", "Execute prepared Brotli dictionary contracts on native, x86 and WASI");
    const compile_wasm = b.step("check-br-prepared-dictionary-wasm", "Compile the prepared Brotli dictionary WASI contracts");
    const x86 = b.resolveTargetQuery(.{ .cpu_arch = .x86, .os_tag = .linux, .abi = .musl });
    const wasi = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .wasi });
    for ([_]struct { suffix: []const u8, module: *std.Build.Module }{
        .{ .suffix = "", .module = native_tests },
        .{ .suffix = "-x86", .module = codecModule(b, "br", x86, optimize) },
        .{ .suffix = "-wasm", .module = codecModule(b, "br", wasi, optimize) },
    }, 0..) |variant, index| {
        const gate = b.step(b.fmt("test-br-prepared-dictionary{s}", .{variant.suffix}), "Run prepared Brotli dictionary contracts");
        const tests = b.addTest(.{
            .name = b.fmt("vort-br-prepared-dictionary{s}-tests", .{variant.suffix}),
            .root_module = variant.module,
            .filters = &.{filter},
        });
        if (index == 2) {
            tests.stack_size = 8 * 1024 * 1024;
            compile_wasm.dependOn(&tests.step);
            const run = b.addSystemCommand(&.{ "node", "tools/wasi_test_gate.js", "brotli", filter });
            run.addArtifactArg(tests);
            gate.dependOn(&b.addInstallFile(run.captureStdOut(.{}), "br-prepared-dictionary-wasm.json").step);
        } else {
            gate.dependOn(&b.addRunArtifact(tests).step);
        }
        check.dependOn(gate);
    }

    const probe = b.addExecutable(.{
        .name = "vort-br-prepared-dictionary-interop",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/br/prepared_dictionary_interop.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "vort", .module = public_module }},
        }),
    });
    const run = b.addRunArtifact(probe);
    if (b.args) |args| run.addArgs(args);
    b.step("run-br-prepared-dictionary-diff", "Compare cross-instance prepared dictionaries with libbrotli")
        .dependOn(&run.step);
    return .{ .compile_wasm = compile_wasm, .compile_probe = &probe.step };
}
