const std = @import("std");

const filters: []const []const u8 = &.{ "br meta-block diagnostic contracts", "literal pair" };

pub fn register(
    b: *std.Build,
    optimize: std.builtin.OptimizeMode,
    native_module: *std.Build.Module,
    wasm_target: std.Build.ResolvedTarget,
    wasm_record_object: *std.Build.Step.Compile,
    wasm_check: *std.Build.Step,
) void {
    const native = b.addTest(.{
        .name = "vort-br-literal-pair-diagnostic-tests",
        .root_module = native_module,
        .filters = filters,
    });
    b.step("test-br-literal-pair-diagnostics", "Validate scoped literal pair tracker, diagnostic replay and allocation failure contracts")
        .dependOn(&b.addRunArtifact(native).step);

    const wasm_module = b.createModule(.{
        .root_source_file = b.path("src/br.zig"),
        .target = wasm_target,
        .optimize = optimize,
        .single_threaded = true,
    });
    wasm_module.addObject(wasm_record_object);
    const wasm = b.addTest(.{
        .name = "vort-br-literal-pair-diagnostic-wasm-tests",
        .root_module = wasm_module,
        .filters = filters,
    });
    wasm.stack_size = 8 * 1024 * 1024;
    const run_wasm = b.addSystemCommand(&.{ "node", "tools/br/decode_mozilla/literal_pair_wasm_gate.js" });
    run_wasm.addArtifactArg(wasm);
    b.step("test-br-literal-pair-diagnostics-wasm", "Execute scoped literal pair tracker, replay and allocation contracts on 32-bit WASI")
        .dependOn(&run_wasm.step);
    wasm_check.dependOn(&wasm.step);
}
