"use strict";
const fs = require("node:fs");
const crypto = require("node:crypto");
const assert = require("node:assert/strict");
const { WASI } = require("node:wasi");

const paths = process.argv.slice(2);
assert.equal(paths.length, 1, "usage: table_retention_wasm_gate.js codec.wasm");
const path = paths[0];
const bytes = fs.readFileSync(path);
const wasmModule = new WebAssembly.Module(bytes);
for (const item of WebAssembly.Module.imports(wasmModule)) {
    assert.equal(item.module, "wasi_snapshot_preview1");
    assert.equal(item.kind, "function");
}
const wasi = new WASI({ version: "preview1", args: [path], env: {}, preopens: {}, returnOnExit: true });
const instance = new WebAssembly.Instance(wasmModule, { wasi_snapshot_preview1: wasi.wasiImport });
const exitCode = wasi.start(instance);
assert.equal(exitCode, 0, path);
console.log(JSON.stringify({
    schema: "vort.zstd.table-retention.wasm.v1",
    pointer_bits: 32,
    status: "ok",
    executions: [{
        path,
        exit_code: exitCode,
        bytes: bytes.length,
        sha256: crypto.createHash("sha256").update(bytes).digest("hex"),
    }],
}));
