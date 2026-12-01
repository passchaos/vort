const std = @import("std");

pub const Gates = struct {
    compile_all: *std.Build.Step,
    compile_wasm: *std.Build.Step,
};

fn codecModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const module = b.createModule(.{
        .root_source_file = b.path("src/zstd.zig"),
        .target = target,
        .optimize = optimize,
        .single_threaded = target.result.cpu.arch == .wasm32,
    });
    module.addObject(b.addObject(.{
        .name = b.fmt("vort-zstd-table-retention-huffman-x2-{s}", .{@tagName(target.result.cpu.arch)}),
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/zstd_huffman_x2_object.zig"),
            .target = target,
            .optimize = optimize,
        }),
    }));
    return module;
}

pub fn register(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) Gates {
    const x86 = b.resolveTargetQuery(.{ .cpu_arch = .x86, .os_tag = .linux });
    const wasi = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .wasi });
    const compile_all = b.step("check-zstd-table-retention", "Compile all Zstd sequence table-retention contracts");
    const compile_wasm = b.step("check-zstd-table-retention-wasm", "Compile Zstd sequence table-retention WASI contracts");
    compile_all.dependOn(compile_wasm);

    for ([_]std.Build.ResolvedTarget{ target, x86, wasi }, 0..) |variant, index| {
        const suffix = ([_][]const u8{ "", "-x86", "-wasm" })[index];
        const gate = b.step(
            b.fmt("test-zstd-table-retention{s}", .{suffix}),
            "Run Zstd sequence table-retention contracts",
        );
        const codec_tests = b.addTest(.{
            .name = b.fmt("vort-zstd-table-retention{s}-tests", .{suffix}),
            .root_module = codecModule(b, variant, optimize),
            .filters = &.{
                "Zstd successor table retention",
                "Zstd raw mixed predefined compressed predefined sequence oracle",
                "zstd sequence emitter reuses compressed FSE tables across blocks",
            },
        });
        if (index == 2) {
            codec_tests.stack_size = 8 * 1024 * 1024;
            compile_wasm.dependOn(&codec_tests.step);
            const run = b.addSystemCommand(&.{ "node", "tools/zstd/table_retention_wasm_gate.js" });
            run.addArtifactArg(codec_tests);
            gate.dependOn(&b.addInstallFile(run.captureStdOut(.{}), "zstd-table-retention-wasm.json").step);
        } else {
            compile_all.dependOn(&codec_tests.step);
            gate.dependOn(&b.addRunArtifact(codec_tests).step);
        }
    }
    return .{ .compile_all = compile_all, .compile_wasm = compile_wasm };
}
