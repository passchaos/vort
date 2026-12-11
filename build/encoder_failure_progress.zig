const std = @import("std");
const gate = @import("codec_test_gate.zig");

pub fn register(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const compile_wasm = b.step("check-encoder-failure-progress-wasm", "Compile stored Deflate and Brotli encoder recovery tests for WASI");
    gate.registerGate(b, target, optimize, compile_wasm, "deflate", "deflate-stored-failure-progress", "Deflate stored failure progress", "Validate stored Deflate rollback and failure progress");
    gate.registerGate(b, target, optimize, compile_wasm, "br", "br-encoder-failure-progress", "Brotli encoder failure progress", "Validate Brotli encoding and streamed metadata failure progress");
    return compile_wasm;
}
