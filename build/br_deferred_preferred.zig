const std = @import("std");

const filters: []const []const u8 = &.{
    "Brotli deferred preferred",
    "command group selection",
    "entropy wire selection",
    "Brotli context primary",
};

pub fn register(
    b: *std.Build,
    optimize: std.builtin.OptimizeMode,
    native_module: *std.Build.Module,
    wasm_target: std.Build.ResolvedTarget,
    wasm_record_object: *std.Build.Step.Compile,
    wasm_check: *std.Build.Step,
) void {
    const native = b.addTest(.{
        .name = "vort-br-deferred-preferred-tests",
        .root_module = native_module,
        .filters = filters,
    });
    b.step("test-br-deferred-preferred", "Compare deferred and materialized preferred choices, complete wires and resource contracts")
        .dependOn(&b.addRunArtifact(native).step);

    const wasm_module = b.createModule(.{
        .root_source_file = b.path("src/br.zig"),
        .target = wasm_target,
        .optimize = optimize,
        .single_threaded = true,
    });
    wasm_module.addObject(wasm_record_object);
    const wasm = b.addTest(.{
        .name = "vort-br-deferred-preferred-wasm-tests",
        .root_module = wasm_module,
        .filters = filters,
    });
    wasm.stack_size = 8 * 1024 * 1024;
    const build_only = b.step("build-br-deferred-preferred", "Compile and install frozen deferred preferred Native/WASI test artifacts without running them");
    build_only.dependOn(&b.addInstallArtifact(native, .{}).step);
    build_only.dependOn(&b.addInstallArtifact(wasm, .{}).step);
    const run_wasm = b.addSystemCommand(&.{ "node", "tools/br/deferred_preferred_wasm_gate.js" });
    run_wasm.addArtifactArg(wasm);
    b.step("test-br-deferred-preferred-wasm", "Execute deferred preferred wire and ownership oracles on 32-bit WASI")
        .dependOn(&run_wasm.step);
    wasm_check.dependOn(&run_wasm.step);
}
