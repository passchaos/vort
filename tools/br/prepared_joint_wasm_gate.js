const assert = require("node:assert/strict");
const fs = require("node:fs");
const crypto = require("node:crypto");
const childProcess = require("node:child_process");
const path = require("node:path");

assert.equal(process.argv.length, 3);
const artifact = process.argv[2];
const expectedTests = [
    "br prepared joint literal counts and emits the reference wire",
    "br prepared joint literal releases every allocation failure",
    "br prepared joint literal preserves complete quality winners",
];
const result = childProcess.spawnSync(process.execPath, [
    path.join(__dirname, "deferred_preferred_wasm_gate.js"), "--execute", artifact,
], {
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
assert.ok(testsPassed > 0, "A zero-test artifact cannot validate prepared joint literal behavior");
assert.ok(testsPassed >= expectedTests.length, "The artifact must execute all prepared joint literal tests");
const lines = log.split(/\r?\n/);
for (const name of expectedTests) {
    assert.ok(lines.some((line) => /^\d+\/\d+/.test(line) && line.endsWith(`${name}...OK`)),
        `The artifact must execute and pass ${name}`);
}
console.log(JSON.stringify({
    target: "wasm32-wasi",
    node_version: process.version,
    wasm_sha256: crypto.createHash("sha256").update(fs.readFileSync(artifact)).digest("hex"),
    tests_passed: testsPassed,
    test_names: expectedTests,
    exit_code: 0,
    stack_limit_bytes: 8 * 1024 * 1024,
    measured_stack: false,
}));
