const assert = require("node:assert/strict");
const fs = require("node:fs");
const crypto = require("node:crypto");
const childProcess = require("node:child_process");
const { WASI } = require("node:wasi");

if (process.argv[2] === "--execute") {
    assert.equal(process.argv.length, 4);
    const path = process.argv[3];
    const bytes = fs.readFileSync(path);
    const moduleObject = new WebAssembly.Module(bytes);
    for (const entry of WebAssembly.Module.imports(moduleObject)) {
        assert.equal(entry.module, "wasi_snapshot_preview1");
        assert.equal(entry.kind, "function");
    }
    const wasi = new WASI({ version: "preview1", args: [path], env: {}, preopens: {}, returnOnExit: true });
    const instance = new WebAssembly.Instance(moduleObject, { wasi_snapshot_preview1: wasi.wasiImport });
    assert.equal(wasi.start(instance), 0);
} else {
    assert.equal(process.argv.length, 3);
    const path = process.argv[2];
    const result = childProcess.spawnSync(process.execPath, [__filename, "--execute", path], {
        encoding: "utf8",
        maxBuffer: 8 * 1024 * 1024,
    });
    if (result.stdout) process.stdout.write(result.stdout);
    if (result.stderr) process.stderr.write(result.stderr);
    if (result.error) throw result.error;
    assert.equal(result.signal, null);
    assert.equal(result.status, 0);
    const log = result.stdout + result.stderr;
    const match = /All (\d+) tests passed\./.exec(log);
    assert.ok(match, "WASI test runner must retain its complete passed-test summary");
    const testsPassed = Number(match[1]);
    assert.ok(testsPassed > 0, "A zero-test artifact cannot validate deferred preferred behavior");
    assert.match(log, /\d+\/\d+[^\n]*Brotli deferred preferred/,
        "The artifact must execute the new deferred preferred codec tests as well as its controls");
    console.log(JSON.stringify({
        target: "wasm32-wasi",
        node_version: process.version,
        wasm_sha256: crypto.createHash("sha256").update(fs.readFileSync(path)).digest("hex"),
        tests_passed: testsPassed,
        exit_code: 0,
        stack_limit_bytes: 8 * 1024 * 1024,
        measured_stack: false,
    }));
}
