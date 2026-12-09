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
    "br prepared joint literal retained model owner contracts",
    "br prepared joint literal retains scored models",
    "joint retained model reproduces oracle modes assignments trees payload and map",
    "joint retained model exact duplicate and loss bounds prune without changing the oracle winner",
    "joint retained model pointer and shape keys survive plan moves and reject stale borrows",
    "joint retained model supports maximum geometry and preserves strict tie null result",
    "joint retained model requested heap accounting and scratch admission are exact",
    "joint retained model rejects unsupported options before allocation and validates input",
    "joint retained model constructor cap and ownership rejection leave borrowed allocations intact",
    "joint retained model cleans every partial allocation including winner replacements and null results",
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
    const index = lines.findIndex((line) => /^\d+\/\d+/.test(line) && line.includes(`${name}...`));
    assert.ok(index >= 0, `The artifact must execute ${name}`);
    let passed = lines[index].endsWith(`${name}...OK`);
    for (let next = index + 1; !passed && next < lines.length; next++) {
        if (/^\d+\/\d+/.test(lines[next]) || /^All \d+ tests passed\./.test(lines[next])) break;
        if (lines[next] === "OK") passed = true;
    }
    assert.ok(passed, `The artifact must execute and pass ${name}`);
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
