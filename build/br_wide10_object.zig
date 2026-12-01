const std = @import("std");

fn kernelObject(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step.Compile {
    const object = b.addObject(.{
        .name = b.fmt("vort-br-wide10-object-{s}", .{@tagName(target.result.cpu.arch)}),
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/br_wide10_object.zig"),
            .target = target,
            .optimize = optimize,
            .single_threaded = target.result.cpu.arch == .wasm32,
        }),
    });
    object.lto = .none;
    return object;
}

/// Experimental consumers only. The normal package keeps the scalar route
/// until linked correctness, code-generation isolation and performance pass.
pub fn register(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, vort: *std.Build.Module, provenance: *std.Build.Module) void {
    const object = kernelObject(b, target, .ReleaseFast);
    const probe = b.addExecutable(.{
        .name = "vort-br-wide10-decode-compare",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/br_wide10_compare.zig"),
            .target = target,
            .optimize = .ReleaseFast,
            .link_libc = true,
            .imports = &.{
                .{ .name = "vort", .module = vort },
                .{ .name = "benchmark_provenance", .module = provenance },
                .{ .name = "libzstd_runtime", .module = b.createModule(.{ .root_source_file = b.path("tools/zstd/libzstd_runtime.zig"), .target = target, .optimize = .ReleaseFast }) },
                .{ .name = "libbrotli_runtime", .module = b.createModule(.{ .root_source_file = b.path("tools/br/libbrotli_runtime.zig"), .target = target, .optimize = .ReleaseFast }) },
            },
        }),
    });
    probe.root_module.addObject(object);
    probe.lto = .none;
    b.step("build-br-wide10-decode-compare", "Build experimental independently compiled wide10 decoder comparison").dependOn(&b.addInstallArtifact(probe, .{}).step);

    const scalar_control = b.addExecutable(.{
        .name = "vort-br-wide10-scalar-compare",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/br_wide10_scalar_compare.zig"),
            .target = target,
            .optimize = .ReleaseFast,
            .link_libc = true,
            .imports = &.{
                .{ .name = "vort", .module = vort },
                .{ .name = "benchmark_provenance", .module = provenance },
                .{ .name = "libzstd_runtime", .module = b.createModule(.{ .root_source_file = b.path("tools/zstd/libzstd_runtime.zig"), .target = target, .optimize = .ReleaseFast }) },
                .{ .name = "libbrotli_runtime", .module = b.createModule(.{ .root_source_file = b.path("tools/br/libbrotli_runtime.zig"), .target = target, .optimize = .ReleaseFast }) },
            },
        }),
    });
    scalar_control.lto = .none;
    const scalar_install = b.addInstallArtifact(scalar_control, .{});
    b.step("build-br-wide10-scalar-compare", "Build scalar control with the same imported decoder harness").dependOn(&scalar_install.step);
    const matched = b.step("build-br-wide10-matched-compare", "Build scalar and object controls with identical imported harness names");
    matched.dependOn(&scalar_install.step);
    matched.dependOn(&b.addInstallFile(probe.getEmittedBin(), "bin/vort-br-wide10-matched-object-compare").step);

    const smoke = b.addExecutable(.{
        .name = "vort-br-wide10-smoke",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/br_wide10_smoke.zig"),
            .target = target,
            .optimize = .ReleaseFast,
            .imports = &.{.{ .name = "vort", .module = vort }},
        }),
    });
    smoke.root_module.addObject(object);
    smoke.lto = .none;
    b.step("build-br-wide10-smoke", "Build untimed public-stream wide10 object validator").dependOn(&b.addInstallArtifact(smoke, .{}).step);

    const wasi = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .wasi });
    for ([_]std.Build.ResolvedTarget{ target, wasi }, 0..) |variant, index| {
        const suffix = if (index == 0) "" else "-wasm";
        const tests = b.addTest(.{
            .name = b.fmt("vort-br-wide10-object{s}-tests", .{suffix}),
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/br_wide10_tests.zig"),
                .target = variant,
                .optimize = optimize,
                .single_threaded = index == 1,
            }),
            .filters = &.{"Brotli wide10 linked object contracts"},
            .test_runner = .{ .path = b.path("src/br_wide10_test_runner.zig"), .mode = .server },
        });
        const default_runner = b.createModule(.{
            .root_source_file = .{ .cwd_relative = b.pathJoin(&.{ b.graph.zig_lib_directory.path.?, "compiler", "test_runner.zig" }) },
            .target = variant,
            .optimize = optimize,
            .single_threaded = index == 1,
        });
        tests.root_module.addImport("br_default_test_runner", default_runner);
        tests.root_module.addObject(kernelObject(b, variant, optimize));
        const record = b.addObject(.{
            .name = b.fmt("vort-br-wide10-record{s}", .{suffix}),
            .root_module = b.createModule(.{ .root_source_file = b.path("src/br/encoder/record_optimal_object.zig"), .target = variant, .optimize = optimize }),
        });
        tests.root_module.addObject(record);
        tests.lto = .none;
        const gate = b.step(b.fmt("test-br-wide10-object{s}", .{suffix}), "Compare actual wide10 C object with scalar output and error progress");
        if (index == 0) {
            gate.dependOn(&b.addRunArtifact(tests).step);
        } else {
            tests.stack_size = 8 * 1024 * 1024;
            const run = b.addSystemCommand(&.{ "node", "tools/wasi_test_gate.js", "br-wide10", "Brotli wide10 linked object contracts" });
            run.addArtifactArg(tests);
            gate.dependOn(&b.addInstallFile(run.captureStdOut(.{}), "br-wide10-object-wasm.json").step);
        }
    }
}
